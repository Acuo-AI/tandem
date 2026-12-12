import Foundation
import GRDB

@MainActor
enum NativeDocumentHoldSelftest {
    typealias Require = NativeSpokenAskSelftest.Require

    static let start = NativeSpokenAskSelftest.start

    static func run() throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try requestRoundTrip(require)
        try withoutRule(require)
        try reopen(require)
        try perConversation(require)
        try removeByMessage(require)
        try deletingConversation(require)
        try answerOnce(require)
        try upgradeFromShipped(require)
        try freshShape(require)
        print("NATIVE DOCUMENT HOLD SELFTEST OK (\(counter.value) checks)")
    }

    static func fail(_ message: String) -> NativeTaskFixture.Failure { NativeTaskFixture.Failure.assertion(message) }

    static func store() throws -> (NativeDocumentHoldStore, LocalChatRepository, NativeEffectTestClock) {
        let repository = try LocalChatRepository(inMemory: true)
        let clock = NativeEffectTestClock(start)
        return (NativeDocumentHoldStore(database: repository.database, now: { clock.now }), repository, clock)
    }

    static let request: [String: NativeJSONValue] = [
        "title": .string("Garden plan"),
        "length": .string("short"),
        "requirements": .array([.string("List the spring beds"), .string("Keep it to one page")]),
    ]

    static func requestRoundTrip(_ require: Require) throws {
        let (first, repository, _) = try store()
        let opened = try first.open(NativeDocumentHold(conversationID: "c1", messageID: "m-request", title: "Garden plan", request: request))
        try require(opened.request == request, "The stored hold keeps what the document was asked to be")
        let second = NativeDocumentHoldStore(database: repository.database)
        let restored = try second.waiting(conversationID: "c1")
        try require(restored.count == 1 && restored.first?.request == request, "After a relaunch the waiting hold still has its title, length and requirements")
        let raw = try repository.database.read { db in
            try String.fetchOne(db, sql: "SELECT request FROM native_document_holds WHERE id = ?", arguments: [opened.id])
        }
        let parsed = raw.flatMap { try? JSONDecoder().decode([String: NativeJSONValue].self, from: Data($0.utf8)) }
        try require(parsed == request, "The request is stored as JSON")
        let bare = try first.open(NativeDocumentHold(conversationID: "c1", messageID: "m-bare", title: "Seed list"))
        let reread = try first.hold(id: bare.id)
        try require(bare.request == nil && reread != nil && reread?.request == nil, "A hold opened without a request keeps none")
    }

    static func withoutRule(_ require: Require) throws {
        let (holds, _, clock) = try store()
        let settings = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-settings", title: "Garden plan"))
        try require(settings.ruleID == nil && settings.state == .waiting, "A question asked because of Settings needs no saved rule")
        clock.advance(1)
        let spoken = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-spoken", title: "Seed list", ruleID: "spoken-file_edits"))
        try require(spoken.ruleID == "spoken-file_edits", "A question asked because of a saved rule keeps that rule")
        try require(try holds.waiting().map(\.id) == [settings.id, spoken.id], "Both questions wait")
    }

    static func reopen(_ require: Require) throws {
        let (holds, _, clock) = try store()
        let opened = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-retry", title: "Garden plan", request: request))
        let same = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-retry", title: "Garden plan", request: request))
        try require(same.id == opened.id && same.state == .waiting, "Opening again while the question waits gives the same question")
        clock.advance(3)
        try require(try holds.answer(id: opened.id, allow: false, by: .card), "The question is answered")
        clock.advance(2)
        let fresh = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-retry", title: "Garden plan", request: request))
        try require(fresh.id != opened.id, "A retry after an answer asks a new question")
        try require(fresh.state == .waiting && fresh.answeredBy == nil && fresh.answeredAt == nil, "The new question waits")
        try require(fresh.createdAt == start.addingTimeInterval(5) && fresh.request == request, "The new question is asked now with the same request")
        try require(try holds.hold(id: opened.id) == nil, "The answered question is replaced")
        try require(try holds.waiting().map(\.id) == [fresh.id], "Only the new question waits")
    }

    static func perConversation(_ require: Require) throws {
        let (holds, _, clock) = try store()
        let later = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-a", title: "Garden plan"))
        clock.advance(1)
        let other = try holds.open(NativeDocumentHold(conversationID: "c2", messageID: "m-b", title: "Seed list"))
        clock.advance(1)
        let next = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-c", title: "Watering notes"))
        clock.advance(1)
        let answered = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-d", title: "Harvest log"))
        try require(try holds.answer(id: answered.id, allow: true, by: .typed), "One question in the first chat is answered")
        try require(try holds.waiting(conversationID: "c1").map(\.id) == [later.id, next.id], "A chat lists only its own waiting questions, oldest first")
        try require(try holds.waiting(conversationID: "c2").map(\.id) == [other.id], "The other chat lists its own question")
        try require(try holds.waiting(conversationID: "c3").isEmpty, "A chat with no questions lists none")
        try require(try holds.waiting().map(\.id) == [later.id, other.id, next.id], "Every waiting question is still listed together")
    }

    static func removeByMessage(_ require: Require) throws {
        let (holds, _, _) = try store()
        let gone = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-gone", title: "Garden plan"))
        let kept = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-kept", title: "Seed list"))
        try require(try holds.remove(messageID: "m-gone") == 1, "Removing by message removes that question")
        try require(try holds.hold(id: gone.id) == nil, "The removed question is gone")
        try require(try holds.waiting().map(\.id) == [kept.id], "Other questions stay")
        try require(try holds.remove(messageID: "m-missing") == 0, "Removing an unknown message removes nothing")
    }

    static func deletingConversation(_ require: Require) throws {
        let (holds, repository, _) = try store()
        _ = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-one", title: "Garden plan"))
        let answered = try holds.open(NativeDocumentHold(conversationID: "c1", taskID: "t-one", title: "Seed list"))
        try require(try holds.answer(id: answered.id, allow: true, by: .card), "One question in the deleted chat was answered")
        let kept = try holds.open(NativeDocumentHold(conversationID: "c2", messageID: "m-two", title: "Watering notes"))
        try repository.deleteConversation("c1")
        let left = try repository.database.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM native_document_holds ORDER BY id")
        }
        try require(left == [kept.id], "Deleting a chat removes only that chat's questions")
        try require(try holds.waiting(conversationID: "c1").isEmpty, "The deleted chat has nothing waiting")
        try require(try holds.waiting(conversationID: "c2").map(\.id) == [kept.id], "The other chat still waits for its answer")
    }

    static func answerOnce(_ require: Require) throws {
        let (holds, _, _) = try store()
        let opened = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-once", title: "Garden plan"))
        try require(try holds.answer(id: opened.id, allow: true, by: .typed), "The first answer lands")
        try require(!(try holds.answer(id: opened.id, allow: false, by: .card)), "A second answer returns false")
        try require(!(try holds.answer(id: opened.id, allow: true, by: .card)), "A repeated answer also returns false")
        let stored = try holds.hold(id: opened.id)
        try require(stored?.state == .allowed && stored?.answeredBy == .typed, "The first answer stands")
        try require(!(try holds.answer(id: "missing", allow: true, by: .card)), "Answering an unknown question returns false")
    }

    static let currentColumns = ["id", "conversation_id", "task_id", "schedule_id", "message_id", "title", "request", "rule_id", "start", "owed",
                                 "state", "answered_by", "created_at", "answered_at"]

    static let currentIndexes: Set<String> = ["native_document_holds_task", "native_document_holds_message", "native_document_holds_state",
                                              "native_document_holds_conversation"]

    static func shape(_ db: Database) throws -> ([String], Bool?, Set<String>) {
        let columns = try db.columns(in: "native_document_holds")
        let indexes = Set(try String.fetchAll(db, sql: """
            SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'native_document_holds' AND sql IS NOT NULL
            """))
        return (columns.map(\.name), columns.first { $0.name == "rule_id" }?.isNotNull, indexes)
    }

    static func upgradeFromShipped(_ require: Require) throws {
        let queue = try DatabaseQueue()
        var shipped = DatabaseMigrator()
        shipped.registerMigration(NativeDocumentHoldStore.migration) { db in try NativeDocumentHoldStore.migrate(db) }
        try shipped.migrate(queue)
        let created = start.addingTimeInterval(-60)
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO native_document_holds(id, conversation_id, task_id, schedule_id, message_id, title, rule_id, state, answered_by, created_at, answered_at)
                VALUES(?, ?, ?, ?, ?, ?, ?, 'waiting', NULL, ?, NULL)
                """, arguments: ["shipped-hold", "c1", "t-shipped", "s-shipped", "m-shipped", "Garden plan", "spoken-file_edits", created.timeIntervalSince1970])
        }
        let before = try queue.read { db in try shape(db) }
        try require(before.0.count == 11 && before.1 == true && !before.2.contains("native_document_holds_conversation"),
                    "The fixture table has the shipped shape")
        var upgraded = DatabaseMigrator()
        upgraded.registerMigration(NativeDocumentHoldStore.migration) { db in try NativeDocumentHoldStore.migrate(db) }
        upgraded.registerMigration(NativeDocumentHoldStore.rebuildMigration) { db in try NativeDocumentHoldStore.migrateRebuild(db) }
        try upgraded.migrate(queue)
        let after = try queue.read { db in try shape(db) }
        try require(after.0 == currentColumns, "The rebuilt table has every column in order")
        try require(after.1 == false, "The rebuilt table lets a question have no saved rule")
        try require(after.2 == currentIndexes, "Every index exists after the rebuild")
        let clock = NativeEffectTestClock(start)
        let holds = NativeDocumentHoldStore(database: queue, now: { clock.now })
        let kept = try holds.waiting()
        try require(kept == [NativeDocumentHold(id: "shipped-hold", conversationID: "c1", taskID: "t-shipped", scheduleID: "s-shipped",
                                                messageID: "m-shipped", title: "Garden plan", ruleID: "spoken-file_edits", createdAt: created)],
                    "The shipped question survives with every field and still waits")
        try require(try holds.waiting(conversationID: "c1").map(\.id) == ["shipped-hold"], "The shipped question is listed for its chat")
        let saved = try holds.open(NativeDocumentHold(conversationID: "c1", messageID: "m-new", title: "Seed list", request: request))
        try require(saved.request == request && saved.ruleID == nil, "After the rebuild a question keeps its request and needs no saved rule")
        try require(try holds.answer(id: saved.id, allow: true, by: .card, owes: true), "After the rebuild a question is answered")
        try require(try holds.owed().map(\.id) == [saved.id], "After the rebuild an allowed question is owed its start")
        let refused = (try? queue.write { db in
            try db.execute(sql: "UPDATE native_document_holds SET owed = 1 WHERE id = ?", arguments: ["shipped-hold"])
        }) == nil
        try require(refused, "A waiting question is never owed")
    }

    static func freshShape(_ require: Require) throws {
        let repository = try LocalChatRepository(inMemory: true)
        let state = try repository.database.read { db in
            (try shape(db), try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations"))
        }
        let shipped = state.1.firstIndex(of: NativeDocumentHoldStore.migration)
        let rebuilt = state.1.firstIndex(of: NativeDocumentHoldStore.rebuildMigration)
        try require(NativeDocumentHoldStore.migration.hasSuffix("V54") && NativeDocumentHoldStore.rebuildMigration.hasSuffix("V57"),
                    "The shipped migration keeps its name and the rebuild has its own")
        try require(shipped != nil && rebuilt != nil && shipped! < rebuilt!, "A new file runs the shipped migration and then the rebuild")
        try require(state.0.0 == currentColumns && state.0.1 == false && state.0.2 == currentIndexes, "A new file has the current shape")
    }
}
