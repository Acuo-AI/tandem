import Foundation
import GRDB

@MainActor
enum SavedStoreSelftest {
    static func checkSavedProfileDeferred() throws {
        let require = NativeTaskFixture.require
        var asked = 0
        func lookUp() -> URL? {
            asked += 1
            return nil
        }
        let flag = NativeToolEvalSavedProfile.flag
        _ = NativeToolEvalSavedProfile.setup(arguments: [], host: "127.0.0.1", model: "fixture", file: lookUp())
        _ = NativeToolEvalSavedProfile.setup(arguments: [NativeToolEvalSavedProfile.templateFlag, "{\"a\": 1}"], host: "127.0.0.1", model: "fixture", file: lookUp())
        _ = NativeToolEvalSavedProfile.setup(arguments: [flag], host: "model.example", model: "fixture", file: lookUp())
        try require(asked == 0, "An evaluation without a saved profile never looks up the real settings file")
        _ = NativeToolEvalSavedProfile.setup(arguments: [flag], host: "127.0.0.1", model: "fixture", file: lookUp())
        try require(asked == 1, "Only an evaluation that asks for the saved profile looks it up")
    }

    static func run(_ folder: URL) throws {
        try checkSavedProfileDeferred()
        let require = NativeTaskFixture.require
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = AppLocations.databaseFile(in: folder)
        let writer = try DatabaseQueue(path: database.path)
        try LocalChatRepository.migrator().migrate(writer)
        let link = "tandem-memory://record?id=saved&revision=3"
        let urls = [["url": link, "title": link, "extra": "kept"], ["url": "https://example.test/article"]]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: urls), as: UTF8.self)
        let now = Date()
        let memory = NativeMemoryRecord(id: "saved", title: "Garden", summary: "Plant peas in spring", details: ["Peas"],
                                        group: .areas, category: .goal, bank: "garden", durability: .durable, expiry: nil,
                                        status: .approved, embedding: nil, sourceConversationID: "a", sourceMessageID: "m",
                                        createdAt: now, updatedAt: now)
        try writer.inDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode=WAL")
            try db.execute(sql: "INSERT INTO conversations (id, title, created_at, updated_at, origin_type, origin_id) VALUES ('a','History',1,1,'assistant','tandem'), ('b','Other',1,1,'external','other')")
            try db.execute(sql: "INSERT INTO messages (id, conversation_id, ordinal, role, content, created_at, state, sources_json) VALUES ('m','a',0,'assistant',?,1,'complete',?)", arguments: [link, text])
            try LocalChatRepository.writeMemory(memory, db: db)
            try db.execute(sql: """
                INSERT INTO native_rule_records(id, scope_kind, effect, statement, origin, status, created_at, updated_at)
                VALUES('r','everywhere','ask','Ask me first','settings','active',1,1)
                """)
        }
        try writer.close()
        try require(ChatStore.isCompanionOrigin(type: "assistant", id: "tandem")
                    && !ChatStore.isCompanionOrigin(type: "external", id: "tandem")
                    && !ChatStore.isCompanionOrigin(type: "assistant", id: "other"), "Only the companion thread matches")
        let store = try DatabaseQueue(path: database.path)
        try LocalChatRepository.migrator().migrate(store)
        try LocalChatRepository.migrator().migrate(store)
        try store.close()
        let reopened = try DatabaseQueue(path: database.path)
        try reopened.read { db in
            try require(try String.fetchAll(db, sql: "SELECT statement FROM native_rule_records WHERE status = 'active'") == ["Ask me first"], "The saved rule still applies after reopening")
            try require(try String.fetchAll(db, sql: "SELECT summary FROM native_memories WHERE status = 'approved' AND source_message_id = 'm'") == [memory.summary],
                        "Approved memory keeps its source after reopening")
            try require(try String.fetchAll(db, sql: "SELECT origin_id FROM conversations ORDER BY id") == ["tandem", "other"], "Companion and external origins stay distinct")
            try require(try String.fetchOne(db, sql: "SELECT content FROM messages") == link, "An ordinary mention is unchanged")
            let saved = try String.fetchOne(db, sql: "SELECT sources_json FROM messages") ?? ""
            let values = try JSONDecoder().decode([[String: String]].self, from: Data(saved.utf8))
            try require(values == urls && NativeMemoryCitation.recordID(link) == "saved" && NativeMemoryCitation.revision(link) == 3,
                        "Memory links reopen with their source and revision")
            try require(NativeMemoryCitation.recordID("other-memory://record?id=saved&revision=3") == nil, "Only app citations are opened as memories")
            try require(try Int.fetchOne(db, sql: "SELECT count(*) FROM grdb_migrations WHERE identifier = 'savedNamesV60'") == 1,
                        "The migration remains recorded after reopening")
        }
        try reopened.close()
        let config = folder.appendingPathComponent("config.json")
        try ConfigFile.write(["tandem_api_base": "https://example.org", "custom": "keep"], at: config)
        let saved = ConfigFile.read(at: config)
        try require(saved["tandem_api_base"] as? String == "https://example.org" && saved["custom"] as? String == "keep",
                    "Saved settings preserve the endpoint and other choices")
    }
}
