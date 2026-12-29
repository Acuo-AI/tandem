import Foundation

extension ChatStore {
    func refreshNativeTaskDeliveries() {
        guard let local = repository as? LocalChatRepository else { return }
        nativeTaskResultDeliveries = (try? local.taskResultDeliveries()) ?? nativeTaskResultDeliveries
        refreshNativeTaskLibrarySaves()
    }

    private func refreshNativeTaskLibrarySaves() {
        guard let local = repository as? LocalChatRepository, let saves = try? local.taskLibrarySaves(),
              saves != nativeTaskLibrarySaves else { return }
        nativeTaskLibrarySaves = saves
        reloadArtifacts()
    }

    @discardableResult
    func deliverNativeTaskMessages(_ updates: [NativeTaskMessageUpdate], now: Date = Date()) -> Bool {
        guard let local = repository as? LocalChatRepository else { return false }
        var delivered = false
        var attempted = false
        var seen: Set<UUID> = []
        for update in updates {
            guard let id = update.referenceID, seen.insert(id).inserted,
                  !(nativeTaskResultDeliveries.keys.contains(id) && nativeTaskLibrarySaves.contains(id)) else { continue }
            attempted = true
            guard let posts = try? local.deliverTaskMessages(id: id, now: now) else {
                if let nativeTaskTracker { Task { await nativeTaskTracker.deliveryFailed() } }
                continue
            }
            for post in posts {
                noteDeliveredConversation(post)
                companionReactions.delivered(post, thread: companionThreadID)
                delivered = true
            }
        }
        if delivered { refreshNativeTaskDeliveries() } else if attempted { refreshNativeTaskLibrarySaves() }
        return reconcileDeliveredMessages() || delivered
    }

    func deliverNativeTasks(conversationID: String) {
        let references = ((try? nativeTaskRepository?.taskReferences(conversationID: conversationID)) ?? nil) ?? []
        deliverNativeTaskMessages(references.map {
            NativeTaskMessageUpdate(conversationID: conversationID, messageID: $0.origin.assistantMessageID, blocks: [], referenceID: $0.id)
        })
    }

    func noteDeliveredConversation(_ post: NativeTaskDeliveredPost) {
        if let index = conversations.firstIndex(where: { $0.id == post.conversationID }) {
            conversations[index].updatedAt = max(conversations[index].updatedAt, post.message.createdAt)
            conversations[index].isPersisted = true
            if keepsRunningInMenuBar && isCompanionThread(post.conversationID) {
                loadMessagesIfNeeded(post.conversationID)
            }
        } else if let stored = try? repository?.listConversations().first(where: { $0.id == post.conversationID }) {
            conversations.insert(stored, at: 0)
        }
    }

    func showUnloadedConversation(_ id: String) {
        guard selectedID == id, conversations.contains(where: { $0.id == id && $0.isPersisted && $0.messages.isEmpty }) else { return }
        loadMessagesIfNeeded(id)
    }

    @discardableResult
    func reconcileDeliveredMessages() -> Bool {
        guard let local = repository as? LocalChatRepository else { return false }
        if let selectedID, conversations.contains(where: { $0.id == selectedID && $0.isPersisted && $0.messages.isEmpty }) {
            loadMessagesIfNeeded(selectedID)
        }
        let loaded = Set(conversations.filter { !$0.messages.isEmpty }.map(\.id))
        guard !loaded.isEmpty, let stored = try? local.deliveredMessages(conversationIDs: loaded) else { return false }
        var placed = false
        var ordinals: [String: [UUID: Int]] = [:]
        for entry in stored {
            guard let index = conversations.firstIndex(where: { $0.id == entry.post.conversationID }) else { continue }
            if entry.post.message.delivery?.finished == true, let id = entry.post.completedReplyID,
               let reply = conversations[index].messages.firstIndex(where: { $0.id == id && $0.state == .interrupted &&
                   $0.failure == LocalChatRepository.closedBeforeAnswer && $0.text.isEmpty }) {
                conversations[index].messages[reply].state = .complete
                conversations[index].messages[reply].failure = nil
                if let turn = conversationTurns.firstIndex(where: { $0.assistantMessageID == id && $0.state == .interrupted }) {
                    conversationTurns[turn].state = .complete
                }
                placed = true
            }
            if let position = conversations[index].messages.firstIndex(where: { $0.id == entry.post.message.id }) {
                let shown = conversations[index].messages[position]
                if shown.delivery?.isResult == true, shown.delivery?.referenceID == entry.post.message.delivery?.referenceID,
                   shown.delivery?.finished != entry.post.message.delivery?.finished ||
                   shown.delivery?.needsReview != entry.post.message.delivery?.needsReview || shown.text != entry.post.message.text {
                    conversations[index].messages[position].text = entry.post.message.text
                    conversations[index].messages[position].delivery?.finished = entry.post.message.delivery?.finished == true
                    conversations[index].messages[position].delivery?.needsReview = entry.post.message.delivery?.needsReview
                    placed = true
                }
                continue
            }
            let conversationID = entry.post.conversationID
            if ordinals[conversationID] == nil {
                ordinals[conversationID] = (try? local.messageOrdinals(conversationID: conversationID)) ?? [:]
            }
            let known = ordinals[conversationID] ?? [:]
            let messages = conversations[index].messages
            let position = messages.firstIndex { message in (known[message.id] ?? Int.min) > entry.ordinal } ?? messages.endIndex
            conversations[index].messages.insert(entry.post.message, at: position)
            conversations[index].updatedAt = max(conversations[index].updatedAt, entry.post.message.createdAt)
            placed = true
        }
        return placed
    }

    func deliveredMessageID(for referenceID: UUID) -> UUID? {
        nativeTaskResultDeliveries[referenceID] ?? nil
    }

    var nativeTaskNewFlowIDs: Set<UUID> {
        Set(nativeTaskReferences.map(\.id).filter { !settledBeforeDelivery($0) })
    }

    func settledBeforeDelivery(_ referenceID: UUID) -> Bool {
        guard let entry = nativeTaskResultDeliveries[referenceID] else { return false }
        return entry == nil
    }

    func resultWasDelivered(_ referenceID: UUID) -> Bool {
        deliveredMessageID(for: referenceID) != nil
    }

    func revealDeliveredResult(_ referenceID: UUID, conversationID: String) -> Bool {
        guard let messageID = deliveredMessageID(for: referenceID),
              let conversation = conversations.first(where: { $0.id == conversationID }) else { return false }
        if let message = conversation.messages.first(where: { $0.id == messageID }) {
            guard TranscriptVisibility.shows(message) else { return false }
        } else if nativeTaskReferences.first(where: { $0.id == referenceID })?.snapshot?.state == .failed {
            return false
        }
        if selectedID != conversationID || !(section == .chat || section == .companion) { select(conversationID) }
        pendingHighlightMessageID = messageID
        return true
    }
}

enum TranscriptVisibility {
    static func shows(_ message: Message, in conversation: Conversation?) -> Bool {
        scheduledPrompt(message, in: conversation) || shows(message)
    }

    static func scheduledPrompt(_ message: Message, in conversation: Conversation?) -> Bool {
        message.contentType == .runOrigin && message.role == .user && conversation?.originType == ChatStore.scheduleOriginType
            && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func shows(_ message: Message) -> Bool {
        if message.contentType == .runOrigin { return message.role == .assistant && !message.displayBlocks.isEmpty }
        guard message.role == .assistant, message.state == .complete else { return true }
        let empty = message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return !(empty && message.displayBlocks.isEmpty && message.toolActivities.isEmpty && message.artifacts.isEmpty
                 && message.attachments.isEmpty && message.ask == nil && message.pulse == nil)
    }
}
