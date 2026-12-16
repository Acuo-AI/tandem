import Foundation
import SwiftUI

@MainActor
final class FirstChatSetup: ObservableObject {
    typealias Lookup = @Sendable (String, String, Bool) async throws -> [String]

    @Published private(set) var job: Task<Void, Never>?
    @Published var problem: String?
    private var attempt = UUID()

    func cancel() {
        attempt = UUID()
        job?.cancel()
        job = nil
        problem = nil
    }

    func connect(_ config: ConfigStore, lookup: @escaping Lookup = ConnectionTest.models,
                 advance: @escaping @MainActor (Int) -> Void) {
        cancel()
        let settings = config.nativeDiscoveryConfiguration
        guard NativeChatSettings.validAddress(settings.baseURL) else {
            problem = "Enter the full server address, starting with http:// or https:// and ending in /v1."
            return
        }
        let revision = config.serverRevision
        let id = attempt
        let nearby = config.activeNativeProfile?.nearby == true
        job = Task { [weak self] in
            defer { if self?.attempt == id { self?.job = nil } }
            do {
                let models = try await lookup(settings.baseURL, settings.apiKey, nearby)
                guard let self, id == self.attempt, !Task.isCancelled, revision == config.serverRevision else { return }
                guard !models.isEmpty else {
                    self.problem = ModelSettingsCopy.empty
                    return
                }
                config.prepareModelSelection()
                config.cacheDiscoveredModels(models)
                if let only = models.first, models.count == 1 {
                    if config.nativeResolved?.model != only {
                        config.updateActiveNativeProfile {
                            $0.selectedModel = only
                            $0.selectionBasis = .recommended
                        }
                    }
                    advance(2)
                } else {
                    advance(1)
                }
            } catch {
                guard let self, id == self.attempt, !Task.isCancelled, revision == config.serverRevision else { return }
                let state = ModelDiscoveryState.classify(error)
                if case .failed = state {
                    self.problem = "Couldn’t load models. Check the address and API key, then try again."
                } else {
                    self.problem = ModelSettingsCopy.discoveryMessage(state)
                }
            }
        }
    }

    static func back(from step: Int, profile: NativeEndpointProfile?) -> Int {
        step == 2 && profile?.discoveredModels.count != 1 ? 1 : 0
    }

    static func shouldSaveImage(_ draft: ImageServerDraft, check: ImageServerCheck, config: ConfigStore) -> Bool {
        guard let value = draft.value, config.envOverride(NativeImageTools.configKey) == nil else { return false }
        if value.isEmpty { return true }
        guard check.address == draft.address(in: config), case .success = check.result else { return false }
        return true
    }

    static let question = "What’s worth doing first? Ask me what’s on my list, then help me choose one thing to start."

    static func offerQuestion(in store: ChatStore) {
        if store.isCompanionThread(store.selectedID) || store.section == .scheduled || store.section == .tasks {
            store.newConversation()
        } else {
            store.section = .chat
        }
        guard !store.generating, store.draft.isEmpty, store.attachments.isEmpty,
              store.conversations.allSatisfy({ $0.messages.isEmpty }),
              !store.isCompanionThread(store.selectedID) else { return }
        store.showFirstQuestion = true
        store.focusTick &+= 1
    }
}
