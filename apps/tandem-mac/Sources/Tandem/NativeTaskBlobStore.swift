import Foundation
import GRDB
import CryptoKit

struct NativeTaskBlobStore: Sendable {
    static let maximumBytes = 16 * 1024 * 1024
    let database: DatabaseQueue

    static func requireRunning(_ db: Database, task: NativeTaskRecord) throws {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT generation, state, cancel_requested, pause_requested FROM native_engine_tasks
            WHERE id = ? AND NOT EXISTS (
                SELECT 1 FROM native_task_outbox WHERE id = native_engine_tasks.creation_key AND orphaned = 1
            )
            """, arguments: [task.id]),
              (row["generation"] as Int) == task.generation,
              (row["state"] as String) == "running",
              (row["cancel_requested"] as Int) == 0,
              (row["pause_requested"] as Int) == 0 else { throw CancellationError() }
    }

    static func read(_ db: Database, revision: String, taskID: String) throws -> Data {
        guard let data = try Data.fetchOne(db, sql: "SELECT snapshot FROM native_dsh_snapshots WHERE task_id = ? AND revision = ?", arguments: [taskID, revision]),
              data.count <= Self.maximumBytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == revision else {
            throw NativeTaskStoreError.invalid("The saved conversation could not be restored")
        }
        return data
    }

    func save(_ snapshot: Data, task: NativeTaskRecord, keeping draft: String? = nil) throws -> String {
        guard snapshot.count <= Self.maximumBytes,
              (try? JSONSerialization.jsonObject(with: snapshot)) != nil else {
            throw NativeTaskStoreError.invalid("The saved conversation exceeds its storage limit")
        }
        let revision = SHA256.hash(data: snapshot).map { String(format: "%02x", $0) }.joined()
        try database.write { db in
            try Self.requireRunning(db, task: task)
            try db.execute(sql: "INSERT OR IGNORE INTO native_dsh_snapshots (task_id, revision, snapshot) VALUES (?, ?, ?)", arguments: [task.id, revision, snapshot])
            let held = try NativeWorkerSnapshot.companion(task.checkpoint)
            try db.execute(sql: """
                DELETE FROM native_dsh_snapshots WHERE task_id = ? AND revision NOT IN (?, ?, ?, ?, ?)
                """, arguments: [task.id, revision, held.historyRevision ?? revision, held.portableRevision ?? revision, held.pending?.held?.revision ?? revision, draft ?? revision])
        }
        return revision
    }
}

struct NativeHeldDocumentStore: Sendable {
    let database: DatabaseQueue

    func save(_ draft: NativeCompanionHeld, task: NativeTaskRecord) throws -> String {
        try NativeTaskBlobStore(database: database).save(nativeTaskEncoded(draft), task: task)
    }

    func load(_ revision: String, taskID: String) throws -> NativeCompanionHeld {
        let data = try database.read { db in
            try NativeTaskBlobStore.read(db, revision: revision, taskID: taskID)
        }
        if let draft = try? JSONDecoder().decode(NativeCompanionHeld.self, from: data), draft.result != nil { return draft }
        return NativeCompanionHeld(result: String(decoding: data, as: UTF8.self))
    }
}
