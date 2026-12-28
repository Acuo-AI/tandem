import Foundation
import Darwin

@MainActor
struct NativeMCPServiceIndex {
    let store: any NativeCredentialStore
    let list: String
    let folder: String
    private static var holdingLock = false

    static func coordinated<T>(_ action: () throws -> T) throws -> T {
        if holdingLock { return try action() }
        let descriptor = open(AppLocations.serviceLockFile.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw NativeCredentialError.write }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0 else { throw NativeCredentialError.write }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw NativeCredentialError.write }
        }
        holdingLock = true
        defer {
            holdingLock = false
            flock(descriptor, LOCK_UN)
        }
        return try action()
    }

    private func entries() throws -> Set<String> {
        guard let value = try store.readForStartup(for: list) else { return [] }
        return try JSONDecoder().decode(Set<String>.self, from: Data(value.utf8))
    }

    private func write(_ entries: Set<String>) throws {
        let data = try JSONEncoder().encode(entries.sorted())
        try store.set(entries.isEmpty ? nil : String(decoding: data, as: UTF8.self), for: list)
    }

    private func key(_ id: String) -> String { folder + ":" + id }

    private func references(_ entry: String, _ id: String) -> Bool {
        entry == id || entry.hasSuffix(":" + id)
    }

    @discardableResult
    func remember(_ id: String, save: () throws -> Void = {}) throws -> Bool {
        var held = try entries()
        let added = !held.contains(id) && held.insert(key(id)).inserted
        if added { try write(held) }
        do { try save() }
        catch {
            if added { withdraw(id) }
            throw error
        }
        return added
    }

    func withdraw(_ id: String) {
        guard var held = try? entries(), held.remove(key(id)) != nil else { return }
        try? write(held)
    }

    func forget(_ id: String) {
        guard let held = try? entries() else { return }
        let remaining = held.filter { !references($0, id) }
        if remaining != held { try? write(remaining) }
    }

    func release(_ id: String) throws -> Bool {
        var held = try entries()
        guard held.remove(key(id)) != nil else { return false }
        if !held.contains(where: { references($0, id) }) { return true }
        try write(held)
        return false
    }

    func prune(keeping ids: Set<String>, remove: (String) throws -> Void) {
        guard let held = try? entries() else { return }
        let prefix = folder + ":"
        var remaining = held
        for entry in held where entry.hasPrefix(prefix) {
            let id = String(entry.dropFirst(prefix.count))
            guard UUID(uuidString: id) != nil, !ids.contains(id) else { continue }
            let shared = held.contains { $0 != entry && references($0, id) }
            if !shared {
                do { try remove(id) } catch { continue }
            }
            remaining.remove(entry)
        }
        if remaining != held { try? write(remaining) }
    }
}
