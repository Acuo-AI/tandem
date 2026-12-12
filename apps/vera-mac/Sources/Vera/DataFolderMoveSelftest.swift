import Foundation
import Darwin
import GRDB

@MainActor
enum DataFolderMoveSelftest {
    static let hotRows = 300
    static let serverFolder = "engine"
    static let serverNames = ["vera-coder.sh", "vera-dream.sh", "dream.env", "ha-token", "sandbox-token", "scheduler.db", "veins.json"]

    struct Failed: Error {}

    final class MisreadingStore: NativeCredentialStore, @unchecked Sendable {
        let base: NativeCredentialFixtureStore
        init(_ base: NativeCredentialFixtureStore) { self.base = base }
        func read(for profileID: String) throws -> String? { try base.read(for: profileID).map { $0 + "-changed" } }
        func set(_ value: String?, for profileID: String) throws { try base.set(value, for: profileID) }
        func addIfAbsent(_ value: String, for profileID: String) throws { try base.addIfAbsent(value, for: profileID) }
    }

    struct Fixture {
        let places: DataPlaces
        let previous: NativeCredentialFixtureStore
        let next: NativeCredentialFixtureStore
        let oldConfig: [String: String]
        let ownConfig: [String: String]
        let leftBehind: [String: String]
        let server: [String: String]
        let data: [String: String]
        let keys: [String: String]
        let rows: Int
    }

    static func run() throws {
        guard let runRoot = AppLocations.headlessRoot else { throw NativeTaskFixture.Failure.assertion("This check runs inside a headless run") }
        let scratch = runRoot.appendingPathComponent("data-folder-move-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try checkFirstAndSecondLaunch(scratch.appendingPathComponent("first", isDirectory: true))
        try checkFailures(scratch.appendingPathComponent("failures", isDirectory: true))
        try checkCrashes(scratch.appendingPathComponent("crashes", isDirectory: true))
        try checkInUse(scratch.appendingPathComponent("busy", isDirectory: true))
        try checkFolderSettings(scratch.appendingPathComponent("settings", isDirectory: true))
        try checkSeparateRuns()
        try checkHotJournal(scratch.appendingPathComponent("journal", isDirectory: true))
        try checkServerFilesUnread()
        try checkFresh(scratch.appendingPathComponent("fresh", isDirectory: true))
    }

    static func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    static func makeDatabase(_ url: URL, rows: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in
            try db.execute(sql: "CREATE TABLE notes(id INTEGER PRIMARY KEY, body TEXT NOT NULL)")
            for index in 1...rows { try db.execute(sql: "INSERT INTO notes(body) VALUES (?)", arguments: ["note \(index) " + String(repeating: "y", count: 1000)]) }
        }
        try queue.close()
    }

    static func rows(_ url: URL) throws -> Int {
        let queue = try DatabaseQueue(path: url.path)
        let count = try queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM notes WHERE body LIKE 'note %'") } ?? -1
        try queue.close()
        return count
    }

    static func snapshot(_ root: URL, skipping: Set<String> = []) throws -> [String: String] {
        var result: [String: String] = [:]
        let manager = FileManager.default
        func walk(_ url: URL, _ relative: String) throws {
            switch AppLocations.fileType(url.path) {
            case S_IFDIR:
                if !relative.isEmpty { result[relative] = "folder" }
                for name in try manager.contentsOfDirectory(atPath: url.path) where !skipping.contains(name) {
                    try walk(url.appendingPathComponent(name), relative.isEmpty ? name : relative + "/" + name)
                }
            case S_IFREG:
                result[relative] = try Data(contentsOf: url).base64EncodedString()
            case S_IFLNK:
                result[relative] = "link:" + (try manager.destinationOfSymbolicLink(atPath: url.path))
            case nil:
                break
            default:
                result[relative] = "other"
            }
        }
        try walk(root, "")
        return result
    }

    static func top(_ path: String) -> String { String(path.split(separator: "/").first ?? "") }

    static func seed(_ root: URL, journal: Bool = false) throws -> Fixture {
        let home = root.appendingPathComponent("home", isDirectory: true)
        let places = DataPlaces(home: home, applicationSupport: AppLocations.supportFolder(home: home))
        let old = places.previousConfig
        let config: [String: Any] = ["native_chat": ["profiles": [["id": "profile-a"], ["id": "profile-b"], ["id": "profile-unsaved"]]]]
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]).write(to: old.appendingPathComponent("config.json"))
        try write("{\"older\": 1}", old.appendingPathComponent("config.json.bak-2026-11-01"))
        try write("{\"older\": 2}", old.appendingPathComponent("config.json.bak-2026-12-01"))
        try makeDatabase(old.appendingPathComponent(AppLocations.databaseName), rows: 10)
        try FileManager.default.copyItem(at: old.appendingPathComponent(AppLocations.databaseName),
                                        to: old.appendingPathComponent(AppLocations.databaseName + ".bak-2026-12-01"))
        try write("", places.engineLock)
        try makeDatabase(old.appendingPathComponent("backups/snapshot-1.sqlite"), rows: 3)
        try write("{\"name\": \"one\"}", old.appendingPathComponent("tools.d/one.json"))
        try write("#!/bin/sh\necho coder\n", old.appendingPathComponent("vera-coder.sh"))
        try write("#!/bin/sh\necho dream\n", old.appendingPathComponent("vera-dream.sh"))
        try write("A=1\n", old.appendingPathComponent("dream.env"))
        try write("token-ha", old.appendingPathComponent("ha-token"))
        try write("token-sandbox", old.appendingPathComponent("sandbox-token"))
        try write("scheduler", old.appendingPathComponent("data/scheduler.db"))
        try write("{}", old.appendingPathComponent("data/veins.json"))
        try write("binary", old.appendingPathComponent(serverFolder).appendingPathComponent("vera-api"))
        try FileManager.default.createDirectory(at: old.appendingPathComponent("scripts", isDirectory: true), withIntermediateDirectories: true)
        let data = places.previousData
        try write("png", data.appendingPathComponent("attachments/picture.png"))
        try write("notes", data.appendingPathComponent("projects/garden/notes.md"))
        try write("[]", data.appendingPathComponent("artifacts.json"))
        try write("{}", data.appendingPathComponent("reports/memory-gate.json"))
        try write("", data.appendingPathComponent("Assistant/broker.lock"))
        try write("{\"m\": 1}", data.appendingPathComponent("Assistant/model/state.json"))
        try FileManager.default.createSymbolicLink(at: data.appendingPathComponent("projects/garden/latest.md"), withDestinationURL: URL(fileURLWithPath: "notes.md"))
        if journal { try makeHotJournal(old) }
        let previous = NativeCredentialFixtureStore()
        let keys = ["profile-a": "key-a", "profile-b": "key-b", ConfigStore.visionBridgeCredentialID: "vision",
                    ConfigStore.memoryCredentialID: "memory", NativeMCPTokenKeeper.holders: "[\"garden\"]",
                    NativeMCPTokenKeeper.account("garden"): "{\"endpoint\":\"x\",\"token\":\"t\"}",
                    NativeMCPAddressBook.holders: "[\"garden\"]", NativeMCPAddressBook.account("garden"): "https://garden.example/mcp"]
        previous.values = keys
        let whole = try snapshot(old)
        let own = whole.filter { DataPlaces.isOwnItem(top($0.key)) }
        let left = whole.filter { !DataPlaces.isOwnItem(top($0.key)) }
        let server = left.filter { top($0.key) != DataPlaces.engineLockName }
        return Fixture(places: places, previous: previous, next: NativeCredentialFixtureStore(), oldConfig: whole, ownConfig: own,
                       leftBehind: left, server: server, data: try snapshot(data), keys: keys, rows: journal ? hotRows : 10)
    }

    static func plan(_ fixture: Fixture, credentials: (any NativeCredentialStore)? = nil, others: [pid_t] = [],
                     after: @escaping (DataFolderMove.Step) throws -> Void = { _ in }) -> DataFolderMove.Plan {
        let places = fixture.places
        var plan = DataFolderMove.Plan(places: places, previousCredentials: fixture.previous, credentials: credentials ?? fixture.next,
                                       claim: { DataFolderMove.claim(places, otherCopies: others) })
        plan.after = after
        return plan
    }

    static func resolved(_ places: DataPlaces) -> AppLocations {
        AppLocations.resolve(environment: [:], home: places.home, applicationSupport: places.applicationSupport, headlessRoot: nil,
                             previous: places.runsFromPrevious)
    }

    static func requireMoved(_ fixture: Fixture, _ label: String) throws {
        let require = NativeTaskFixture.require
        let places = fixture.places
        let skipped: Set<String> = [DataPlaces.markerName, DataPlaces.stampName]
        try require(try snapshot(places.config, skipping: skipped) == fixture.ownConfig, "\(label): the app's own files are in the new folder, identical")
        try require(try snapshot(places.data, skipping: skipped) == fixture.data, "\(label): the data folder is in its new place, identical")
        try require(try rows(places.config.appendingPathComponent(AppLocations.databaseName)) == fixture.rows, "\(label): the database reads in its new place")
        try require(try snapshot(places.previousConfig) == fixture.leftBehind, "\(label): only the app's own files left the old folder")
        try require(try snapshot(places.previousConfig).filter { top($0.key) != DataPlaces.engineLockName } == fixture.server,
                    "\(label): the server's files are still there, untouched")
        try require(AppLocations.fileType(places.previousData.path) == nil, "\(label): the old data folder is gone")
        try require(fixture.keys.allSatisfy { fixture.next.values[$0.key] == $0.value }, "\(label): every saved key reads under the new service")
        try require(fixture.keys.keys.allSatisfy { fixture.previous.values[$0] == nil }, "\(label): the old saved keys are removed")
        try require(places.completed && !places.runsFromPrevious, "\(label): the move is complete and the new places are used")
        try require(DataFolderMove.readRecord(places.marker)?.finished == true, "\(label): the move records that it finished")
        for leftover in [places.configStaging, places.dataStaging, places.config.appendingPathComponent(DataPlaces.stampName),
                         places.data.appendingPathComponent(DataPlaces.stampName)] {
            try require(AppLocations.fileType(leftover.path) == nil, "\(label): nothing from staging is left: \(leftover.lastPathComponent)")
        }
        let locations = resolved(places)
        try require(locations.configFile == places.config.appendingPathComponent("config.json") && locations.dataRoot == places.data
                    && locations.credentialService == KeychainNativeCredentialStore.standardService, "\(label): the app resolves the new places")
    }

    static func requireUntouched(_ fixture: Fixture, _ label: String) throws {
        let require = NativeTaskFixture.require
        let places = fixture.places
        try require(try snapshot(places.previousConfig) == fixture.oldConfig, "\(label): the old folder is complete")
        try require(try snapshot(places.previousData) == fixture.data, "\(label): the old data folder is complete")
        try require(fixture.previous.values == fixture.keys, "\(label): the old saved keys are all there")
        try require(AppLocations.fileType(places.configStaging.path) == nil && AppLocations.fileType(places.dataStaging.path) == nil,
                    "\(label): staging is cleared")
        try require(places.runsFromPrevious && !places.completed, "\(label): the app runs from the old places")
        let locations = resolved(places)
        try require(locations.configFile == places.previousConfig.appendingPathComponent("config.json") && locations.dataRoot == places.previousData
                    && locations.credentialService == KeychainNativeCredentialStore.previousService, "\(label): the app resolves the old places")
    }

    static func checkFirstAndSecondLaunch(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let fixture = try seed(root)
        try require(DataFolderMove.run(plan(fixture)) == .moved, "A first launch with data in both old places moves it")
        try requireMoved(fixture, "first launch")
        let before = try snapshot(root)
        let reads = fixture.previous.reads.count
        try require(DataFolderMove.run(plan(fixture)) == .alreadyMoved, "A second launch finds the completed move")
        try require(try snapshot(root) == before && fixture.previous.reads.count == reads, "A second launch changes nothing and reads no old saved key")
        try write("{\"stray\": true}", fixture.places.previousConfig.appendingPathComponent("config.json"))
        try require(DataFolderMove.run(plan(fixture)) == .alreadyMoved, "A stray settings file in the old folder doesn't start another move")
        try require(resolved(fixture.places).configFile == fixture.places.config.appendingPathComponent("config.json"),
                    "With the move complete the app reads only the new places")
    }

    static func checkFailures(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let failing = NativeCredentialFixtureStore()
        failing.failWrites = true
        let cases: [(String, (Fixture) -> DataFolderMove.Plan, [String])] = [
            ("copy", { fixture in plan(fixture) { step in if step == .copied { throw Failed() } } }, []),
            ("size check", { fixture in plan(fixture) { step in
                guard step == .copied else { return }
                let staged = fixture.places.dataStaging.appendingPathComponent("attachments/picture.png")
                try Data("png, but longer".utf8).write(to: staged)
            } }, []),
            ("database check", { fixture in plan(fixture) { step in
                guard step == .sized else { return }
                try Data(repeating: 7, count: 4096).write(to: fixture.places.configStaging.appendingPathComponent(AppLocations.databaseName))
            } }, []),
            ("saved key copy", { fixture in plan(fixture, credentials: failing) }, []),
            ("saved key read back", { fixture in plan(fixture, credentials: MisreadingStore(fixture.next)) }, []),
            ("putting the data folder in place", { fixture in plan(fixture) { step in
                guard step == .credentialsRead else { return }
                try write("someone else's", fixture.places.data.appendingPathComponent("other.txt"))
            } }, ["data"]),
            ("putting the settings folder in place", { fixture in plan(fixture) { step in
                guard step == .dataPlaced else { return }
                try write("someone else's", fixture.places.config)
            } }, ["config"]),
        ]
        for (index, (label, make, sabotaged)) in cases.enumerated() {
            let fixture = try seed(root.appendingPathComponent("case-\(index)", isDirectory: true))
            let outcome = DataFolderMove.run(make(fixture))
            try require(outcome == .failed, "A failure at \(label) is reported as a failure, not \(outcome)")
            try requireUntouched(fixture, label)
            try require(fixture.next.values.isEmpty, "\(label): no saved key is left under the new service")
            if !sabotaged.contains("data") {
                try require(AppLocations.fileType(fixture.places.data.path) == nil, "\(label): the new data folder isn't left half made")
            }
            if !sabotaged.contains("config") {
                try require(AppLocations.fileType(fixture.places.config.path) == nil, "\(label): the new settings folder isn't left half made")
            }
            try require(DataFolderMove.notice(for: outcome) == DataFolderMove.line, "\(label): the plain line is set")
        }
        try require(DataFolderMove.notice(for: .moved) == nil && DataFolderMove.notice(for: .inUse) == nil && DataFolderMove.notice(for: .alreadyMoved) == nil,
                    "Only a failure sets the plain line")
        try require(DataFolderMove.line == "Your data couldn't be moved to its new folder yet. Tandem is using it where it was and will try again next time it opens.",
                    "The plain line reads as agreed")
    }

    static func checkCrashes(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let completing: Set<DataFolderMove.Step> = [.configPlaced, .filesRemoved, .credentialsRemoved]
        for step in DataFolderMove.Step.allCases {
            let fixture = try seed(root.appendingPathComponent(step.rawValue, isDirectory: true))
            let crashed = DataFolderMove.run(plan(fixture) { if $0 == step { throw DataFolderMove.Crash() } })
            try require(crashed == .interrupted, "A crash after \(step.rawValue) stops the move where it was")
            if completing.contains(step) {
                try require(fixture.places.completed && !fixture.places.runsFromPrevious, "After a crash past \(step.rawValue) the completed move is used")
                try require(DataFolderMove.run(plan(fixture)) == .alreadyMoved, "The next launch after \(step.rawValue) finishes the move")
            } else {
                try require(fixture.places.runsFromPrevious && !fixture.places.completed,
                            "After a crash at \(step.rawValue) the app runs from the old places and never uses staging")
                try require(try snapshot(fixture.places.previousConfig) == fixture.oldConfig && (try snapshot(fixture.places.previousData)) == fixture.data
                             && fixture.previous.values == fixture.keys, "A crash at \(step.rawValue) leaves the old places untouched")
                try require(DataFolderMove.run(plan(fixture)) == .moved, "The next launch after a crash at \(step.rawValue) completes the move")
            }
            try requireMoved(fixture, "after a crash at \(step.rawValue)")
        }
    }

    static func checkInUse(_ root: URL) throws {
        let require = NativeTaskFixture.require
        for (index, lock) in ["database", "assistant"].enumerated() {
            let fixture = try seed(root.appendingPathComponent("lock-\(index)", isDirectory: true))
            let path = lock == "database" ? fixture.places.engineLock : fixture.places.brokerLock
            let handle = open(path.path, O_RDWR | O_CLOEXEC)
            try require(handle >= 0 && flock(handle, LOCK_EX | LOCK_NB) == 0, "The stand-in \(lock) lock is held")
            let outcome = DataFolderMove.run(plan(fixture))
            close(handle)
            try require(outcome == .inUse, "With the \(lock) lock held nothing moves")
            try requireUntouched(fixture, "\(lock) lock held")
            try require(fixture.next.values.isEmpty && fixture.previous.reads.isEmpty, "With the \(lock) lock held no saved key is read or written")
        }
        let fixture = try seed(root.appendingPathComponent("second-copy", isDirectory: true))
        try require(DataFolderMove.run(plan(fixture, others: [99_999])) == .inUse, "With a second copy running nothing moves")
        try requireUntouched(fixture, "second copy running")
        try require(DataFolderMove.run(plan(fixture)) == .moved, "Once nothing holds the data it moves")
        try requireMoved(fixture, "after the other copy quit")
    }

    static func checkFolderSettings(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let newer = root.appendingPathComponent("newer", isDirectory: true)
        let older = root.appendingPathComponent("older", isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let support = AppLocations.supportFolder(home: home)
        func settled(_ environment: [String: String]) -> AppLocations {
            AppLocations.resolve(environment: environment, home: home, applicationSupport: support, headlessRoot: nil)
        }
        let bundled: (LaunchPlan.Mode, [String: String]) -> Bool = { mode, environment in
            DataFolderMove.shouldMove(mode: mode, headless: false, bundled: true, bundleIdentifier: DataFolderMove.installedBundle, environment: environment)
        }
        try require(bundled(.app, [:]), "The installed app with no folder setting moves its data")
        try require(!bundled(.app, [AppLocations.settingName: newer.path]) && !bundled(.app, [AppLocations.previousSettingName: older.path]),
                    "With either folder setting nothing moves")
        try require(bundled(.app, [AppLocations.settingName: "  ", AppLocations.previousSettingName: ""]), "A blank folder setting counts as unset")
        try require(settled([AppLocations.settingName: newer.path, AppLocations.previousSettingName: older.path]).configDirectory.path == newer.path,
                    "The new folder setting wins over the old one")
        try require(settled([AppLocations.previousSettingName: older.path]).configDirectory.path == older.path, "The old folder setting still works")
        try require(settled([AppLocations.settingName: " ", AppLocations.previousSettingName: older.path]).configDirectory.path == older.path,
                    "A blank new setting falls back to the old one")
        try require(settled([AppLocations.settingName: newer.path]).dataRoot.path == newer.appendingPathComponent("data").path,
                    "With a folder setting the app keeps its data in that folder")
        let fixture = try seed(root.appendingPathComponent("held", isDirectory: true))
        try require(fixture.places.runsFromPrevious, "Data in the old places is found without a setting")
        try requireUntouched(fixture, "a folder setting run")
    }

    static func checkSeparateRuns() throws {
        let require = NativeTaskFixture.require
        let installed = DataFolderMove.installedBundle
        func moves(_ mode: LaunchPlan.Mode, headless: Bool = false, bundled: Bool = true, identifier: String? = installed) -> Bool {
            DataFolderMove.shouldMove(mode: mode, headless: headless, bundled: bundled, bundleIdentifier: identifier, environment: [:])
        }
        let modes = LaunchPlan.namedModes + [LaunchPlan.shotMode, LaunchPlan.documentArtifactMode, LaunchPlan.weatherLiveMode, LaunchPlan.credentialMode,
                                             "--pi-native-selftest", "--pi-checkpoint", "--pi-candidate-mock"]
        for mode in modes {
            try require(!moves(.run(mode)), "\(mode) never moves anything")
        }
        try require(!moves(.refused("--unknown")), "A refused option never moves anything")
        try require(!moves(.app, headless: true), "A headless run never moves anything")
        try require(!moves(.app, bundled: false, identifier: nil), "A debug build run from a worktree never moves anything")
        try require(!moves(.app, identifier: DataFolderMove.previousBundle) && !moves(.app, identifier: nil), "Only the installed app moves its data")
        try require(AppLocations.isHeadless, "The selftest is a headless run")
        let before = DataFolderMove.notice
        DataFolderMove.launch(.app)
        DataFolderMove.launch(LaunchPlan.current)
        try require(DataFolderMove.notice == before, "Asking this selftest to move does nothing")
        if let home = AppLocations.accountHome {
            let real = DataPlaces(home: home, applicationSupport: AppLocations.supportFolder(home: home))
            let current = AppLocations.current
            let reached = ([current.configDirectory, current.database, current.configFile] + current.dataLocations).filter { location in
                [real.config, real.previousConfig, real.data, real.previousData, real.configStaging, real.dataStaging].contains { place in
                    location.standardizedFileURL.path == place.standardizedFileURL.path || location.standardizedFileURL.path.hasPrefix(place.standardizedFileURL.path + "/")
                }
            }
            try require(reached.isEmpty, "This run never resolves the real places")
            try require(AppLocations.touchesRealFiles(real.config.appendingPathComponent("config.json"))
                        && AppLocations.touchesRealFiles(real.previousConfig.appendingPathComponent("config.json"))
                        && AppLocations.isInsideRealDataFolder(real.data.appendingPathComponent("attachments"))
                        && AppLocations.isInsideRealDataFolder(real.previousData.appendingPathComponent("attachments"))
                        && AppLocations.isRealDatabaseFile(real.config.appendingPathComponent(AppLocations.databaseName))
                        && AppLocations.isRealDatabaseFile(real.previousConfig.appendingPathComponent(AppLocations.databaseName + "-journal")),
                        "The guards protect both the new and the old places")
        }
    }

    static func makeHotJournal(_ folder: URL) throws {
        let work = folder.appendingPathComponent("hot-work", isDirectory: true)
        let database = work.appendingPathComponent("work.sqlite")
        try makeDatabase(database, rows: hotRows)
        let queue = try DatabaseQueue(path: database.path)
        let target = folder.appendingPathComponent(AppLocations.databaseName)
        try? FileManager.default.removeItem(at: target)
        try queue.inDatabase { db in
            try db.execute(sql: "PRAGMA cache_size = 10")
            try db.execute(sql: "PRAGMA cache_spill = 10")
            try db.execute(sql: "BEGIN IMMEDIATE")
            try db.execute(sql: "UPDATE notes SET body = 'changed ' || body")
            try FileManager.default.copyItem(at: database, to: target)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: database.path + "-journal"), to: URL(fileURLWithPath: target.path + "-journal"))
            try db.execute(sql: "ROLLBACK")
        }
        try queue.close()
        try FileManager.default.removeItem(at: work)
    }

    static func checkHotJournal(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let fixture = try seed(root.appendingPathComponent("moved", isDirectory: true), journal: true)
        let old = fixture.places.previousConfig.appendingPathComponent(AppLocations.databaseName)
        try require(AppLocations.fileType(old.path + "-journal") == S_IFREG, "The stand-in database has a journal left by an interrupted write")
        let bare = root.appendingPathComponent("without-journal", isDirectory: true)
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: old, to: bare.appendingPathComponent("alone.sqlite"))
        let alone = (try? rows(bare.appendingPathComponent("alone.sqlite"))) ?? -1
        try require(alone != fixture.rows, "Without its journal the interrupted database doesn't read as it was")
        try require(DataFolderMove.run(plan(fixture)) == .moved, "A database with a journal moves")
        try require(try rows(fixture.places.config.appendingPathComponent(AppLocations.databaseName)) == fixture.rows,
                    "The journal moved with the database, so it reads as it was before the interrupted write")
        try require(AppLocations.fileType(old.path) == nil && AppLocations.fileType(old.path + "-journal") == nil, "The old database and its journal are removed")
    }

    static func checkServerFilesUnread() throws {
        let require = NativeTaskFixture.require
        for name in serverNames + ["data", serverFolder, "scripts", DataPlaces.engineLockName] {
            try require(!DataPlaces.isOwnItem(name), "\(name) is never moved")
        }
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let own = URL(fileURLWithPath: #filePath).lastPathComponent
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".swift") && $0 != own }
        try require(names.count > 100, "The app's source is there to search")
        for name in names {
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            for server in serverNames {
                try require(!text.contains(server), "\(name) never names the old server's \(server)")
            }
        }
    }

    static func checkFresh(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let places = DataPlaces(home: home, applicationSupport: AppLocations.supportFolder(home: home))
        let fixture = Fixture(places: places, previous: NativeCredentialFixtureStore(), next: NativeCredentialFixtureStore(), oldConfig: [:], ownConfig: [:],
                              leftBehind: [:], server: [:], data: [:], keys: [:], rows: 0)
        try require(!places.runsFromPrevious, "A new install uses the new places")
        try require(DataFolderMove.run(plan(fixture)) == .fresh && places.completed, "A new install marks the new places as its own")
        try require(fixture.previous.reads.isEmpty && fixture.next.values.isEmpty, "A new install touches no saved key")
    }
}
