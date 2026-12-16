import Foundation
import GRDB

struct CompanionResetDraft: Equatable {
    let text: String
    let attachments: [UUID]

    init(_ text: String, _ attachments: [Attachment]) {
        self.text = text
        self.attachments = attachments.map(\.id)
    }
}

@MainActor
final class CompanionResetSignals {
    var mainSend: CompanionResetDraft?
    var panelSend: CompanionResetDraft?
    var initialDraft: CompanionResetDraft?
    var withheld = false
    private var count = 0
    private(set) var local: Set<String> = []
    var settled: Bool { count == 0 }

    func watch(_ turns: [Task<Void, Never>], workers: Set<String>) {
        local.formUnion(workers)
        count += turns.count
        for turn in turns {
            Task {
                await turn.value
                count -= 1
            }
        }
    }
}

struct CompanionResetWork {
    static let stopping = "Waiting for work to stop."
    static let waiting = "Still waiting for work to stop. Try Start over again."
    var references: Set<UUID> = []
    var local: Set<String> = []
    var external: Set<UUID> = []

    var isEmpty: Bool { local.isEmpty && external.isEmpty }

    func settled(_ repository: LocalChatRepository?) -> Bool {
        guard let repository else { return isEmpty }
        do {
            return try repository.database.read { db in
                for id in local {
                    guard let raw = try String.fetchOne(db, sql: "SELECT state FROM native_engine_tasks WHERE id = ?", arguments: [id]),
                          NativeTaskState(rawValue: raw)?.isTerminal == true else { return false }
                }
                for id in external {
                    guard let reference = try LocalChatRepository.readTaskReference(db, id: id),
                          reference.deliveryState == .rejected || reference.cancelDelivered || reference.snapshot?.state.isTerminal == true else { return false }
                }
                return true
            }
        } catch { return false }
    }
}

extension LocalChatRepository {
    func revokeCompanionWork(thread: String?, schedules: Set<String>) throws -> CompanionResetWork {
        try database.write { db in
            var pending = CompanionResetWork()
            let ids = try String.fetchAll(db, sql: "SELECT id FROM native_task_outbox WHERE reference_json IS NOT NULL")
            for raw in ids {
                guard let id = UUID(uuidString: raw), var reference = try Self.readTaskReference(db, id: id),
                      reference.origin.conversationID == thread || reference.request.scheduleID.map(schedules.contains) == true else { continue }
                let latest = try Self.readTaskProjection(db, id: id)?.snapshot ?? reference.snapshot
                if reference.pendingChange == nil && (latest?.state.isTerminal == true || reference.deliveryState == .rejected) {
                    if NativeTaskProjection.reopens(reference: reference, snapshot: latest) {
                        reference.revoked = true
                        try Self.persistReference(db, reference)
                    }
                    continue
                }
                reference.pendingChange = nil
                try Self.revokeAssignment(db, reference: &reference)
                pending.references.insert(id)
                if reference.engine == NativeTaskLocalEngine.identity {
                    if let active = try String.fetchOne(db, sql: """
                        SELECT id FROM native_engine_tasks WHERE creation_key = ? AND state = 'running'
                        """, arguments: [reference.createRequest.idempotencyKey]) {
                        pending.local.insert(active)
                    }
                } else if reference.deliveryState != .rejected && !reference.cancelDelivered {
                    pending.external.insert(id)
                }
            }
            return pending
        }
    }
}
