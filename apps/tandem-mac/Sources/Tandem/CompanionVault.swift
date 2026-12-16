import CryptoKit
import Foundation

protocol CompanionVaultAuthority: Sendable {
    func current(for scope: CompanionVault.Scope) throws -> CompanionVault.Head
    func commit(_ next: CompanionVault.Head, replacing previous: CompanionVault.Head, for scope: CompanionVault.Scope) throws
}

protocol VaultPrivateValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}

extension VaultPrivateValue {
    var description: String { "<private>" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

enum CompanionVault {
    struct Scope: Hashable, Sendable {
        let owner: UUID
        let companion: UUID
    }

    struct Version: Codable, Equatable, Sendable {
        let id: UUID
        let digest: Data
    }

    struct Head: Equatable, Sendable, VaultPrivateValue {
        let key: SymmetricKey
        let version: Version?

        static func empty() -> Self {
            Self(key: SymmetricKey(size: .bits256), version: nil)
        }
    }

    struct Selection: Codable, Hashable, Sendable {
        let id: UUID
        let revision: UUID
    }

    enum Failure: Error, Equatable {
        case locked
        case changed
        case wrongUse
        case invalid
        case unavailable
    }

    enum Use: Codable, Equatable, Sendable, VaultPrivateValue {
        case login(origin: String)
        case payment
        case contact
    }

    struct Login: Codable, Equatable, Sendable, VaultPrivateValue {
        let origin: String
        let username: String
        let password: String
        let label: String
    }

    struct Address: Codable, Equatable, Sendable, VaultPrivateValue {
        let line1: String
        let line2: String
        let city: String
        let region: String
        let postalCode: String
        let country: String
    }

    struct Card: Codable, Equatable, Sendable, VaultPrivateValue {
        let label: String
        let number: String
        let holder: String
        let month: Int
        let year: Int
        let billing: Address?

        var digits: String {
            number.unicodeScalars.compactMap { scalar -> String? in
                guard scalar.properties.numericType == .decimal, let value = scalar.properties.numericValue else { return nil }
                return String(Int(value))
            }.joined()
        }
    }

    enum SecurityCodeChange: Sendable, VaultPrivateValue {
        case keep
        case remove
        case save(String)
    }

    struct Contact: Codable, Equatable, Sendable, VaultPrivateValue {
        let label: String
        let name: String
        let addresses: [Address]
        let phones: [String]
        let emails: [String]
    }

    struct Summary: Codable, Equatable, Sendable, VaultPrivateValue {
        let selection: Selection
        let use: Use
        let title: String
        let subtitle: String
    }

    enum Item: Codable, Equatable, Sendable, VaultPrivateValue {
        case login(Login)
        case card(Card)
        case contact(Contact)

        func summary(for selection: Selection) throws -> Summary {
            switch self {
            case .login(let login):
                guard !login.origin.isEmpty else { throw Failure.invalid }
                return Summary(selection: selection, use: .login(origin: login.origin),
                               title: login.label.isEmpty ? login.origin : login.label, subtitle: login.username)
            case .card(let card):
                let digits = card.digits
                guard digits.count > 4 else { throw Failure.invalid }
                return Summary(selection: selection, use: .payment, title: card.label, subtitle: "•••• " + digits.suffix(4))
            case .contact(let contact):
                return Summary(selection: selection, use: .contact, title: contact.label, subtitle: contact.name)
            }
        }
    }
}
