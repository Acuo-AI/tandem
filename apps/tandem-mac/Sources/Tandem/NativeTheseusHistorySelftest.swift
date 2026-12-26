import Foundation
import GRDB

enum NativeTheseusHistorySelftest {
    static func check(_ condition: Bool, _ detail: String) throws {
        if !condition { throw NativeTaskFixture.Failure.assertion("Saved progress: " + detail) }
    }

    static func refused(_ run: () throws -> Void) throws {
        do { try run() } catch NativeTaskStoreError.invalid { return }
        throw NativeTaskFixture.Failure.assertion("Damaged or unrelated evidence was accepted")
    }

    static func event(_ index: Int, type: String, data: [String: NativeJSONValue]) -> NativeTaskPlainJSON {
        var fields: [String: NativeJSONValue] = ["seq": .number(Double(index)), "type": .string(type), "data": .object(data)]
        if type == "tool/result" { fields["sourceEventSeqs"] = .array([.number(Double(index - 1))]) }
        return .init(value: .object(fields))
    }

    static func legacyFrames() throws {
        let body = String(repeating: "x", count: NativeTheseusProcess.maximumFrameBytes - 512)
        let header: [String: Any] = ["checkpointVersion": 2, "snapshot": ["version": 1, "body": body],
                                     "prompt": String(repeating: "note", count: 256)]
        let data = try JSONSerialization.data(withJSONObject: header)
        let pair = try NativeTheseusProcess.frames(data, start: header)
        guard let snapshot = pair.snapshot, let start = try JSONSerialization.jsonObject(with: pair.start) as? [String: Any] else {
            throw NativeTaskFixture.Failure.assertion("A legacy checkpoint near the frame limit can migrate")
        }
        try check(data.count > NativeTheseusProcess.maximumFrameBytes && snapshot.count < NativeTheseusProcess.maximumFrameBytes &&
                  pair.start.count < NativeTheseusProcess.maximumFrameBytes && start["snapshot"] == nil &&
                  start["snapshotDigest"] as? String == nativeTaskDigest(snapshot), "both frames fit the existing limit and agree")
    }

    static func run() throws {
        try legacyFrames()
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Done.") }
        let id = try harness.create("Keep the measurements.")
        guard var entry = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskStoreError.notFound }
        let state = NativeTheseusStateStore(database: harness.repository.database)
        let session = UUID().uuidString
        let log = NativeTaskPlainJSON(value: .object(["turn": .number(1), "step": .number(1)]))
        func call(_ index: Int) -> NativeChatToolCall {
            NativeChatToolCall(id: "read-\(index)", name: "read", arguments: "{}")
        }
        func batch(_ index: Int) -> NativeTheseusHistory.Batch {
            let item = call(index)
            return .init(calls: [.init(id: item.id, name: item.name, arguments: item.arguments, seq: 2 * index)], log: log)
        }
        func action(_ index: Int) -> NativeTaskPlainJSON {
            event(index * 2, type: "tool/call", data: ["callId": .string(call(index).id), "name": .string("read"), "arguments": .string("{}")])
        }
        let legacy = NativeTheseusHistory(version: 1, sessionId: session, position: nil, active: nil, pending: batch(0), events: [action(0)])
        let original = try nativeTaskEncoded(legacy)
        let legacyID = try state.save(original, task: entry)
        var key = legacyID
        let body = String(repeating: "verified ", count: 30_000)
        var total = 0
        for index in 1...64 {
            let data = "\(index) " + body
            let sequence = 2 * index - 1
            let receipt = event(sequence, type: "tool/result", data: ["message": .object([
                "toolCallId": .string(call(index - 1).id), "content": .array([.object(["text": .string(data)])])
            ])])
            let delta = NativeTheseusHistory(version: 2, sessionId: session, position: sequence + 2, active: [sequence + 1],
                                         pending: batch(index), events: [receipt, action(index)])
            let fields = try JSONDecoder().decode(NativeTaskPlainJSON.self, from: nativeTaskEncoded(delta))
            let result = NativeTaskGenerationMessage(role: "tool", content: data, toolCallID: call(index - 1).id)
            func append() throws -> String {
                try state.append(fields, task: entry, previous: key, calls: [call(index)], results: [result])
            }
            if index == 1 {
                let snapshot = try JSONDecoder().decode(NativeTaskPlainJSON.self, from: original)
                let queued = NativeTaskGenerationMessage(role: "assistant", content: "", toolCalls: [call(0)])
                try NativeTheseusHistory.validateResume(snapshot, transcript: [queued, result])
                try refused { try NativeTheseusHistory.validateResume(snapshot, transcript: [.init(role: "assistant", content: "", toolCalls: [call(3)])]) }
                try refused { try NativeTheseusHistory.validateResume(snapshot, transcript: [queued, result, result]) }
                try refused { _ = try state.append(fields, task: entry, previous: key, calls: [call(3)], results: [result]) }
                try refused { _ = try state.append(fields, task: entry, previous: key, calls: [call(index)], results: [result, result]) }
            }
            if index == 4 {
                try state.database.write { db in
                    try db.execute(sql: """
                        CREATE TEMP TRIGGER fail_save BEFORE INSERT ON native_dsh_events WHEN NEW.sequence = 8
                        BEGIN SELECT RAISE(ABORT, 'disk full'); END
                        """)
                }
                let prior = try state.load(key, taskID: id)
                do { _ = try append(); throw NativeTaskFixture.Failure.assertion("An interrupted save was accepted") }
                catch is DatabaseError {}
                try state.database.write { db in try db.execute(sql: "DROP TRIGGER fail_save") }
                try check(try state.load(key, taskID: id) == prior, "the prior revision stays readable after an interrupted write")
            }
            let next = try append()
            if index == 5 {
                _ = try harness.store.recover()
                do { _ = try append(); throw NativeTaskFixture.Failure.assertion("A retired generation saved its progress") }
                catch is CancellationError {}
                guard let claimed = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskStoreError.notFound }
                entry = claimed
                try check(try NativeTheseusWorker.restored(entry.checkpoint).historyRevision == key, "the prior pointer survives a crash before commit")
                try check(try append() == next, "replay reuses the same evidence")
            }
            key = next
            total += data.utf8.count
            let restored = try state.load(key, taskID: id)
            try check(restored.count < NativeTheseusProcess.maximumFrameBytes && restored.count < data.utf8.count, "only active evidence crosses the boundary")
            var checkpoint = NativeCompanionCheckpoint()
            checkpoint.historyRevision = key
            let progress = NativeTaskStepResult(state: .queued, checkpoint: try checkpoint.encoded(), event: "progress")
            _ = try harness.store.commitStep(id, generation: entry.generation, step: progress)
            guard let claimed = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskStoreError.notFound }
            entry = claimed
        }
        try check(total > NativeTheseusProcess.maximumFrameBytes, "lifetime evidence passes the frame size")
        try check(try state.load(legacyID, taskID: id) == original, "the imported snapshot stays readable")
        try refused { _ = try state.evidence(taskID: "other", revision: key, range: 1..<2) }
        let page = try state.evidence(taskID: id, revision: key, range: 1..<2)
        let expected = event(1, type: "tool/result", data: ["message": .object([
            "toolCallId": .string("read-0"), "content": .array([.object(["text": .string("1 " + body)])])
        ])])
        try check(try nativeTaskEncoded(page) == nativeTaskEncoded([expected]), "the earliest result is still exact")
        try state.database.write { db in
            try db.execute(sql: "UPDATE native_dsh_events SET event = X'00' WHERE task_id = ? AND sequence = 128", arguments: [id])
        }
        try refused { _ = try state.load(key, taskID: id) }
        try state.database.write { db in
            try db.execute(sql: "DELETE FROM native_dsh_events WHERE task_id = ? AND sequence = 1", arguments: [id])
        }
        try refused { _ = try state.evidence(taskID: id, revision: key, range: 1..<2) }
        try state.database.write { db in
            try db.execute(sql: """
                INSERT INTO native_task_outbox (id, intent_key)
                SELECT creation_key, creation_key FROM native_engine_tasks WHERE id = ?
                """, arguments: [id])
            try db.execute(sql: "UPDATE native_task_outbox SET orphaned = 1 WHERE id = (SELECT creation_key FROM native_engine_tasks WHERE id = ?)",
                           arguments: [id])
        }
        try refused { _ = try state.load(legacyID, taskID: id) }
        do { _ = try state.save(original, task: entry); throw NativeTaskFixture.Failure.assertion("Deleted history was recreated") }
        catch is CancellationError {}
        try check(try state.database.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM native_dsh_events") == 0 },
                  "deletion removes archived evidence")
        print("Saved progress OK (migration, ordered evidence, restart, interrupted save, damaged history and deletion)")
    }
}
