import Foundation

@MainActor
enum SendArrivalSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Send arrival: " + message) }
    }

    static func run() async throws {
        try rules()
        try await store()
    }

    static func rules() throws {
        let sent = UUID()
        let at = Date(timeIntervalSince1970: 1_000)
        let send = ComposerSend(conversationID: "chat", count: 1, messageID: sent, at: at)
        try require(SendArrival.plays(sent, send: send, now: at), "the message just sent fades up into place")
        try require(SendArrival.plays(sent, send: send, now: at.addingTimeInterval(0.4)), "it still plays when its row is drawn a moment later")
        try require(!SendArrival.plays(UUID(), send: send, now: at), "no other message plays it")
        try require(!SendArrival.plays(sent, send: send, now: at.addingTimeInterval(SendArrival.window)),
                    "a row drawn again later, after scrolling away and back or reopening the chat, does not replay it")
        try require(!SendArrival.plays(sent, send: send, now: at.addingTimeInterval(-1)), "a clock that reads before the send plays nothing")
        try require(!SendArrival.plays(sent, send: ComposerSend(), now: at), "history that loads with no send plays nothing")
        try require(!SendArrival.plays(sent, send: ComposerSend(conversationID: "chat", count: 3), now: at),
                    "a send recorded without a message plays nothing")

        try require(!SendArrival.plays(sent, send: send, now: at.addingTimeInterval(0.4), spent: sent),
                    "once it has played, switching chats and coming straight back does not play it again")
        try require(SendArrival.plays(sent, send: send, now: at, spent: UUID()), "an earlier message having played doesn't stop the new one")
        let next = ComposerSend(conversationID: "chat", count: 2, messageID: UUID(), at: at)
        try require(!SendArrival.plays(sent, send: next, now: at), "after a second quick send, only the newest message is the one arriving")
        try require(SendArrival.animation(reduceMotion: true) == nil, "with Reduce Motion the message and the message box change directly")
        try require(SendArrival.animation(reduceMotion: false) != nil, "with motion allowed both settle briefly")
    }

    static func store() async throws {
        let transport = NativeSessionFixtureTransport()
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport,
                              repository: repository, artifactPersistenceEnabled: false)
        store.loadDotProfile()
        store.skipDotSetup()
        store.newConversation()
        let start = store.composerSend

        store.draft = "Wh"
        store.draft = "What should I plant in March?"
        try require(store.composerSend == start, "typing in the message box records no send, so nothing animates")
        store.draft = "Line one\nLine two\nLine three"
        try require(store.composerSend == start, "pasting several lines records no send, so the box grows without animating")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("send-arrival-\(UUID().uuidString).txt")
        try Data("notes".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let attached = Attachment(url: file)
        store.attachments.append(attached)
        try require(store.composerSend == start, "adding an attachment records no send")
        store.attachments.removeAll { $0.id == attached.id }
        try require(store.composerSend == start, "removing an attachment records no send")
        store.draft = "   "
        store.send()
        try require(store.composerSend == start, "a refused send records nothing and plays nothing")

        store.draft = "First line\nSecond line"
        store.send()
        let first = store.composerSend
        let firstUser = store.selected?.messages.last { $0.role == .user }
        try require(first.count == start.count + 1 && first.conversationID == store.selectedID, "an accepted send is recorded once for its chat")
        try require(first.messageID != nil && first.messageID == firstUser?.id && first.at != nil,
                    "the record names the message that was just sent, so only that row fades up")
        try require(store.draft.isEmpty, "the draft clears at once, without waiting on any animation")
        store.draft = "Next thought"
        try require(store.draft == "Next thought" && store.composerSend == first, "typing straight after a send is kept and records nothing")
        store.send()
        let second = store.composerSend
        try require(second.count == first.count + 1 && second.messageID != first.messageID,
                    "a second send right after is its own record for its own message")
        let users = store.selected?.messages.filter { $0.role == .user } ?? []
        try require(users.count == 2 && Set(users.map(\.id)).count == 2, "two quick sends make two messages, never a duplicate")
        try await settle(store, "both replies finish")
    }

    static func settle(_ store: ChatStore, _ label: String) async throws {
        try await NativeSessionFixture.eventually(label) {
            let last = store.conversations.flatMap(\.messages).last { $0.role == .assistant }
            let idle = !store.conversationTurns.contains { $0.state == .pending || $0.state == .running }
            return idle && last?.state == .complete
        }
    }
}
