import Foundation
import Darwin
import GRDB

@MainActor
enum DatabaseNameMove {
    enum Step: String, CaseIterable {
        case claimed, checkpointed, copied, verified, backups, archived
    }

    private struct Failure: Error {}

    static func run(in folder: URL, after: (Step) throws -> Void = { _ in }) -> DataFolderMove.Outcome {
        let manager = FileManager.default
        let source = folder.appendingPathComponent(AppLocations.previousDatabaseName)
        let destination = folder.appendingPathComponent(AppLocations.databaseName)
        guard AppLocations.fileType(destination.path) == nil else { return .alreadyMoved }
        guard AppLocations.fileType(source.path) != nil else { return .fresh }
        guard AppLocations.fileType(source.path) == S_IFREG else { return .failed }
        let oldLock = URL(fileURLWithPath: source.path + NativeTaskEngineLock.suffix)
        let newLock = URL(fileURLWithPath: destination.path + NativeTaskEngineLock.suffix)
        guard let release = DataFolderMove.claim(locks: [(oldLock, true), (newLock, true)]) else { return .inUse }
        defer { release() }
        var linked: [(URL, URL)] = []
        func retain(_ item: URL, as target: URL) throws {
            guard AppLocations.fileType(item.path) == S_IFREG else { throw Failure() }
            if AppLocations.fileType(target.path) == nil {
                try manager.linkItem(at: item, to: target)
            } else {
                guard AppLocations.fileType(target.path) == S_IFREG, AppLocations.sameNode(item.path, target.path) else { throw Failure() }
            }
            linked.append((item, target))
        }
        do {
            try after(.claimed)
            guard AppLocations.databaseSiblingSuffixes.allSatisfy({ AppLocations.fileType(destination.path + $0) == nil }),
                  AppLocations.databaseSiblingSuffixes.allSatisfy({ [nil, S_IFREG].contains(AppLocations.fileType(source.path + $0)) }) else { throw Failure() }
            let staging = folder.appendingPathComponent(".database-" + UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: staging) }
            let staged = staging.appendingPathComponent(AppLocations.databaseName)
            let reader = try DatabaseQueue(path: source.path)
            defer { try? reader.close() }
            try reader.inDatabase { db in
                try db.execute(sql: "PRAGMA locking_mode = EXCLUSIVE")
                guard try Int.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)") == 0 else { throw Failure() }
                try db.execute(sql: "BEGIN EXCLUSIVE; COMMIT")
            }
            try after(.checkpointed)
            let copy = try DatabaseQueue(path: staged.path)
            defer { try? copy.close() }
            try reader.backup(to: copy)
            try after(.copied)
            guard try counts(reader) == counts(copy) else { throw Failure() }
            try copy.close()
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
            try after(.verified)
            let prefix = AppLocations.previousDatabaseName + ".bak."
            for item in try manager.contentsOfDirectory(atPath: folder.path) where item.hasPrefix(prefix) && DataPlaces.isOwnItem(item) {
                let name = AppLocations.databaseName + item.dropFirst(AppLocations.previousDatabaseName.count)
                try retain(folder.appendingPathComponent(item), as: folder.appendingPathComponent(name))
            }
            try after(.backups)
            let archive = source.appendingPathExtension("moved")
            try retain(source, as: archive)
            try after(.archived)
            guard AppLocations.databaseSiblingSuffixes.allSatisfy({ AppLocations.fileType(destination.path + $0) == nil }),
                  renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 else { throw Failure() }
            try? reader.close()
            for (original, retained) in linked where AppLocations.sameNode(original.path, retained.path) {
                try? manager.removeItem(at: original)
            }
            try? manager.removeItem(at: oldLock)
            return .moved
        } catch {
            for (original, retained) in linked.reversed() where AppLocations.sameNode(original.path, retained.path) {
                try? manager.removeItem(at: retained)
            }
            return .failed
        }
    }

    private static func counts(_ queue: DatabaseQueue) throws -> [String: Int] {
        try queue.read { db in
            guard try String.fetchAll(db, sql: "PRAGMA integrity_check") == ["ok"] else { throw Failure() }
            let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
            var counts: [String: Int] = [:]
            for table in tables {
                counts[table] = try Int.fetchOne(db, sql: "SELECT count(*) FROM " + table.quotedDatabaseIdentifier)
            }
            return counts
        }
    }
}
