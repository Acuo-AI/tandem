import Foundation
import GRDB

struct NativeAssignmentSource: Codable, Sendable {
    static let missing = "I can't recover the original wording of this request. Please restate the whole job."
    static let missingChange = "I can't recover the latest change to this request. Please restate the whole job, including the change."

    let referenceID: UUID
    let previousID: UUID?
    let revision: Int
    let assignment: String
    let words: String?
    let restatesRequest: Bool?

    static func migrate(_ db: Database) throws {
        try db.execute(sql: "ALTER TABLE native_task_outbox ADD COLUMN assignment_source BLOB")
        try db.execute(sql: "ALTER TABLE native_task_outbox ADD COLUMN assignment_digest TEXT")
    }

    static func original(_ db: Database, _ reference: NativeTaskReference) throws -> String? {
        guard let dot = reference.request.dot, dot.mode == "manual" else { return nil }
        if !dot.typedRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return dot.typedRequest }
        guard try db.tableExists("native_conversation_turns") else { return nil }
        let origin = reference.origin
        return try String.fetchOne(db, sql: """
            SELECT m.content FROM messages m JOIN native_conversation_turns t
              ON t.conversation_id = m.conversation_id AND t.user_message_id = m.id
            WHERE m.conversation_id = ? AND m.id = ? AND m.role = 'user'
              AND json_extract(t.record_json, '$.preferenceEligible') = 1
            """, arguments: [origin.conversationID, origin.userMessageID.uuidString])
    }

    @discardableResult
    static func capture(_ db: Database, _ reference: NativeTaskReference, previous: NativeAssignmentSource? = nil,
                        change: NativeTaskPendingChange? = nil) throws -> NativeAssignmentSource? {
        guard reference.engine == NativeTaskLocalEngine.identity, let dot = reference.request.dot else { return nil }
        let words = try dot.mode == "manual" ? (change?.said ?? original(db, reference)) : nil
        let source = NativeAssignmentSource(referenceID: reference.id, previousID: previous?.referenceID,
                                            revision: (previous?.revision ?? 0) + 1, assignment: dot.assignment, words: words,
                                            restatesRequest: change?.restatesRequest)
        let data = try nativeTaskEncoded(source)
        try db.execute(sql: """
            UPDATE native_task_outbox SET assignment_source = ?, assignment_digest = ?
            WHERE id = ? AND orphaned = 0 AND assignment_digest IS NULL
            """, arguments: [data, nativeTaskDigest(data), reference.id.uuidString])
        guard db.changesCount == 1 else { throw NativeTaskError.persistenceUnavailable }
        return source
    }

    static func saved(_ db: Database, id: UUID) throws -> NativeAssignmentSource? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT assignment_source, assignment_digest FROM native_task_outbox WHERE id = ? AND orphaned = 0
            """, arguments: [id.uuidString]) else { throw CancellationError() }
        let digest: String? = row["assignment_digest"]
        let bytes: Data? = row["assignment_source"]
        if bytes == nil, digest == nil { return nil }
        guard let bytes, nativeTaskDigest(bytes) == digest,
              let source = try? JSONDecoder().decode(Self.self, from: bytes), source.referenceID == id, source.revision > 0 else {
            throw NativeAssignmentLoss.original
        }
        return source
    }

    static func ensure(_ db: Database, _ reference: NativeTaskReference) throws -> NativeAssignmentSource? {
        guard reference.engine == NativeTaskLocalEngine.identity, reference.request.dot != nil else { return nil }
        var pending = [NativeTaskReference]()
        var seen = Set<UUID>()
        var cursor = reference
        var previous: NativeAssignmentSource?
        while true {
            guard seen.insert(cursor.id).inserted else { throw NativeAssignmentLoss.original }
            if let stored = try saved(db, id: cursor.id) {
                previous = stored
                break
            }
            pending.append(cursor)
            let ids = try String.fetchAll(db, sql: """
                SELECT id FROM native_task_outbox
                WHERE orphaned = 0 AND json_extract(CAST(reference_json AS TEXT), '$.replacedBy') = ?
                """, arguments: [cursor.id.uuidString])
            guard let raw = ids.first else { break }
            guard ids.count == 1, let id = UUID(uuidString: raw),
                  let parent = try LocalChatRepository.readTaskReference(db, id: id), parent.id == id,
                  parent.cancelRequested, parent.replacedBy == cursor.id, parent.engine == reference.engine,
                  parent.request.dot != nil else { throw NativeAssignmentLoss.original }
            cursor = parent
        }
        for ref in pending.reversed() {
            previous = try capture(db, ref, previous: previous)
        }
        return previous
    }

    static func current(_ db: Database, taskID: String) throws -> NativeTaskReference? {
        guard try db.tableExists("native_task_outbox"),
              let row = try Row.fetchOne(db, sql: """
                  SELECT o.id, o.reference_json, o.orphaned FROM native_engine_tasks t
                  JOIN native_task_outbox o ON t.creation_key = o.id WHERE t.id = ?
                  """, arguments: [taskID]) else { return nil }
        guard (row["orphaned"] as Int) == 0, let bytes: Data = row["reference_json"],
              let ref = try? JSONDecoder().decode(NativeTaskReference.self, from: bytes),
              ref.id.uuidString == (row["id"] as String), ref.replacedBy == nil, ref.pendingChange == nil,
              !ref.cancelRequested, ref.remoteTaskID == nil || ref.remoteTaskID == taskID else { throw CancellationError() }
        return ref
    }

    static func history(_ db: Database, taskID: String, dot: NativeCompanionTaskPayload) throws -> [NativeAssignmentSource] {
        guard dot.mode == "manual", let ref = try current(db, taskID: taskID), ref.engine == NativeTaskLocalEngine.identity else { return [] }
        guard ref.request.dot == dot else { throw CancellationError() }
        guard var source = try ensure(db, ref) else { return [] }
        guard source.assignment.utf8.elementsEqual(dot.assignment.utf8) else { throw NativeAssignmentLoss.original }
        var result = [source]
        var restated = source.restatesRequest == true
        while let previous = source.previousID {
            guard let parent = try saved(db, id: previous), parent.revision == source.revision - 1,
                  let earlier = try LocalChatRepository.readTaskReference(db, id: previous), earlier.replacedBy == source.referenceID,
                  let request = earlier.request.dot, request.assignment.utf8.elementsEqual(parent.assignment.utf8),
                  restated || !request.readsMessage || parent.words?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                throw NativeAssignmentLoss.original
            }
            restated = restated || parent.restatesRequest == true
            source = parent
            result.append(parent)
        }
        guard source.revision == 1 else { throw NativeAssignmentLoss.original }
        return result
    }
}

enum NativeAssignmentLoss: Error {
    case original
    case amendment

    func pause(_ task: NativeTaskRecord) throws -> NativeTaskStepResult {
        let prompt = self == .original ? NativeAssignmentSource.missing : NativeAssignmentSource.missingChange
        var step = try NativeCompanionWorker.decide(NativeCompanionCheckpoint(), prompt, ["retry"])
        step.checkpoint = task.checkpoint
        return step
    }
}
