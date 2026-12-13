import Foundation
import GRDB
import Synchronization

final class StoreWriteCount: TransactionObserver, Sendable {
    static let unwatched: Set<String> = ["native_scheduler_state"]
    private let state = Mutex<(count: Int64, pending: Bool)>((0, false))

    var count: Int64 { state.withLock { $0.count } }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        !Self.unwatched.contains(eventKind.tableName)
    }

    func databaseDidChange(with event: DatabaseEvent) {
        state.withLock { $0.pending = true }
    }

    func databaseDidCommit(_ db: Database) {
        state.withLock {
            if $0.pending { $0.count += 1 }
            $0.pending = false
        }
    }

    func databaseDidRollback(_ db: Database) {
        state.withLock { $0.pending = false }
    }
}
