import Foundation
import Darwin
import GRDB
import TandemAssistantUI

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
        try DatabaseNameMoveSelftest.run(scratch.appendingPathComponent("database", isDirectory: true))
        try checkFirstAndSecondLaunch(scratch.appendingPathComponent("first", isDirectory: true))
        try checkFailures(scratch.appendingPathComponent("failures", isDirectory: true))
        try checkCrashes(scratch.appendingPathComponent("crashes", isDirectory: true))
        try checkInUse(scratch.appendingPathComponent("busy", isDirectory: true))
        try checkFolderSettings(scratch.appendingPathComponent("settings", isDirectory: true))
        try checkSeparateRuns()
        try checkHotJournal(scratch.appendingPathComponent("journal", isDirectory: true))
        try checkServerFilesUnread()
        try checkFresh(scratch.appendingPathComponent("fresh", isDirectory: true))
        try checkSourceHeld(scratch.appendingPathComponent("source-held", isDirectory: true))
        try checkUnreadable(scratch.appendingPathComponent("unreadable", isDirectory: true))
        try checkLinks(scratch.appendingPathComponent("links", isDirectory: true))
        try checkSettingKeys(scratch.appendingPathComponent("setting-keys", isDirectory: true))
        try checkSavedProfileDeferred()
        try checkExactNames()
        try checkNewerKeyKept(scratch.appendingPathComponent("newer-key", isDirectory: true))
        try checkOtherCopyBeforeRemoval(scratch.appendingPathComponent("other-copy", isDirectory: true))
        try checkNestedLink(scratch.appendingPathComponent("nested-link", isDirectory: true))
        try checkAssistantReopens(scratch.appendingPathComponent("assistant", isDirectory: true))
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
        try write("{\"older\": 1}", old.appendingPathComponent("config.json.bak.2026-11-01"))
        try write("{\"older\": 2}", old.appendingPathComponent("config.json.bak.2026-12-01"))
        try makeDatabase(old.appendingPathComponent(AppLocations.previousDatabaseName), rows: 10)
        try FileManager.default.copyItem(at: old.appendingPathComponent(AppLocations.previousDatabaseName),
                                        to: old.appendingPathComponent(AppLocations.previousDatabaseName + ".bak.2026-12-01"))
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
        try write("{\"kept\": true}", old.appendingPathComponent("config.json.template"))
        try write("export", old.appendingPathComponent(AppLocations.previousDatabaseName + ".export"))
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
        try require(try rows(places.config.appendingPathComponent(AppLocations.previousDatabaseName)) == fixture.rows, "\(label): the database reads in its new place")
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
                    && locations.credentialServices == [KeychainNativeCredentialStore.standardService], "\(label): the app resolves the new places")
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
                    && locations.credentialServices == [KeychainNativeCredentialStore.previousService], "\(label): the app resolves the old places")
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
                try Data(repeating: 7, count: 4096).write(to: fixture.places.configStaging.appendingPathComponent(AppLocations.previousDatabaseName))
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
            DataFolderMove.shouldMove(mode: mode, headless: false, packaged: true, bundlePath: DataFolderMove.installedPath, bundleIdentifier: DataFolderMove.installedBundle,
                                      environment: environment)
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
        func moves(_ mode: LaunchPlan.Mode, headless: Bool = false, packaged: Bool = true, path: String = DataFolderMove.installedPath,
                   identifier: String? = installed) -> Bool {
            DataFolderMove.shouldMove(mode: mode, headless: headless, packaged: packaged, bundlePath: path, bundleIdentifier: identifier, environment: [:])
        }
        let modes = LaunchPlan.namedModes + [LaunchPlan.shotMode, LaunchPlan.documentArtifactMode, LaunchPlan.weatherLiveMode, LaunchPlan.credentialMode,
                                             "--pi-native-selftest", "--pi-checkpoint", "--pi-candidate-mock"]
        for mode in modes {
            try require(!moves(.run(mode)), "\(mode) never moves anything")
        }
        try require(!moves(.refused("--unknown")), "A refused option never moves anything")
        try require(!moves(.app, headless: true), "A headless run never moves anything")
        try require(moves(.app), "The installed app moves its data")
        try require(!moves(.app, packaged: false), "A build that isn't packaged never moves anything, even installed in the Applications folder")
        try require(!moves(.app, path: "/tmp/checkout/apps/tandem-mac/.build/debug", identifier: nil), "A debug build run from a worktree never moves anything")
        for elsewhere in ["/tmp/checkout/apps/tandem-mac/build/Tandem.app", "/tmp/Applications/Tandem.app", "/Applications/Tandem Copy.app"] {
            try require(!moves(.app, path: elsewhere), "A bundle outside the installed place never moves anything: \(elsewhere)")
        }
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
                        && AppLocations.isRealDatabaseFile(real.config.appendingPathComponent(AppLocations.previousDatabaseName))
                        && AppLocations.isRealDatabaseFile(real.previousConfig.appendingPathComponent(AppLocations.previousDatabaseName + "-journal")),
                        "The guards protect both the new and the old places")
        }
    }

    static func makeHotJournal(_ folder: URL) throws {
        let work = folder.appendingPathComponent("hot-work", isDirectory: true)
        let database = work.appendingPathComponent("work.sqlite")
        try makeDatabase(database, rows: hotRows)
        let queue = try DatabaseQueue(path: database.path)
        let target = folder.appendingPathComponent(AppLocations.previousDatabaseName)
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
        let old = fixture.places.previousConfig.appendingPathComponent(AppLocations.previousDatabaseName)
        try require(AppLocations.fileType(old.path + "-journal") == S_IFREG, "The stand-in database has a journal left by an interrupted write")
        let bare = root.appendingPathComponent("without-journal", isDirectory: true)
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: old, to: bare.appendingPathComponent("alone.sqlite"))
        let alone = (try? rows(bare.appendingPathComponent("alone.sqlite"))) ?? -1
        try require(alone != fixture.rows, "Without its journal the interrupted database doesn't read as it was")
        try require(DataFolderMove.run(plan(fixture)) == .moved, "A database with a journal moves")
        try require(try rows(fixture.places.config.appendingPathComponent(AppLocations.previousDatabaseName)) == fixture.rows,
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

    static func checkSourceHeld(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let fixture = try seed(root)
        var configuration = Configuration()
        configuration.allowsUnsafeTransactions = true
        let other = try DatabaseQueue(path: fixture.places.previousConfig.appendingPathComponent(AppLocations.previousDatabaseName).path, configuration: configuration)
        try other.inDatabase { try $0.execute(sql: "BEGIN IMMEDIATE") }
        let outcome = DataFolderMove.run(plan(fixture))
        try other.inDatabase { try $0.execute(sql: "ROLLBACK") }
        try other.close()
        try require(outcome == .inUse, "With another connection holding a write lock on the database nothing moves, not \(outcome)")
        try requireUntouched(fixture, "database write lock held")
        try require(fixture.next.values.isEmpty && fixture.previous.reads.isEmpty, "With the database held no saved key is read or written")
        try require(DataFolderMove.notice(for: outcome) == nil, "A held database shows no line")
        try require(DataFolderMove.run(plan(fixture)) == .moved, "Once the other connection lets go the data moves")
        try requireMoved(fixture, "after the database was let go")
    }

    static func checkUnreadable(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let manager = FileManager.default
        let fixture = try seed(root.appendingPathComponent("with-data", isDirectory: true))
        let old = fixture.places.previousConfig
        try manager.setAttributes([.posixPermissions: 0o300], ofItemAtPath: old.path)
        let outcome = DataFolderMove.run(plan(fixture))
        let resolvedOld = fixture.places.runsFromPrevious
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: old.path)
        try require(outcome == .failed && DataFolderMove.notice(for: outcome) == DataFolderMove.line, "An unreadable old folder is a failure with the plain line")
        try require(resolvedOld, "With the old folder unreadable the app stays on the old places")
        try requireUntouched(fixture, "unreadable old folder")
        try require(AppLocations.fileType(fixture.places.config.path) == nil && AppLocations.fileType(fixture.places.data.path) == nil,
                    "An unreadable old folder publishes nothing new")
        let alone = try seed(root.appendingPathComponent("settings-only", isDirectory: true))
        try manager.removeItem(at: alone.places.previousData)
        try manager.setAttributes([.posixPermissions: 0o300], ofItemAtPath: alone.places.previousConfig.path)
        let lone = DataFolderMove.run(plan(alone))
        let stays = alone.places.runsFromPrevious
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: alone.places.previousConfig.path)
        try require(lone == .failed && stays && !alone.places.completed, "An unreadable old folder never counts as nothing to move")
        try require(try snapshot(alone.places.previousConfig) == alone.oldConfig, "The unreadable old folder is left as it was")
    }

    static func checkLinks(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let manager = FileManager.default
        let fixture = try seed(root.appendingPathComponent("data-link", isDirectory: true))
        let elsewhere = root.appendingPathComponent("other-disk/old-data", isDirectory: true)
        try manager.createDirectory(at: elsewhere.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.moveItem(at: fixture.places.previousData, to: elsewhere)
        try manager.createSymbolicLink(at: fixture.places.previousData, withDestinationURL: elsewhere)
        let outcome = DataFolderMove.run(plan(fixture))
        try require(outcome == .failed && DataFolderMove.notice(for: outcome) == DataFolderMove.line, "A linked old data folder is a failure with the plain line")
        try require(AppLocations.fileType(fixture.places.previousData.path) == S_IFLNK && (try snapshot(elsewhere)) == fixture.data,
                    "The linked data folder and what it points to are left as they were")
        try require(try snapshot(fixture.places.previousConfig) == fixture.oldConfig && fixture.previous.values == fixture.keys,
                    "With a linked data folder nothing else moves either")
        try require(fixture.places.runsFromPrevious && !fixture.places.completed && resolved(fixture.places).dataRoot == fixture.places.previousData,
                    "With a linked data folder the app keeps using it")
        try require(AppLocations.fileType(fixture.places.config.path) == nil && AppLocations.fileType(fixture.places.data.path) == nil,
                    "With a linked data folder nothing new is published")
        let item = try seed(root.appendingPathComponent("item-link", isDirectory: true))
        let tools = item.places.previousConfig.appendingPathComponent("tools.d", isDirectory: true)
        let away = root.appendingPathComponent("tools-elsewhere", isDirectory: true)
        try manager.moveItem(at: tools, to: away)
        try manager.createSymbolicLink(at: tools, withDestinationURL: away)
        let before = try snapshot(item.places.previousConfig)
        try require(DataFolderMove.run(plan(item)) == .failed, "A linked item in the old folder is a failure")
        try require(try snapshot(item.places.previousConfig) == before && (try snapshot(item.places.previousData)) == item.data
                    && item.places.runsFromPrevious, "With a linked item everything stays in the old places")
    }

    static func checkSettingKeys(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let home = root.appendingPathComponent("home", isDirectory: true)
        let support = AppLocations.supportFolder(home: home)
        let both = [KeychainNativeCredentialStore.standardService, KeychainNativeCredentialStore.previousService]
        for (name, folder) in [(AppLocations.settingName, root.appendingPathComponent("elsewhere", isDirectory: true)),
                               (AppLocations.settingName, AppLocations.configFolder(home: home)),
                               (AppLocations.previousSettingName, AppLocations.previousConfigFolder(home: home))] {
            for previous in [false, true] {
                let locations = AppLocations.resolve(environment: [name: folder.path], home: home, applicationSupport: support, headlessRoot: nil, previous: previous)
                try require(locations.configDirectory.path == folder.path, "\(name) opens exactly the folder it names: \(folder.lastPathComponent)")
                try require(locations.credentialServices == both, "Under a folder setting saved keys are read from the Tandem service, then the earlier one")
            }
        }
        let newer = NativeCredentialFixtureStore()
        let older = NativeCredentialFixtureStore()
        older.values = ["profile-a": "key-a"]
        let store = FallbackCredentialStore(primary: newer, fallbacks: [older])
        try require(try store.read(for: "profile-a") == "key-a" && (try store.readForStartup(for: "profile-a")) == "key-a",
                    "A key only in the earlier service is still readable under a setting")
        try store.set("key-b", for: "profile-a")
        try require(newer.values["profile-a"] == "key-b" && (try store.read(for: "profile-a")) == "key-b" && older.values["profile-a"] == "key-a",
                    "A saved key is written to the Tandem service and read from there first")
        try store.set(nil, for: "profile-a")
        try require(newer.values["profile-a"] == nil && older.values["profile-a"] == nil && (try store.read(for: "profile-a")) == nil,
                    "A removed key is gone from both services")
    }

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

    static func checkExactNames() throws {
        let require = NativeTaskFixture.require
        let moved = ["config.json", "config.json.bak.2026-12-01", "config.json.bak.20261019-130724", "vera.sqlite.bak.2026-08-28", "vera.sqlite", "vera.sqlite-journal", "vera.sqlite-wal", "vera.sqlite-shm",
                     "vera.sqlite.bak.2026-12-01", "backups", "tools.d"]
        let kept = ["config.json.template", "config.json.notes", "config.json.bak.", "config.json.bak-2026", "config.json.bak.notes", "config.json.bak.2026-12-01.old",
                    "vera.sqlite.bak.-1", "vera.sqlite.bak.latest", "vera.sqlite.export", "vera.sqlite.bak.",
                    "vera.sqlite-other", DataPlaces.engineLockName, "notes.txt"]
        try require(moved.allSatisfy(DataPlaces.isOwnItem), "The app's own names and dated backups move")
        for name in kept { try require(!DataPlaces.isOwnItem(name), "\(name) stays where it is") }
    }

    static func checkNewerKeyKept(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let moved = try seed(root.appendingPathComponent("moved", isDirectory: true))
        moved.next.values = ["profile-a": "newer-key"]
        try require(DataFolderMove.run(plan(moved)) == .moved, "A move with a newer key already saved completes")
        try require(moved.next.values["profile-a"] == "newer-key", "The newer key saved under the Tandem service is kept")
        try require(moved.previous.values["profile-a"] == "key-a" && moved.previous.values["profile-b"] == nil && moved.next.values["profile-b"] == "key-b",
                    "A key that differs is left in the earlier service, and the rest move")
        let failed = try seed(root.appendingPathComponent("failed", isDirectory: true))
        failed.next.values = ["profile-a": "newer-key"]
        let outcome = DataFolderMove.run(plan(failed) { step in
            guard step == .sized else { return }
            try Data(repeating: 7, count: 4096).write(to: failed.places.configStaging.appendingPathComponent(AppLocations.previousDatabaseName))
        })
        try require(outcome == .failed && failed.next.values == ["profile-a": "newer-key"] && failed.previous.values == failed.keys,
                    "A failed move keeps the newer key and removes nothing it didn't add")
        let crashed = try seed(root.appendingPathComponent("crashed", isDirectory: true))
        crashed.next.values = ["profile-a": "newer-key"]
        try require(DataFolderMove.run(plan(crashed) { if $0 == .credentialsCopied { throw DataFolderMove.Crash() } }) == .interrupted
                    && crashed.next.values["profile-a"] == "newer-key", "A crash after copying keys never replaced the newer key")
        try require(DataFolderMove.run(plan(crashed)) == .moved && crashed.next.values["profile-a"] == "newer-key",
                    "The next launch completes the move and still keeps the newer key")
    }

    static func checkOtherCopyBeforeRemoval(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let fixture = try seed(root.appendingPathComponent("waits", isDirectory: true))
        var running = true
        var first = plan(fixture)
        first.othersRunning = { running }
        try require(DataFolderMove.run(first) == .moved, "With another copy starting during the move, the move still completes")
        try require(try snapshot(fixture.places.previousConfig) == fixture.oldConfig && (try snapshot(fixture.places.previousData)) == fixture.data
                    && fixture.previous.values == fixture.keys, "With another copy running nothing is removed from the old places")
        try require(DataFolderMove.readRecord(fixture.places.marker)?.finished == false, "The removal is left for a later launch")
        try require(DataFolderMove.run(first) == .alreadyMoved && DataFolderMove.readRecord(fixture.places.marker)?.finished == false,
                    "While the other copy still runs the old places stay")
        running = false
        try require(DataFolderMove.run(first) == .alreadyMoved, "Once the other copy quits a later launch finishes")
        try requireMoved(fixture, "after the other copy quit")
        let rekeyed = try seed(root.appendingPathComponent("rekeyed", isDirectory: true))
        var later = plan(rekeyed)
        var holding = true
        later.othersRunning = { holding }
        try require(DataFolderMove.run(later) == .moved, "The move completes while another copy runs")
        rekeyed.previous.values["profile-b"] = "changed-later"
        holding = false
        try require(DataFolderMove.run(later) == .alreadyMoved, "A later launch finishes the removal")
        try require(rekeyed.previous.values["profile-b"] == "changed-later" && rekeyed.next.values["profile-b"] == "key-b",
                    "An old key that changed after it was copied is kept in the earlier service")
        try require(rekeyed.previous.values["profile-a"] == nil && rekeyed.next.values["profile-a"] == "key-a",
                    "An old key that still matches its copy is removed")
        let changed = try seed(root.appendingPathComponent("changed", isDirectory: true))
        var waiting = plan(changed)
        var busy = true
        waiting.othersRunning = { busy }
        try require(DataFolderMove.run(waiting) == .moved, "The move completes while another copy runs")
        let settings = changed.places.previousConfig.appendingPathComponent("config.json")
        try write("{\"written\": \"by the other copy\"}", settings)
        busy = false
        try require(DataFolderMove.run(waiting) == .alreadyMoved && DataFolderMove.readRecord(changed.places.marker)?.finished == true,
                    "A later launch finishes the removal")
        try require((try? String(contentsOf: settings, encoding: .utf8)) == "{\"written\": \"by the other copy\"}",
                    "A file the other copy changed in the old place after the move is left there")
        try require(AppLocations.fileType(changed.places.previousConfig.appendingPathComponent("tools.d").path) == nil
                    && AppLocations.fileType(changed.places.previousData.path) == nil, "Everything left unchanged is removed")
    }

    static func checkNestedLink(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let fixture = try seed(root)
        let tools = fixture.places.previousConfig.appendingPathComponent("tools.d", isDirectory: true)
        try write("{\"name\": \"custom\"}", fixture.places.previousConfig.appendingPathComponent("custom-tools/custom.json"))
        try FileManager.default.createSymbolicLink(atPath: tools.appendingPathComponent("custom.json").path, withDestinationPath: "../custom-tools/custom.json")
        let before = try snapshot(fixture.places.previousConfig)
        let outcome = DataFolderMove.run(plan(fixture))
        try require(outcome == .failed && DataFolderMove.notice(for: outcome) == DataFolderMove.line, "A link inside tools.d is a failure with the plain line")
        try require(try snapshot(fixture.places.previousConfig) == before && (try snapshot(fixture.places.previousData)) == fixture.data
                    && fixture.previous.values == fixture.keys && fixture.places.runsFromPrevious, "With a nested link everything stays in the old places")
        try require(AppLocations.fileType(fixture.places.config.path) == nil && AppLocations.fileType(fixture.places.data.path) == nil,
                    "With a nested link nothing new is published")
    }

    static func checkAssistantReopens(_ root: URL) throws {
        let require = NativeTaskFixture.require
        let manager = FileManager.default
        let support = root.appendingPathComponent("support", isDirectory: true)
        let previousData = support.appendingPathComponent(AppLocations.previousSupportFolderName, isDirectory: true)
        let data = support.appendingPathComponent(NativeAttachmentStore.supportFolderName, isDirectory: true)
        let oldModel = previousData.appendingPathComponent("Assistant/model", isDirectory: true)
        try manager.createDirectory(at: oldModel.appendingPathComponent("runtime/workspaces/first", isDirectory: true), withIntermediateDirectories: true)
        try write("# Saved", oldModel.appendingPathComponent("runtime/workspaces/first/document.md"))
        let oldRoot = URL(fileURLWithPath: AppLocations.canonicalPath(oldModel), isDirectory: true)
        let profile = "fixture-profile"
        let endpoint = URL(string: "http://127.0.0.1:9")!
        let send: @Sendable (URLRequest) async throws -> (Data, Int) = { _ in (Data(), 500) }
        let before = try AssistantWorkspace(dataRoot: previousData.appendingPathComponent("Assistant/ui", isDirectory: true), endpoint: endpoint,
                                            workspaceRoot: oldRoot.appendingPathComponent("runtime/workspaces"),
                                            runtimeIdentity: MovedAssistant.identity(root: oldRoot, profile: profile), send: send)
        let assistant = before.assistantID
        try manager.moveItem(at: previousData, to: data)
        let newModel = data.appendingPathComponent("Assistant/model", isDirectory: true)
        let newRoot = URL(fileURLWithPath: AppLocations.canonicalPath(newModel), isDirectory: true)
        let ui = data.appendingPathComponent("Assistant/ui", isDirectory: true)
        guard let earlier = MovedAssistant.earlierForm(newRoot, data: data, previousData: previousData) else {
            throw NativeTaskFixture.Failure.assertion("The assistant's folder maps back to where it was saved")
        }
        try require(earlier.path == oldRoot.path, "The earlier form of the moved assistant folder is the folder it was saved in")
        let chosen = MovedAssistant.runtimeIdentity(root: newRoot, profile: profile, uiRoot: ui, earlierRoot: earlier)
        try require(chosen == MovedAssistant.identity(root: oldRoot, profile: profile), "The moved assistant keeps the identity it was saved with")
        var refused = false
        do {
            _ = try AssistantWorkspace(dataRoot: ui, endpoint: endpoint, workspaceRoot: newRoot.appendingPathComponent("runtime/workspaces"),
                                       runtimeIdentity: MovedAssistant.identity(root: newRoot, profile: profile), send: send)
        } catch { refused = true }
        try require(refused, "Without the earlier identity the saved state wouldn't reopen")
        let after = try AssistantWorkspace(dataRoot: ui, endpoint: endpoint, workspaceRoot: newRoot.appendingPathComponent("runtime/workspaces"),
                                           runtimeIdentity: chosen, previousWorkspaceRoots: [earlier.appendingPathComponent("runtime/workspaces")], send: send)
        try require(after.assistantID == assistant, "State saved under the earlier support folder reopens under the Tandem one")
        let fresh = MovedAssistant.runtimeIdentity(root: newRoot, profile: profile, uiRoot: root.appendingPathComponent("none", isDirectory: true), earlierRoot: earlier)
        try require(fresh == MovedAssistant.identity(root: newRoot, profile: profile), "An assistant with no earlier state uses its own folder's identity")
        try require(MovedAssistant.earlierForm(root.appendingPathComponent("elsewhere"), data: data, previousData: previousData) == nil,
                    "A folder outside the moved data has no earlier form")
    }
}
