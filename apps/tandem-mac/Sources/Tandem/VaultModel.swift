import AppKit
import Foundation
import SwiftUI

extension VaultAccess {
    static var localRoot: URL { AppLocations.current.dataRoot.appendingPathComponent("Vault", isDirectory: true) }

    static func hasLocalFiles(thread: String) -> Bool {
        guard !AppLocations.isHeadless, VaultSession.unlocked, let companion = UUID(uuidString: thread),
              FileManager.default.fileExists(atPath: localRoot.path), let owner = try? VaultSession.owner() else { return false }
        let name = account(for: .init(owner: owner, companion: companion))
        return FileManager.default.fileExists(atPath: localRoot.appendingPathComponent(name).path)
    }

    static func local(thread: String, repository: any ChatRepository, root: URL) throws -> VaultAccess {
        guard !AppLocations.isHeadless, VaultSession.unlocked, let companion = UUID(uuidString: thread) else {
            throw CompanionVault.Failure.locked
        }
        let scope = CompanionVault.Scope(owner: try VaultSession.owner(), companion: companion)
        return VaultAccess(scope: scope, root: root, storage: VaultKeychain()) {
            guard VaultSession.unlocked,
                  let live = try? repository.conversation(originType: ChatStore.companionThreadOriginType,
                                                           originID: ChatStore.companionThreadOriginID) else { return false }
            return live.id == thread
        }
    }
}

@MainActor
final class VaultModel: ObservableObject {
    enum Page { case loading, setup, ready, locked, unavailable, changed }
    enum Action: Sendable {
        case show
        case enroll
        case edit(CompanionVault.Summary)
        case save(VaultEntry)
        case remove(CompanionVault.Selection)
        case prefer(CompanionVault.Selection?, previous: CompanionVault.Selection?)
    }

    struct Result: Sendable, VaultPrivateValue {
        var catalog: CompanionVaultStore.Catalog?
        var entry: VaultEntry?
        var saved: CompanionVault.Selection?
    }

    @Published private(set) var page = Page.loading
    @Published private(set) var catalog = CompanionVaultStore.Catalog()
    @Published private(set) var busy = false
    @Published var category = VaultCategory.all
    @Published var query = ""
    @Published var editor: VaultEntry?
    @Published var focus: CompanionVault.Selection?
    private var access: VaultAccess?
    private var request: Task<Void, Never>?
    private var generation = UUID()
    private let fixture: (() -> VaultAccess)?

    init(fixture: (() -> VaultAccess)? = nil) {
        self.fixture = fixture
    }

    func clear(_ next: Page = .locked) {
        generation = UUID()
        request?.cancel()
        request = nil
        access?.revoke()
        access = nil
        busy = false
        editor = nil
        focus = nil
        query = ""
        catalog = .init()
        page = next
    }

    func open(_ store: ChatStore) {
        clear(.loading)
        if let fixture {
            access = fixture()
            perform(.show)
            return
        }
        guard !AppLocations.isHeadless, !store.isResettingCompanion,
              let thread = store.companionThreadID, let repository = store.repository else {
            page = .unavailable
            return
        }
        let root = VaultAccess.localRoot
        let start = generation
        request = Task {
            do {
                let candidate = try await Task.detached {
                    try VaultAccess.local(thread: thread, repository: repository, root: root)
                }.value
                guard generation == start, thread == store.companionThreadID, !store.isResettingCompanion else {
                    candidate.revoke()
                    return
                }
                access = candidate
                perform(.show)
            } catch {
                if generation == start { fail(error) }
            }
        }
    }

    func perform(_ action: Action) {
        guard !busy, let access else { return }
        busy = true
        let start = generation
        request = Task {
            do {
                let result = try await Task.detached { try Self.run(action, using: access) }.value
                guard generation == start else { return }
                busy = false
                if let catalog = result.catalog {
                    self.catalog = catalog
                    page = .ready
                    if let selection = result.saved {
                        focus = selection
                        if !catalog.rows(category, matching: query).contains(where: { $0.selection == selection }) {
                            query = ""
                            if !catalog.rows(category).contains(where: { $0.selection == selection }) { category = .all }
                        }
                    }
                } else if result.entry == nil {
                    page = .setup
                }
                editor = result.entry
            } catch {
                if generation == start { fail(error) }
            }
        }
    }

    private func fail(_ error: Error) {
        switch error as? CompanionVault.Failure {
        case .locked: clear(.locked)
        case .changed: clear(.changed)
        default: clear(.unavailable)
        }
    }

    nonisolated static func run(_ action: Action, using access: VaultAccess) throws -> Result {
        try access.verify()
        let store = access.store
        var result = Result()
        switch action {
        case .show:
            if try !access.enrolled() { return result }
        case .enroll: try access.enroll()
        case .edit(let row):
            result.entry = try VaultEntry(row, store: store)
        case .save(let draft):
            result.saved = try draft.save(in: store)
        case .remove(let ref):
            try store.remove(ref)
        case .prefer(let chosen, let previous):
            try store.prefer(chosen, replacing: previous)
        }
        if result.entry == nil { result.catalog = try store.catalog() }
        try access.verify()
        return result
    }
}
