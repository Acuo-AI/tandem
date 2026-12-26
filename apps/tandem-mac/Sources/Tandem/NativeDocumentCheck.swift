import Foundation
import GRDB

struct NativeDocumentCheck: Codable, Hashable, Sendable {
    enum Status: String, Codable { case saved, missing, superseded }
    let status: Status
    let version: String?
    let contentHash: String

    var notice: String? {
        switch status {
        case .saved: return nil
        case .missing: return "The Library copy couldn’t be verified. Open the document here to save a copy."
        case .superseded: return "The Library copy has changed. Review the current version."
        }
    }

    static func verify(_ db: Database, directory: URL, draft: ArtifactDraft, earlier: Self?, target: String?) throws -> Self {
        let hash = LocalChatRepository.contentHash(draft.data)
        guard let entry = try LocalChatRepository.artifactVersion(db, sourceKey: draft.sourceKey) else {
            return Self(status: .missing, version: earlier?.version, contentHash: hash)
        }
        let newest = try String.fetchOne(db, sql: "SELECT id FROM artifact_versions WHERE artifact_id = ? ORDER BY ordinal DESC LIMIT 1",
                                         arguments: [entry.artifactID])
        let key = earlier?.version ?? entry.id
        guard newest == entry.id, key == entry.id, target == nil || target == entry.artifactID,
              hash == entry.contentHash, earlier == nil || earlier?.contentHash == hash else {
            return Self(status: .superseded, version: key, contentHash: hash)
        }
        guard let stored = LocalChatRepository.versionText(entry, directory: directory) else {
            return Self(status: .missing, version: key, contentHash: hash)
        }
        return Self(status: stored.utf8.elementsEqual(draft.data) ? .saved : .superseded, version: key, contentHash: hash)
    }
}

extension LocalChatRepository {
    func savedDocuments(in conversationID: String, messages: [Message], event: NativeCompanionEvent?) throws -> [UUID: String] {
        guard event == nil, messages.last?.role == .user else { return [:] }
        let visible = Set(messages.filter { $0.role == .assistant && $0.text.hasPrefix(NativeTaskDelivery.modelLead) }.map(\.id))
        guard !visible.isEmpty else { return [:] }
        return try database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT reference_id, message_id FROM native_task_deliveries
                WHERE conversation_id = ? AND kind = ? AND message_id IS NOT NULL
                """, arguments: [conversationID, NativeDeliveredMessage.result])
            var documents: [UUID: String] = [:]
            for row in rows {
                guard let message = UUID(uuidString: row["message_id"]), visible.contains(message),
                      let id = UUID(uuidString: row["reference_id"]), try !TasksMarksStore.orphaned(db, id: id),
                      let reference = try Self.readTaskReference(db, id: id), reference.origin.conversationID == conversationID,
                      reference.replacedBy == nil, reference.pendingChange == nil, let remote = reference.remoteTaskID,
                      let snapshot = reference.snapshot, snapshot.state == .completed, snapshot.id == remote,
                      let linked = try Self.artifactVersion(db, sourceKey: ChatStore.taskArtifactSourceKey(remote)),
                      let latest = try Row.fetchOne(db, sql: """
                        SELECT v.*, a.title FROM artifact_versions v JOIN artifacts a ON a.id = v.artifact_id
                        WHERE a.id = ? AND a.conversation_id = ? AND a.kind = ? ORDER BY v.ordinal DESC LIMIT 1
                        """, arguments: [linked.artifactID, conversationID, ArtifactKind.document.rawValue]),
                      let version = Self.decodeArtifactVersion(latest), !version.details.unfinished,
                      let body = Self.versionText(version, directory: artifactDirectory),
                      Self.contentHash(Data(body.utf8)) == version.contentHash else { continue }
                let title: String = latest["title"]
                documents[message] = "Current saved document. Use this version for questions about its contents. If a detail is absent, say so. " +
                    NativeTaskDelivery.modelText(title + "\n\n" + body)
            }
            return documents
        }
    }

    static func checkSavedDocument(_ db: Database, directory: URL, reference: NativeTaskReference,
                                   snapshot: NativeTaskSnapshot) throws -> NativeTaskDeliveredPost? {
        let conversationID = reference.origin.conversationID
        guard snapshot.state == .completed, reference.replacedBy == nil, reference.pendingChange == nil, snapshot.id == reference.remoteTaskID,
              snapshot.payload == reference.createRequest.payload,
              let draft = try NativeTaskDelivery.libraryDraft(db, reference: reference, snapshot: snapshot, conversationID: conversationID) else {
            return nil
        }
        let origin = reference.origin
        let target = try revisionTarget(db, messageID: origin.assistantMessageID.uuidString) ?? revisionTarget(db, messageID: origin.userMessageID.uuidString)
        let previous = snapshot.result?.documentCheck
        let check = try NativeDocumentCheck.verify(db, directory: directory, draft: draft, earlier: previous, target: target)
        guard check != previous else { return nil }
        var checked = snapshot
        checked.result?.documentCheck = check
        return try saveResultCheck(db, reference: reference, original: snapshot, checked: checked)
    }

    static func saveResultCheck(_ db: Database, reference: NativeTaskReference, original: NativeTaskSnapshot,
                                checked: NativeTaskSnapshot) throws -> NativeTaskDeliveredPost? {
        guard checked != original, reference.replacedBy == nil, checked.id == reference.remoteTaskID,
              checked.payload == reference.createRequest.payload, checked.state == .completed,
              try !TasksMarksStore.orphaned(db, id: reference.id) else { return nil }
        let conversationID = reference.origin.conversationID
        var updated = reference
        updated.snapshot = checked
        let id = reference.id.uuidString
        try db.execute(sql: "UPDATE native_task_projections SET snapshot_json = ? WHERE reference_id = ?",
                       arguments: [try nativeTaskEncoded(checked), id])
        try db.execute(sql: "UPDATE native_task_outbox SET reference_json = ? WHERE id = ? AND orphaned = 0",
                       arguments: [try nativeTaskEncoded(updated), id])
        guard checked.result?.verificationNote != original.result?.verificationNote,
              let row = try Row.fetchOne(db, sql: """
                SELECT m.* FROM native_task_deliveries d JOIN messages m ON m.id = d.message_id
                WHERE d.reference_id = ? AND d.kind = ? AND m.conversation_id = ?
                """, arguments: [id, NativeDeliveredMessage.result, conversationID]),
              var message = Self.decodeMessages([row]).first, message.delivery?.referenceID == id,
              let revised = NativeTaskDelivery.resultMessage(reference: updated, snapshot: checked,
                                                              scheduled: reference.request.scheduleID != nil, now: message.createdAt) else { return nil }
        message.text = revised.text
        message.delivery?.finished = revised.delivery?.finished == true
        message.delivery?.needsReview = revised.delivery?.needsReview
        try Self.saveMessage(message, conversationID: conversationID, ordinal: row["ordinal"], db: db)
        return NativeTaskDeliveredPost(conversationID: conversationID, message: message)
    }

    func recheckDeliveredResults(environment: NativeCompanionWorkerEnvironment) async {
        try? recheckSavedDocuments()
        guard let references = try? taskReferences() else { return }
        for item in references {
            guard !Task.isCancelled, item.replacedBy == nil, item.pendingChange == nil, item.engine == NativeTaskLocalEngine.identity,
                  let saved = item.snapshot, saved.id == item.remoteTaskID, saved.state == .completed,
                  let checks = saved.result?.verification, let dot = saved.payload.dot,
                  let task = try? environment.tasks.get(saved.id), task.state == .completed,
                  task.generation == saved.generation, let original = task.result,
                  let produced = try? JSONDecoder().decode(NativeResearchTaskResult.self, from: original),
                  produced.verification?.map(\.receipt) == checks.map(\.receipt),
                  let checkpoint = try? NativeTheseusWorker.restored(task.checkpoint), let requests = checkpoint.requestedResults,
                  let context = await environment.context(dot.mode), checkpoint.threadID == context.threadID,
                  let latest = try? taskReference(id: item.id), latest == item else { continue }
            let run = NativeCompanionRun(task: task, dot: dot, context: context, environment: environment,
                                          model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable() })
            await run.readTyped()
            guard let next = try? run.restoredChecks(checks, requests: requests), next != checks else { continue }
            try? persistChecks(next, for: item, saved: saved)
        }
    }

    private func persistChecks(_ checks: [NativeTaskVerification], for reference: NativeTaskReference, saved: NativeTaskSnapshot) throws {
        try database.write { db in
            guard let current = try Self.readTaskReference(db, id: reference.id), current == reference,
                  try Self.readTaskProjection(db, id: reference.id)?.snapshot == saved else { return }
            var checked = saved
            checked.result?.verification = checks
            _ = try Self.saveResultCheck(db, reference: current, original: saved, checked: checked)
        }
    }

    func recheckSavedDocuments() throws {
        let directory = artifactDirectory
        try database.write { db in
            let ids = try String.fetchAll(db, sql: """
                SELECT p.reference_id FROM native_task_projections p JOIN native_task_outbox o ON o.id = p.reference_id
                WHERE o.orphaned = 0 AND json_type(CAST(p.snapshot_json AS TEXT), '$.result.documentCheck') = 'object'
                """)
            for raw in ids {
                guard let id = UUID(uuidString: raw), let reference = try Self.readTaskReference(db, id: id),
                      let snapshot = try Self.readTaskProjection(db, id: id)?.snapshot else { continue }
                _ = try Self.checkSavedDocument(db, directory: directory, reference: reference, snapshot: snapshot)
            }
        }
    }
}
