import CryptoKit
import Foundation
import Synchronization

enum CompanionVaultSelftest {
    private final class Authority: CompanionVaultAuthority {
        struct State {
            var heads: [CompanionVault.Scope: CompanionVault.Head] = [:]
            var locked = false
            var rejectCommit = false
        }

        let state = Mutex(State())
        let beforeCommit = Mutex<(@Sendable () throws -> Void)?>(nil)

        func current(for scope: CompanionVault.Scope) throws -> CompanionVault.Head {
            try state.withLock { value in
                guard !value.locked, let head = value.heads[scope] else { throw CompanionVault.Failure.locked }
                return head
            }
        }

        func commit(_ next: CompanionVault.Head, replacing previous: CompanionVault.Head, for scope: CompanionVault.Scope) throws {
            let intervene = beforeCommit.withLock { pending in
                defer { pending = nil }
                return pending
            }
            try intervene?()
            try state.withLock { value in
                guard !value.locked else { throw CompanionVault.Failure.locked }
                guard !value.rejectCommit, value.heads[scope] == previous else { throw CompanionVault.Failure.changed }
                value.heads[scope] = next
            }
        }
    }

    private static func expect(_ failure: CompanionVault.Failure, _ operation: () throws -> Void) throws {
        do {
            try operation()
            throw NativeTaskFixture.Failure.assertion("Vault accepted an invalid operation")
        } catch let actual as CompanionVault.Failure {
            try NativeTaskFixture.require(actual == failure, "Unexpected vault failure")
        }
    }

    static func run() throws {
        let require = NativeTaskFixture.require
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = CompanionVault.Scope(owner: UUID(), companion: UUID())
        let authority = Authority()
        func reopen(_ target: CompanionVault.Scope) -> CompanionVaultStore {
            CompanionVaultStore(directory: root, scope: target, authority: authority)
        }
        let store = reopen(scope)
        try expect(.locked) { _ = try store.list() }
        try require(!FileManager.default.fileExists(atPath: root.path), "Reading a missing vault created files")
        authority.state.withLock { $0.heads[scope] = .empty() }

        let password = UUID().uuidString
        let nickname = UUID().uuidString
        let origin = "https://\(UUID().uuidString.lowercased()).example"
        let account = "\(UUID().uuidString)@example.test"
        let name = UUID().uuidString
        let number = String(Int64.random(in: 1000000000000000...9999999999999999))
        let code = "0" + String(Int.random(in: 100...999))
        let address = CompanionVault.Address(line1: UUID().uuidString, line2: "", city: "City", region: "Region",
                                             postalCode: "01234", country: "US")
        let login = CompanionVault.Item.login(.init(origin: origin, username: account, password: password, label: nickname))
        let other = CompanionVault.Item.login(.init(origin: origin, username: "Work", password: UUID().uuidString, label: ""))
        let card = CompanionVault.Item.card(.init(label: nickname, number: number, holder: name, month: 10, year: 2036, billing: address))
        let person = CompanionVault.Item.contact(.init(label: nickname, name: name, addresses: [address],
                                                       phones: ["100", "200"], emails: [account, "work@example.test"]))
        let personal = try store.add(login)
        let work = try store.add(other)
        let payment = try store.add(card, savingSecurityCode: code)
        let recipient = try store.add(person)
        let second = reopen(scope)
        let summaries = try second.list()
        try require(summaries.map(\.selection) == [personal, work, payment, recipient], "Reopen lost a selection")
        try require(summaries[0].subtitle == account && summaries[1].subtitle == "Work", "Same-site accounts were merged")
        try require(summaries[2].subtitle == "•••• " + number.suffix(4), "Card summary was not masked")
        try require(summaries[3].subtitle == name, "Contact name did not survive")
        let use = CompanionVault.Use.login(origin: origin)
        try require(try second.read(personal, for: use) == login, "Login did not round trip")
        try require(try second.read(payment, for: .payment) == card, "Card did not round trip")
        try require(try second.hasSavedSecurityCode(for: payment), "Code choice missing after reopen")
        var delivered: [String] = []
        try require(try second.withSavedSecurityCode(for: payment) { delivered.append($0) } && delivered == [code],
                    "Private entry lost a leading zero")
        try expect(.wrongUse) { _ = try second.withSavedSecurityCode(for: personal) { delivered.append($0) } }
        try expect(.wrongUse) { _ = try store.add(person, savingSecurityCode: code) }
        try expect(.wrongUse) { _ = try second.replace(work, with: other, securityCode: .save(code)) }
        try require(try second.read(recipient, for: .contact) == person, "Contact did not round trip")
        try expect(.wrongUse) { _ = try second.read(personal, for: .login(origin: origin + ".example")) }
        try expect(.wrongUse) { _ = try second.read(payment, for: .contact) }
        try expect(.wrongUse) { _ = try store.replace(payment, with: person) }

        let original = try authority.current(for: scope)
        guard let version = original.version else { throw NativeTaskFixture.Failure.assertion("Missing vault version") }
        let file = store.file(for: version)
        let bytes = try Data(contentsOf: file)
        let markers = [password, nickname, origin, account, name, number, address.line1]
        func leaks(_ data: Data) -> Bool { markers.contains { data.range(of: Data($0.utf8)) != nil } }
        try require(leaks(bytes + Data(password.utf8)), "Marker scan did not detect plaintext")
        for path in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            try require(!leaks(try Data(contentsOf: path)), "Private value in vault file")
        }
        try require(!leaks(Data(String(reflecting: [login, card, person]).utf8)), "Private value in diagnostics")
        let marker = UUID().uuidString
        let edit = CompanionVault.SecurityCodeChange.save(marker)
        try require(!String(reflecting: edit).contains(marker), "Security code in diagnostics")
        for target in [CompanionVault.Scope(owner: UUID(), companion: scope.companion),
                       CompanionVault.Scope(owner: scope.owner, companion: UUID())] {
            authority.state.withLock { $0.heads[target] = original }
            try expect(.invalid) { _ = try reopen(target).list() }
        }
        authority.state.withLock { $0.heads[scope] = .init(key: SymmetricKey(size: .bits256), version: version) }
        try expect(.invalid) { _ = try store.list() }
        authority.state.withLock { $0.heads[scope] = original }
        var damaged = bytes
        damaged[damaged.count / 2] ^= 1
        for invalid in [damaged, Data(bytes.prefix(8))] {
            try invalid.write(to: file)
            try expect(.invalid) { _ = try store.list() }
        }
        try bytes.write(to: file)
        authority.state.withLock { $0.locked = true }
        try expect(.locked) { _ = try second.read(personal, for: use) }
        try expect(.locked) { _ = try store.withSavedSecurityCode(for: payment) { delivered.append($0) } }
        try expect(.locked) { try store.remove(work) }
        authority.state.withLock {
            $0.locked = false
            $0.rejectCommit = true
        }
        try expect(.changed) { _ = try store.replace(personal, with: other) }
        try expect(.changed) { try store.rotateKey() }
        authority.state.withLock { $0.rejectCommit = false }
        try require(try reopen(scope).read(personal, for: use) == login, "Interrupted commit lost the original")
        try store.rotateKey()
        let rotated = try authority.current(for: scope)
        try require(rotated.key != original.key && rotated.version != original.version, "Rotation reused the old key or file")
        try require(try second.read(payment, for: .payment) == card, "Rotation changed the card")
        try require(try second.withSavedSecurityCode(for: payment) { delivered.append($0) } && delivered == [code, code],
                    "Rotation lost the code or an unauthorized operation delivered it")
        try require(try second.read(personal, for: use) == login, "Rotation changed the login")

        let replacement = try second.replace(personal, with: login)
        try require(replacement != personal, "Same-label replacement retained a stale selection")
        try expect(.changed) { _ = try store.read(personal, for: use) }
        try expect(.changed) { _ = try store.replace(personal, with: other) }
        try expect(.changed) { try store.remove(personal) }
        try store.remove(payment)
        try expect(.changed) { _ = try reopen(scope).read(payment, for: .payment) }
        try expect(.changed) { _ = try second.withSavedSecurityCode(for: payment) { delivered.append($0) } }
        try require(try second.read(work, for: use) == other, "Edit affected the other login")

        let final = try authority.current(for: scope)
        guard let latest = final.version else { throw NativeTaskFixture.Failure.assertion("Missing current version") }
        let currentFile = store.file(for: latest)
        let currentBytes = try Data(contentsOf: currentFile)
        try FileManager.default.removeItem(at: currentFile)
        try expect(.unavailable) { _ = try second.add(card) }
        try currentBytes.write(to: currentFile)
        try bytes.write(to: file)
        try require(try reopen(scope).list().count == 3, "Restored file resurrected an entry")
        try bytes.write(to: currentFile)
        try expect(.invalid) { _ = try second.list() }
        try currentBytes.write(to: currentFile)
        let historical = Authority()
        historical.state.withLock { $0.heads[scope] = original }
        let backup = CompanionVaultStore(directory: root, scope: scope, authority: historical)
        try require(try backup.read(payment, for: .payment) == card, "Historical key control failed")
        try expect(.changed) { _ = try store.read(payment, for: .payment) }
        authority.beforeCommit.withLock { pending in
            pending = { try second.remove(recipient) }
        }
        try expect(.changed) { _ = try store.replace(recipient, with: person) }
        try expect(.changed) { _ = try reopen(scope).read(recipient, for: .contact) }
        try require(try reopen(scope).read(replacement, for: use) == login, "Conflict lost a different entry")
        try store.remove(work)
        try store.remove(replacement)
        try require(try reopen(scope).list().isEmpty, "Last removal did not persist")
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        try require(files.count == 2, "A conflicting writer left an uncommitted generation")
        let unsaved = try store.add(card)
        try require(try !second.withSavedSecurityCode(for: unsaved) { delivered.append($0) }, "Code saved without a choice")
        let saved = try store.replace(unsaved, with: card, securityCode: edit)
        let renamed = CompanionVault.Item.card(.init(label: "Work", number: number, holder: name, month: 11, year: 2037, billing: address))
        let updated = try second.replace(saved, with: renamed)
        try expect(.changed) { _ = try store.withSavedSecurityCode(for: saved) { delivered.append($0) } }
        try require(try store.withSavedSecurityCode(for: updated) { delivered.append($0) } && delivered == [code, code, marker],
                    "Masked edit lost the code or stale selection exposed it")
        let savedHead = try authority.current(for: scope)
        guard let versionWithCode = savedHead.version else { throw NativeTaskFixture.Failure.assertion("Missing card") }
        let persisted = try Data(contentsOf: store.file(for: versionWithCode))
        try require(persisted.range(of: Data(marker.utf8)) == nil, "Plain security code persisted")
        let visible = try PropertyListEncoder().encode(second.list())
        let details = try PropertyListEncoder().encode(second.read(updated, for: .payment))
        try require((visible + details).range(of: Data(marker.utf8)) == nil, "Security code exposed outside private entry")
        let removed = try store.replace(updated, with: renamed, securityCode: .remove)
        try require(try !reopen(scope).hasSavedSecurityCode(for: removed), "Cleared code survived restart")
        let newCode = try store.replace(removed, with: renamed, securityCode: .save(code))
        let different = CompanionVault.Item.card(.init(label: nickname, number: "9" + number, holder: name, month: 10,
                                                      year: 2036, billing: address))
        let newCard = try second.replace(newCode, with: different)
        try require(try !store.hasSavedSecurityCode(for: newCard), "Different card inherited a code")
        let prefix = String(number.prefix(12))
        func mixedCard(_ suffix: String) -> CompanionVault.Item {
            .card(.init(label: nickname, number: prefix + suffix, holder: name, month: 10, year: 2036, billing: address))
        }
        let mixed = try store.add(mixedCard(" １２３４"), savingSecurityCode: code)
        try require(try reopen(scope).list().last?.subtitle == "•••• 1234", "Full-width digits changed the displayed card")
        let equivalent = try second.replace(mixed, with: mixedCard("-1234"))
        try require(try reopen(scope).hasSavedSecurityCode(for: equivalent), "Formatting removed the same card’s code")
        let originalWidth = try store.replace(equivalent, with: mixedCard(" １２３４"))
        try require(try reopen(scope).hasSavedSecurityCode(for: originalWidth), "Digit width changed the card identity")
        let changed = try store.replace(originalWidth, with: mixedCard(" ５６７８"))
        let reopened = reopen(scope)
        try require(try reopened.list().last?.subtitle == "•••• 5678", "Mixed-width replacement showed an old number")
        try require(try !reopened.hasSavedSecurityCode(for: changed), "Mixed-width replacement inherited a code")
        try require(try !reopened.withSavedSecurityCode(for: changed) { delivered.append($0) }, "Old code reached the new card")
        try expect(.changed) { _ = try reopened.withSavedSecurityCode(for: originalWidth) { delivered.append($0) } }
        try require(delivered == [code, code, marker], "Code was delivered after card replacement")
        print("  companion vault OK (private card codes, encrypted entries, scope, purpose, restart, rotation, stale files, conflicting writers)")
    }
}
