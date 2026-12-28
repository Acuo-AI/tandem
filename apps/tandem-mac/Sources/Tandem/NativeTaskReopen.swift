import Foundation
import GRDB

extension LocalChatRepository {
    func reopenTask(id: UUID, workflow: WorkflowLink? = nil) throws -> NativeTaskReference? {
        try database.write { db in
            guard var reference = try Self.readTaskReference(db, id: id), let remote = reference.remoteTaskID,
                  let projection = try Self.readTaskProjection(db, id: id), let shown = projection.snapshot,
                  NativeTaskProjection.reopens(reference: reference, snapshot: shown),
                  reference.snapshot == nil || reference.snapshot?.id == remote else { return nil }
            let current = try JSONDecoder().decode(NativeTaskSnapshot.self, from: try NativeTaskStore.stored(db, remote).snapshotJSON())
            guard current.state == shown.state, current.generation == shown.generation,
                  NativeTaskProjection.reopens(reference: reference, snapshot: current) else { return nil }
            try ReviewedWorkflow.resume(db, reference: id, work: remote, using: workflow)
            let record = try NativeTaskStore.reopen(db, remote)
            let reopened = try JSONDecoder().decode(NativeTaskSnapshot.self, from: try record.snapshotJSON())
            reference.cancelRequested = false
            reference.cancelDelivered = false
            reference.lastDeliveryError = nil
            reference.snapshot = reopened
            try db.execute(sql: "UPDATE native_task_outbox SET reference_json = ? WHERE id = ?",
                           arguments: [try nativeTaskEncoded(reference), id.uuidString])
            try db.execute(sql: """
                UPDATE native_task_projections SET snapshot_json = ?, connection_note = NULL, request_generation = request_generation + 1
                WHERE reference_id = ?
                """, arguments: [try nativeTaskEncoded(reopened), id.uuidString])
            try db.execute(sql: "DELETE FROM native_task_deliveries WHERE reference_id = ? AND kind IN (?, ?)",
                           arguments: [id.uuidString, NativeDeliveredMessage.result, NativeDeliveredMessage.library])
            return reference
        }
    }
}


extension NativeTaskReference {
    var isLocalChatDocument: Bool {
        engine == NativeTaskLocalEngine.identity && createRequest.workerType == "document" && request.scheduleID == nil
    }

    static func older(_ snapshot: NativeTaskSnapshot, than held: NativeTaskSnapshot?) -> Bool {
        guard let held, held.id == snapshot.id else { return false }
        if snapshot.generation != held.generation { return snapshot.generation < held.generation }
        return held.cancelRequested && !snapshot.cancelRequested && !snapshot.state.isTerminal
    }
}
