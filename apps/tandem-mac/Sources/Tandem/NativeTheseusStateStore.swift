import Foundation
import GRDB

struct NativeTheseusStateStore: Sendable {
    let database: DatabaseQueue

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE native_dsh_snapshots (
                task_id TEXT NOT NULL REFERENCES native_engine_tasks(id) ON DELETE CASCADE,
                revision TEXT NOT NULL,
                snapshot BLOB NOT NULL,
                PRIMARY KEY (task_id, revision)
            )
            """)
    }

    func save(_ snapshot: Data, task: NativeTaskRecord) throws -> String {
        try NativeTaskBlobStore(database: database).save(snapshot, task: task)
    }

    func load(_ revision: String, taskID: String) throws -> Data {
        try database.read { db in
            let chain = try NativeTheseusHistory.chain(db, taskID: taskID, revision: revision)
            if chain.isEmpty { return try NativeTaskBlobStore.read(db, revision: revision, taskID: taskID) }
            return try NativeTheseusHistory.restore(db, chain: chain)
        }
    }
}
