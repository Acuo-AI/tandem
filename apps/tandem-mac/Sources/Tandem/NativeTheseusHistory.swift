import Foundation
import GRDB

struct NativeTheseusHistory: Codable, Sendable {
    struct Batch: Codable, Sendable {
        struct Call: Codable, Sendable {
            let id: String
            let name: String
            let arguments: String
            let seq: Int
        }

        let calls: [Call]
        let log: NativeTaskPlainJSON
    }

    struct Index: Codable, Sendable {
        let taskID: String
        let parent: String?
        let sessionId: String
        let position: Int
        let active: [Int]
        let pending: Batch?
        let hashes: [String]

        var first: Int { position - hashes.count }
    }

    static let format = 2
    static let damaged = NativeTaskStoreError.invalid("The saved conversation could not be restored")

    let version: Int
    let sessionId: String
    let position: Int?
    let active: [Int]?
    let pending: Batch?
    let events: [NativeTaskPlainJSON]

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE native_dsh_segments (
                task_id TEXT NOT NULL REFERENCES native_engine_tasks(id) ON DELETE CASCADE,
                revision TEXT NOT NULL,
                manifest BLOB NOT NULL,
                PRIMARY KEY(task_id, revision)
            );
            CREATE TABLE native_dsh_events (
                task_id TEXT NOT NULL,
                revision TEXT NOT NULL,
                sequence INTEGER NOT NULL,
                event BLOB NOT NULL,
                PRIMARY KEY(task_id, revision, sequence),
                FOREIGN KEY(task_id, revision) REFERENCES native_dsh_segments(task_id, revision) ON DELETE CASCADE
            );
            CREATE TRIGGER clear_dsh_history AFTER UPDATE OF orphaned ON native_task_outbox
            WHEN NEW.orphaned = 1
            BEGIN
                DELETE FROM native_dsh_segments WHERE task_id IN (SELECT id FROM native_engine_tasks WHERE creation_key = NEW.id);
                DELETE FROM native_dsh_snapshots WHERE task_id IN (SELECT id FROM native_engine_tasks WHERE creation_key = NEW.id);
            END
            """)
    }

    static func chain(_ db: Database, taskID: String, revision: String) throws -> [(String, Index)] {
        var segments = [(String, Index)]()
        var cursor: String? = revision
        while let key = cursor {
            guard let row = try Row.fetchOne(db, sql: """
                SELECT manifest, (SELECT COUNT(*) FROM native_dsh_events WHERE task_id = ? AND revision = ?) AS entries
                FROM native_dsh_segments WHERE task_id = ? AND revision = ?
                """, arguments: [taskID, key, taskID, key]) else {
                if segments.isEmpty { return [] }
                throw damaged
            }
            let bytes: Data = row["manifest"]
            guard nativeTaskDigest(bytes) == key, let index = try? JSONDecoder().decode(Index.self, from: bytes),
                  index.taskID == taskID, !index.sessionId.isEmpty, !index.hashes.isEmpty,
                  index.position >= index.hashes.count, index.hashes.count == (row["entries"] as Int) else { throw damaged }
            if let child = segments.last?.1 {
                guard child.sessionId == index.sessionId, child.first == index.position else { throw damaged }
            }
            segments.append((key, index))
            cursor = index.parent
        }
        guard segments.last?.1.first == 0 else { throw damaged }
        return segments
    }

    static func read(_ db: Database, _ chain: [(String, Index)], sequences: [Int]) throws -> [NativeTaskPlainJSON] {
        guard let latest = chain.first?.1, Set(sequences).count == sequences.count,
              sequences.allSatisfy({ $0 >= 0 && $0 < latest.position }) else { throw damaged }
        var events = [Int: NativeTaskPlainJSON]()
        var remaining = sequences.sorted()
        for (key, index) in chain {
            while let seq = remaining.last, seq >= index.first {
                guard seq < index.position, let data = try Data.fetchOne(db, sql: """
                    SELECT event FROM native_dsh_events WHERE task_id = ? AND revision = ? AND sequence = ?
                    """, arguments: [index.taskID, key, seq]), nativeTaskDigest(data) == index.hashes[seq - index.first],
                      let event = try? JSONDecoder().decode(NativeTaskPlainJSON.self, from: data),
                      case .object(let fields) = event.value, fields["seq"] == .number(Double(seq)) else { throw damaged }
                events[seq] = event
                remaining.removeLast()
            }
            if remaining.isEmpty { break }
        }
        return try sequences.map {
            guard let value = events[$0] else { throw damaged }
            return value
        }
    }

    static func restore(_ db: Database, chain: [(String, Index)]) throws -> Data {
        guard let latest = chain.first?.1 else { throw damaged }
        let selected = try read(db, chain, sequences: latest.active)
        return try nativeTaskEncoded(Self(version: format, sessionId: latest.sessionId, position: latest.position,
                                          active: nil, pending: latest.pending, events: selected))
    }

    static func validateResume(_ snapshot: NativeTaskPlainJSON, transcript: [NativeTaskGenerationMessage]) throws {
        guard case .object(let fields) = snapshot.value, fields["version"] != nil else { return }
        guard fields["version"] == .number(1) || fields["version"] == .number(Double(format)) else { throw damaged }
        let expected = transcript.last(where: { $0.role == "assistant" })?.toolCalls ?? []
        let answered = transcript.filter { $0.role == "tool" }
        guard case .object(let pending)? = fields["pending"] else {
            guard expected.isEmpty, answered.isEmpty else { throw damaged }
            return
        }
        guard transcript.count == answered.count + 1, transcript.first?.role == "assistant",
              transcript.first?.toolCallID == nil, answered.allSatisfy({ $0.toolCalls == nil }),
              case .array(let calls)? = pending["calls"], !calls.isEmpty, calls.count == expected.count,
              Set(expected.map(\.id)).count == expected.count, answered.count <= calls.count,
              zip(answered, expected).allSatisfy({ $0.toolCallID == $1.id }),
              case .array(let events)? = fields["events"] else { throw damaged }
        let recorded = try events.reduce(into: [Double: NativeJSONValue]()) { result, event in
            guard case .object(let row) = event, case .number(let sequence)? = row["seq"] else { throw damaged }
            if row["type"] == .string("tool/call") { result[sequence] = row["data"] }
        }
        for (item, sent) in zip(calls, expected) {
            guard case .object(let call) = item, case .number(let seq)? = call["seq"],
                  case .object(let event)? = recorded[seq], call["id"] == .string(sent.id), event["callId"] == call["id"],
                  call["name"] == .string(sent.name), event["name"] == call["name"],
                  case .string(let arguments)? = call["arguments"], case .string(let original)? = event["arguments"],
                  arguments.utf8.elementsEqual(sent.arguments.utf8), arguments.utf8.elementsEqual(original.utf8) else { throw damaged }
        }
    }

    func verify(_ calls: [NativeTaskGenerationToolCall], results: [NativeTaskGenerationMessage], waiting: Batch?) throws {
        guard let active, let position, position >= events.count, !events.isEmpty, !sessionId.isEmpty,
              !active.isEmpty, Set(active).count == active.count, active.allSatisfy({ $0 >= 0 && $0 < position }),
              calls.isEmpty == (pending == nil), (pending?.calls.count ?? 0) == calls.count else { throw Self.damaged }
        let start = position - events.count
        var replies = [String]()
        for (offset, event) in events.enumerated() {
            guard case .object(let fields) = event.value, fields["seq"] == .number(Double(start + offset)),
                  case .string(let type)? = fields["type"], case .object(let data)? = fields["data"] else { throw Self.damaged }
            if type == "tool/result" {
                guard case .object(let message)? = data["message"], case .string(let id)? = message["toolCallId"],
                      let requested = waiting?.calls, replies.count < requested.count, requested[replies.count].id == id,
                      fields["sourceEventSeqs"] == .array([.number(Double(requested[replies.count].seq))]),
                      replies.count < results.count, case .array(let blocks)? = message["content"], blocks.count == 1,
                      case .object(let block) = blocks[0], case .string(let text)? = block["text"],
                      text.utf8.elementsEqual(results[replies.count].content.utf8) else { throw Self.damaged }
                replies.append(id)
            }
        }
        guard replies == results.compactMap(\.toolCallID), replies.count == results.count,
              Set(replies).count == replies.count else { throw Self.damaged }
        for (sent, waiting) in zip(calls, pending?.calls ?? []) {
            guard waiting.seq >= start, waiting.seq < position, active.contains(waiting.seq),
                  sent.id == waiting.id, sent.name == waiting.name, sent.arguments.utf8.elementsEqual(waiting.arguments.utf8),
                  case .object(let fields) = events[waiting.seq - start].value, fields["type"] == .string("tool/call"),
                  case .object(let data)? = fields["data"], data["callId"] == .string(sent.id),
                  data["name"] == .string(sent.name), data["arguments"] == .string(sent.arguments) else { throw Self.damaged }
        }
    }
}

extension NativeTheseusStateStore {
    func evidence(taskID: String, revision: String, range: Range<Int>) throws -> [NativeTaskPlainJSON] {
        try database.read { db in
            let chain = try NativeTheseusHistory.chain(db, taskID: taskID, revision: revision)
            guard let latest = chain.first?.1, range.lowerBound >= 0, range.upperBound <= latest.position else {
                throw NativeTheseusHistory.damaged
            }
            return try NativeTheseusHistory.read(db, chain, sequences: Array(range))
        }
    }

    func append(_ snapshot: NativeTaskPlainJSON, task: NativeTaskRecord, previous: String?,
                calls: [NativeTaskGenerationToolCall], results: [NativeTaskGenerationMessage]) throws -> String {
        let bytes = try nativeTaskEncoded(snapshot)
        guard case .object(let fields) = snapshot.value, fields["version"] != nil else { return try save(bytes, task: task) }
        guard let history = try? JSONDecoder().decode(NativeTheseusHistory.self, from: bytes), history.version == NativeTheseusHistory.format,
              let position = history.position, let active = history.active else { throw NativeTheseusHistory.damaged }
        return try database.write { db in
            try NativeTaskBlobStore.requireRunning(db, task: task)
            let chain = try previous.map { try NativeTheseusHistory.chain(db, taskID: task.id, revision: $0) } ?? []
            var events = history.events
            var before = chain.first?.1.position ?? 0
            var waiting = chain.first?.1.pending
            if let previous, chain.isEmpty {
                let old = try NativeTaskBlobStore.read(db, revision: previous, taskID: task.id)
                guard let legacy = try? JSONDecoder().decode(NativeTheseusHistory.self, from: old),
                      legacy.version == 1, legacy.sessionId == history.sessionId, !legacy.events.isEmpty else {
                    throw NativeTheseusHistory.damaged
                }
                before = legacy.events.count
                waiting = legacy.pending
                events = legacy.events + events
            } else if let latest = chain.first?.1, latest.sessionId != history.sessionId { throw NativeTheseusHistory.damaged }
            guard position - history.events.count == before,
                  (waiting?.calls.map(\.id) ?? []) == results.compactMap(\.toolCallID) else { throw NativeTheseusHistory.damaged }
            try history.verify(calls, results: results, waiting: waiting)
            let blocks = try events.map(nativeTaskEncoded)
            let index = NativeTheseusHistory.Index(taskID: task.id, parent: chain.first?.0, sessionId: history.sessionId,
                                               position: position, active: active, pending: history.pending, hashes: blocks.map(nativeTaskDigest))
            let manifest = try nativeTaskEncoded(index)
            let key = nativeTaskDigest(manifest)
            try db.execute(sql: "INSERT OR IGNORE INTO native_dsh_segments (task_id, revision, manifest) VALUES (?, ?, ?)",
                           arguments: [task.id, key, manifest])
            for (offset, bytes) in blocks.enumerated() {
                try db.execute(sql: "INSERT OR IGNORE INTO native_dsh_events (task_id, revision, sequence, event) VALUES (?, ?, ?, ?)",
                               arguments: [task.id, key, index.first + offset, bytes])
            }
            let saved = try NativeTheseusHistory.chain(db, taskID: task.id, revision: key)
            _ = try NativeTheseusHistory.restore(db, chain: saved)
            return key
        }
    }
}
