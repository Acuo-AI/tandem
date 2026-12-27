import Foundation
import GRDB

extension LocalChatRepository: NativeTaskRepository {
    static func migrateNativeTasks(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE native_task_outbox (
                id TEXT PRIMARY KEY NOT NULL,
                intent_key TEXT UNIQUE NOT NULL,
                conversation_id TEXT,
                reference_json BLOB,
                orphaned INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX native_task_conversation ON native_task_outbox(conversation_id);
            CREATE TABLE native_task_generations (
                request_id TEXT NOT NULL REFERENCES native_task_outbox(id),
                generation_key TEXT NOT NULL,
                messages_digest TEXT NOT NULL,
                reserved_until DOUBLE NOT NULL,
                state TEXT NOT NULL CHECK (state IN ('reserved', 'completed', 'failed')),
                response TEXT,
                failure TEXT,
                PRIMARY KEY(request_id, generation_key)
            );
            """)
    }

    nonisolated static func admissionBinding(_ request: NativeResearchTaskRequest, profile: NativeTaskProfileBinding?,
                                             engine: NativeTaskEngineIdentity) throws -> NativeTaskAdmissionBinding? {
        guard let profile else { return nil }
        let sized = engine == NativeTaskLocalEngine.identity && NativeResearchTaskRequest.chatWorkerTypes.contains(request.workerType)
        let companion = engine == NativeTaskLocalEngine.identity && request.workerType == "companion"
        return NativeTaskAdmissionBinding(id: profile.id, admissionBase: profile.provider.base,
            enrollmentDigest: nativeTaskDigest(try nativeTaskEncoded(profile) + nativeTaskEncoded(request)),
            outputTokens: sized || companion ? profile.outputLimit : nil,
            reasoning: sized ? profile.reasoning ?? false : nil,
            contextTokens: sized ? profile.contextTokens ?? NativeResourcePolicy.defaultContextTokens : companion ? profile.contextTokens : nil,
            planner: engine == NativeTaskLocalEngine.identity ? profile.planner : nil)
    }

    func prepareTaskReference(origin: NativeTaskOrigin, engine: NativeTaskEngineIdentity,
                              request: NativeResearchTaskRequest,
                              profile: NativeTaskProfileBinding?,
                              options: NativeTaskResearchOptions = .standard) throws -> NativeTaskReference {
        try database.write { db in
            try Self.prepareTaskReference(db, origin: origin, engine: engine, request: request, profile: profile, options: options)
        }
    }

    func prepareTaskChange(id: UUID, change: NativeTaskPendingChange, engine: NativeTaskEngineIdentity,
                           request: NativeResearchTaskRequest, profile: NativeTaskProfileBinding?,
                           options: NativeTaskResearchOptions) throws -> NativeTaskReference? {
        try database.write { db in
            guard var old = try Self.readTaskReference(db, id: id), old.pendingChange == change, old.replacedBy == nil,
                  old.cancelRequested else { return nil }
            if old.engine == NativeTaskLocalEngine.identity,
               let state = try String.fetchOne(db, sql: "SELECT state FROM native_engine_tasks WHERE creation_key = ?",
                                               arguments: [old.createRequest.idempotencyKey]),
               NativeTaskState(rawValue: state)?.isTerminal != true { return nil }
            var prepared = try Self.prepareTaskReference(db, origin: change.origin, engine: engine, request: request,
                                                         profile: profile, options: options, replacing: old, change: change)
            guard prepared.id != id, prepared.request == request else { throw NativeTaskError.persistenceUnavailable }
            if engine == NativeTaskLocalEngine.identity, old.request.dot != nil {
                guard try NativeAssignmentSource.saved(db, id: prepared.id)?.previousID == old.id else {
                    throw NativeTaskError.persistenceUnavailable
                }
            }
            prepared.assignmentGeneration = (old.assignmentGeneration ?? 0) + 1
            try Self.persistReference(db, prepared)
            try db.execute(sql: "INSERT INTO assignment_predecessors(successor, predecessor) VALUES (?, ?)",
                           arguments: [prepared.id.uuidString, old.id.uuidString])
            old.replacedBy = prepared.id
            old.pendingChange = nil
            try db.execute(sql: "UPDATE native_task_outbox SET reference_json = ? WHERE id = ?",
                           arguments: [try nativeTaskEncoded(old), id.uuidString])
            return prepared
        }
    }

    static func prepareTaskReference(_ db: Database, origin: NativeTaskOrigin, engine: NativeTaskEngineIdentity,
                                     request: NativeResearchTaskRequest, profile: NativeTaskProfileBinding?,
                                     options: NativeTaskResearchOptions, replacing: NativeTaskReference? = nil,
                                     change: NativeTaskPendingChange? = nil) throws -> NativeTaskReference {
        struct Intent: Encodable {
            let userMessageID: UUID
            let engine: NativeTaskEngineIdentity
            let index: Int?
        }
        let index = origin.index ?? 0
        let intentKey = nativeTaskDigest(try nativeTaskEncoded(
            Intent(userMessageID: origin.userMessageID, engine: engine, index: index > 0 ? index : nil)))
        if let bytes = try Data.fetchOne(db, sql: """
            SELECT reference_json FROM native_task_outbox WHERE conversation_id = ?
            AND json_extract(CAST(reference_json AS TEXT), '$.origin.userMessageID') = ?
            AND COALESCE(json_extract(CAST(reference_json AS TEXT), '$.origin.index'), 0) = ? ORDER BY rowid LIMIT 1
            """, arguments: [origin.conversationID, origin.userMessageID.uuidString, index]) {
            let existing = try Self.asked(db, try JSONDecoder().decode(NativeTaskReference.self, from: bytes))
            guard existing.engine == engine else { throw NativeTaskError.engineChanged }
            return existing
        }
        if let row = try Row.fetchOne(db, sql: "SELECT reference_json FROM native_task_outbox WHERE intent_key = ?",
                                      arguments: [intentKey]) {
            guard let bytes: Data = row["reference_json"] else { throw NativeTaskError.persistenceUnavailable }
            return try Self.asked(db, try JSONDecoder().decode(NativeTaskReference.self, from: bytes))
        }
        guard (1...5).contains(options.subquestions), (0...4).contains(options.pagesPerQuestion) else {
            throw NativeTaskError.invalidRequest("Research limits must be bounded.")
        }
        if origin.onItsOwn != true, let raw = try String.fetchOne(db, sql: "SELECT record_json FROM native_conversation_turns WHERE assistant_message_id = ?",
                                                                 arguments: [origin.assistantMessageID.uuidString]),
           (try? JSONDecoder().decode(NativeConversationTurn.self, from: Data(raw.utf8)))?.stoppedByPerson == true {
            throw NativeTaskError.replyStopped
        }
        let count = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM messages WHERE conversation_id = ? AND
            ((id = ? AND role = 'user') OR (id = ? AND role = 'assistant'))
            """, arguments: [origin.conversationID, origin.userMessageID.uuidString,
                               origin.assistantMessageID.uuidString])
        guard count == 2 else { throw NativeTaskError.persistenceUnavailable }
        let id = UUID()
        let binding = try Self.admissionBinding(request, profile: profile, engine: engine)
        let create = NativeTaskCreateRequest(request: request, idempotencyKey: id, nativeBinding: binding, options: options)
        let reference = NativeTaskReference(
            id: id, origin: origin, engine: engine, request: request, createRequest: create,
            body: try create.encoded(), profile: profile, remoteTaskID: nil, deliveryState: .pending,
            cancelRequested: false, cancelDelivered: false, lastDeliveryError: nil, snapshot: nil)
        try db.execute(sql: """
            INSERT INTO native_task_outbox(id, intent_key, conversation_id, reference_json)
            VALUES (?, ?, ?, ?)
            """, arguments: [id.uuidString, intentKey, origin.conversationID, try nativeTaskEncoded(reference)])
        if let target = origin.replacingDraft, request.workerType == "document", replacing == nil,
           let draft = try readTaskReference(db, id: target), draft.engine == engine, draft.origin.userMessageID != origin.userMessageID {
            try retireDraft(db, target: target, conversationID: origin.conversationID, message: origin.assistantMessageID, replacement: id)
        }
        let previous = try replacing.flatMap { try NativeAssignmentSource.ensure(db, $0) }
        try NativeAssignmentSource.capture(db, reference, previous: previous, change: change)
        try ReviewedWorkflow.bind(db, reference: reference)
        return try Self.asked(db, reference)
    }

    func taskReferences(conversationID: String? = nil) throws -> [NativeTaskReference] {
        try database.read { db in
            let rows: [Row]
            if let conversationID {
                rows = try Row.fetchAll(db, sql: """
                    SELECT reference_json FROM native_task_outbox
                    WHERE conversation_id = ? AND reference_json IS NOT NULL
                    """, arguments: [conversationID])
            } else {
                let token = [try Int64.fetchOne(db, sql: "PRAGMA data_version") ?? 0,
                             try Int64.fetchOne(db, sql: "SELECT total_changes()") ?? 0]
                if let held = taskReferencesRead.withLock({ $0 }), held.token == token { return held.references }
                let references = try Row.fetchAll(db, sql: "SELECT reference_json FROM native_task_outbox WHERE reference_json IS NOT NULL").map { row in
                    let bytes: Data = row["reference_json"]
                    return try Self.asked(db, try JSONDecoder().decode(NativeTaskReference.self, from: bytes))
                }
                taskReferencesRead.withLock { $0 = (token, references) }
                return references
            }
            return try rows.map { row in
                let bytes: Data = row["reference_json"]
                return try Self.asked(db, try JSONDecoder().decode(NativeTaskReference.self, from: bytes))
            }
        }
    }

    func taskReference(id: UUID) throws -> NativeTaskReference? {
        try database.read { db in try Self.readTaskReference(db, id: id) }
    }

    func acknowledgeTaskReference(id: UUID, snapshot: NativeTaskSnapshot) throws -> NativeTaskReference {
        try mutateTaskReference(id) { reference in
            guard reference.remoteTaskID == nil || reference.remoteTaskID == snapshot.id,
                  reference.createRequest.payload == snapshot.payload else { throw NativeTaskError.invalidResponse }
            if reference.snapshot?.state.isTerminal == true || NativeTaskReference.older(snapshot, than: reference.snapshot) { return }
            reference.remoteTaskID = snapshot.id
            reference.deliveryState = .accepted
            reference.snapshot = snapshot
            reference.lastDeliveryError = nil
        }
    }

    func failTaskDelivery(id: UUID, permanent: Bool, message: String) throws -> NativeTaskReference {
        try mutateTaskReference(id) { reference in
            if permanent && reference.remoteTaskID == nil { reference.deliveryState = .rejected }
            reference.lastDeliveryError = String(message.prefix(300))
        }
    }

    func requestTaskCancellation(id: UUID) throws -> NativeTaskReference {
        try database.write { db in
            guard var reference = try Self.readTaskReference(db, id: id) else { throw NativeTaskError.persistenceUnavailable }
            if !reference.cancelRequested {
                reference.cancelRequested = true
                try Self.persistReference(db, reference)
            }
            if reference.createRequest.workerType == "companion" { try NativeTaskStore.stop(db, reference: reference) }
            try Self.cleanOrphanedTask(db, reference: reference)
            return reference
        }
    }

    func withdrawTaskChange(id: UUID) throws -> Bool {
        var withdrawn = false
        _ = try mutateTaskReference(id) { reference in
            withdrawn = reference.pendingChange != nil && reference.replacedBy == nil
            if withdrawn { reference.pendingChange = nil }
        }
        return withdrawn
    }

    static func persistReference(_ db: Database, _ reference: NativeTaskReference) throws {
        try db.execute(sql: "UPDATE native_task_outbox SET reference_json = ? WHERE id = ?",
                       arguments: [try nativeTaskEncoded(reference), reference.id.uuidString])
    }

    static func retireDraft(_ db: Database, target: UUID, conversationID: String, message: UUID, replacement: UUID? = nil) throws {
        guard var draft = try readTaskReference(db, id: target), draft.origin.conversationID == conversationID,
              draft.origin.assistantMessageID != message, draft.request.workerType == "document", draft.request.scheduleID == nil,
              draft.pendingChange == nil, draft.replacedBy == nil else { return }
        if draft.revoked == true {
            guard let replacement, draft.correctionMessageID == message else { return }
            draft.replacedBy = replacement
            try persistReference(db, draft)
            return
        }
        guard !draft.cancelRequested, draft.deliveryState != .rejected,
              try Bool.fetchOne(db, sql: "SELECT 1 FROM native_task_deliveries WHERE reference_id = ? AND kind IN (?, ?)",
                                arguments: [target.uuidString, NativeDeliveredMessage.result, NativeDeliveredMessage.library]) != true else { return }
        draft.correctionMessageID = message
        draft.replacedBy = replacement
        try revokeAssignment(db, reference: &draft)
    }

    static func revokeAssignment(_ db: Database, reference: inout NativeTaskReference) throws {
        reference.revoked = true
        reference.cancelRequested = true
        try persistReference(db, reference)
        try NativeTaskStore.stop(db, reference: reference)
        try db.execute(sql: "UPDATE native_task_retries SET pending = 0 WHERE reference_id = ?", arguments: [reference.id.uuidString])
        try db.execute(sql: "UPDATE native_task_projections SET request_generation = request_generation + 1 WHERE reference_id = ?",
                       arguments: [reference.id.uuidString])
    }

    func saveTaskChange(id: UUID, change: NativeTaskPendingChange) throws -> NativeTaskReference {
        try database.write { db in
            guard var reference = try Self.readTaskReference(db, id: id), reference.replacedBy == nil else {
                throw NativeTaskError.persistenceUnavailable
            }
            if reference.pendingChange == change { return reference }
            guard reference.pendingChange == nil, reference.revoked != true else { throw NativeTaskError.persistenceUnavailable }
            let projected = try Self.readTaskProjection(db, id: id)?.snapshot
            var states = [projected?.state, reference.snapshot?.state].compactMap { $0 }
            if reference.engine == NativeTaskLocalEngine.identity,
               let raw = try String.fetchOne(db, sql: "SELECT state FROM native_engine_tasks WHERE creation_key = ?",
                                             arguments: [reference.createRequest.idempotencyKey]),
               let local = NativeTaskState(rawValue: raw) {
                states.append(local)
            }
            guard !states.contains(where: { $0.isTerminal && $0 != .canceled }) else { throw NativeTaskError.persistenceUnavailable }
            reference.pendingChange = change
            try Self.revokeAssignment(db, reference: &reference)
            return reference
        }
    }

    func acknowledgeTaskCancellation(id: UUID, snapshot: NativeTaskSnapshot) throws -> NativeTaskReference {
        try mutateTaskReference(id) { reference in
            guard reference.remoteTaskID == snapshot.id,
                  reference.createRequest.payload == snapshot.payload else { throw NativeTaskError.invalidResponse }
            if reference.isLocalChatDocument, !reference.cancelRequested { return }
            guard snapshot.cancelRequested || snapshot.state.isTerminal else { throw NativeTaskError.invalidResponse }
            if NativeTaskReference.older(snapshot, than: reference.snapshot) { return }
            if reference.snapshot?.state.isTerminal == true {
                reference.cancelDelivered = true
                reference.lastDeliveryError = nil
                return
            }
            reference.snapshot = snapshot
            reference.cancelDelivered = snapshot.state.isTerminal
            reference.lastDeliveryError = nil
        }
    }

    func mutateTaskReference(_ id: UUID,
                             change: (inout NativeTaskReference) throws -> Void) throws -> NativeTaskReference {
        try database.write { db in
            guard var reference = try Self.readTaskReference(db, id: id) else {
                throw NativeTaskError.persistenceUnavailable
            }
            let before = reference
            try change(&reference)
            if reference != before {
                try db.execute(sql: "UPDATE native_task_outbox SET reference_json = ? WHERE id = ?",
                               arguments: [try nativeTaskEncoded(reference), id.uuidString])
            }
            try Self.cleanOrphanedTask(db, reference: reference)
            return reference
        }
    }

    static func asked(_ db: Database, _ reference: NativeTaskReference) throws -> NativeTaskReference {
        guard let dot = reference.request.dot, reference.request.title == nil, reference.request.scheduleID == nil,
              (dot.said ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return reference }
        var named = reference
        named.asked = try String.fetchOne(db, sql: "SELECT content FROM messages WHERE id = ? AND role = 'user'",
                                          arguments: [reference.origin.userMessageID.uuidString]).flatMap(NativeResearchTaskRequest.shortTitle)
        return named
    }

    static func readTaskReference(_ db: Database, id: UUID) throws -> NativeTaskReference? {
        guard let row = try Row.fetchOne(db, sql: "SELECT reference_json FROM native_task_outbox WHERE id = ?",
                                        arguments: [id.uuidString]), let bytes: Data = row["reference_json"] else { return nil }
        return try Self.asked(db, try JSONDecoder().decode(NativeTaskReference.self, from: bytes))
    }

    static func detachTasks(_ db: Database, conversationID: String) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT id FROM native_task_outbox WHERE conversation_id = ?",
                                   arguments: [conversationID])
        for row in rows {
            let text: String = row["id"]
            guard let id = UUID(uuidString: text), var reference = try readTaskReference(db, id: id) else { continue }
            reference.cancelRequested = true
            reference.snapshot = reference.snapshot?.state.isTerminal == true ? reference.snapshot : nil
            try db.execute(sql: """
                UPDATE native_task_outbox SET conversation_id = NULL, orphaned = 1, reference_json = ?,
                    assignment_source = NULL, assignment_digest = NULL WHERE id = ?
                """, arguments: [try nativeTaskEncoded(reference), text])
            try db.execute(sql: "UPDATE native_task_generations SET response = NULL, failure = NULL WHERE request_id = ?",
                           arguments: [text])
            for mirror in try taskCardMirrorIDs(db, referenceID: id) {
                try db.execute(sql: "DELETE FROM messages WHERE id = ? AND conversation_id != ?", arguments: [mirror.uuidString, conversationID])
            }
            if try db.tableExists("native_task_card_mirrors") {
                try db.execute(sql: "DELETE FROM native_task_card_mirrors WHERE reference_id = ?", arguments: [text])
            }
            try cleanOrphanedTask(db, reference: reference)
        }
    }

    func mirroredCardMessageIDs(originConversationID: String) throws -> Set<UUID> {
        try database.read { db in
            guard try db.tableExists("native_task_card_mirrors") else { return [] }
            return Set(try String.fetchAll(db, sql: """
                SELECT c.message_id FROM native_task_card_mirrors c JOIN native_task_outbox o ON o.id = c.reference_id
                WHERE o.conversation_id = ? AND c.conversation_id != ?
                """, arguments: [originConversationID, originConversationID]).compactMap(UUID.init(uuidString:)))
        }
    }

    static func cleanOrphanedTask(_ db: Database, reference: NativeTaskReference) throws {
        guard reference.snapshot?.state.isTerminal == true || reference.deliveryState == .rejected else { return }
        let orphaned = try Bool.fetchOne(db, sql: "SELECT orphaned FROM native_task_outbox WHERE id = ?",
                                        arguments: [reference.id.uuidString]) ?? false
        guard orphaned else { return }
        try db.execute(sql: "UPDATE native_task_outbox SET reference_json = NULL WHERE id = ?",
                       arguments: [reference.id.uuidString])
        try db.execute(sql: "UPDATE native_task_generations SET response = NULL, failure = NULL WHERE request_id = ?",
                       arguments: [reference.id.uuidString])
    }
}
