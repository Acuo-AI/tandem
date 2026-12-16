import Foundation

enum VaultCategory: String, CaseIterable, Identifiable {
    case all = "All"
    case login = "Logins"
    case card = "Payments"
    case contact = "Contact info"

    var id: Self { self }

    var singular: String {
        switch self {
        case .all: "item"
        case .login: "login"
        case .card: "card"
        case .contact: "contact"
        }
    }

    var icon: InterfaceIcon {
        switch self {
        case .all: .locked
        case .login: .key
        case .card: .paymentCard
        case .contact: .person
        }
    }
}

extension CompanionVault.Card {
    var network: String? {
        let n = digits
        if n.hasPrefix("4") { return "Visa" }
        if n.hasPrefix("34") || n.hasPrefix("37") { return "American Express" }
        if (51...55).contains(Int(n.prefix(2)) ?? 0) || (2221...2720).contains(Int(n.prefix(4)) ?? 0) { return "Mastercard" }
        if n.hasPrefix("6011") || n.hasPrefix("65") || (644...649).contains(Int(n.prefix(3)) ?? 0) { return "Discover" }
        if (3528...3589).contains(Int(n.prefix(4)) ?? 0) { return "JCB" }
        return nil
    }
}

extension CompanionVault.Summary {
    var category: VaultCategory {
        switch use {
        case .login: .login
        case .payment: .card
        case .contact: .contact
        }
    }

    var site: String? {
        guard case .login(let origin) = use else { return nil }
        return origin.hasPrefix("https://") ? String(origin.dropFirst(8)) : origin
    }

    func heading(_ catalog: CompanionVaultStore.Catalog) -> String {
        if case .login(let origin) = use, origin == title { return site ?? title }
        if use == .payment && title.isEmpty { return catalog.brands[selection] ?? "Card" }
        return title.isEmpty ? subtitle : title
    }

    func detail(_ catalog: CompanionVaultStore.Catalog) -> String {
        let heading = heading(catalog)
        if let site, site != heading { return site + " · " + subtitle }
        if let brand = catalog.brands[selection], brand != heading { return brand + " " + subtitle }
        return heading == subtitle ? "" : subtitle
    }
}

extension CompanionVault.Address {
    var fields: [String] { [line1, line2, city, region, postalCode, country] }
    var line: String { fields.filter { !$0.isEmpty }.joined(separator: ", ") }
}

extension CompanionVaultStore.Catalog {
    func rows(_ category: VaultCategory, matching search: String = "") -> [CompanionVault.Summary] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { row in
            guard category == .all || row.category == category else { return false }
            guard !query.isEmpty else { return true }
            var values = [row.heading(self), row.subtitle, row.site ?? "", brands[row.selection] ?? ""]
            if let person = people[row.selection] {
                values += person.emails + person.phones + person.addresses.map(\.line)
            }
            return values.contains { $0.localizedStandardContains(query) }
        }.sorted { $0.heading(self).localizedStandardCompare($1.heading(self)) == .orderedAscending }
    }
}

struct VaultAddressFields: Identifiable, Sendable, VaultPrivateValue {
    let id = UUID()
    var line1 = ""
    var line2 = ""
    var city = ""
    var region = ""
    var postalCode = ""
    var country = ""

    init(_ address: CompanionVault.Address? = nil) {
        guard let address else { return }
        line1 = address.line1
        line2 = address.line2
        city = address.city
        region = address.region
        postalCode = address.postalCode
        country = address.country
    }

    var value: CompanionVault.Address? {
        let address = CompanionVault.Address(line1: line1, line2: line2, city: city, region: region, postalCode: postalCode, country: country)
        return address.line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : address
    }
}

struct VaultField: Identifiable, Sendable, VaultPrivateValue {
    let id = UUID()
    var text: String
    init(_ text: String = "") { self.text = text }
}

struct VaultEntry: Identifiable, Sendable, VaultPrivateValue {
    typealias Vault = CompanionVault
    let id = UUID()
    let category: VaultCategory
    var source: Vault.Summary?
    var label = ""
    var site = ""
    var username = ""
    var password = ""
    var name = ""
    var number = ""
    var expiration = ""
    var savedCode = false
    var keepCode = false
    var code = ""
    var billing = VaultAddressFields()
    var addresses = [VaultAddressFields()]
    var phones = [VaultField()]
    var emails = [VaultField()]

    init(_ category: VaultCategory) { self.category = category }

    init(_ source: Vault.Summary, store: CompanionVaultStore) throws {
        self.init(source.category)
        self.source = source
        switch try store.read(source.selection, for: source.use) {
        case .login(let login):
            site = login.origin
            username = login.username
            label = login.label
        case .card(let card):
            label = card.label
            name = card.holder
            expiration = (2000...2099).contains(card.year) ? String(format: "%02d/%02d", card.month, card.year % 100)
                : String(format: "%02d/%04d", card.month, card.year)
            billing = VaultAddressFields(card.billing)
            savedCode = try store.hasSavedSecurityCode(for: source.selection)
            keepCode = savedCode
        case .contact(let person):
            name = person.name
            label = person.label
            if !person.addresses.isEmpty { addresses = person.addresses.map(VaultAddressFields.init) }
            if !person.phones.isEmpty { phones = person.phones.map(VaultField.init) }
            if !person.emails.isEmpty { emails = person.emails.map(VaultField.init) }
        }
    }

    private func clean(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    var origin: String? {
        let input = clean(site)
        guard !input.isEmpty, !input.contains("\\"),
              let parts = URLComponents(string: input.contains("://") ? input : "https://" + input),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              parts.user == nil, parts.password == nil, let host = parts.url?.host()?.lowercased(), !host.isEmpty else { return nil }
        var origin = scheme + "://" + host
        if let port = parts.port {
            guard (1...65535).contains(port) else { return nil }
            if port != (scheme == "https" ? 443 : 80) { origin += ":\(port)" }
        }
        return origin
    }

    var expiry: (month: Int, year: Int)? {
        let parts = expiration.components(separatedBy: "/").map(clean)
        guard parts.count == 2, let month = Int(parts[0]), (1...12).contains(month),
              parts[1].contains(#/^(?:[0-9]{2}|[1-9][0-9]{3})$/#), let year = Int(parts[1]) else { return nil }
        return (month, parts[1].count == 2 ? 2000 + year : year)
    }

    var error: String? {
        switch category {
        case .login:
            if origin == nil { return "Enter a website, like example.com." }
            if clean(username).isEmpty { return "Enter a username or email." }
            if source == nil && password.isEmpty { return "Enter a password." }
        case .card:
            if clean(name).isEmpty { return "Enter the name on the card." }
            if !number.isEmpty || source == nil {
                let digits = number.unicodeScalars.filter { $0.properties.numericType == .decimal }
                guard digits.count > 4, number.unicodeScalars.allSatisfy({
                    $0.properties.numericType == .decimal || $0.properties.isWhitespace || $0 == "-"
                }) else { return "Check the card number." }
            }
            if expiry == nil { return "Enter the expiration as MM/YY." }
            if keepCode && (!code.isEmpty || !savedCode) && !code.contains(#/^[0-9]{3,4}$/#) {
                return "Enter the three or four digits printed on the card."
            }
        case .contact:
            if clean(name).isEmpty { return "Enter a name." }
        case .all: return "Choose an item type."
        }
        return nil
    }

    @discardableResult
    func save(in store: CompanionVaultStore) throws -> Vault.Selection {
        let (item, change) = try contents(prior: source.map { try store.read($0.selection, for: $0.use) })
        if let source { return try store.replace(source.selection, with: item, securityCode: change) }
        return try store.add(item, savingSecurityCode: category == .card && keepCode ? code : nil)
    }

    func contents(prior: Vault.Item? = nil) throws -> (Vault.Item, Vault.SecurityCodeChange) {
        guard error == nil else { throw Vault.Failure.invalid }
        let item: Vault.Item
        var change: Vault.SecurityCodeChange = .keep
        switch category {
        case .login:
            guard let origin else { throw Vault.Failure.invalid }
            var value = password
            if case .login(let old) = prior, value.isEmpty { value = old.password }
            item = .login(.init(origin: origin, username: clean(username), password: value, label: clean(label)))
        case .card:
            guard let expiry else { throw Vault.Failure.invalid }
            var value = number
            if case .card(let old) = prior, value.isEmpty { value = old.number }
            let card = Vault.Card(label: clean(label), number: value, holder: clean(name), month: expiry.month,
                                  year: expiry.year, billing: billing.value)
            item = .card(.init(label: card.label, number: card.digits,
                               holder: card.holder, month: card.month, year: card.year, billing: card.billing))
            if !keepCode { change = .remove }
            else if !code.isEmpty { change = .save(code) }
        case .contact:
            item = .contact(.init(label: clean(label), name: clean(name), addresses: addresses.compactMap(\.value),
                                  phones: phones.map { clean($0.text) }.filter { !$0.isEmpty },
                                  emails: emails.map { clean($0.text) }.filter { !$0.isEmpty }))
        case .all: throw Vault.Failure.invalid
        }
        return (item, change)
    }
}
