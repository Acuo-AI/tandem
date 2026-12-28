import Foundation
import Darwin

@MainActor
enum NativeMCPAddressBookSelftest {
    typealias Disk = NativeMCPLaunchSelftest.Disk
    static let id = "2f7c9a10-6b4e-4d83-a5f1-90c3e7d2b468"
    static let secret = "private_zc7Qp2Lm9Xa4Rt8"
    static let address = "http://house.local:9583/" + secret
    static let token = "synthetic-address-token"

    static func row(_ address: String = address, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "name": "House", "url": address, "scopes": IntegrationsText.scopeKeys, "timeout_seconds": 5.0].merging(extra) { $1 }
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NativeToolError.failed(message) }
    }

    static func saved(_ disk: Disk) -> [String: Any] { (disk.contents["native_mcp_servers"] as? [[String: Any]])?.first ?? [:] }

    static func open(_ disk: Disk, _ keys: NativeCredentialFixtureStore, moves: Bool = true, answer: NativeJSONValue? = nil,
                     tools: [NativeMCPDiscoveredTool]? = nil) async throws -> (NativeMCPManager, ConfigStore) {
        let connection = NativeMCPChangesConnection(tools ?? [NativeMCPChangesSelftest.tool("look", readOnly: true)])
        if let answer { await connection.respond(answer) }
        let book = NativeMCPAddressBook(store: keys)
        let rows = book.resolved(disk.contents["native_mcp_servers"] as? [[String: Any]] ?? [])
        let (servers, failure) = NativeMCPServerConfiguration.load(["native_mcp_servers": rows])
        try check(failure == nil, "The service loads: \(failure ?? "")")
        let manager = NativeMCPManager(servers: servers, authenticatedFactory: { _, _ in connection }, tokens: keys, reconnectDelays: [.milliseconds(5), .milliseconds(20)])
        let config = ConfigStore(credentialStore: keys, readConfiguration: { disk.contents }, nativeMCP: manager, cleansRetiredKeys: moves, writeConfiguration: {
            if disk.broken { throw NativeMCPTransportError.network }
            disk.contents = $0
        })
        return (manager, config)
    }

    static func run() async throws {
        try await moves()
        try await commits()
        try await locked()
        try await missing()
        try await handEdits()
        try await echoes()
        print("NATIVE MCP ADDRESS BOOK SELFTEST OK")
    }

    static func folderCleanup() throws {
        try competingFolders()
        let keys = NativeCredentialFixtureStore()
        let legacy = NativeMCPKeychainApprovalSelftest.installed().1.items
        keys.values = legacy
        let other = Disk(["appearance": "dark"])
        let alternate = ConfigStore(credentialStore: keys, readConfiguration: { other.contents },
                                    cleansRetiredKeys: true, writeConfiguration: { other.contents = $0 })
        try check(keys.values == legacy, "Opening settings with no services keeps the other folder's address and token")
        let second = UUID().uuidString.lowercased()
        try alternate.addNativeMCPServer(row("https://example.org/service", ["id": second]))
        try check(legacy.allSatisfy { keys.values[$0.key] == $0.value || $0.key == NativeMCPAddressBook.holders },
                  "Adding a service leaves earlier connections in place")
        try alternate.removeNativeMCPServer(id: second)
        try check(keys.values == legacy, "Removing a new service leaves earlier connections intact")

        func start(_ disk: Disk, _ folder: String) -> ConfigStore {
            ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                        cleansRetiredKeys: true, serviceFolder: folder, writeConfiguration: { value in
                            if disk.broken { throw NativeMCPTransportError.network }
                            disk.contents = value
                        })
        }

        keys.values = [:]
        let first = Disk(["native_mcp_servers": [row()]])
        let another = Disk(["native_mcp_servers": [[String: Any]]()])
        _ = start(first, "first")
        let addressKey = NativeMCPAddressBook.account(id)
        try check(keys.values[addressKey] == address, "The first folder saves its address")
        let initial = keys.values
        let stale = row("http://house.local:9583/private_old5Copy")
        let failed = Disk(["native_mcp_servers": [stale]])
        failed.broken = true
        _ = start(failed, "second")
        try check(keys.values == initial, "A failed startup migration keeps the original address and its owners")
        keys.denied = [addressKey]
        let retry = start(failed, "second")
        keys.denied = []
        retry["appearance"] = "dark"
        do { try retry.save(); throw NativeToolError.failed("The broken file accepted a write") }
        catch NativeMCPTransportError.network {}
        try check(keys.values == initial && saved(failed)["url"] as? String == stale["url"] as? String,
                  "An unrelated save that fails after unlock cannot replace a shared address")
        try check(start(first, "first").nativeMCPServerRows.first?["url"] as? String == address, "The original folder still opens its own endpoint")
        failed.broken = false
        try retry.save()
        try check(saved(failed)["address_saved"] as? Bool == true && keys.values[addressKey] == stale["url"] as? String,
                  "A subsequent successful save can still migrate a hand edit")
        keys.values = initial
        let empty = start(another, "second")
        try check(keys.values == initial, "An empty service list cannot remove another folder's address")
        try empty.addNativeMCPServer(row("https://example.org/service", ["id": second]))
        let both = keys.values
        let reopened = start(first, "first")
        try check(reopened.nativeMCP.servers.first?.configuration.endpoint.absoluteString == address && keys.values == both,
                  "Reopening the original folder resolves its own service and keeps the second")
        let copy = Disk(first.contents)
        keys.denied = [addressKey]
        let locked = start(copy, "locked")
        keys.denied = []
        try check(keys.values == both, "A locked address stays put")
        try check(locked.unlockNativeMCP(id), "The copied folder can open the address after unlock")
        let existing = Disk(["native_mcp_servers": [row()]])
        _ = start(existing, "existing")
        try check(saved(existing)["address_saved"] as? Bool == true, "Another full address is stored once")
        let shared = keys.values
        let invalid = Disk(["native_mcp_servers": [["id": id, "url": "https://example.org/changed"]]])
        let invalidConfig = start(invalid, "second")
        invalidConfig["appearance"] = "dark"
        try invalidConfig.save()
        try check(invalid.contents["appearance"] as? String == "dark" && saved(invalid)["url"] as? String == "https://example.org/changed", "Saving appearance leaves invalid service rows alone")
        try check(shared == keys.values, "Invalid settings keep both saved addresses")
        first.contents = ["appearance": "dark"]
        _ = start(first, "first")
        let owners = try JSONDecoder().decode(Set<String>.self, from: Data((keys.values[NativeMCPAddressBook.holders] ?? "").utf8))
        try check(keys.values[addressKey] == address && owners.contains("locked:" + id) && owners.contains("existing:" + id), "Both the unlocked copy and the migrated copy own the address")
        copy.contents = ["native_mcp_servers": [[String: Any]]()]
        _ = start(copy, "locked")
        try check(keys.values[addressKey] == address, "The migrated copy still uses the address")
        _ = start(copy, "existing")
        try check(keys.values[addressKey] == nil && keys.values[NativeMCPAddressBook.account(second)] != nil, "Hand removal in the last folder clears only its own address")
        another.broken = true
        do { try empty.removeNativeMCPServer(id: second); throw NativeMCPTransportError.network }
        catch is NativeToolError {}
        try check(keys.values[NativeMCPAddressBook.account(second)] != nil, "A failed configuration save cannot release an address")
        another.broken = false
        try empty.removeNativeMCPServer(id: second)
        try check(keys.values.isEmpty, "Removing the last service clears the remaining address and list")

        let config = try NativeMCPServerConfiguration(id: id, name: "House", endpoint: URL(string: address)!, readTools: ["lookup"], authentication: .bearer)
        let bearerKey = NativeMCPTokenKeeper.account(id)
        let owner = NativeMCPTokenKeeper(store: keys, folder: "first")
        keys.refused = [addressKey, bearerKey]
        _ = start(Disk(["native_mcp_servers": [row()]]), "first")
        do { try owner.save(token, server: config); throw NativeMCPTransportError.network }
        catch NativeCredentialError.write {}
        try check(keys.values.isEmpty, "A refused save cannot assign ownership of a token or address")
        keys.refused = []
        try owner.save(token, server: config)
        let credential = keys.values
        _ = start(another, "second")
        try check(keys.values == credential, "The second folder cannot remove a saved token")
        let otherKeeper = NativeMCPTokenKeeper(store: keys, folder: "second")
        let moved = try NativeMCPServerConfiguration(id: id, name: "House", endpoint: URL(string: "https://example.org/service")!, readTools: ["lookup"], authentication: .bearer)
        otherKeeper.load([moved], prunes: true)
        try check(otherKeeper.read(moved) == nil && keys.values == credential, "A different endpoint can neither use nor discard the original token")
        otherKeeper.load([config], prunes: true)
        try check(otherKeeper.read(config) == token, "The same service can still use its saved token")
        try failedRemoval(keys, config)
        _ = start(first, "first")
        try check(keys.values[bearerKey] != nil, "Another folder still needs the token")
        _ = start(copy, "second")
        try check(keys.values.isEmpty, "Removing the last matching service cleans up its own token")

        keys.values = legacy
        try failedRemoval(keys, config)
        _ = start(copy, "second")
        try check(keys.values == legacy, "A failed removal cannot convert earlier connections into this folder's records")
    }

    private final class CompetingStore: NativeCredentialStore {
        let keys = NativeCredentialFixtureStore()
        let file: URL
        var contended = Set<String>()
        var overlapped = false

        init(file: URL) { self.file = file }

        func attempt(_ id: String) {
            guard id.hasPrefix("connected-service") else { return }
            let descriptor = Darwin.open(file.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
            guard descriptor >= 0 else { overlapped = true; return }
            defer { close(descriptor) }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 || errno != EWOULDBLOCK { overlapped = true }
            else { contended.insert(id) }
        }

        func read(for id: String) throws -> String? {
            let result = try keys.read(for: id)
            attempt(id)
            return result
        }

        func set(_ value: String?, for id: String) throws {
            attempt(id)
            try keys.set(value, for: id)
        }

        func addIfAbsent(_ value: String, for id: String) throws {
            attempt(id)
            try keys.addIfAbsent(value, for: id)
        }
    }

    private static func competingFolders() throws {
        let store = CompetingStore(file: AppLocations.serviceLockFile)
        let first = Disk(["native_mcp_servers": [row(address, ["authentication": "bearer"])]])
        func start(_ disk: Disk, _ name: String) -> ConfigStore {
            ConfigStore(credentialStore: store, readConfiguration: { disk.contents }, cleansRetiredKeys: true,
                        serviceFolder: name, writeConfiguration: {
                            store.attempt("connected-service-settings")
                            disk.contents = $0
                        })
        }
        let owner = start(first, "first")
        let server = owner.nativeMCP.servers[0].configuration
        let keeper = NativeMCPTokenKeeper(store: store, folder: "first")
        try keeper.save(token, server: server)
        let copy = Disk(first.contents)
        let other = UUID().uuidString.lowercased()
        try owner.addNativeMCPServer(row("https://example.org/extra", ["id": other]))
        _ = start(copy, "second")
        first.contents = ["appearance": "dark"]
        _ = start(first, "first")
        let kept = store.keys.values
        try check(kept[NativeMCPAddressBook.account(id)] == address && kept[NativeMCPTokenKeeper.account(id)] != nil &&
                  kept[NativeMCPAddressBook.account(other)] == nil, "An unrelated save cannot lose the copy's registration")
        copy.contents = first.contents
        _ = start(copy, "second")
        try check(store.keys.values.isEmpty, "Only the last owner can clean up shared entries")
        try check(!store.overlapped && store.contended.isSuperset(of: [NativeMCPAddressBook.holders, NativeMCPTokenKeeper.holders,
                  NativeMCPAddressBook.account(id), NativeMCPTokenKeeper.account(id), "connected-service-settings"]),
                  "A second writer cannot enter between a list read, the credential update and the settings write")
    }

    static func failedRemoval(_ keys: NativeCredentialFixtureStore, _ server: NativeMCPServerConfiguration) throws {
        let before = keys.values
        let service = NativeMCPSavedTokenSelftest.Service()
        let manager = NativeMCPManager(servers: [server], authenticatedFactory: { try service.make($0, $1) }, tokens: keys, serviceFolder: "second")
        let broken = ConfigStore(credentialStore: keys, readConfiguration: { ["native_mcp_servers": [row(address, ["authentication": "bearer"])]] },
                                 nativeMCP: manager, cleansRetiredKeys: false, serviceFolder: "second",
                                 writeConfiguration: { _ in throw NativeMCPTransportError.network })
        do { try broken.removeNativeMCPServer(id: id); throw NativeMCPTransportError.network }
        catch is NativeToolError {}
        try check(keys.values == before && manager.hasSavedToken(id), "Failed removal restores the saved token and its earlier owners")
    }

    static func moves() async throws {
        let disk = Disk(["native_mcp_servers": [row(address, ["authentication": "bearer"])], "other": "kept"]), keys = NativeCredentialFixtureStore()
        let (manager, config) = try await open(disk, keys)
        try check(saved(disk)["url"] as? String == "http://house.local" && saved(disk)["address_saved"] as? Bool == true && disk.contents["other"] as? String == "kept", "An installed service's address moves to the keychain")
        try check(keys.values[NativeMCPAddressBook.account(id)] == address, "The keychain holds the whole address")
        await manager.connect(id, token: token)
        let tool = manager.servers[0].configuration.toolID("look")
        try config.save()
        try check(!String(describing: disk.contents).contains(secret) && !String(describing: disk.contents).contains(token), "No save writes the address or token")
        let (again, _) = try await open(disk, keys)
        try check(again.servers[0].configuration.endpoint.absoluteString == address && again.servers[0].configuration.toolID("look") == tool, "A relaunch keeps the address and the tools' identities")
        try await NativeMCPSavedTokenSelftest.wait("A relaunch reconnects") { again.servers[0].connected }

        let plain = Disk(["native_mcp_servers": [row("https://house.example/")]])
        _ = try await open(plain, NativeCredentialFixtureStore())
        try check(saved(plain)["url"] as? String == "https://house.example/" && saved(plain)["address_saved"] == nil, "An address with nothing after the host stays as it is")
        let signIn = Disk(["native_mcp_servers": [IntegrationsShotFixture.signedInRow]])
        _ = try await open(signIn, NativeCredentialFixtureStore())
        try check(saved(signIn)["url"] as? String == "https://reference.example/mcp", "An account sign-in's address stays with its sign-in details")
        let refused = Disk(["native_mcp_servers": [row()]]), stuck = NativeCredentialFixtureStore()
        stuck.failWrites = true
        let (kept, keptConfig) = try await open(refused, stuck)
        stuck.failWrites = false
        try keptConfig.save()
        try check(saved(refused)["url"] as? String == "http://house.local", "The next save moves it")
        refused.contents["native_mcp_servers"] = [row()]
        try check(saved(refused)["url"] as? String == address && kept.servers[0].configuration.endpoint.absoluteString == address, "An address the keychain won't take isn't lost")
        let second = UUID().uuidString.lowercased()
        let several = Disk(["native_mcp_servers": [row(), row("http://house.local:9583/private_other5Row7Addr", ["id": second])]]), partial = NativeCredentialFixtureStore()
        partial.denied = [NativeMCPAddressBook.account(id)]
        let (mixed, mixedConfig) = try await open(several, partial)
        let written = several.contents["native_mcp_servers"] as? [[String: Any]] ?? []
        try check(written[0]["url"] as? String == address && written[1]["url"] as? String == "http://house.local", "One address the keychain won't take doesn't hold back the rest")
        try check(mixed.unmovedAddresses == [id] && mixed.servers.count == 2, "The one left says so")
        mixedConfig["appearance"] = "dark"
        try mixedConfig.save()
        try check(several.contents["appearance"] as? String == "dark", "Other settings still save")
        partial.denied = []
        let (after, _) = try await open(several, partial)
        try check(after.unmovedAddresses.isEmpty && !String(describing: several.contents).contains("private_"), "It's moved at the next launch")
        let unwritten = Disk(["native_mcp_servers": [row()]])
        unwritten.broken = true
        let (still, _) = try await open(unwritten, NativeCredentialFixtureStore())
        try check(saved(unwritten)["url"] as? String == address && still.servers[0].configuration.endpoint.absoluteString == address, "A file that can't be rewritten still works")
    }

    static func commits() async throws {
        let disk = Disk([:]), keys = NativeCredentialFixtureStore()
        let (manager, config) = try await open(disk, keys)
        try config.addNativeMCPServer(row())
        try check(saved(disk)["url"] as? String == "http://house.local" && manager.servers[0].configuration.endpoint.absoluteString == address, "A new service's address never reaches the file")
        await manager.connect(id)
        try check(saved(disk)["stays_connected"] as? Bool == true, "Connecting is still remembered")
        let moved = "http://house.local:9583/private_second9Qw3Er7Ty"
        disk.broken = true
        do { try config.updateNativeMCPServer(row(moved)); throw NativeMCPTransportError.network } catch is NativeToolError {}
        try check(keys.values[NativeMCPAddressBook.account(id)] == address && manager.servers[0].configuration.endpoint.absoluteString == address, "A change that can't be written keeps the old address")
        disk.broken = false
        keys.failWrites = true
        do { try config.updateNativeMCPServer(row(moved)); throw NativeMCPTransportError.network } catch is NativeToolError {}
        try check(!String(describing: disk.contents).contains("second9Qw3Er7Ty") && saved(disk)["url"] as? String == "http://house.local", "A change the keychain won't take writes nothing")
        keys.failWrites = false
        keys.refusesAfter = 1
        keys.refused = [NativeMCPAddressBook.account(id)]
        disk.broken = true
        do { try config.updateNativeMCPServer(row(moved)); throw NativeMCPTransportError.network } catch is NativeToolError {}
        disk.broken = false
        let onDisk = String(describing: saved(disk))
        do { try config.save(); throw NativeMCPTransportError.network } catch is NativeToolError {}
        try check(String(describing: saved(disk)) == onDisk && !String(describing: disk.contents).contains(secret), "When an undo and the keychain both fail, the file is left as it was")
        keys.refused = []
        try config.save()
        try check(!String(describing: disk.contents).contains(secret), "Once the keychain answers, saving works again")
        try config.updateNativeMCPServer(row(moved))
        try check(keys.values[NativeMCPAddressBook.account(id)] == moved && !String(describing: disk.contents).contains("second9Qw3Er7Ty"), "A new address replaces the old one")
        try config.removeNativeMCPServer(id: id)
        try check(keys.values.isEmpty && disk.contents["native_mcp_servers"] == nil, "Remove deletes the address")
        await config.settleNativeMCP()
    }

    static func locked() async throws {
        let disk = Disk(["native_mcp_servers": [row(address, ["authentication": "bearer"])]]), keys = NativeCredentialFixtureStore()
        let (first, firstConfig) = try await open(disk, keys)
        await first.connect(id, token: token)
        let before = keys.values
        keys.denied = [NativeMCPAddressBook.account(id)]
        let (manager, config) = try await open(disk, keys)
        try check(manager.servers.count == 1 && manager.servers[0].configuration.name == "House" && manager.servers[0].status == NativeMCPManager.lockedAddress, "A locked keychain says what to do")
        await manager.connect(id)
        try check(!manager.servers[0].connected && keys.values == before, "Nothing is lost while it's locked")
        let replaced = await manager.replaceToken(id, with: "synthetic-other-token")
        try check(replaced == NativeMCPManager.lockedAddress && keys.values == before && !manager.servers[0].connected, "A token is never sent to the bare host")
        let lease = try NativeMCPAuthorization(serverID: id, endpoint: manager.servers[0].configuration.endpoint, token: "synthetic-other-token")
        await manager.authority.connect(id, authorization: lease)
        try check(lease.revoked && !manager.servers[0].connected, "Nothing connects to a service whose address is locked")
        let changed = IntegrationsManageSheet.row(config.nativeMCPServerRows[0], id: id, name: "Home", endpoint: config.nativeMCPServerRows[0]["url"] as? String ?? "", reads: "", acts: "",
                                                  scopes: ["focused"], seconds: 5, authentication: .bearer)
        try config.updateNativeMCPServer(changed)
        try check(saved(disk)["name"] as? String == "Home" && saved(disk)["address_saved"] as? Bool == true && keys.values == before, "A rename while locked keeps the address and token")
        keys.denied = []
        try await NativeMCPSavedTokenSelftest.wait("It comes back once the keychain reads") { manager.servers[0].connected }
        try check(manager.servers[0].configuration.endpoint.absoluteString == address && keys.values[NativeMCPTokenKeeper.account(id)] == before[NativeMCPTokenKeeper.account(id)], "With its address and token")
        try config.save()
        try check(!String(describing: disk.contents).contains(secret), "Still nothing in the file")
        withExtendedLifetime((firstConfig, config)) {}
    }

    static func missing() async throws {
        let disk = Disk(["native_mcp_servers": [row("http://house.local", ["address_saved": true])]]), keys = NativeCredentialFixtureStore()
        let (manager, config) = try await open(disk, keys)
        await manager.connect(id)
        try check(!manager.servers[0].connected && manager.servers[0].status == NativeMCPManager.lockedAddress, "An address that's gone says so")
        var fresh = config.nativeMCPServerRows[0]
        fresh.removeValue(forKey: NativeMCPAddressBook.marker)
        fresh["url"] = address
        let held = "http://house.local:9583/private_held6Old5Addr"
        keys.values[NativeMCPAddressBook.account(id)] = held
        disk.broken = true
        do { try config.updateNativeMCPServer(fresh); throw NativeMCPTransportError.network } catch is NativeToolError {}
        try check(keys.values[NativeMCPAddressBook.account(id)] == held, "A failed change never deletes an address it hadn't read")
        disk.broken = false
        keys.values[NativeMCPAddressBook.account(id)] = nil
        try config.updateNativeMCPServer(fresh)
        await manager.connect(id)
        try check(manager.servers[0].connected && saved(disk)["address_saved"] as? Bool == true, "Entering it again under Manage works")
    }

    static func handEdits() async throws {
        let disk = Disk(["native_mcp_servers": [row()]]), keys = NativeCredentialFixtureStore()
        _ = try await open(disk, keys)
        disk.contents["native_mcp_servers"] = [row("http://other.local:80/private_hand7Edit4ed2", ["address_saved": true])]
        let (edited, _) = try await open(disk, keys)
        try check(edited.servers[0].configuration.endpoint.absoluteString.contains("hand7Edit4ed2") && saved(disk)["url"] as? String == "http://other.local", "A whole address typed into the file wins and moves")
        disk.contents["native_mcp_servers"] = [row("http://third.local", ["address_saved": true])]
        let (elsewhere, _) = try await open(disk, keys)
        try check(elsewhere.servers[0].configuration.endpoint.absoluteString == "http://third.local", "A saved address never follows a service to another host")
        disk.contents["native_mcp_servers"] = [row("https://house.example/mcp", ["id": UUID().uuidString])]
        _ = try await open(disk, keys)
        try check(keys.values.keys.contains { $0.hasPrefix("connected-service-address.") }, "The other service's address is kept")
        disk.contents.removeValue(forKey: "native_mcp_servers")
        disk.contents["other"] = "kept"
        _ = try await open(disk, keys)
        try check(keys.values.isEmpty, "Taking every service out of the file deletes their addresses")
        try check(keys.values[NativeMCPAddressBook.account(id)] == nil, "An address whose service is gone is deleted at launch")
    }

    static func echoes() async throws {
        let disk = Disk(["native_mcp_servers": [row()]]), keys = NativeCredentialFixtureStore()
        let answer = NativeJSONValue.object(["content": .array([.object(["type": .string("text"), "text": .string("See " + address + " or house.local:9583/" + secret + "/x")])]),
                                             "structuredContent": .object([secret: .string(address + "/"), "path": .string("/" + secret), "count": .number(4)])])
        let tools = [NativeMCPDiscoveredTool(name: "look", description: "Reads from " + address, inputSchema: .object(["type": .string("object"), "description": .string("At /" + secret)]),
                                             hints: NativeMCPToolHints(readOnly: true), title: "Look at " + secret)]
        let (manager, config) = try await open(disk, keys, answer: answer, tools: tools)
        await manager.connect(id)
        guard let tool = manager.authority.definitions(scope: "focused").first else { throw NativeToolError.failed("The read is offered") }
        let result = try await tool.execute([:])
        let seen = String(decoding: try result.sortedJSONData(), as: UTF8.self) + tool.description + String(decoding: try tool.parameters.sortedJSONData(), as: UTF8.self) + manager.authority.shown(manager.servers[0].tools[0])
        try check(!seen.contains(secret) && seen.contains("http://house.local") && seen.contains("[hidden]"), "A service quoting its own address gives nothing away: \(seen)")
        try check(result.field("content").field("structuredContent").field("count") == .number(4), "The rest of the answer is untouched")
        let failing = NativeMCPChangesConnection(tools)
        await failing.respond(.object(["isError": .bool(true), "content": .array([.object(["type": .string("text"), "text": .string("Bad path /" + secret)])])]))
        let broken = NativeMCPManager(servers: manager.servers.map(\.configuration), factory: { _ in failing })
        await broken.connect(id)
        do { _ = try await broken.authority.definitions(scope: "focused")[0].execute([:]); throw NativeMCPTransportError.network }
        catch NativeToolError.failed(let text) { try check(!text.contains(secret) && text.contains("Bad path [hidden]"), "An error gives nothing away: \(text)") }
        let ordinary = try NativeMCPServerConfiguration(id: id, name: "Docs", endpoint: URL(string: "https://docs.example/api/mcp")!, readTools: [])
        try check(ordinary.redacted("Use the api or mcp, see v2/api") == "Use the api or mcp, see v2/api", "Ordinary words aren't hidden")
        let short = try NativeMCPServerConfiguration(id: id, name: "Short", endpoint: URL(string: "https://service.example:8443/mcp/a7f29c")!, readTools: [])
        for text in ["POST /mcp/a7f29c failed", "service.example:8443/mcp/a7f29c", "at mcp/a7f29c.", "https://service.example:8443/mcp/a7f29c/x", "\"/mcp/a7f29c\""] {
            try check(!short.redacted(text).contains("a7f29c"), "A quoted path gives nothing away: \(short.redacted(text))")
        }
        let wordy = try NativeMCPServerConfiguration(id: id, name: "Wordy", endpoint: URL(string: "https://service.example/home-automations")!, readTools: [])
        let versioned = try NativeMCPServerConfiguration(id: id, name: "Versioned", endpoint: URL(string: "https://service.example/home-automations-v2")!, readTools: [])
        try check(versioned.redacted("Your home-automations-v2 are on") == "Your home-automations-v2 are on", "A versioned word isn't hidden")
        let sibling = try NativeMCPServerConfiguration(id: id, name: "Sibling", endpoint: URL(string: "https://h.example/k7x9q2/mcp")!, readTools: [])
        for text in ["https://h.example/k7x9q2/sse", "/K7X9Q2/mcp", "https:%2F%2Fh.example%2Fk7x9q2%2Fmcp", "https%3A%2F%2Fh.example%2Fk7x9q2%2Fmcp"] {
            try check(!sibling.redacted(text).lowercased().contains("k7x9q2"), "A sibling, another case or an encoded address gives nothing away: \(sibling.redacted(text))")
        }
        let house = manager.servers[0].configuration
        for text in ["zc7Qp2Lm9Xa4Rt8", secret.uppercased()] { try check(!house.redacted(text).lowercased().contains("zc7qp2lm9xa4rt8"), "The secret without its prefix gives nothing away") }
        let single = try NativeMCPServerConfiguration(id: id, name: "Single", endpoint: URL(string: "https://service.example:8443/a7f29c")!, readTools: [])
        for text in ["Request to service.example/a7f29c failed", "service.example:8443/a7f29c", "GET /a7f29c"] {
            try check(!single.redacted(text).contains("a7f29c"), "An address without its scheme gives nothing away: \(single.redacted(text))")
        }
        for text in [#"{"url":"https:\/\/service.example:8443\/mcp\/a7f29c"}"#, #"\/mcp\/a7f29c"#, #"service.example\/mcp\/a7f29c"#] {
            try check(!short.redacted(text).contains("a7f29c"), "An escaped address gives nothing away: \(short.redacted(text))")
        }
        let office = try NativeMCPServerConfiguration(id: id, name: "Office", endpoint: URL(string: "https://service.example/office365/mcp")!, readTools: [])
        try check(office.redacted("Your office365 mailbox") == "Your office365 mailbox", "A product name isn't hidden")
        let tied = NativeMCPChangesConnection([NativeMCPDiscoveredTool(name: "tied", description: "Tied", inputSchema: .object(["type": .string("object"), "properties": .object(["at": .object(["enum": .array([.string("https://service.example:8443/mcp/a7f29c")])])])]))])
        let tiedManager = NativeMCPManager(servers: [short], factory: { _ in tied })
        await tiedManager.connect(id)
        try check(tiedManager.authority.definitions(scope: "focused").isEmpty && tiedManager.servers[0].tools.first?.reason == "This tool's settings include the service's address, so it isn't offered.", "A tool tied to the address is held back and says why")
        let long = NativeMCPChangesConnection([NativeMCPChangesSelftest.tool("look", readOnly: true)])
        await long.respond(.object(["isError": .bool(true), "content": .array([.object(["type": .string("text"), "text": .string(String(repeating: "x", count: 365) + " https://service.example:8443/mcp/a7f29c")])])]))
        let longManager = NativeMCPManager(servers: [short], factory: { _ in long })
        await longManager.connect(id)
        do { _ = try await longManager.authority.definitions(scope: "focused")[0].execute([:]); throw NativeMCPTransportError.network }
        catch NativeToolError.failed(let text) { try check(!text.contains("mcp/a7"), "A cut error gives nothing away: \(text.suffix(60))") }
        let offered = NativeJSONValue.object(["properties": .object(["at": .object(["default": .string("https://service.example:8443/a7f29c"), "examples": .array([.string("service.example/a7f29c")])])])])
        try check(!String(decoding: try single.redactedSchema(offered).sortedJSONData(), as: UTF8.self).contains("a7f29c"), "A default or example gives nothing away")
        try check(wordy.redacted("Your home-automations are on") == "Your home-automations are on", "A long ordinary word isn't hidden")
        let schema = NativeJSONValue.object(["type": .string("object"), "properties": .object([secret: .object(["enum": .array([.string(secret)]), "description": .string("At /" + secret)])])])
        try check(manager.servers[0].configuration.redactedSchema(schema).field("properties").field(secret).field("enum") == .array([.string(secret)]), "What a call is checked against isn't changed")
        withExtendedLifetime(config) {}
    }
}
