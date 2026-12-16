import Foundation

struct PassageInspection: Identifiable {
    let id: String
    let chat: String
    let original: PassageCatalog.Location?
}

extension NativeConversationTurn {
    var passageBoundary: PassageCatalog.Boundary {
        .init(messageID: userMessageID, projectID: noteProjectID)
    }
}

extension PassageCatalog {
    func current(_ sources: [PulseSource], in chat: String, through: Boundary) async -> Bool {
        for source in sources {
            guard (try? open(source.url, in: chat, through: through, preview: false)) != nil else { return false }
        }
        return true
    }

    func inspect(_ url: String, chat: String) async -> Location? {
        try? open(url, in: chat)
    }
}

extension ChatStore {
    func passageEmbeddings(enabled: Bool) -> PassageCatalog.Embeddings? {
        let model = nativeMemoryService?.embeddingsModelName
        let endpoint = Self.memoryServiceKey(nativeMemoryService)
        return PassageCatalog.Embeddings(nativeMemoryService, enabled: enabled && nativeMemorySettings.enabled) { [weak self] in
            await MainActor.run {
                guard let self else { return false }
                return self.nativeMemorySettings.enabled && self.nativeMemoryService?.embeddingsModelName == model
                    && ChatStore.memoryServiceKey(self.nativeMemoryService) == endpoint
            }
        }
    }

    func filePassages(_ text: String, turn: NativeConversationTurn, memoryEnabled: Bool) async -> KnowledgeGrounding.Assembly? {
        guard turn.companionEvent == nil, !text.isEmpty, let local = repository as? LocalChatRepository else { return nil }
        let catalog = PassageCatalog(repository: local)
        do {
            let previous = askedBefore(turn.userMessageID, conversationID: turn.conversationID)
            return try await catalog.find(text, in: turn.conversationID, through: turn.passageBoundary,
                                          previous: previous, embeddings: passageEmbeddings(enabled: memoryEnabled))
        } catch is CancellationError {
            return nil
        } catch {
            return KnowledgeGrounding.Assembly(block: "File search did not finish. If the answer needs files, say so and use the available direct reads.", sources: [])
        }
    }

    func inspectPassage(_ url: String) {
        guard let local = repository as? LocalChatRepository, let id = selectedID else { return }
        Task {
            let original = await PassageCatalog(repository: local).inspect(url, chat: id)
            guard selectedID == id else { return }
            inspectedPassage = PassageInspection(id: url, chat: id, original: original)
        }
    }
}
