import Foundation
import CryptoKit
import GRDB

struct PassageScope: Identifiable, Sendable, Hashable {
    let owner: String
    let grant: FolderGrant?
    let label: String

    var id: String {
        guard let grant else { return owner + "/files" }
        let identity = grant.identity ?? NativeFolderIdentity.of(path: grant.path)
        let key = identity.map { "\($0.device):\($0.inode)" } ?? grant.path
        return owner + "/" + grant.id + "/" + PassageCatalog.digest(Data(key.utf8))
    }

    var attachments: Bool { owner.hasPrefix("chat/") && grant == nil }
    var project: Bool { owner.hasPrefix("project/") }

    static func project(_ record: ProjectRecord) -> [Self] {
        let owner = "project/" + record.id
        return [Self(owner: owner, grant: nil, label: "Project files")]
            + record.grants.map { Self(owner: owner, grant: $0, label: $0.name) }
    }

    static func chat(_ id: String, grants: [FolderGrant]) -> [Self] {
        let owner = "chat/" + id
        return [Self(owner: owner, grant: nil, label: "Attachments")]
            + grants.map { Self(owner: owner, grant: $0, label: $0.name) }
    }
}

struct PassageCatalog: Sendable {
    let repository: LocalChatRepository

    struct Boundary: Sendable {
        let messageID: UUID
        let projectID: String?
    }

    struct Entry: Sendable {
        let scope: PassageScope
        let folder: FolderGrant
        let files: [File]?
        let embedding: String?
        let through: Boundary?

        var fileIDs: Set<String>? { files.map { Set($0.map { $0.identifier(scope) }) } }

        func contains(_ file: File) -> Bool {
            files?.contains { $0.key == file.key && $0.components == file.components } ?? true
        }
    }

    struct File: Sendable {
        let key: String
        let name: String
        let components: [String]

        func identifier(_ scope: PassageScope) -> String {
            PassageCatalog.digest(Data((scope.id + "\n" + key).utf8))
        }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE passage_scopes(id TEXT PRIMARY KEY, owner TEXT NOT NULL, embedding TEXT);
            CREATE TABLE passage_files(
                id TEXT PRIMARY KEY, scope TEXT NOT NULL REFERENCES passage_scopes(id) ON DELETE CASCADE,
                record TEXT NOT NULL, title TEXT NOT NULL, path TEXT NOT NULL, stamp TEXT NOT NULL, digest TEXT NOT NULL
            );
            CREATE INDEX passage_by_scope ON passage_files(scope);
            CREATE TABLE passage_parts(
                id INTEGER PRIMARY KEY, file TEXT NOT NULL REFERENCES passage_files(id) ON DELETE CASCADE,
                page INTEGER NOT NULL, position INTEGER NOT NULL, body TEXT NOT NULL, vector BLOB, embedding TEXT,
                UNIQUE(file, page, position)
            );
            CREATE VIRTUAL TABLE passage_words USING fts5(body, tokenize='porter unicode61');
            CREATE TRIGGER passage_insert AFTER INSERT ON passage_parts BEGIN
                INSERT INTO passage_words(rowid, body) VALUES (new.id, new.body);
            END;
            CREATE TRIGGER passage_delete AFTER DELETE ON passage_parts BEGIN
                DELETE FROM passage_words WHERE rowid = old.id;
            END;
            CREATE TRIGGER passage_project_removed AFTER DELETE ON projects BEGIN
                DELETE FROM passage_scopes WHERE owner = 'project/' || old.id;
            END;
            CREATE TRIGGER passage_chat_removed AFTER DELETE ON conversations BEGIN
                DELETE FROM passage_scopes WHERE owner = 'chat/' || old.id;
            END;
            CREATE TRIGGER passage_attachment_removed AFTER DELETE ON messages WHEN old.attachments_json IS NOT NULL BEGIN
                DELETE FROM passage_files WHERE scope = 'chat/' || old.conversation_id || '/files'
                  AND record IN (SELECT json_extract(value, '$.id') FROM json_each(CASE WHEN json_valid(old.attachments_json)
                      THEN old.attachments_json ELSE '[]' END) WHERE type = 'object');
            END;
            CREATE TRIGGER passage_attachment_updated AFTER UPDATE OF attachments_json, route_json ON messages
            WHEN old.attachments_json IS NOT NULL AND (old.attachments_json IS NOT new.attachments_json OR old.route_json IS NOT new.route_json) BEGIN
                DELETE FROM passage_files WHERE scope = 'chat/' || old.conversation_id || '/files'
                  AND record IN (SELECT json_extract(value, '$.id') FROM json_each(CASE WHEN json_valid(old.attachments_json)
                      THEN old.attachments_json ELSE '[]' END) WHERE type = 'object');
            END;
            """)
    }

    static func retain(_ scopes: [PassageScope], files: [ProjectFile]? = nil, db: Database) throws {
        guard let owner = scopes.first?.owner, try db.tableExists("passage_scopes") else { return }
        let enabled = try String.fetchAll(db, sql: "SELECT id FROM passage_scopes WHERE owner = ?", arguments: [owner])
        guard !enabled.isEmpty else { return }
        let ids = Set(scopes.map(\.id))
        for id in enabled where !ids.contains(id) {
            try db.execute(sql: "DELETE FROM passage_scopes WHERE id = ?", arguments: [id])
        }
        if let files {
            let keys = Set(files.map(\.id))
            let records = try String.fetchAll(db, sql: "SELECT record FROM passage_files WHERE scope = ?", arguments: [scopes[0].id])
            for key in records where !keys.contains(key) {
                try db.execute(sql: "DELETE FROM passage_files WHERE scope = ? AND record = ?", arguments: [scopes[0].id, key])
            }
        }
    }

    func attachmentChats() throws -> Set<String> {
        try repository.database.read { db in
            try Set(String.fetchAll(db, sql: """
                SELECT DISTINCT conversation_id FROM messages WHERE role = 'user' AND attachments_json IS NOT NULL
                """))
        }
    }

    func choices() throws -> [String: String] {
        try repository.database.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT id, embedding FROM passage_scopes")
            return Dictionary(uniqueKeysWithValues: rows.map { ($0["id"] as String, ($0["embedding"] as String?) ?? "") })
        }
    }

    func set(_ scope: PassageScope, enabled: Bool, embedding: String? = nil) throws {
        try repository.database.write { db in
            if !enabled {
                try db.execute(sql: "DELETE FROM passage_scopes WHERE id = ?", arguments: [scope.id])
                return
            }
            try db.execute(sql: """
                INSERT INTO passage_scopes(id, owner, embedding) VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET embedding = excluded.embedding
                """, arguments: [scope.id, scope.owner, embedding])
            try db.execute(sql: """
                UPDATE passage_parts SET embedding = NULL, vector = NULL
                WHERE file IN (SELECT id FROM passage_files WHERE scope = ?) AND embedding IS NOT ?
                """, arguments: [scope.id, embedding])
        }
    }

    func selection(_ chat: String, through: Boundary? = nil, only: String? = nil) throws -> (scopes: [PassageScope], entries: [Entry]) {
        try repository.database.read { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM passage_scopes)") == true,
                  let row = try Row.fetchOne(db, sql: "SELECT project_id, grants_json FROM conversations WHERE id = ?", arguments: [chat])
            else { return ([], []) }
            let projectID: String? = row["project_id"]
            let project: ProjectRecord? = try projectID.flatMap { id in
                guard through == nil || through?.projectID == id else { return nil }
                return try LocalChatRepository.fetchProject(id, db: db)
            }
            var scopes = PassageScope.chat(chat, grants: FolderGrant.decode(row["grants_json"]))
            if let project { scopes += PassageScope.project(project) }
            let entries = try scopes.compactMap { scope -> Entry? in
                guard only == nil || only == scope.id,
                      let choice = try Row.fetchOne(db, sql: "SELECT embedding FROM passage_scopes WHERE id = ?", arguments: [scope.id]) else { return nil }
                let embedding: String? = choice["embedding"]
                if let folder = scope.grant {
                    guard let current = folder.current() else { return nil }
                    return Entry(scope: scope, folder: current, files: nil, embedding: embedding, through: through)
                }
                let directory: URL
                let files: [File]
                if scope.attachments {
                    directory = repository.artifactDirectory
                    let snapshots = try Row.fetchAll(db, sql: """
                        SELECT attachments_json, route_json FROM messages
                        WHERE conversation_id = ? AND role = 'user' AND state = 'complete' AND attachments_json IS NOT NULL
                        AND (? IS NULL OR ordinal <= (SELECT ordinal FROM messages WHERE conversation_id = ? AND id = ?))
                        """, arguments: [chat, through?.messageID.uuidString, chat, through?.messageID.uuidString])
                    files = snapshots.flatMap { snapshot -> [File] in
                        if let route: String = snapshot["route_json"] {
                            guard let note = try? JSONDecoder().decode(MessageRouteNote.self, from: Data(route.utf8)),
                                  note.route != .withheld else { return [] }
                        }
                        let raw: String = snapshot["attachments_json"]
                        let items = try? JSONDecoder().decode([MessageAttachment].self, from: Data(raw.utf8))
                        return (items ?? []).compactMap { item in
                            guard let name = item.fileName else { return nil }
                            return File(key: item.id.uuidString, name: item.name, components: [name])
                        }
                    }
                } else if let project {
                    directory = repository.projectFilesDirectory(project.id)
                    files = project.files.map { File(key: $0.id, name: $0.name, components: [$0.fileName]) }
                } else { return nil }
                guard let folder = try? FolderGrant.make(url: directory) else { return nil }
                return Entry(scope: scope, folder: folder, files: files, embedding: embedding, through: through)
            }
            return (scopes, entries)
        }
    }

    func live(_ entry: Entry, chat: String, file: File? = nil) throws -> Bool {
        try Task.checkCancellation()
        guard let current = try selection(chat, through: entry.through, only: entry.scope.id).entries.first,
              current.folder.identity == entry.folder.identity else { return false }
        return file.map(current.contains) ?? true
    }
}
