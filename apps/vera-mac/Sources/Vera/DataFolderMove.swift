import Foundation
import AppKit
import Darwin
import GRDB

struct DataPlaces: Equatable, Sendable {
    let home: URL
    let applicationSupport: URL

    static let markerName = ".move-complete"
    static let stampName = ".move-staging"
    static let stagingSuffix = "-moving"
    static let engineLockName = AppLocations.databaseName + NativeTaskEngineLock.suffix
    static let folderItems: Set<String> = ["backups", "tools.d"]
    static let filePrefixes = ["config.json", AppLocations.databaseName]

    var previousConfig: URL { AppLocations.previousConfigFolder(home: home) }
    var config: URL { AppLocations.configFolder(home: home) }
    var previousData: URL { applicationSupport.appendingPathComponent(AppLocations.previousSupportFolderName, isDirectory: true) }
    var data: URL { applicationSupport.appendingPathComponent(NativeAttachmentStore.supportFolderName, isDirectory: true) }
    var configStaging: URL { home.appendingPathComponent(AppLocations.configFolderName + Self.stagingSuffix, isDirectory: true) }
    var dataStaging: URL { applicationSupport.appendingPathComponent(NativeAttachmentStore.supportFolderName + Self.stagingSuffix, isDirectory: true) }
    var marker: URL { config.appendingPathComponent(Self.markerName) }
    var engineLock: URL { previousConfig.appendingPathComponent(Self.engineLockName) }
    var brokerLock: URL { previousData.appendingPathComponent("Assistant", isDirectory: true).appendingPathComponent("broker.lock") }

    var completed: Bool { AppLocations.fileType(marker.path) == S_IFREG }
    var holdsPreviousData: Bool { AppLocations.fileType(previousData.path) == S_IFDIR }

    var holdsPrevious: Bool {
        if AppLocations.fileType(previousData.path) != nil { return true }
        guard let items = try? Self.ownItems(in: previousConfig) else { return true }
        return !items.isEmpty
    }

    func previousItems() throws -> [String] { try Self.ownItems(in: previousConfig) }
    var runsFromPrevious: Bool { !completed && holdsPrevious }
    var currentConfig: URL { runsFromPrevious ? previousConfig : config }

    static func ownItems(in folder: URL) throws -> [String] {
        guard AppLocations.fileType(folder.path) != nil else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter(isOwnItem).sorted()
    }

    static func isOwnItem(_ name: String) -> Bool {
        if name == engineLockName { return false }
        return folderItems.contains(name) || filePrefixes.contains { name.hasPrefix($0) }
    }
}

struct FallbackCredentialStore: NativeCredentialStore {
    let primary: any NativeCredentialStore
    let fallbacks: [any NativeCredentialStore]

    func read(for profileID: String) throws -> String? {
        if let value = try primary.read(for: profileID) { return value }
        for store in fallbacks {
            if let value = try store.read(for: profileID) { return value }
        }
        return nil
    }

    @MainActor func readForStartup(for profileID: String) throws -> String? {
        if let value = try primary.readForStartup(for: profileID) { return value }
        for store in fallbacks {
            if let value = try store.readForStartup(for: profileID) { return value }
        }
        return nil
    }

    func set(_ value: String?, for profileID: String) throws {
        try primary.set(value, for: profileID)
        guard value?.isEmpty ?? true else { return }
        for store in fallbacks { try store.set(nil, for: profileID) }
    }

    func addIfAbsent(_ value: String, for profileID: String) throws {
        try primary.addIfAbsent(value, for: profileID)
    }
}

@MainActor
enum DataFolderMove {
    static let line = "Your data couldn't be moved to its new folder yet. Tandem is using it where it was and will try again next time it opens."
    static let installedBundle = "app.tandem.mac"
    static let installedPath = "/Applications/Tandem.app"
    static let previousBundle = "app.vera.mac"
    nonisolated(unsafe) static var notice: String?

    enum Step: String, CaseIterable, Sendable {
        case claimed, copied, sized, databaseChecked, credentialsCopied, credentialsRead, dataPlaced, configPlaced, filesRemoved, credentialsRemoved
    }

    enum Outcome: Equatable, Sendable {
        case fresh, alreadyMoved, moved, inUse, failed, interrupted
    }

    struct Crash: Error {}

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    struct Record: Codable, Equatable {
        var items: [String]
        var data: Bool
        var accounts: [String]
        var finished: Bool
    }

    struct Plan {
        let places: DataPlaces
        let previousCredentials: any NativeCredentialStore
        let credentials: any NativeCredentialStore
        let claim: () -> (() -> Void)?
        var checkDatabase: (URL) throws -> Void = DataFolderMove.checkDatabase
        var after: (Step) throws -> Void = { _ in }
    }

    static func shouldMove(mode: LaunchPlan.Mode, headless: Bool, bundlePath: String, bundleIdentifier: String?, environment: [String: String]) -> Bool {
        let installed = bundlePath == installedPath && bundleIdentifier == installedBundle
        return mode == .app && !headless && installed && AppLocations.settingValue(environment) == nil
    }

    static func launch(_ mode: LaunchPlan.Mode) {
        let bundle = Bundle.main
        guard shouldMove(mode: mode, headless: AppLocations.isHeadless, bundlePath: bundle.bundleURL.standardizedFileURL.path,
                         bundleIdentifier: bundle.bundleIdentifier, environment: ProcessInfo.processInfo.environment) else { return }
        let places = AppLocations.standardPlaces
        let plan = Plan(places: places,
                        previousCredentials: AppLocations.credentialStore(service: KeychainNativeCredentialStore.previousService),
                        credentials: AppLocations.credentialStore(service: KeychainNativeCredentialStore.standardService),
                        claim: { claim(places, otherCopies: otherCopies()) })
        notice = notice(for: run(plan))
    }

    static func notice(for outcome: Outcome) -> String? { outcome == .failed ? line : nil }

    static func otherCopies() -> [pid_t] {
        [installedBundle, previousBundle]
            .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .map(\.processIdentifier)
            .filter { $0 != getpid() }
    }

    static func claim(_ places: DataPlaces, otherCopies: [pid_t]) -> (() -> Void)? {
        guard otherCopies.isEmpty else { return nil }
        var held: [Int32] = []
        func release() {
            for handle in held {
                flock(handle, LOCK_UN)
                close(handle)
            }
        }
        for (lock, creates) in [(places.engineLock, true), (places.brokerLock, false)] {
            let parentExists = AppLocations.fileType(lock.deletingLastPathComponent().path) == S_IFDIR
            if !parentExists { continue }
            let handle = open(lock.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW | (creates ? O_CREAT : 0), 0o600)
            if handle < 0 {
                if errno == ENOENT && !creates { continue }
                release()
                return nil
            }
            guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
                close(handle)
                release()
                return nil
            }
            held.append(handle)
        }
        return release
    }

    static func run(_ plan: Plan) -> Outcome {
        let places = plan.places
        if places.completed {
            guard let record = readRecord(places.marker), !record.finished else { return .alreadyMoved }
            guard let release = plan.claim() else { return .alreadyMoved }
            defer { release() }
            guard let source = try? lockSource(places), source.held else { return .alreadyMoved }
            defer { source.release() }
            do { try finish(plan, record: record) } catch { return .interrupted }
            return .alreadyMoved
        }
        guard places.holdsPrevious else { return fresh(places) }
        guard let release = plan.claim() else { return .inUse }
        defer { release() }
        let source: SourceLock
        do {
            try refuseLinks([places.previousConfig, places.previousData])
            source = try lockSource(places)
        } catch {
            return .failed
        }
        defer { source.release() }
        guard source.held else { return .inUse }
        var written: [String] = []
        let record: Record
        do {
            try plan.after(.claimed)
            try clearLeftovers(places)
            let items = try places.previousItems()
            try refuseLinks(items.map { places.previousConfig.appendingPathComponent($0) })
            let movesData = places.holdsPreviousData
            try stage(places, items: items, movesData: movesData)
            try plan.after(.copied)
            for item in items {
                try sameTree(places.previousConfig.appendingPathComponent(item), places.configStaging.appendingPathComponent(item))
            }
            if movesData { try sameTree(places.previousData, places.dataStaging) }
            try plan.after(.sized)
            if items.contains(AppLocations.databaseName) {
                try plan.checkDatabase(places.configStaging.appendingPathComponent(AppLocations.databaseName))
            }
            try plan.after(.databaseChecked)
            let copied = try copyCredentials(plan, written: &written)
            try plan.after(.credentialsCopied)
            for (account, value) in copied {
                guard try plan.credentials.read(for: account) == value else { throw Failure(description: "A saved key didn't read back") }
            }
            try plan.after(.credentialsRead)
            record = Record(items: items, data: movesData, accounts: copied.map(\.0), finished: false)
            try writeRecord(record, to: places.configStaging.appendingPathComponent(DataPlaces.markerName))
            if movesData { try FileManager.default.moveItem(at: places.dataStaging, to: places.data) }
            try plan.after(.dataPlaced)
            try FileManager.default.moveItem(at: places.configStaging, to: places.config)
        } catch is Crash {
            return .interrupted
        } catch {
            undo(plan, written: written)
            return .failed
        }
        do {
            try plan.after(.configPlaced)
            try finish(plan, record: record)
        } catch {
            return .interrupted
        }
        return .moved
    }

    final class SourceLock {
        let queue: DatabaseQueue?
        let held: Bool

        init(queue: DatabaseQueue?, held: Bool) {
            self.queue = queue
            self.held = held
        }

        func release() {
            guard let queue else { return }
            try? queue.inDatabase { db in
                if db.isInsideTransaction { try db.execute(sql: "ROLLBACK") }
            }
            try? queue.close()
        }
    }

    static func refuseLinks(_ urls: [URL]) throws {
        for url in urls where AppLocations.fileType(url.path) == S_IFLNK {
            throw Failure(description: "A folder or file to move is a link: \(url.lastPathComponent)")
        }
    }

    static func lockSource(_ places: DataPlaces) throws -> SourceLock {
        let database = places.previousConfig.appendingPathComponent(AppLocations.databaseName)
        switch AppLocations.fileType(database.path) {
        case nil:
            return SourceLock(queue: nil, held: true)
        case S_IFREG:
            break
        default:
            throw Failure(description: "The database isn't a plain file")
        }
        var configuration = Configuration()
        configuration.allowsUnsafeTransactions = true
        do {
            let queue = try DatabaseQueue(path: database.path, configuration: configuration)
            do {
                try queue.inDatabase { try $0.execute(sql: "BEGIN EXCLUSIVE") }
            } catch let error as DatabaseError where [.SQLITE_BUSY, .SQLITE_LOCKED].contains(error.resultCode) {
                try? queue.close()
                return SourceLock(queue: nil, held: false)
            }
            return SourceLock(queue: queue, held: true)
        } catch let error as DatabaseError where [.SQLITE_BUSY, .SQLITE_LOCKED].contains(error.resultCode) {
            return SourceLock(queue: nil, held: false)
        }
    }

    static func fresh(_ places: DataPlaces) -> Outcome {
        let manager = FileManager.default
        do {
            if AppLocations.fileType(places.config.path) == nil {
                try manager.createDirectory(at: places.config, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            try writeRecord(Record(items: [], data: false, accounts: [], finished: true), to: places.marker)
        } catch {}
        return .fresh
    }

    static func clearLeftovers(_ places: DataPlaces) throws {
        let manager = FileManager.default
        for staging in [places.configStaging, places.dataStaging] where AppLocations.fileType(staging.path) != nil {
            try manager.removeItem(at: staging)
        }
        for place in [places.config, places.data] where AppLocations.fileType(place.path) != nil {
            let stamped = AppLocations.fileType(place.appendingPathComponent(DataPlaces.stampName).path) == S_IFREG
            let empty = AppLocations.fileType(place.path) == S_IFDIR && ((try? manager.contentsOfDirectory(atPath: place.path)) ?? ["?"]).isEmpty
            guard stamped || empty else { throw Failure(description: "The new folder already holds other files") }
            try manager.removeItem(at: place)
        }
    }

    static func stage(_ places: DataPlaces, items: [String], movesData: Bool) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: places.configStaging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data().write(to: places.configStaging.appendingPathComponent(DataPlaces.stampName))
        for item in items {
            let from = places.previousConfig.appendingPathComponent(item)
            let to = places.configStaging.appendingPathComponent(item)
            if item == AppLocations.databaseName {
                guard clonefile(from.path, to.path, 0) == 0 else { throw Failure(description: "The database couldn't be copied") }
            } else {
                try manager.copyItem(at: from, to: to)
            }
        }
        if movesData {
            try manager.createDirectory(at: places.applicationSupport, withIntermediateDirectories: true)
            try manager.copyItem(at: places.previousData, to: places.dataStaging)
            try Data().write(to: places.dataStaging.appendingPathComponent(DataPlaces.stampName))
        }
    }

    static func sameTree(_ source: URL, _ copy: URL) throws {
        let kind = AppLocations.fileType(source.path)
        guard kind == AppLocations.fileType(copy.path) else { throw Failure(description: "A copied item is missing: \(copy.lastPathComponent)") }
        let manager = FileManager.default
        switch kind {
        case S_IFDIR:
            for name in try manager.contentsOfDirectory(atPath: source.path) {
                try sameTree(source.appendingPathComponent(name), copy.appendingPathComponent(name))
            }
        case S_IFREG:
            var left = stat()
            var right = stat()
            guard lstat(source.path, &left) == 0, lstat(copy.path, &right) == 0, left.st_size == right.st_size else {
                throw Failure(description: "A copied file has a different size: \(copy.lastPathComponent)")
            }
        case S_IFLNK:
            guard try manager.destinationOfSymbolicLink(atPath: source.path) == manager.destinationOfSymbolicLink(atPath: copy.path) else {
                throw Failure(description: "A copied link points elsewhere: \(copy.lastPathComponent)")
            }
        default:
            break
        }
    }

    nonisolated static func checkDatabase(_ url: URL) throws {
        let queue = try DatabaseQueue(path: url.path)
        let tables = try queue.inDatabase { db -> Int? in
            guard try String.fetchOne(db, sql: "PRAGMA quick_check") == "ok" else { throw Failure(description: "The copied database didn't pass its check") }
            return try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master")
        }
        try queue.close()
        guard tables != nil else { throw Failure(description: "The copied database couldn't be read") }
    }

    static func accounts(_ places: DataPlaces, store: any NativeCredentialStore) throws -> [String] {
        var names: [String] = []
        let file = places.previousConfig.appendingPathComponent("config.json")
        if let bytes = try? Data(contentsOf: file),
           let raw = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
           let settings = raw["native_chat"] as? [String: Any],
           let profiles = settings["profiles"] as? [[String: Any]] {
            names += profiles.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
        }
        names += [ConfigStore.visionBridgeCredentialID, ConfigStore.memoryCredentialID]
        let holders: [(String, (String) -> String)] = [(NativeMCPTokenKeeper.holders, NativeMCPTokenKeeper.account),
                                                       (NativeMCPAddressBook.holders, NativeMCPAddressBook.account)]
        for (holder, account) in holders {
            guard let value = try store.read(for: holder) else { continue }
            names.append(holder)
            names += try JSONDecoder().decode(Set<String>.self, from: Data(value.utf8)).sorted().map(account)
        }
        var seen: Set<String> = []
        return names.filter { seen.insert($0).inserted }
    }

    static func copyCredentials(_ plan: Plan, written: inout [String]) throws -> [(String, String)] {
        var copied: [(String, String)] = []
        for account in try accounts(plan.places, store: plan.previousCredentials) {
            guard let value = try plan.previousCredentials.read(for: account) else { continue }
            let existed = (try? plan.credentials.read(for: account)) != nil
            try plan.credentials.set(value, for: account)
            if !existed { written.append(account) }
            copied.append((account, value))
        }
        return copied
    }

    static func undo(_ plan: Plan, written: [String]) {
        let places = plan.places
        let manager = FileManager.default
        for staging in [places.configStaging, places.dataStaging] where AppLocations.fileType(staging.path) != nil {
            try? manager.removeItem(at: staging)
        }
        if !places.completed, AppLocations.fileType(places.data.appendingPathComponent(DataPlaces.stampName).path) == S_IFREG {
            try? manager.removeItem(at: places.data)
        }
        for account in written { try? plan.credentials.set(nil, for: account) }
    }

    static func finish(_ plan: Plan, record: Record) throws {
        let places = plan.places
        let manager = FileManager.default
        var complete = true
        for item in record.items {
            let old = places.previousConfig.appendingPathComponent(item)
            guard AppLocations.fileType(old.path) != nil else { continue }
            if (try? manager.removeItem(at: old)) == nil { complete = false }
        }
        if record.data, AppLocations.fileType(places.previousData.path) != nil {
            if (try? manager.removeItem(at: places.previousData)) == nil { complete = false }
        }
        try plan.after(.filesRemoved)
        for account in record.accounts {
            guard let kept = try? plan.credentials.read(for: account), kept != nil else {
                complete = false
                continue
            }
            if (try? plan.previousCredentials.set(nil, for: account)) == nil { complete = false }
        }
        try plan.after(.credentialsRemoved)
        for place in [places.config, places.data] {
            let stamp = place.appendingPathComponent(DataPlaces.stampName)
            if AppLocations.fileType(stamp.path) != nil { try? manager.removeItem(at: stamp) }
        }
        guard complete else { return }
        var done = record
        done.finished = true
        try? writeRecord(done, to: places.marker)
    }

    static func readRecord(_ url: URL) -> Record? {
        guard let bytes = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: bytes)
    }

    static func writeRecord(_ record: Record, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(record).write(to: url, options: .atomic)
    }
}
