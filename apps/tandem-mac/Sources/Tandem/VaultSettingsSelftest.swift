import Foundation
import SwiftUI
import Synchronization

@MainActor
enum VaultSettingsSelftest {
    typealias Vault = CompanionVault

    final class Keys: VaultKeyStorage {
        let items = Mutex([String: Vault.Head]())

        func read(_ account: String) throws -> Vault.Head? { items.withLock { $0[account] } }

        func write(_ head: Vault.Head, account: String, creating: Bool, authorize: () throws -> Void) throws {
            try authorize()
            try items.withLock { values in
                guard (values[account] == nil) == creating else { throw Vault.Failure.changed }
                values[account] = head
            }
        }
    }

    static func run() async throws {
        let require = NativeTaskFixture.require
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vault-settings-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = Keys()
        let scope = Vault.Scope(owner: UUID(), companion: UUID())
        let unlocked = Mutex(true)
        func open(_ target: Vault.Scope) -> VaultAccess {
            VaultAccess(scope: target, root: directory, storage: keys, allowed: { unlocked.withLock { $0 } })
        }
        let first = open(scope)
        let second = open(scope)
        try require(try !first.enrolled(), "A fresh Vault enrolls only by choice")
        try first.enroll()
        try expect(.changed) { try second.enroll() }
        let store = first.store
        let password = UUID().uuidString
        var login = VaultEntry(.login)
        login.site = "Books.Example:443/orders"
        login.username = "work@example.com"
        login.password = password
        let saved = try login.save(in: store)
        login.username = "home@example.com"
        let other = try login.save(in: store)
        var catalog = try second.store.catalog()
        let matches = catalog.rows(.login, matching: "WORK@")
        try require(matches.count == 1 && matches.first?.selection == saved && other != saved, "Search distinguished accounts")
        try require(catalog.rows(.all, matching: "books.example").count == 2 && catalog.rows(.all, matching: password).isEmpty, "Only public login fields matched")
        var edit = try VaultEntry(matches[0], store: store)
        try require(edit.password.isEmpty && edit.origin == "https://books.example", "The password stayed out of the editor")
        edit.label = "Purchasing"
        let replaced = try edit.save(in: store)
        try expect(.changed) { _ = try edit.save(in: store) }
        guard case .login(let restored) = try second.store.read(replaced, for: .login(origin: "https://books.example")) else {
            throw Vault.Failure.invalid
        }
        try require(restored.password == password, "An unchanged password survived")
        var person = VaultEntry(.contact)
        person.name = "Alex"
        person.label = "Studio"
        person.phones = [VaultField("200"), VaultField("300")]
        person.emails = [VaultField("primary@example.com"), VaultField("office@example.com")]
        person.addresses[0].line1 = "First address"
        person.addresses.append(.init())
        person.addresses[1].line1 = "Billing address"
        person.addresses[1].postalCode = "01234"
        let contact = try person.save(in: store)
        catalog = try second.store.catalog()
        try require(catalog.rows(.contact, matching: "office").first?.selection == contact &&
                    catalog.people[contact]?.phones == ["200", "300"], "Contact details survived")
        var card = VaultEntry(.card)
        card.name = person.name
        card.label = "Everyday"
        card.number = "４" + String(repeating: "0", count: 11) + "2845"
        card.expiration = "09/32"
        card.keepCode = true
        card.code = "03"
        try require(card.error != nil, "Check short codes")
        card.code = "0031"
        card.billing = person.addresses[1]
        let firstCard = try card.save(in: store)
        let before = try first.current(for: scope)
        try store.prefer(firstCard, replacing: nil)
        try expect(.changed) { try second.commit(.empty(), replacing: before, for: scope) }
        try expect(.changed) { try second.store.prefer(nil, replacing: nil) }
        try expect(.wrongUse) { try store.prefer(contact, replacing: firstCard) }
        catalog = try second.store.catalog()
        try require(catalog.preferred == firstCard && catalog.brands[firstCard] == "Visa", "Saved preferred card and network")
        try require(catalog.rows(.card, matching: "2845").count == 1 && catalog.rows(.card, matching: card.code).isEmpty &&
                    catalog.rows(.all, matching: card.number).isEmpty, "Card search uses only the last four and labels")
        var changedContact = try VaultEntry(catalog.rows(.contact)[0], store: store)
        changedContact.addresses[1].line1 = "New address"
        _ = try changedContact.save(in: store)
        var update = try VaultEntry(catalog.rows(.card)[0], store: store)
        try require(update.keepCode && update.number.isEmpty && update.code.isEmpty &&
                    update.billing.line1 == "Billing address" && update.billing.postalCode == "01234", "Editing a person left billing and private fields alone")
        update.label = "Daily"
        let revised = try update.save(in: store)
        try store.rotateKey()
        var received = ""
        try require(try second.store.withSavedSecurityCode(for: revised) { received = $0 } && received == "0031",
                    "A saved code survived an unrelated edit and rotation")
        catalog = try second.store.catalog()
        try require(catalog.preferred == revised, "Default follows the edited card")
        update = try VaultEntry(catalog.rows(.card)[0], store: store)
        update.keepCode = false
        let cleared = try update.save(in: store)
        try require(try !second.store.hasSavedSecurityCode(for: cleared), "Turning off saving cleared the code")
        update = try VaultEntry(try store.catalog().rows(.card)[0], store: store)
        update.keepCode = true
        update.label = ""
        update.code = "007"
        let withCode = try update.save(in: store)
        update = try VaultEntry(try store.catalog().rows(.card)[0], store: store)
        try require(update.label.isEmpty, "A detected card brand is not an owner nickname")
        update.number = "51" + String(repeating: "0", count: 10) + "4055"
        let replacement = try update.save(in: store)
        try expect(.changed) { _ = try second.store.hasSavedSecurityCode(for: withCode) }
        try require(try !second.store.hasSavedSecurityCode(for: replacement), "A new number never inherits the old code")
        let catalogAfterReplacement = try second.store.catalog()
        let renamed = catalogAfterReplacement.rows(.card)[0]
        try require(renamed.heading(catalogAfterReplacement) == "Mastercard" && renamed.detail(catalogAfterReplacement) == "•••• 4055" &&
                    catalogAfterReplacement.preferred == replacement, "An unnamed default follows the new brand")
        try store.remove(replacement)
        try require(try second.store.catalog().preferred == nil, "Removing the default clears the preference")
        let another = open(.init(owner: scope.owner, companion: UUID()))
        let different = open(.init(owner: UUID(), companion: scope.companion))
        try require(try !another.enrolled() && !different.enrolled(), "Starting over or changing owner cannot revive old entries")
        try expect(.locked) { _ = try first.current(for: another.scope) }
        try require(NativeDotRemovalSummary(vault: true).sentence(name: "Sam").contains("lose access") &&
                    !NativeDotRemovalSummary().sentence(name: "Sam").contains("Vault"), "Reset explains the loss of an existing Vault")
        let live = try first.current(for: scope)
        guard let version = live.version else { throw Vault.Failure.invalid }
        let bytes = try Data(contentsOf: store.file(for: version))
        keys.items.withLock { $0[first.account] = nil }
        try expect(.unavailable) { _ = try first.enrolled() }
        try expect(.unavailable) { try first.enroll() }
        try FileManager.default.removeItem(at: store.file(for: version))
        keys.items.withLock { $0[first.account] = live }
        try expect(.unavailable) { _ = try store.catalog() }
        try bytes.write(to: store.file(for: version))
        try require(try second.store.catalog().entries.count == 3, "Only the matching trusted version recovered")
        let model = VaultModel { open(scope) }
        let chat = ChatStore()
        model.open(chat)
        try await wait(model)
        try require(model.page == .ready && model.catalog.entries.count == 3, "Unlocked view reopened")
        model.query = password
        model.editor = login
        model.perform(.save(login))
        model.clear()
        await Task.yield()
        try require(model.query.isEmpty && model.editor == nil && model.catalog.entries.isEmpty && model.page == .locked,
                    "Lock invalidated the list, editor and outstanding results")
        unlocked.withLock { $0 = false }
        try expect(.locked) { _ = try second.store.read(replaced, for: .login(origin: "https://books.example")) }
        unlocked.withLock { $0 = true }
        first.revoke()
        try expect(.locked) { _ = try first.store.list() }
        try rules(chat)
        print("  Vault settings OK (private edits, default card, permissions, recovery, lock and reset)")
    }

    private static func wait(_ model: VaultModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while model.page == .loading || model.busy {
            guard ContinuousClock.now < deadline else { throw Vault.Failure.unavailable }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func expect(_ value: Vault.Failure, _ work: () throws -> Void) throws {
        do { try work() }
        catch let error as Vault.Failure where error == value { return }
        throw NativeTaskFixture.Failure.assertion("The private operation should have stopped")
    }

    private static func rules(_ chat: ChatStore) throws {
        let require = NativeTaskFixture.require
        let disk = CompanionAppearanceFixtureDisk()
        var shouldFail = false
        func config() -> ConfigStore {
            ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { disk.contents },
                        nativeMCP: NativeMCPManager(servers: []), writeConfiguration: { value in
                if shouldFail { throw Vault.Failure.unavailable }
                disk.contents = value
            })
        }
        let settings = config()
        var change = VaultPurchaseChange()
        let initial = settings.nativeSettings.rules
        try require(initial.holds(.payments) && change.start(.act, rules: initial) == nil, "No implicit spending")
        try require(change.confirm(initial) == nil && change.advanced.question == .allow(.payments), "Open Advanced before enabling")
        try require(change.confirm(initial) == nil && change.advanced.question == .withoutAsking(.payments), "Automatic purchases need the final confirmation")
        change.cancel()
        try require(change.confirm(initial) == nil && settings.nativeSettings.rules == initial, "Cancel changes nothing")
        _ = change.start(.act, rules: initial)
        _ = change.confirm(initial)
        _ = change.confirm(initial)
        guard let automatic = change.confirm(initial) else { throw Vault.Failure.invalid }
        VaultPurchaseChange.apply(automatic, config: settings, store: chat)
        let order = { chat.nativeRuleSource.resolver(for: "order", requestText: "Order this book.").decision(for: .payments) }
        try require(order() == .act(.rule) && config().nativeSettings.rules.choice(for: .payments) == .act &&
                    settings.nativeSettings.rules.holds(.credentialEntry), "Purchase permission persisted separately")
        let autoResolver = chat.nativeRuleSource.resolver(for: "order", requestText: "")
        let autoHeader = NativeDotContext.headerSummary(resolver: autoResolver)
        try require(NativeDotContext.render(resolver: autoResolver).contains("Make purchases: Allowed.") &&
                    autoHeader.contains("purchases"), "The companion can explain automatic purchases")
        settings.setChoice(.ask, for: .payments, store: chat)
        try require(order() == .ask && config().nativeSettings.rules.choice(for: .payments) == .ask, "Changed Rules apply to an existing request")
        let askResolver = chat.nativeRuleSource.resolver(for: "order", requestText: "")
        let askHeader = NativeDotContext.headerSummary(resolver: askResolver)
        try require(NativeDotContext.render(resolver: askResolver).contains("Make purchases: Ask first.") &&
                    askHeader.contains("purchases") && askHeader != autoHeader, "The companion explains when approval is needed")
        shouldFail = true
        VaultPurchaseChange.apply(.act, config: settings, store: chat)
        try require(order() == .act(.rule) && settings.unsavedPurchaseNotice?.contains("Auto-approve now") == true &&
                    settings.unsavedPurchaseNotice?.contains("Always ask") == true && config().nativeSettings.rules.choice(for: .payments) == .ask,
                    "A failed save shows that the live choice differs from the saved one")
        shouldFail = false
        try settings.save()
        try require(settings.unsavedPurchaseNotice == nil && chat.rulesNotice == nil &&
                    config().nativeSettings.rules.choice(for: .payments) == .act, "A later successful settings save clears the warning")
        VaultPurchaseChange.apply(.handOff, config: settings, store: chat)
        try require(config().nativeSettings.rules.holds(.payments), "The saved hold survived relaunch")
    }

    static func preview(_ name: String, root: URL, store: ChatStore, config: ConfigStore) throws -> AnyView {
        guard AppLocations.isHeadless else { throw Vault.Failure.locked }
        let keys = Keys()
        let scope = Vault.Scope(owner: UUID(), companion: UUID())
        func open() -> VaultAccess {
            VaultAccess(scope: scope, root: root, storage: keys, allowed: { true })
        }
        let access = open()
        let model = VaultModel(fixture: open)
        store.settingsTab = .vault
        if name != "vault-setup" {
            try access.enroll()
            if name != "vault-empty" {
                let saved = access.store
                let home = Vault.Address(line1: "12 Oak Street", line2: "", city: "Portland", region: "Oregon", postalCode: "97205", country: "United States")
                for (site, account) in [("books", "work"), ("books", "personal"), ("garden", "orders")] {
                    _ = try saved.add(.login(.init(origin: "https://" + site + ".example", username: account + "@example.com",
                                                   password: UUID().uuidString, label: "")))
                }
                for (label, person) in [("Home", "Alex Chen"), ("Studio", "Sam Rivera")] {
                    _ = try saved.add(.contact(.init(label: label, name: person, addresses: [home], phones: [], emails: ["orders@example.com"])))
                }
                let card = try saved.add(.card(.init(label: "Everyday", number: "4" + String(repeating: "0", count: 11) + "0831",
                                                       holder: "Alex Chen", month: 9, year: 2032, billing: home)), savingSecurityCode: "012")
                _ = try saved.add(.card(.init(label: "Studio supplies", number: "51" + String(repeating: "0", count: 10) + "5261",
                                                holder: "Sam Rivera", month: 4, year: 2033, billing: nil)))
                try saved.prefer(card, replacing: nil)
                config.letThrough(.payments, store: store)
                if name == "vault-payments" { model.category = .card }
                if name == "vault-logins" { model.category = .login }
                if name == "vault-contacts" { model.category = .contact }
                if name.hasPrefix("vault-edit-") {
                    let kind: VaultCategory = name.hasSuffix("card") ? .card : name.hasSuffix("contact") ? .contact : .login
                    guard let first = try saved.catalog().rows(kind).first else { throw Vault.Failure.invalid }
                    model.open(store)
                    return AnyView(VaultEditor(model: model, draft: try VaultEntry(first, store: saved)))
                }
            }
        }
        if name == "vault-tabs" { return AnyView(SettingsView(vaultFixture: model)) }
        return AnyView(VaultSettingsTab(fixture: model))
    }
}
