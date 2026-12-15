import Foundation
import GRDB
import Darwin

@MainActor
enum DatabaseNameMoveSelftest {
    static func run(_ root: URL) throws {
        let require = NativeTaskFixture.require
        for step in DatabaseNameMove.Step.allCases {
            let folder = root.appendingPathComponent(step.rawValue, isDirectory: true)
            let source = folder.appendingPathComponent(AppLocations.previousDatabaseName)
            let target = folder.appendingPathComponent(AppLocations.databaseName)
            let backup = source.appendingPathExtension("bak.20261215-130000")
            try DataFolderMoveSelftest.makeDatabase(source, rows: 4)
            try FileManager.default.copyItem(at: source, to: backup)
            let outcome = DatabaseNameMove.run(in: folder) { reached in
                if step == reached { throw DataFolderMoveSelftest.Failed() }
            }
            try require(outcome == .failed && AppLocations.databaseFile(in: folder) == source, "A failed move keeps the old path at \(step)")
            try require(try DataFolderMoveSelftest.rows(source) == 4 && DataFolderMoveSelftest.rows(backup) == 4, "The old database and backup still open")
            try require(DatabaseNameMove.run(in: folder) == .moved, "The move retries after \(step)")
            try require(try DataFolderMoveSelftest.rows(target) == 4 && DataFolderMoveSelftest.rows(target.appendingPathExtension("bak.20261215-130000")) == 4,
                        "The database and its backup both move")
            try require(try DataFolderMoveSelftest.rows(source.appendingPathExtension("moved")) == 4, "The earlier database remains available for rollback")
            try require(AppLocations.fileType(source.path) == nil && AppLocations.fileType(backup.path) == nil && AppLocations.databaseFile(in: folder) == target,
                        "Only the new store and backup are active")
            let first = try DataFolderMoveSelftest.snapshot(folder)
            try require(DatabaseNameMove.run(in: folder) == .alreadyMoved && (try DataFolderMoveSelftest.snapshot(folder)) == first, "A second launch changes nothing")
        }
        let folder = root.appendingPathComponent("busy", isDirectory: true)
        let source = folder.appendingPathComponent(AppLocations.previousDatabaseName)
        let target = folder.appendingPathComponent(AppLocations.databaseName)
        try DataFolderMoveSelftest.makeDatabase(source, rows: 5)
        let setting = [AppLocations.settingName: folder.path]
        let home = root.appendingPathComponent("home", isDirectory: true)
        func resolved() -> URL {
            AppLocations.resolve(environment: setting, home: home, applicationSupport: root, headlessRoot: nil, previous: true).database
        }
        try require(resolved() == source && NativeToolEvalFiles.storageAt(folder) && NativeToolEvalIsolation.selftestRefusal(setting),
                    "A separate folder containing only the previous store is protected")
        try DataFolderMoveSelftest.makeDatabase(target, rows: 2)
        try require(resolved() == target && DatabaseNameMove.run(in: folder) == .alreadyMoved, "The separate store wins even while the default folder is moving")
        try require(try DataFolderMoveSelftest.rows(target) == 2 && DataFolderMoveSelftest.rows(source) == 5, "Two stores are never combined or overwritten")
        try FileManager.default.removeItem(at: target)
        let lock = open(source.path + NativeTaskEngineLock.suffix, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw DataFolderMoveSelftest.Failed() }
        let blocked = DatabaseNameMove.run(in: folder)
        close(lock)
        try require(blocked == .inUse, "The database stays in place while in use")
        try DataFolderMoveSelftest.write("other file", target.appendingPathExtension("bak.20261215"))
        try DataFolderMoveSelftest.write("earlier backup", source.appendingPathExtension("bak.20261215"))
        try require(DatabaseNameMove.run(in: folder) == .failed && (try DataFolderMoveSelftest.rows(source)) == 5, "A conflicting backup keeps the source active")
        try require(try String(contentsOf: target.appendingPathExtension("bak.20261215"), encoding: .utf8) == "other file", "A different backup is never replaced")
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        let alias = linked.appendingPathComponent(AppLocations.previousDatabaseName)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)
        try require(DatabaseNameMove.run(in: linked) == .failed && AppLocations.databaseFile(in: linked) == alias,
                    "A database reached by a link stays in place and keeps working")
        try require(try DataFolderMoveSelftest.rows(alias) == 5, "The original history is still there")
        try checkStore(root.appendingPathComponent("history", isDirectory: true))
        try checkConfig(root.appendingPathComponent("config.json"))
    }

    static func checkStore(_ folder: URL) throws {
        let require = NativeTaskFixture.require
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appendingPathComponent(AppLocations.previousDatabaseName)
        let writer = try DatabaseQueue(path: old.path)
        try LocalChatRepository.migrator().migrate(writer, upTo: TasksSuggestionsStore.migration)
        let link = "vera-memory://record?id=saved&revision=3"
        let urls = [["url": link, "title": link, "extra": "kept"], ["url": "https://example.test/vera-memory://record"]]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: urls), as: UTF8.self)
        let now = Date()
        let memory = NativeMemoryRecord(id: "saved", title: "Garden", summary: "Plant peas in spring", details: ["Peas"],
                                        group: .areas, category: .goal, bank: "garden", durability: .durable, expiry: nil,
                                        status: .approved, embedding: nil, sourceConversationID: "a", sourceMessageID: "m",
                                        createdAt: now, updatedAt: now)
        try writer.inDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode=WAL")
            try db.execute(sql: "INSERT INTO conversations (id, title, created_at, updated_at, origin_type, origin_id) VALUES ('a','History',1,1,'assistant','vera'), ('b','Other',1,1,'external','vera')")
            try db.execute(sql: "INSERT INTO messages (id, conversation_id, ordinal, role, content, created_at, state, sources_json) VALUES ('m','a',0,'assistant',?,1,'complete',?)", arguments: [link, text])
            try LocalChatRepository.writeMemory(memory, db: db)
            try db.execute(sql: """
                INSERT INTO native_rule_records(id, scope_kind, effect, statement, origin, status, created_at, updated_at)
                VALUES('r','everywhere','ask','Ask me first','settings','active',1,1)
                """)
        }
        let manager = FileManager.default
        let copy = folder.appendingPathComponent("wal", isDirectory: true)
        try manager.createDirectory(at: copy, withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            try manager.copyItem(at: URL(fileURLWithPath: old.path + suffix), to: copy.appendingPathComponent(old.lastPathComponent + suffix))
        }
        try writer.close()
        try require(ChatStore.isCompanionOrigin(type: "assistant", id: "vera") && !ChatStore.isCompanionOrigin(type: "external", id: "vera"), "The previous companion is recognized before migration")
        try require(DatabaseNameMove.run(in: copy) == .moved, "A store with uncheckpointed history moves")
        let store = try DatabaseQueue(path: AppLocations.databaseFile(in: copy).path)
        try LocalChatRepository.migrator().migrate(store)
        try LocalChatRepository.migrator().migrate(store)
        try store.close()
        let reopened = try DatabaseQueue(path: AppLocations.databaseFile(in: copy).path)
        try reopened.read { db in
            try require(try String.fetchAll(db, sql: "SELECT statement FROM native_rule_records WHERE status = 'active'") == ["Ask me first"], "The saved rule still applies after reopening")
            try require(try String.fetchAll(db, sql: "SELECT summary FROM native_memories WHERE status = 'approved' AND source_message_id = 'm'") == [memory.summary],
                        "Approved memory keeps its source after reopening")
            try require(try String.fetchAll(db, sql: "SELECT origin_id FROM conversations ORDER BY id") == ["tandem", "vera"], "Only the companion origin moves")
            try require(try String.fetchOne(db, sql: "SELECT content FROM messages") == link, "An ordinary mention is unchanged")
            let saved = try String.fetchOne(db, sql: "SELECT sources_json FROM messages") ?? ""
            let values = try JSONDecoder().decode([[String: String]].self, from: Data(saved.utf8))
            let next = "tandem-memory://record?id=saved&revision=3"
            try require(values.count == 2 && values[0]["url"] == next && values[0]["title"] == link && values[0]["extra"] == "kept" && values[1] == urls[1], "Only citation URLs change")
            for url in [link, next] {
                try require(NativeMemoryCitation.recordID(url) == "saved" && NativeMemoryCitation.revision(url) == 3, "Both forms of a citation open")
            }
        }
        try reopened.close()
    }

    static func checkConfig(_ url: URL) throws {
        let require = NativeTaskFixture.require
        let original = ["vera_api_base": "https://old.example", "other": "keep"]
        try JSONSerialization.data(withJSONObject: original).write(to: url)
        try require(ConfigFile.read(at: url)["tandem_api_base"] as? String == original["vera_api_base"], "The saved address still loads")
        try ConfigFile.write(original.merging(["tandem_api_base": "https://new.example"]) { _, new in new }, at: url)
        let saved = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        try require(saved == ["tandem_api_base": "https://new.example", "other": "keep"], "The current address wins and only its new key is saved")
    }
}
