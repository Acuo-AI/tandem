import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import OpenDirectory
import Security
import Synchronization

enum VaultSession {
    static func owner() throws -> UUID {
        let node = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication))
        let record = try node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(),
                                     attributes: [kODAttributeTypeGUID, kODAttributeTypeUniqueID])
        guard let value = try record.values(forAttribute: kODAttributeTypeGUID).first as? String,
              let owner = UUID(uuidString: value),
              try record.values(forAttribute: kODAttributeTypeUniqueID).first as? String == String(geteuid()) else {
            throw CompanionVault.Failure.unavailable
        }
        return owner
    }

    static var unlocked: Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any],
              info[kCGSessionOnConsoleKey as String] as? Bool == true,
              info[kCGSessionLoginDoneKey as String] as? Bool == true,
              (info[kCGSessionUserIDKey as String] as? NSNumber)?.uint32Value == geteuid() else { return false }
        return info["CGSSessionScreenIsLocked"] == nil || info["CGSSessionScreenIsLocked"] as? Bool == false
    }
}

protocol VaultKeyStorage: Sendable {
    func read(_ account: String) throws -> CompanionVault.Head?
    func write(_ head: CompanionVault.Head, account: String, creating: Bool, authorize: () throws -> Void) throws
}

struct VaultKeychain: VaultKeyStorage {
    typealias Failure = CompanionVault.Failure
    private let service: String
    private var protection: CFString { kSecAttrAccessibleWhenUnlockedThisDeviceOnly }

    init(service: String = "org.displacedforest.tandem.vault") {
        AppLocations.refuseRealKeychain()
        self.service = service
    }

    private struct Contents: Codable, VaultPrivateValue {
        let key: Data
        let version: CompanionVault.Version?
    }

    private struct Box: Codable, VaultPrivateValue {
        let privateHandle: Data
        let publicPoint: Data
        let sealed: Data
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecUseDataProtectionKeychain as String: !SecureEnclave.isAvailable]
    }

    private func wrappingKey(_ device: SecureEnclave.P256.KeyAgreement.PrivateKey, _ peer: P256.KeyAgreement.PublicKey,
                             context: Data) throws -> SymmetricKey {
        let secret = try device.sharedSecretFromKeyAgreement(with: peer)
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(service.utf8), sharedInfo: context, outputByteCount: 32)
    }

    private func protect(_ bytes: Data, account: String) throws -> Data {
        guard SecureEnclave.isAvailable else { return bytes }
        guard let access = SecAccessControlCreateWithFlags(nil, protection, .privateKeyUsage, nil) else { throw Failure.unavailable }
        let device = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let peer = P256.KeyAgreement.PrivateKey().publicKey
        let context = Data(account.utf8)
        let key = try wrappingKey(device, peer, context: context)
        guard let sealed = try AES.GCM.seal(bytes, using: key, authenticating: context).combined else { throw Failure.invalid }
        return try PropertyListEncoder().encode(Box(privateHandle: device.dataRepresentation, publicPoint: peer.rawRepresentation, sealed: sealed))
    }

    private func unprotect(_ bytes: Data, account: String) throws -> Data {
        guard SecureEnclave.isAvailable else { return bytes }
        let box = try PropertyListDecoder().decode(Box.self, from: bytes)
        let device = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: box.privateHandle)
        let peer = try P256.KeyAgreement.PublicKey(rawRepresentation: box.publicPoint)
        let context = Data(account.utf8)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: box.sealed), using: wrappingKey(device, peer, context: context),
                                authenticating: context)
    }

    func read(_ account: String) throws -> CompanionVault.Head? {
        var matching = query(account)
        matching[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = NativeKeychainOperations().read(matching as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = value as? Data else { throw Failure.unavailable }
        let decoded = try PropertyListDecoder().decode(Contents.self, from: unprotect(bytes, account: account))
        guard decoded.key.count == 32, decoded.version.map({ $0.digest.count == 32 }) ?? true else { throw Failure.invalid }
        return .init(key: SymmetricKey(data: decoded.key), version: decoded.version)
    }

    func write(_ head: CompanionVault.Head, account: String, creating: Bool, authorize: () throws -> Void) throws {
        let data = try head.key.withUnsafeBytes { try PropertyListEncoder().encode(Contents(key: Data($0), version: head.version)) }
        let protected = try protect(data, account: account)
        guard try unprotect(protected, account: account) == data else { throw Failure.invalid }
        var matching = query(account)
        let status: OSStatus
        try authorize()
        if creating {
            matching[kSecAttrLabel as String] = "Tandem Vault"
            matching[kSecValueData as String] = protected
            if !SecureEnclave.isAvailable { matching[kSecAttrAccessible as String] = protection }
            status = NativeKeychainOperations().add(matching as CFDictionary, nil)
        } else {
            status = NativeKeychainOperations().update(matching as CFDictionary, [kSecValueData as String: protected] as CFDictionary)
        }
        guard status == errSecSuccess else { throw status == errSecDuplicateItem ? Failure.changed : Failure.unavailable }
    }
}

final class VaultAccess: CompanionVaultAuthority {
    typealias Vault = CompanionVault
    typealias Failure = Vault.Failure
    let scope: Vault.Scope
    private let storage: any VaultKeyStorage
    private let allowed: @Sendable () -> Bool
    private let active = Mutex(true)
    private let root: URL
    let account: String

    init(scope: Vault.Scope, root: URL, storage: any VaultKeyStorage, allowed: @escaping @Sendable () -> Bool) {
        self.scope = scope
        self.root = root
        self.storage = storage
        self.allowed = allowed
        account = Self.account(for: scope)
    }

    static func account(for scope: Vault.Scope) -> String {
        let name = scope.owner.uuidString + "." + scope.companion.uuidString
        return SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var directory: URL { root.appendingPathComponent(account, isDirectory: true) }
    var store: CompanionVaultStore { .init(directory: directory, scope: scope, authority: self) }

    func revoke() { active.withLock { $0 = false } }

    func verify() throws {
        guard active.withLock({ $0 }), !Task.isCancelled, allowed() else { throw Failure.locked }
    }

    func enrolled() throws -> Bool {
        try verify()
        let saved = try storage.read(account)
        try verify()
        if saved != nil { return true }
        guard !FileManager.default.fileExists(atPath: directory.path) else { throw Failure.unavailable }
        return false
    }

    func enroll() throws {
        try verify()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try exclusive {
            guard try !enrolled() else { throw Failure.changed }
            let initial = Vault.Head.empty()
            try verify()
            try storage.write(initial, account: account, creating: true, authorize: verify)
            guard try current(for: scope) == initial else { throw Failure.unavailable }
        }
    }

    func current(for target: Vault.Scope) throws -> Vault.Head {
        guard target == scope else { throw Failure.locked }
        try verify()
        guard let head = try storage.read(account) else { throw Failure.unavailable }
        try verify()
        return head
    }

    func commit(_ next: Vault.Head, replacing previous: Vault.Head, for target: Vault.Scope) throws {
        try exclusive {
            guard try current(for: target) == previous else { throw Failure.changed }
            try verify()
            try storage.write(next, account: account, creating: false, authorize: verify)
            guard try current(for: target) == next else { throw Failure.unavailable }
        }
    }

    private func exclusive(_ work: () throws -> Void) throws {
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw Failure.unavailable }
        defer { flock(fd, LOCK_UN) }
        try work()
    }
}
