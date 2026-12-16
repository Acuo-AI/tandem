import Foundation

@MainActor
enum NativeHistorySelftest {
    typealias Chat = NativeChatCompactionSelftest
    static let require = NativeTaskFixture.require

    static func fit() throws {
        let source = UUID()
        let optional = UUID()
        let opening = NativeChatMessage(role: "system", content: String(repeating: "r", count: 700))
        let early = NativeChatMessage(role: "user", content: "Ask before sending.", historyID: source)
        let older = NativeChatMessage(role: "user", content: String(repeating: "x", count: 1600), historyID: optional)
        let call = NativeChatToolCall(id: "a", name: "read", arguments: "{}")
        let recent = [NativeChatMessage(role: "user", content: "Can you check?", historyID: UUID()),
                      NativeChatMessage(role: "assistant", content: "", toolCalls: [call]),
                      NativeChatMessage(role: "tool", content: "Done", toolCallID: call.id),
                      NativeChatMessage(role: "user", content: NativeToolLoop.plainAnswerInstruction)]
        let messages = [opening, early, older, NativeChatMessage(role: "assistant", content: "OK")] + recent
        let result = try NativeHistoryFit.prepare(messages, required: [source], rules: 400) {
            NativeChatBudget.measure($0, ruleBytes: 400, window: .reported(660), outputTokens: nil)
        }
        try require(result.missing == [optional] && result.history == [opening, early] + recent && !result.budget.over,
                    "Fitting the final prompt keeps a waiting source, live instructions, the request and both parts of its call")
        let forced = try? NativeHistoryFit.prepare(messages, required: [source, optional], rules: 400) {
            NativeChatBudget.measure($0, ruleBytes: 400, window: .reported(660), outputTokens: nil)
        }
        try require(forced == nil, "Required material is never clipped to make a smaller request")
    }

    static func delegated() throws {
        let question = "Assignment:\nReview the stock sheet."
        let opening = NativeTaskGenerationMessage(role: "system", content: "Use the saved sheet.")
        let summary = NativeTaskGenerationMessage(role: "user", content: "Earlier checks identified the date.")
        let call = NativeChatToolCall(id: "one", name: "lookup", arguments: "{}")
        let batch = [NativeTaskGenerationMessage(role: "assistant", content: "", toolCalls: [call]),
                     NativeTaskGenerationMessage(role: "tool", content: "Friday", toolCallID: call.id)]
        let held = NativeDelegatedHistory(assignment: question, waiting: batch)
        let reduced = try held.restoring([opening, summary])
        try require(reduced.contains { $0.role == "user" && $0.content == question } && Array(reduced.suffix(2)) == batch,
                    "The host restores the assignment and the complete outstanding call after a summary")
        try require(try held.restoring(reduced) == reduced, "Rechecking at dispatch does not duplicate calls or instructions")
        try require(try held.restoring([opening, summary, batch[1]]) == reduced, "An orphaned receipt is reunited with the actual call")
        let stray = NativeTaskGenerationMessage(role: "tool", content: "unexpected", toolCallID: "unknown")
        try require((try? held.restoring([opening, stray])) == nil, "An unrelated orphaned tool result cannot be sent")
    }

    static func finalRequest() async throws {
        let attempts = CompanionTalkBox(0)
        let harness = try Chat.sized(summaries: attempts, size: CompanionTalkBox(0), summary: CompanionTalkBox("cut"))
        let store = harness.store
        defer { store.conversationTurnLoop?.cancel() }
        let chat = try await Chat.opened(harness)
        guard let room = store.lastChatBudgets[chat.id]?.room else { throw NativeTaskFixture.Failure.assertion("A known model window") }
        let earlier = String(repeating: "a", count: room / 2)
        let current = String(repeating: "b", count: room / 2)
        try await Chat.say(harness, earlier, in: chat.id)
        try await Chat.say(harness, current, in: chat.id)
        guard let loss = store.historyLosses[chat.id], let sent = Chat.requests(harness, summaries: false).last else {
            throw NativeTaskFixture.Failure.assertion("A failed summary and actual omission have a recovery action")
        }
        try require(attempts.value > 0 && !loss.reviewed && sent.messages.contains(where: { $0.content == current }) &&
                    !sent.messages.contains(where: { $0.content == earlier }) && Chat.cost(sent) <= room,
                    "The actual request omits only earlier exchanges, after a summary attempt")
        let stored = try harness.repository.messages(conversationID: chat.id)
        try require(stored.contains { $0.text == earlier } && stored.contains { $0.id == loss.first }, "The transcript still has the source")
        store.reviewHistory(chat.id)
        store.loadChatCheckpoints()
        try require(store.historyLosses[chat.id]?.reviewed == true && store.pendingHighlightMessageID == loss.first,
                    "Review opens the first missing message and survives reopening")
        let before = Chat.requests(harness, summaries: false).count
        let huge = String(repeating: "more ", count: room / 4) + "end"
        store.draft = huge
        store.send()
        try await NativeSessionFixture.eventually("An oversized request returns to its composer") {
            store.selected?.messages.last?.failure == NativeHistoryFit.tooLarge && store.turnExecutions.isEmpty
        }
        try require(store.draft == huge, "The composer retains the unsent request")
        try require(Chat.requests(harness, summaries: false).count == before, "No partial request reached the model")
        try require(try harness.repository.messages(conversationID: chat.id).contains { $0.text == huge }, "The transcript retains the full request")
        let other = try Chat.chat(harness)
        try require(store.historyLosses[other] == nil, "Other chats have no notice")
    }

    static func companionLoss() async throws {
        typealias Companion = NativeCompanionCompactionSelftest
        let attempts = CompanionTalkBox(0)
        let harness = try Companion.harness(summaries: attempts, fails: CompanionTalkBox(true))
        let store = harness.store
        let id = harness.threadID
        defer { store.conversationTurnLoop?.cancel() }
        _ = try await Companion.opened(harness)
        guard let room = store.lastChatBudgets[id]?.room else { throw NativeTaskFixture.Failure.assertion("A known window") }
        let earlier = String(repeating: "x", count: room / 2)
        let next = String(repeating: "y", count: room / 2)
        try await Companion.say(harness, earlier)
        try await Companion.say(harness, next)
        try require(attempts.value > 0 && store.historyLosses[id]?.reviewed == false && store.summaryStatus(id) == nil,
                    "The panel can show recovery without adding narration to the companion conversation")
        let record = harness.transport.records.last { $0.user == next }
        try require(record?.messages.contains(where: { $0.content == earlier }) == false,
                    "Recovery follows an actual omission from the companion request")
        store.reviewHistory(id)
        try require(store.pendingHighlightMessageID == store.historyLosses[id]?.first, "Review leads back to the companion source")
    }

    static let ceiling = 8192

    static func fixture(_ transport: SelfTestNativeTransport, bridge: SelfTestNativeTransport? = nil,
                        storage: NativeAttachmentStore = NativeAttachmentStore()) throws -> ChatStore {
        let options = NativeChatRequestOptions(topLevel: [], kwargs: [], streamingOverride: nil, contextCeiling: ceiling)
        let chat = NativeChatConfig(baseURL: URL(string: "https://chat.example/v1")!, apiKey: nil,
                                    model: "history-model", chatTemplateKwargs: nil, options: options)
        let vision = VisionBridgeConfig(baseURL: URL(string: "https://images.example/v1")!, apiKey: nil, model: "image-model")
        return ChatStore(nativeConfig: chat, nativeTransport: transport, repository: try LocalChatRepository(inMemory: true),
                         nativeCapabilityOverrides: [chat.model: bridge == nil ? .vision : .textOnly],
                         visionBridgeConfig: bridge == nil ? nil : vision, visionBridgeTransportFactory: { _ in bridge ?? transport },
                         attachmentStore: storage, artifactPersistenceEnabled: false)
    }

    enum AfterSend { case shorten, switchChats, anotherReply, newText }

    static func failedReply(_ next: AfterSend) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chat = SelfTestNativeTransport()
        let store = try fixture(chat, storage: NativeAttachmentStore(directory: directory))
        defer { store.conversationTurnLoop?.cancel() }
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureCompanionThread()
        guard let id = store.companionThreadID else { throw NativeTaskFixture.Failure.assertion("A companion conversation") }
        store.select(id)
        let answer = Message(role: .assistant, text: "The upstairs reading room.")
        let other = Message(role: .assistant, text: "The cafe is downstairs.")
        try MessageReactionsSelftest.place([answer, other], in: store, conversationID: id)
        store.startReply(to: answer)
        let original = PendingReply(messageID: answer.id, quote: answer.text)
        let question = String(repeating: "Check each day. ", count: 1800) + "When does it close?"
        store.draft = question
        if next != .shorten {
            store.addPastedImages([try picture()])
            try require(store.attachments.count == 1, "An image accompanies the reply")
        }
        store.send()
        try require(store.shownPendingReply == nil && store.draft.isEmpty, "The accepted turn consumes its reply")
        let fresh = "Check tomorrow instead."
        switch next {
        case .switchChats:
            store.newConversation()
            store.draft = fresh
        case .anotherReply: store.startReply(to: other)
        case .newText: store.draft = fresh
        case .shorten: break
        }
        try await NativeSessionFixture.eventually("The companion request does not fit") {
            store.conversations.first { $0.id == id }?.messages.last?.failure == NativeHistoryFit.tooLarge && store.turnExecutions.isEmpty
        }
        switch next {
        case .switchChats:
            try require(store.draft == fresh && store.attachments.isEmpty && store.shownPendingReply == nil,
                        "The active chat keeps its own draft")
            store.select(id)
            try require(store.draft == question && store.attachments.count == 1 && store.shownPendingReply == original,
                        "The original text, picture and reply stay together in the companion conversation")
            try require(store.resetDot() && store.companionMarks.pending[id] == nil && store.resetDraft(id).images.isEmpty,
                        "Starting over clears the recovered reply and picture")
        case .anotherReply:
            try require(store.shownPendingReply?.messageID == other.id && store.draft.isEmpty && store.attachments.isEmpty,
                        "A newer reply selection keeps the earlier question and image out")
        case .newText:
            try require(store.draft == fresh && store.attachments.isEmpty && store.shownPendingReply == nil,
                        "A new draft never inherits an earlier quote or picture")
        case .shorten:
            try require(store.draft == question && store.shownPendingReply == original, "The reply bar restores the original quote")
            let shorter = "Is it open late?"
            store.draft = shorter
            try await WindowGuidanceSelftest.sendAndWait(store)
            let expected = MessageReplyCopy.replyLead(answer.text) + "\n\n" + shorter
            let user = store.selected?.messages.last { $0.role == .user }
            try require(store.shownPendingReply == nil && user?.text == shorter &&
                        user.flatMap { store.companionMarks.replies[$0.id] } == MessageReply(answeredID: answer.id, quote: answer.text) &&
                        chat.histories.contains { $0.last(where: { $0.role == "user" })?.content == expected },
                        "The new message and the model request answer the original quote")
        }
    }

    static func picture() throws -> Data {
        let url = try WindowGuidanceSelftest.view(at: 16).imageURL()
        guard let image = Data(base64Encoded: url.components(separatedBy: ",").last ?? "") else {
            throw NativeTaskFixture.Failure.assertion("A pasted picture")
        }
        return image
    }

    static func failedImage(switchFirst: Bool, newDraft: Bool = false) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = NativeAttachmentStore(directory: directory)
        let chat = SelfTestNativeTransport()
        let store = try fixture(chat, storage: storage)
        defer { store.conversationTurnLoop?.cancel() }
        let image = try picture()
        let question = String(repeating: "Check every row. ", count: 1600)
        store.draft = question
        store.addPastedImages([image])
        store.newConversation()
        guard let first = store.selectedID, store.draft == question else {
            throw NativeTaskFixture.Failure.assertion("The first chat adopts the initial draft")
        }
        guard let file = store.attachments.first?.nativeRecord?.fileName else {
            throw NativeTaskFixture.Failure.assertion("The pasted image was saved")
        }
        store.send()
        if newDraft {
            store.draft = "The second picture"
            store.addPastedImages([image])
        }
        let fresh = store.attachments.first?.id
        if switchFirst { store.newConversation() }
        try await NativeSessionFixture.eventually("The first chat rejects a request that will not fit") {
            store.conversations.first { $0.id == first }?.messages.last?.failure == NativeHistoryFit.tooLarge && store.turnExecutions.isEmpty
        }
        if !switchFirst { store.newConversation() }
        store.draft = "Which flowers bloom in April?"
        try await WindowGuidanceSelftest.sendAndWait(store)
        try require(store.selectedID != first && chat.histories.count == 1 && chat.histories[0].flatMap(\.images).isEmpty,
                    "A recovered picture stays out of the next chat")
        store.select(first)
        let expected = newDraft ? "The second picture" : question.trimmingCharacters(in: .whitespacesAndNewlines)
        try require(store.draft == expected && store.attachments.count == 1 && (fresh == nil || store.attachments.first?.id == fresh),
                    "The original chat keeps text and image together without replacing a newer draft")
        guard let pending = store.attachments.first, let copy = pending.nativeRecord?.fileName else {
            throw NativeTaskFixture.Failure.assertion("The draft includes its own image")
        }
        try require(copy != file && storage.image(for: copy) != nil, "The draft uses an independent copy")
        store.removeAttachment(pending.id)
        try require(storage.image(for: file) != nil && storage.image(for: copy) == nil, "Removing the draft leaves the transcript intact")
    }

    static func sharedHistory(bridged: Bool) async throws {
        let chat = SelfTestNativeTransport()
        let vision = bridged ? SelfTestNativeTransport() : nil
        let store = try fixture(chat, bridge: vision)
        store.newConversation()
        defer { store.endWindowSharing(); store.conversationTurnLoop?.cancel() }
        guard let repository = store.repository as? LocalChatRepository, var conversation = store.selected else {
            throw NativeTaskFixture.Failure.assertion("A conversation to share a window in")
        }
        let id = conversation.id
        let pending = Message(role: .user, text: "Ask before changing the file.")
        var answer = Message(role: .assistant, text: "Should I remember that?")
        answer.displayBlocks = [.ruleOffer(NativeRuleOffer(subject: .action(.commands)))]
        let earlier = Message(role: .user, text: "Look up the other table.")
        let call = NativeToolActivity(id: "read", toolID: "notes", name: "notes_lookup", title: "Read notes", round: 1,
                                      request: "{}", result: String(repeating: "r", count: NativeChatBudget.room(ceiling, nil)),
                                      state: .succeeded, confirmationRequired: false)
        conversation.messages = [pending, answer, earlier, Message(role: .assistant, text: "Found it.", toolActivities: [call])]
        try repository.saveConversation(conversation)
        for (index, message) in conversation.messages.enumerated() {
            try repository.saveMessage(message, conversationID: id, ordinal: index)
        }
        store.conversations = [conversation]
        let session = try WindowGuidanceSelftest.begin(store)
        let question = "How can I freeze the top row?"
        store.draft = question
        try await WindowGuidanceSelftest.sendAndWait(store)
        guard let sent = chat.histories.last, let loss = store.historyLosses[id], let frame = try session.current?.imageURL() else {
            throw NativeTaskFixture.Failure.assertion("The shared window reply provides Review when an earlier tool exchange did not fit")
        }
        let visual = (vision ?? chat).histories.last
        try require(visual?.flatMap(\.images) == [frame] && sent.contains { $0.content == question } && sent.contains { $0.content == pending.text },
                    "The latest question, view and pending request reach the intended models")
        try require(!sent.contains { !$0.toolCalls.isEmpty || $0.role == "tool" || $0.content == earlier.text } &&
                    NativeChatBudget.cost(sent) <= NativeChatBudget.room(ceiling, nil) && store.lastChatBudgets[id]?.used == NativeChatBudget.cost(sent),
                    "The complete shared-window request fits with no orphaned tool messages")
        store.reviewHistory(id)
        try require(loss.first == earlier.id && store.pendingHighlightMessageID == earlier.id,
                    "Review leads to the omitted tool exchange in this chat")
        let before = chat.histories.count
        let source = conversation.messages[3].id
        let card = NativeRuleOffer(subject: .action(.commands))
        store.conversations[0].messages[3].displayBlocks = try repository.appendDisplayBlock(.ruleOffer(card), messageID: source) ?? []
        try require(store.waitingRuleSources(id).contains(earlier.id), "The earlier request now has a pending rule")
        let followUp = "Where is that menu?"
        let previous = store.selected?.messages.last
        store.draft = followUp
        store.send()
        guard let reply = store.selected?.messages.last, reply.role == .assistant, reply.id != previous?.id,
              let turn = store.conversationTurns.first(where: { $0.assistantMessageID == reply.id }) else {
            throw NativeTaskFixture.Failure.assertion("The live follow-up was queued")
        }
        let settled: @MainActor (Message?) -> Bool = { message in
            guard let message, message.id == reply.id else { return false }
            return message.state == .interrupted || message.state == .complete
        }
        try require(turn.state == .pending && store.turnExecutions[turn.id] == nil && !settled(reply) && !settled(previous),
                    "A queued follow-up and an earlier reply cannot finish the wait")
        try await NativeSessionFixture.eventually("The live follow-up settles") { settled(store.selected?.messages.last) }
        try require(store.selected?.messages.last?.failure == NativeHistoryFit.tooLarge, "The pending rule source cannot fit")
        try require(store.draft == followUp, "The entire live question is restored to the draft")
        try require(chat.histories.count == before, "The chat receives no partial request")
    }

    static func run() async throws {
        try fit()
        try await failedReply(.shorten)
        try await failedReply(.switchChats)
        try await failedReply(.anotherReply)
        try await failedReply(.newText)
        try await failedImage(switchFirst: false)
        try await failedImage(switchFirst: true)
        try await failedImage(switchFirst: true, newDraft: true)
        try await sharedHistory(bridged: false)
        try await sharedHistory(bridged: true)
        try delegated()
        try await finalRequest()
        try await companionLoss()
        let harness = try Chat.harness(summaries: CompanionTalkBox(0))
        let store = harness.store
        defer { store.conversationTurnLoop?.cancel() }
        let id = try Chat.chat(harness)
        try await Chat.say(harness, Chat.first, in: id)
        guard let chat = store.conversations.firstIndex(where: { $0.id == id }),
              let reply = store.conversations[chat].messages.lastIndex(where: { $0.role == .assistant }) else {
            throw NativeTaskFixture.Failure.assertion("The first answer exists")
        }
        var message = store.conversations[chat].messages[reply]
        let offer = NativeRuleOffer(subject: .action(.commands))
        message.displayBlocks = try harness.repository.appendDisplayBlock(.ruleOffer(offer), messageID: message.id) ?? []
        store.conversations[chat].messages[reply] = message
        try await Chat.say(harness, Chat.second, in: id)
        try require(store.waitingRuleSources(id).count == 1, "The card still refers to one source before compaction")
        try await Chat.type(harness, "/compact", in: id)
        try await Chat.say(harness, "Check the cover.", in: id)
        try require(store.waitingRuleSources(id).count == 1, "The pending source survives compaction and reload")
        let sent = Chat.requests(harness, summaries: false).last?.messages ?? []
        try require(sent.filter { $0.role == "user" && $0.content == Chat.first }.count == 1,
                    "A waiting rule keeps its original message even when the summary omits it")
        store.answerRuleOffer(.decline, messageID: message.id, blockID: offer.blockID, everywhere: { _ in false })
        try await Chat.say(harness, "What next?", in: id)
        try require(Chat.requests(harness, summaries: false).last?.messages.contains { $0.content == Chat.first } == false,
                    "After the decision, the saved summary suffices")
    }
}
