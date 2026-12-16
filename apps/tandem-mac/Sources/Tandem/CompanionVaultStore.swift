import CryptoKit
import Foundation

struct CompanionVaultStore: Sendable {
    typealias Vault = CompanionVault
    typealias Failure = Vault.Failure

    let directory: URL
    let scope: Vault.Scope
    let authority: any CompanionVaultAuthority

    private struct Payload: Codable, Equatable, VaultPrivateValue {
        let item: Vault.Item
        let securityCode: String?

        init(_ item: Vault.Item, code: String?) throws {
            if let code {
                guard case .card = item else { throw Failure.wrongUse }
                guard !code.isEmpty else { throw Failure.invalid }
            }
            self.item = item
            securityCode = code
        }
    }

    private struct Record: Codable, Equatable, VaultPrivateValue {
        let summary: Vault.Summary
        let wrappedKey: Data
        let ciphertext: Data
        var preferred: Bool?
        var brand: String?
    }

    struct Catalog: Sendable, VaultPrivateValue {
        var entries: [Vault.Summary] = []
        var preferred: Vault.Selection?
        var brands: [Vault.Selection: String] = [:]
        var people: [Vault.Selection: Vault.Contact] = [:]
    }

    func catalog() throws -> Catalog {
        let head = try current()
        var result = Catalog()
        for record in try load(head) {
            let selection = record.summary.selection
            result.entries.append(record.summary)
            switch record.summary.use {
            case .login: break
            case .payment:
                if record.preferred == true { result.preferred = selection }
                result.brands[selection] = record.brand
            case .contact:
                guard case .contact(let person) = try open(record, key: head.key).item else { throw Failure.invalid }
                result.people[selection] = person
            }
        }
        try check(head)
        return result
    }

    func prefer(_ selection: Vault.Selection?, replacing previous: Vault.Selection?) throws {
        let head = try current()
        var records = try load(head)
        guard records.first(where: { $0.preferred == true })?.summary.selection == previous else { throw Failure.changed }
        if let selection {
            let selected = records[try index(of: selection, in: records)]
            guard selected.summary.use == .payment else { throw Failure.wrongUse }
        }
        for index in records.indices {
            records[index].preferred = records[index].summary.selection == selection ? true : nil
        }
        try publish(records, replacing: head, key: head.key)
    }

    func list() throws -> [Vault.Summary] {
        let head = try current()
        let summaries = try load(head).map(\.summary)
        try check(head)
        return summaries
    }

    func read(_ selection: Vault.Selection, for use: Vault.Use) throws -> Vault.Item {
        try payload(selection, for: use).item
    }

    func hasSavedSecurityCode(for selection: Vault.Selection) throws -> Bool {
        try payload(selection, for: .payment).securityCode != nil
    }

    func withSavedSecurityCode(for selection: Vault.Selection, _ receive: (String) -> Void) throws -> Bool {
        guard let code = try payload(selection, for: .payment).securityCode else { return false }
        receive(code)
        return true
    }

    private func payload(_ selection: Vault.Selection, for use: Vault.Use) throws -> Payload {
        let head = try current()
        let records = try load(head)
        let record = records[try index(of: selection, in: records)]
        guard record.summary.use == use else { throw Failure.wrongUse }
        let item = try open(record, key: head.key)
        try check(head)
        return item
    }

    func add(_ item: Vault.Item, savingSecurityCode code: String? = nil) throws -> Vault.Selection {
        let head = try current()
        var records = try load(head)
        let selection = Vault.Selection(id: UUID(), revision: UUID())
        records.append(try seal(Payload(item, code: code), selection: selection, key: head.key))
        try publish(records, replacing: head, key: head.key)
        return selection
    }

    func replace(_ selection: Vault.Selection, with item: Vault.Item,
                 securityCode change: Vault.SecurityCodeChange = .keep) throws -> Vault.Selection {
        let head = try current()
        var records = try load(head)
        let position = try index(of: selection, in: records)
        let next = Vault.Selection(id: selection.id, revision: UUID())
        let previous = try open(records[position], key: head.key)
        let code: String?
        switch (previous.item, item) {
        case (.card(let old), .card(let new)):
            switch change {
            case .keep: code = old.digits == new.digits ? previous.securityCode : nil
            case .remove: code = nil
            case .save(let replacement): code = replacement
            }
        case (.login, .login), (.contact, .contact):
            guard case .keep = change else { throw Failure.wrongUse }
            code = nil
        default:
            throw Failure.wrongUse
        }
        var replacement = try seal(Payload(item, code: code), selection: next, key: head.key)
        replacement.preferred = records[position].preferred
        records[position] = replacement
        try publish(records, replacing: head, key: head.key)
        return next
    }

    func remove(_ selection: Vault.Selection) throws {
        let head = try current()
        var records = try load(head)
        let position = try index(of: selection, in: records)
        records.remove(at: position)
        try publish(records, replacing: head, key: head.key)
    }

    func rotateKey() throws {
        let head = try current()
        let key = SymmetricKey(size: .bits256)
        let records = try load(head).map { record in
            let item = try open(record, key: head.key)
            var updated = try seal(item, selection: record.summary.selection, key: key)
            updated.preferred = record.preferred
            return updated
        }
        try publish(records, replacing: head, key: key)
    }

    private func index(of selection: Vault.Selection, in records: [Record]) throws -> Int {
        guard let index = records.firstIndex(where: { $0.summary.selection == selection }) else { throw Failure.changed }
        return index
    }

    private func current() throws -> Vault.Head {
        do {
            let head = try authority.current(for: scope)
            guard head.key.bitCount == 256 else { throw Failure.invalid }
            return head
        } catch let error as Failure {
            throw error
        } catch {
            throw Failure.unavailable
        }
    }

    private func check(_ head: Vault.Head) throws {
        guard try current() == head else { throw Failure.changed }
    }

    private func binding(_ domain: String, _ id: UUID, summary: Vault.Summary? = nil) throws -> Data {
        var parts = ["Tandem.Vault.1", domain, scope.owner.uuidString, scope.companion.uuidString, id.uuidString]
        if let summary {
            parts.append(summary.selection.revision.uuidString)
            switch summary.use {
            case .login(let origin): parts += ["login", origin]
            case .payment: parts.append("payment")
            case .contact: parts.append("contact")
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return try encoder.encode(parts)
    }

    private func encrypt(_ bytes: Data, key: SymmetricKey, binding: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(bytes, using: key, authenticating: binding).combined else { throw Failure.invalid }
        return combined
    }

    private func decrypt(_ bytes: Data, key: SymmetricKey, binding: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key, authenticating: binding)
    }

    private func seal(_ payload: Payload, selection: Vault.Selection, key: SymmetricKey) throws -> Record {
        do {
            let summary = try payload.item.summary(for: selection)
            let dataKey = SymmetricKey(size: .bits256)
            let wrapped = try dataKey.withUnsafeBytes {
                try encrypt(Data($0), key: key, binding: binding("key", selection.id, summary: summary))
            }
            let encrypted = try encrypt(PropertyListEncoder().encode(payload), key: dataKey,
                                        binding: binding("item", selection.id, summary: summary))
            var record = Record(summary: summary, wrappedKey: wrapped, ciphertext: encrypted)
            if case .card(let card) = payload.item { record.brand = card.network }
            guard try open(record, key: key) == payload else { throw Failure.invalid }
            return record
        } catch {
            throw Failure.invalid
        }
    }

    private func open(_ record: Record, key: SymmetricKey) throws -> Payload {
        do {
            let summary = record.summary
            let id = summary.selection.id
            let bytes = try decrypt(record.wrappedKey, key: key, binding: binding("key", id, summary: summary))
            guard bytes.count == 32 else { throw Failure.invalid }
            let data = try decrypt(record.ciphertext, key: SymmetricKey(data: bytes),
                                   binding: binding("item", id, summary: summary))
            let payload = try PropertyListDecoder().decode(Payload.self, from: data)
            guard try payload.item.summary(for: summary.selection) == summary else { throw Failure.invalid }
            return payload
        } catch {
            throw Failure.invalid
        }
    }

    func file(for version: Vault.Version) -> URL {
        directory.appendingPathComponent(version.id.uuidString)
    }

    private func load(_ head: Vault.Head) throws -> [Record] {
        guard let version = head.version else { return [] }
        guard let bytes = try? Data(contentsOf: file(for: version)) else { throw Failure.unavailable }
        do {
            guard Data(SHA256.hash(data: bytes)) == version.digest else { throw Failure.invalid }
            let plain = try decrypt(bytes, key: head.key, binding: binding("index", version.id))
            let records = try PropertyListDecoder().decode([Record].self, from: plain)
            guard Set(records.map { $0.summary.selection.id }).count == records.count else { throw Failure.invalid }
            let preferred = records.filter { $0.preferred == true }
            guard preferred.count <= 1, preferred.allSatisfy({ $0.summary.use == .payment }) else { throw Failure.invalid }
            return records
        } catch {
            throw Failure.invalid
        }
    }

    private func publish(_ records: [Record], replacing previous: Vault.Head, key: SymmetricKey) throws {
        do {
            let id = UUID()
            let bytes = try encrypt(PropertyListEncoder().encode(records), key: key, binding: binding("index", id))
            let version = Vault.Version(id: id, digest: Data(SHA256.hash(data: bytes)))
            let next = Vault.Head(key: key, version: version)
            let path = file(for: version)
            let manager = FileManager.default
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try bytes.write(to: path, options: .withoutOverwriting)
            var discard = true
            defer {
                if discard { try? manager.removeItem(at: path) }
            }
            let handle = try FileHandle(forWritingTo: path)
            try handle.synchronize()
            try handle.close()
            guard try load(next) == records else { throw Failure.invalid }
            discard = false
            do {
                try authority.commit(next, replacing: previous, for: scope)
            } catch {
                if let live = try? current() { discard = live.version != version }
                throw error
            }
            if let old = previous.version {
                try? manager.removeItem(at: file(for: old))
            }
        } catch let error as Failure {
            throw error
        } catch {
            throw Failure.unavailable
        }
    }
}
