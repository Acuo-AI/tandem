import Foundation
import GRDB

struct TasksMarks: Equatable, Sendable {
    var archivedAt: Double? = nil
    var doneAt: Double? = nil
    var name: String? = nil

    var archived: Bool { archivedAt != nil }
    var done: Bool { doneAt != nil }

    static func shownName(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct TasksMarksTable: Equatable, Sendable {
    var marks: [UUID: TasksMarks] = [:]
    var removed: Set<UUID> = []
}

struct TasksDeletion: Equatable, Sendable {
    var removedMessages: Set<UUID> = []
    var changedMessages: [UUID: [NativeDisplayBlock]] = [:]
}

enum TasksMarksError: Error, Equatable {
    case stillRunning
}

protocol TasksMarksRepository: Sendable {
    func taskMarksTable() throws -> TasksMarksTable
    func setTaskArchived(id: UUID, at date: Date?) throws
    func setTaskDone(id: UUID, at date: Date?) throws
    func setTaskName(id: UUID, name: String?) throws -> [UUID: [NativeDisplayBlock]]
    func deleteTask(id: UUID, pressedAt: Date) throws -> TasksDeletion
}

enum TasksMarksStore {
    static let migration = "nativeTaskMarksV58"

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            ALTER TABLE native_task_outbox ADD COLUMN archived_at DOUBLE;
            ALTER TABLE native_task_outbox ADD COLUMN done_at DOUBLE;
            ALTER TABLE native_task_outbox ADD COLUMN display_name TEXT;
            """)
    }

    static func read(_ db: Database) throws -> TasksMarksTable {
        var table = TasksMarksTable()
        let rows = try Row.fetchAll(db, sql: "SELECT id, archived_at, done_at, display_name, orphaned FROM native_task_outbox")
        for row in rows {
            guard let id = UUID(uuidString: row["id"]) else { continue }
            let orphaned = (row["orphaned"] as Int?) ?? 0
            if orphaned != 0 { table.removed.insert(id) }
            let marks = TasksMarks(archivedAt: row["archived_at"], doneAt: row["done_at"], name: TasksMarks.shownName(row["display_name"]))
            if marks != TasksMarks() { table.marks[id] = marks }
        }
        return table
    }

    static func name(_ db: Database, id: UUID) -> String? {
        let saved = try? String.fetchOne(db, sql: "SELECT display_name FROM native_task_outbox WHERE id = ?", arguments: [id.uuidString])
        return TasksMarks.shownName(saved)
    }

    static func orphaned(_ db: Database, id: UUID) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT orphaned FROM native_task_outbox WHERE id = ?", arguments: [id.uuidString]) ?? false
    }

    static func set(_ db: Database, column: String, value: (any DatabaseValueConvertible)?, id: UUID) throws {
        try db.execute(sql: "UPDATE native_task_outbox SET \(column) = ? WHERE id = ?", arguments: [value, id.uuidString])
    }

    static func blocks(_ row: Row) throws -> [NativeDisplayBlock] {
        let bytes: Data? = row["display_blocks_json"]
        return try bytes.map { try JSONDecoder().decode([NativeDisplayBlock].self, from: $0) } ?? []
    }

    static func showsCard(_ block: NativeDisplayBlock, id: UUID) -> Bool {
        if case .taskCard(let card) = block { return card.id == id.uuidString }
        return false
    }

    static func stopConfirmed(_ reference: NativeTaskReference) -> Bool {
        reference.snapshot?.state.isTerminal == true || reference.deliveryState == .rejected
            || reference.cancelDelivered || reference.snapshot?.cancelRequested == true
    }

    static func removedCard(_ block: NativeDisplayBlock, removed: Set<UUID>) -> Bool {
        guard case .taskCard(let card) = block, let id = UUID(uuidString: card.id) else { return false }
        return removed.contains(id)
    }

    static func withoutRemoved(_ updates: [NativeTaskMessageUpdate], removed: Set<UUID>) -> [NativeTaskMessageUpdate] {
        guard !removed.isEmpty else { return updates }
        return updates.compactMap { update in
            if let id = update.referenceID, removed.contains(id) { return nil }
            let kept = update.blocks.filter { !removedCard($0, removed: removed) }
            guard kept.count != update.blocks.count else { return update }
            return NativeTaskMessageUpdate(conversationID: update.conversationID, messageID: update.messageID, blocks: kept,
                                           mirrors: update.mirrors, referenceID: update.referenceID, copiesShowCard: update.copiesShowCard)
        }
    }

    static func retitled(_ blocks: [NativeDisplayBlock], id: UUID, title: String) -> [NativeDisplayBlock] {
        blocks.map { block in
            guard case .taskCard(var card) = block, card.id == id.uuidString else { return block }
            card.title = title
            return .taskCard(card)
        }
    }

    static func named(_ message: Message, db: Database, id: UUID) -> Message {
        guard let saved = name(db, id: id) else { return message }
        var titled = message
        titled.displayBlocks = retitled(message.displayBlocks, id: id, title: saved)
        return titled
    }

    static func deliveredSince(_ db: Database, id: UUID) throws -> [(id: UUID, at: Double)] {
        guard try db.tableExists("native_task_deliveries") else { return [] }
        return try Row.fetchAll(db, sql: "SELECT message_id, delivered_at FROM native_task_deliveries WHERE reference_id = ? AND message_id IS NOT NULL",
                                arguments: [id.uuidString]).compactMap { row in
            guard let text: String = row["message_id"], let message = UUID(uuidString: text) else { return nil }
            return (message, row["delivered_at"] ?? 0)
        }
    }

    static func deliveredMessageIDs(_ db: Database, id: UUID) throws -> [UUID] {
        guard try db.tableExists("native_task_deliveries") else { return [] }
        return try String.fetchAll(db, sql: "SELECT message_id FROM native_task_deliveries WHERE reference_id = ? AND message_id IS NOT NULL",
                                   arguments: [id.uuidString]).compactMap(UUID.init(uuidString:))
    }

    static func retitleDelivered(_ db: Database, id: UUID) throws -> [UUID: [NativeDisplayBlock]] {
        guard let reference = try LocalChatRepository.readTaskReference(db, id: id) else { return [:] }
        let snapshot = try LocalChatRepository.readTaskProjection(db, id: id)?.snapshot ?? reference.snapshot
        guard let title = name(db, id: id) ?? (try? NativeTaskProjection.display(reference: reference, snapshot: snapshot))?.card.title else {
            return [:]
        }
        var changed: [UUID: [NativeDisplayBlock]] = [:]
        for messageID in try deliveredMessageIDs(db, id: id) {
            guard let row = try Row.fetchOne(db, sql: "SELECT display_blocks_json FROM messages WHERE id = ?",
                                             arguments: [messageID.uuidString]) else { continue }
            let shown = try blocks(row)
            let titled = retitled(shown, id: id, title: title)
            guard titled != shown else { continue }
            try db.execute(sql: "UPDATE messages SET display_blocks_json = ? WHERE id = ?",
                           arguments: [try nativeTaskEncoded(titled), messageID.uuidString])
            changed[messageID] = titled
        }
        return changed
    }

    static func delete(_ db: Database, id: UUID, pressedAt: Date) throws -> TasksDeletion {
        var deletion = TasksDeletion()
        guard var reference = try LocalChatRepository.readTaskReference(db, id: id) else { return deletion }
        guard stopConfirmed(reference) else { throw TasksMarksError.stillRunning }
        let text = id.uuidString
        reference.cancelRequested = true
        reference.snapshot = reference.snapshot?.state.isTerminal == true ? reference.snapshot : nil
        try db.execute(sql: """
            UPDATE native_task_outbox SET conversation_id = NULL, orphaned = 1, reference_json = ? WHERE id = ?
            """, arguments: [try nativeTaskEncoded(reference), text])
        try db.execute(sql: "UPDATE native_task_generations SET response = NULL, failure = NULL WHERE request_id = ?",
                       arguments: [text])
        for mirror in try LocalChatRepository.taskCardMirrorIDs(db, referenceID: id) {
            try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [mirror.uuidString])
            deletion.removedMessages.insert(mirror)
        }
        if try db.tableExists("native_task_card_mirrors") {
            try db.execute(sql: "DELETE FROM native_task_card_mirrors WHERE reference_id = ?", arguments: [text])
        }
        let origin = reference.origin.assistantMessageID
        let pressed = pressedAt.timeIntervalSince1970
        var earlier: [UUID] = [origin]
        for delivered in try deliveredSince(db, id: id) where delivered.id != origin && !deletion.removedMessages.contains(delivered.id) {
            guard delivered.at >= pressed else { earlier.append(delivered.id); continue }
            guard try Row.fetchOne(db, sql: "SELECT id FROM messages WHERE id = ?", arguments: [delivered.id.uuidString]) != nil else { continue }
            try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [delivered.id.uuidString])
            deletion.removedMessages.insert(delivered.id)
        }
        for messageID in earlier where !deletion.removedMessages.contains(messageID) {
            guard let row = try Row.fetchOne(db, sql: "SELECT content, display_blocks_json FROM messages WHERE id = ?",
                                             arguments: [messageID.uuidString]) else { continue }
            let shown = try blocks(row)
            let kept = shown.filter { !showsCard($0, id: id) }
            guard kept != shown else { continue }
            let content = (row["content"] as String?) ?? ""
            if messageID != origin, kept.isEmpty, content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [messageID.uuidString])
                deletion.removedMessages.insert(messageID)
            } else {
                try db.execute(sql: "UPDATE messages SET display_blocks_json = ? WHERE id = ?",
                               arguments: [try nativeTaskEncoded(kept), messageID.uuidString])
                deletion.changedMessages[messageID] = kept
            }
        }
        try LocalChatRepository.cleanOrphanedTask(db, reference: reference)
        return deletion
    }
}

extension LocalChatRepository: TasksMarksRepository {
    func taskMarksTable() throws -> TasksMarksTable {
        try database.read { db in try TasksMarksStore.read(db) }
    }

    func setTaskArchived(id: UUID, at date: Date?) throws {
        try database.write { db in try TasksMarksStore.set(db, column: "archived_at", value: date?.timeIntervalSince1970, id: id) }
    }

    func setTaskDone(id: UUID, at date: Date?) throws {
        try database.write { db in try TasksMarksStore.set(db, column: "done_at", value: date?.timeIntervalSince1970, id: id) }
    }

    func setTaskName(id: UUID, name: String?) throws -> [UUID: [NativeDisplayBlock]] {
        try database.write { db in
            try TasksMarksStore.set(db, column: "display_name", value: TasksMarks.shownName(name), id: id)
            return try TasksMarksStore.retitleDelivered(db, id: id)
        }
    }

    func deleteTask(id: UUID, pressedAt: Date) throws -> TasksDeletion {
        try database.write { db in try TasksMarksStore.delete(db, id: id, pressedAt: pressedAt) }
    }
}
