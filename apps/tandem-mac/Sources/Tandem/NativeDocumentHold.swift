import Foundation
import GRDB

struct NativeDocumentHoldStart: Codable, Equatable, Hashable, Sendable {
    var index: Int? = nil
    var refusals: NativeCarriedRefusals? = nil
    var onItsOwn: Bool? = nil
    var replacingDraft: UUID? = nil
    var canvas: Artifact? = nil
    var revising: String? = nil
    var asDocument: Bool? = nil
    var revisionBase: String? = nil
}

struct NativeDocumentHold: Equatable, Identifiable, Sendable {
    enum State: String, Codable, CaseIterable, Sendable {
        case waiting
        case allowed
        case declined
    }

    enum AnsweredBy: String, Codable, CaseIterable, Sendable {
        case card
        case typed
    }

    var id: String
    var conversationID: String
    var taskID: String?
    var scheduleID: String?
    var messageID: String?
    var title: String
    var request: [String: NativeJSONValue]?
    var ruleID: String?
    var start: NativeDocumentHoldStart?
    var owed: Bool
    var state: State
    var answeredBy: AnsweredBy?
    var createdAt: Date
    var answeredAt: Date?

    init(id: String = UUID().uuidString.lowercased(), conversationID: String, taskID: String? = nil, scheduleID: String? = nil,
         messageID: String? = nil, title: String, request: [String: NativeJSONValue]? = nil, ruleID: String? = nil, start: NativeDocumentHoldStart? = nil, owed: Bool = false, state: State = .waiting, answeredBy: AnsweredBy? = nil,
         createdAt: Date = Date(), answeredAt: Date? = nil) {
        self.id = id
        self.conversationID = conversationID
        self.taskID = taskID
        self.scheduleID = scheduleID
        self.messageID = messageID
        self.title = title
        self.request = request
        self.ruleID = ruleID
        self.start = start
        self.owed = owed
        self.state = state
        self.answeredBy = answeredBy
        self.createdAt = createdAt
        self.answeredAt = answeredAt
    }
}

struct NativeDocumentHoldStore: Sendable {
    let database: DatabaseQueue
    let now: @Sendable () -> Date

    init(database: DatabaseQueue, now: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.now = now
    }

    static let migration = "nativeDocumentHoldsV54"

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE native_document_holds (
                id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT NOT NULL,
                task_id TEXT,
                schedule_id TEXT,
                message_id TEXT,
                title TEXT NOT NULL,
                rule_id TEXT NOT NULL,
                state TEXT NOT NULL CHECK(state IN ('waiting', 'allowed', 'declined')),
                answered_by TEXT CHECK(answered_by IS NULL OR answered_by IN ('card', 'typed')),
                created_at DOUBLE NOT NULL,
                answered_at DOUBLE,
                CHECK((state = 'waiting') = (answered_by IS NULL)),
                CHECK((answered_by IS NULL) = (answered_at IS NULL))
            );
            CREATE UNIQUE INDEX native_document_holds_task ON native_document_holds(task_id) WHERE task_id IS NOT NULL;
            CREATE UNIQUE INDEX native_document_holds_message ON native_document_holds(message_id) WHERE message_id IS NOT NULL;
            CREATE INDEX native_document_holds_state ON native_document_holds(state, created_at);
            """)
    }

    static let rebuildMigration = "nativeDocumentHoldsV57"

    static func tableSQL(name: String) -> String {
        """
        CREATE TABLE \(name) (
            id TEXT PRIMARY KEY NOT NULL,
            conversation_id TEXT NOT NULL,
            task_id TEXT,
            schedule_id TEXT,
            message_id TEXT,
            title TEXT NOT NULL,
            request TEXT,
            rule_id TEXT,
            start TEXT,
            owed INTEGER NOT NULL DEFAULT 0 CHECK(owed IN (0, 1)),
            state TEXT NOT NULL CHECK(state IN ('waiting', 'allowed', 'declined')),
            answered_by TEXT CHECK(answered_by IS NULL OR answered_by IN ('card', 'typed')),
            created_at DOUBLE NOT NULL,
            answered_at DOUBLE,
            CHECK((state = 'waiting') = (answered_by IS NULL)),
            CHECK((answered_by IS NULL) = (answered_at IS NULL)),
            CHECK(owed = 0 OR state = 'allowed')
        )
        """
    }

    static let indexSQL = """
        CREATE UNIQUE INDEX native_document_holds_task ON native_document_holds(task_id) WHERE task_id IS NOT NULL;
        CREATE UNIQUE INDEX native_document_holds_message ON native_document_holds(message_id) WHERE message_id IS NOT NULL;
        CREATE INDEX native_document_holds_state ON native_document_holds(state, created_at);
        CREATE INDEX native_document_holds_conversation ON native_document_holds(conversation_id, state, created_at);
        """

    static let originalColumns = "id, conversation_id, task_id, schedule_id, message_id, title, rule_id, state, answered_by, created_at, answered_at"

    static func migrateRebuild(_ db: Database) throws {
        try db.execute(sql: tableSQL(name: "native_document_holds_next"))
        try db.execute(sql: """
            INSERT INTO native_document_holds_next(\(originalColumns))
            SELECT \(originalColumns) FROM native_document_holds;
            DROP TABLE native_document_holds;
            ALTER TABLE native_document_holds_next RENAME TO native_document_holds;
            """)
        try db.execute(sql: indexSQL)
    }

    private static let columns = "id, conversation_id, task_id, schedule_id, message_id, title, request, rule_id, start, owed, state, answered_by, created_at, answered_at"

    static func encoded(_ request: [String: NativeJSONValue]?) throws -> String? {
        guard let request else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(request), as: UTF8.self)
    }

    static func encodedStart(_ start: NativeDocumentHoldStart?) throws -> String? {
        guard let start else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(start), as: UTF8.self)
    }

    static func decodedStart(_ text: String?) -> NativeDocumentHoldStart?? {
        guard let text else { return .some(nil) }
        guard let start = try? JSONDecoder().decode(NativeDocumentHoldStart.self, from: Data(text.utf8)) else { return nil }
        return .some(start)
    }

    static func decoded(_ text: String?) -> [String: NativeJSONValue]?? {
        guard let text else { return .some(nil) }
        guard let request = try? JSONDecoder().decode([String: NativeJSONValue].self, from: Data(text.utf8)) else { return nil }
        return .some(request)
    }

    private static func decode(_ row: Row) -> NativeDocumentHold? {
        let rawRequest: String? = row["request"]
        let rawStart: String? = row["start"]
        guard let id: String = row["id"], let conversationID: String = row["conversation_id"], let title: String = row["title"],
              let state = NativeDocumentHold.State(rawValue: row["state"] ?? ""), let request = decoded(rawRequest),
              let start = decodedStart(rawStart) else { return nil }
        let owed: Int = row["owed"] ?? 0
        let ruleID: String? = row["rule_id"]
        let rawBy: String? = row["answered_by"]
        let answeredBy = rawBy.flatMap(NativeDocumentHold.AnsweredBy.init(rawValue:))
        if rawBy != nil && answeredBy == nil { return nil }
        let created: Double = row["created_at"] ?? 0
        let answered: Double? = row["answered_at"]
        return NativeDocumentHold(id: id, conversationID: conversationID, taskID: row["task_id"], scheduleID: row["schedule_id"],
                                  messageID: row["message_id"], title: title, request: request, ruleID: ruleID, start: start, owed: owed != 0, state: state, answeredBy: answeredBy,
                                  createdAt: Date(timeIntervalSince1970: created), answeredAt: answered.map(Date.init(timeIntervalSince1970:)))
    }

    private static func existing(_ db: Database, for hold: NativeDocumentHold) throws -> NativeDocumentHold? {
        if let taskID = hold.taskID,
           let found = try Row.fetchOne(db, sql: "SELECT \(columns) FROM native_document_holds WHERE task_id = ?", arguments: [taskID]).flatMap(decode) {
            return found
        }
        if let messageID = hold.messageID,
           let row = try Row.fetchOne(db, sql: "SELECT \(columns) FROM native_document_holds WHERE message_id = ?", arguments: [messageID]) {
            if let found = decode(row), found.state == .waiting { return found }
            try db.execute(sql: "DELETE FROM native_document_holds WHERE message_id = ?", arguments: [messageID])
        }
        return nil
    }

    @discardableResult
    func open(_ hold: NativeDocumentHold) throws -> NativeDocumentHold {
        let stamp = now()
        let request = try Self.encoded(hold.request)
        let start = try Self.encodedStart(hold.start)
        return try database.write { db in
            if let found = try Self.existing(db, for: hold) { return found }
            try db.execute(sql: """
                INSERT INTO native_document_holds(\(Self.columns))
                VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 'waiting', NULL, ?, NULL)
                """, arguments: [hold.id, hold.conversationID, hold.taskID, hold.scheduleID, hold.messageID, hold.title, request, hold.ruleID,
                                 start, stamp.timeIntervalSince1970])
            guard let stored = try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM native_document_holds WHERE id = ?", arguments: [hold.id])
                .flatMap(Self.decode) else { throw NativeRuleRecordError.notFound }
            return stored
        }
    }

    func hold(id: String) throws -> NativeDocumentHold? {
        try database.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM native_document_holds WHERE id = ?", arguments: [id]).flatMap(Self.decode)
        }
    }

    func waiting() throws -> [NativeDocumentHold] {
        try database.read { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM native_document_holds WHERE state = 'waiting' ORDER BY created_at, id")
                .compactMap(Self.decode)
        }
    }

    func waiting(conversationID: String) throws -> [NativeDocumentHold] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT \(Self.columns) FROM native_document_holds WHERE conversation_id = ? AND state = 'waiting' ORDER BY created_at, id
                """, arguments: [conversationID])
                .compactMap(Self.decode)
        }
    }

    @discardableResult
    func answer(id: String, allow: Bool, by answeredBy: NativeDocumentHold.AnsweredBy, owes: Bool = false) throws -> Bool {
        let stamp = now().timeIntervalSince1970
        let state: NativeDocumentHold.State = allow ? .allowed : .declined
        return try database.write { db in
            try db.execute(sql: """
                UPDATE native_document_holds SET state = ?, answered_by = ?, answered_at = ?, owed = ?,
                    start = CASE WHEN ? = 0 AND json_valid(start) AND json_type(start, '$.canvas') = 'object' THEN NULL ELSE start END
                WHERE id = ? AND state = 'waiting'
                """, arguments: [state.rawValue, answeredBy.rawValue, stamp, allow && owes ? 1 : 0, allow, id])
            guard db.changesCount == 1 else { return false }
            if allow && owes,
               let hold = try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM native_document_holds WHERE id = ?", arguments: [id]).flatMap(Self.decode),
               let target = hold.start?.replacingDraft, let message = hold.messageID.flatMap(UUID.init(uuidString:)) {
                try LocalChatRepository.retireDraft(db, target: target, conversationID: hold.conversationID, message: message)
            }
            return true
        }
    }

    func owed() throws -> [NativeDocumentHold] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT \(Self.columns) FROM native_document_holds WHERE state = 'allowed' AND owed = 1 AND task_id IS NULL ORDER BY answered_at, id
                """).compactMap(Self.decode)
        }
    }

    @discardableResult
    func started(id: String, taskID: String) throws -> Bool {
        try database.write { db in
            try db.execute(sql: "UPDATE native_document_holds SET task_id = ?, owed = 0 WHERE id = ? AND owed = 1", arguments: [taskID, id])
            return db.changesCount == 1
        }
    }

    @discardableResult
    func settle(id: String) throws -> Bool {
        try database.write { db in try Self.settle(id: id, db: db) }
    }

    static func settle(id: String, db: Database) throws -> Bool {
        try db.execute(sql: """
            UPDATE native_document_holds SET owed = 0,
                start = CASE WHEN json_valid(start) AND json_type(start, '$.canvas') = 'object' THEN NULL ELSE start END
            WHERE id = ? AND owed = 1
            """, arguments: [id])
        return db.changesCount == 1
    }

    @discardableResult
    func remove(messageID: String) throws -> Int {
        try database.write { db in
            try db.execute(sql: "DELETE FROM native_document_holds WHERE message_id = ?", arguments: [messageID])
            return db.changesCount
        }
    }

    @discardableResult
    static func remove(_ db: Database, conversationID: String) throws -> Int {
        try db.execute(sql: "DELETE FROM native_document_holds WHERE conversation_id = ?", arguments: [conversationID])
        return db.changesCount
    }

    @discardableResult
    func remove(conversationID: String) throws -> Int {
        try database.write { db in try Self.remove(db, conversationID: conversationID) }
    }
}
