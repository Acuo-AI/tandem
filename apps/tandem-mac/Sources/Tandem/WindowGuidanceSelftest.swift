import Foundation

final class HeldWindowAnswer: NativeChatTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var reply: AsyncThrowingStream<NativeChatStreamSnapshot, Error>.Continuation?
    private var requests: [NativeChatMessage] = []
    var received: [NativeChatMessage] { lock.withLock { requests } }

    func discoverModels() async throws -> [String] { ["test-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        AsyncThrowingStream { continuation in
            lock.withLock {
                requests += messages.filter { !$0.images.isEmpty }
                reply = continuation
            }
        }
    }

    func finish() {
        let pending = lock.withLock { reply }
        pending?.yield(NativeChatStreamSnapshot(content: "Select View.\n[target 0.25 0.25 0.25 0.25]", toolCalls: [], finishReason: "stop"))
        pending?.finish()
    }
}

@MainActor
enum WindowGuidanceSelftest {
    static func check(_ ok: Bool, _ detail: String) throws {
        if !ok { throw NativeTaskFixture.Failure.assertion(detail) }
    }

    static func view(at y: Int, column: Int = 16, duplicateAt: Int? = nil) -> SharedWindowPixels {
        var data = Data(repeating: 255, count: 64 * 64 * 4)
        func draw(_ left: Int, _ top: Int) {
            for row in 0..<16 {
                for col in 0..<16 {
                    let i = (top + row) * 256 + (left + col) * 4
                    data[i] = UInt8(row)
                    data[i + 1] = UInt8(col)
                }
            }
        }
        draw(column, y)
        if let duplicateAt { draw(duplicateAt, y + 24) }
        return SharedWindowPixels(width: 64, height: 64, stride: 256, bytes: data)
    }

    static func ready(_ test: () -> Bool) async throws {
        for _ in 0..<1000 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NativeTaskFixture.Failure.assertion("Timed out waiting for a shared window answer")
    }

    static func make(_ transport: any NativeChatTransport, bridge: (any NativeChatTransport)? = nil,
                     profile: ModelCapabilityProfile = .vision, attachments: NativeAttachmentStore = NativeAttachmentStore()) async throws -> ChatStore {
        let chat = NativeChatConfig(baseURL: URL(string: "https://chat.example/v1")!, apiKey: nil, model: "test-model", chatTemplateKwargs: nil)
        let config = VisionBridgeConfig(baseURL: URL(string: "https://images.example/v1")!, apiKey: nil, model: "image-model")
        let store = ChatStore(nativeConfig: chat, nativeTransport: transport, repository: try LocalChatRepository(inMemory: true),
                              nativeCapabilityOverrides: [chat.model: profile],
                              visionBridgeConfig: bridge == nil ? nil : config,
                              visionBridgeTransportFactory: { _ in bridge ?? transport }, attachmentStore: attachments)
        await store.connect()
        return store
    }

    static func begin(_ store: ChatStore, windowID: UInt32 = 1, title: String = "Garden plan") throws -> SharedWindow {
        let window = UUID()
        store.activeWindow = window
        guard let origin = store.screenshotTarget(in: window), let route = store.windowGuideRoute else {
            throw NativeTaskFixture.Failure.assertion("Missing a live window destination")
        }
        let session = SharedWindow(origin: origin, route: route, title: title, windowID: windowID, processID: getpid())
        session.ended = { [weak store] in store?.endWindowSharing() }
        store.sharedWindow = session
        session.receive(view(at: 16))
        return session
    }

    static func stillThenLive(limit: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var profile = ModelCapabilityProfile.vision
        profile.maxImagesPerRequest = limit
        let transport = SelfTestNativeTransport()
        let store = try await make(transport, profile: profile, attachments: NativeAttachmentStore(directory: directory))
        let window = UUID()
        store.activeWindow = window
        guard let target = store.screenshotTarget(in: window),
              let png = Data(base64Encoded: try view(at: 40).imageURL().components(separatedBy: ",").last ?? "") else {
            throw NativeTaskFixture.Failure.assertion("Missing the first screenshot")
        }
        let earlier = "Which row has the herbs?"
        store.draft = earlier
        store.addScreenshot(try ScreenshotImage(data: png), to: target)
        store.send()
        try await ready { !store.generating }
        guard let still = transport.histories.last?.flatMap(\.images).first else {
            throw NativeTaskFixture.Failure.assertion("The first answer needs the screenshot")
        }
        let session = try begin(store)
        let live = try view(at: 16).imageURL()
        store.draft = "Where do I freeze that row?"
        store.send()
        try await ready { !store.generating }
        let history = transport.histories.last ?? []
        let expected = limit == 1 ? [live] : [still, live]
        try check(history.flatMap(\.images) == expected && history.contains(where: { $0.content.contains(earlier) }),
                  "The live view has priority within the image allowance and earlier text stays available")
        store.endWindowSharing()
        try check(!session.active, "Ending the second question releases the shared window")
    }

    static func attachmentWithLiveView() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var profile = ModelCapabilityProfile.vision
        profile.maxImagesPerRequest = 1
        let chat = SelfTestNativeTransport()
        let bridge = SelfTestNativeTransport()
        let store = try await make(chat, bridge: bridge, profile: profile, attachments: NativeAttachmentStore(directory: directory))
        guard let route = store.windowGuideRoute, let origin = store.screenshotTarget(in: nil),
              let png = Data(base64Encoded: try view(at: 40).imageURL().components(separatedBy: ",").last ?? "") else {
            throw NativeTaskFixture.Failure.assertion("Missing the direct window or test attachment")
        }
        let question = "Which row needs water?"
        let split = "Window and question to chat.example\nAttached images to images.example"
        let image = try ScreenshotImage(data: png)
        store.addScreenshot(image, to: origin)
        let before = store.windowDestination(route)
        let session = try begin(store)
        let during = store.windowDestination(session.route)
        if let attachment = store.attachments.first { store.removeAttachment(attachment.id) }
        try check(store.windowDestination(session.route) == "chat.example", "Removing the attachment also removes its destination")
        store.addScreenshot(image, to: session.origin)
        let added = store.windowDestination(session.route)
        store.draft = question
        store.send()
        try await ready { !store.generating }
        let chatImages = chat.histories.flatMap { $0.flatMap(\.images) }
        let stillImages = bridge.histories.flatMap { $0.flatMap(\.images) }
        let frame = try view(at: 16).imageURL()
        try check(chatImages == [frame] && stillImages.count == 1 && !stillImages.contains(frame)
                  && chat.histories.joined().contains { $0.content.contains(question) }
                  && bridge.histories.joined().allSatisfy { !$0.content.contains(question) },
                  "The shared window and question go to chat. Only the attachment goes to the separate destination.")
        try check(before == split && during == split && added == split && store.windowDestination(session.route) == "chat.example",
                  "The confirmation and bar identify the extra image destination before sending")
        store.endWindowSharing()
    }

    static func run() async throws {
        let words = "Select View above the first row."
        let answer = NativeChatStreamSnapshot(content: words + "\n[target 0.25 0.25 0.25 0.25]", toolCalls: [], finishReason: "stop")
        let direct = ScriptedNativeToolTransport(rounds: [[answer], [answer]])
        let store = try await make(direct)
        let session = try begin(store)
        let first = view(at: 16)
        let matching = session.current?.id
        session.receive(first)
        try check(direct.histories.isEmpty && matching == session.current?.id, "Sharing alone sends nothing")
        store.draft = "Where is View?"
        store.send()
        try await ready { !store.generating }
        let saved = store.selected?.messages.last
        try check(saved?.state == .complete && saved?.text == words, "Missing the direction in words. " + (saved?.failure ?? ""))
        let target = WindowGuideTarget(x: 0.25, y: 0.25, width: 0.25, height: 0.25)
        try check(session.target == target && direct.schemas.allSatisfy(\.isEmpty), "The guide only gives directions")
        try check(target.rect(in: CGRect(x: -400, y: 30, width: 400, height: 200)) == CGRect(x: -300, y: 80, width: 100, height: 50)
                  && target.rect(in: CGRect(x: 10, y: -300, width: 800, height: 400)) == CGRect(x: 210, y: -200, width: 200, height: 100),
                  "The highlight uses the selected window on either display")
        let moved = view(at: 32)
        session.receive(moved)
        await session.tracking?.value
        try check(session.target?.y == 0.5, "The highlight follows a scrolled control")
        session.receive(view(at: 2))
        await session.tracking?.value
        try check(session.target?.y == 0.03125, "Rapid scrolling keeps the unique control")
        session.receive(view(at: 8, duplicateAt: 16))
        await session.tracking?.value
        try check(session.target == nil, "A second match clears the highlight")
        let repeated = view(at: 16, duplicateAt: 16)
        session.receive(repeated)
        try session.show(WindowGuidance(observation: repeated.id, text: words, target: target))
        session.receive(view(at: 8))
        await session.tracking?.value
        try check(session.target == nil, "Scrolling the first of two identical controls away clears the highlight")
        let right = view(at: 16, column: 40)
        try check(right.following(target, from: first)?.x == 0.625, "A unique control can scroll horizontally")
        try check(right.following(target, from: view(at: 16, duplicateAt: 40)) == nil,
                  "A duplicate from another column cannot pose as a horizontal scroll")
        let diagonal = view(at: 32, column: 32)
        let repeatedAcrossColumns = view(at: 16, duplicateAt: 40)
        try check(view(at: 8).following(target, from: repeatedAcrossColumns) == nil,
                  "A diagonal scroll cannot move the highlight onto the last of two lookalikes")
        try check(repeatedAcrossColumns.following(target, from: first) == nil, "A diagonal duplicate in the new view clears the highlight")
        try check(diagonal.following(target, from: first) == WindowGuideTarget(x: 0.5, y: 0.5, width: 0.25, height: 0.25),
                  "A unique control can move along both axes")
        session.receive(first)
        try session.show(WindowGuidance(observation: first.id, text: words, target: target))
        session.receive(moved)
        session.receive(diagonal)
        await session.tracking?.value
        try check(session.target?.x == 0.5 && session.target?.y == 0.5, "Only the most recent scroll can move the highlight")
        session.receive(first)
        let late = session.tracking
        session.clear()
        await late?.value
        try check(session.target == nil, "Finishing a search cannot bring a canceled highlight back")
        session.receive(moved)
        let other = SharedWindow(origin: session.origin, route: session.route, title: session.title, windowID: 2, processID: getpid())
        other.receive(view(at: 32))
        if let reference = session.current?.id {
            do {
                try other.show(WindowGuidance(observation: reference, text: words, target: target))
                try check(false, "Two similar windows cannot use the same answer")
            } catch is NativeChatClient.ClientError {}
        }
        other.stop()
        store.draft = "And now?"
        store.send()
        try await ready { !store.generating }
        let images = direct.histories.flatMap { $0.flatMap(\.images) }
        try check(images == [try first.imageURL(), try moved.imageURL()], "Only the current view is sent for each question")
        let stored = String(decoding: try JSONEncoder().encode(store.conversationTurns), as: UTF8.self)
        try check(!stored.contains("base64") && !stored.contains("[target") && !stored.contains("Garden plan"), "Live content stays out of saved work")
        try check(try WindowGuidance.parse(words + "\n[target 0.9 0.9 2 3]", observation: UUID()).target == nil, "Invalid coordinates are ignored")
        session.receive(nil)
        try check(store.sharedWindow == nil && session.current == nil && session.target == nil, "Losing access ends the session")
        try await stillThenLive(limit: 1)
        try await stillThenLive(limit: 2)
        try await attachmentWithLiveView()
        let text = try await make(SelfTestNativeTransport(), profile: .textOnly)
        try check(text.windowGuideRoute == nil, "A model without images needs a compatible destination")
        let different = "Select Insert instead."
        let bridge = ScriptedNativeToolTransport(rounds: [[answer], [answer]])
        let chat = ScriptedNativeToolTransport(rounds: [words, different].map {
            [NativeChatStreamSnapshot(content: $0, toolCalls: [], finishReason: "stop")]
        })
        let bridged = try await make(chat, bridge: bridge, profile: .textOnly)
        let second = try begin(bridged)
        bridged.draft = "Where is View?"
        let question = bridged.draft
        let destination = bridged.windowDestination(second.route)
        bridged.send()
        try await ready { !bridged.generating }
        try check(second.target == target && bridge.histories.flatMap { $0.flatMap(\.images) }.count == 1
                  && chat.histories.joined().allSatisfy(\.images.isEmpty) && chat.schemas.allSatisfy(\.isEmpty)
                  && bridged.selected?.messages.last?.text == words, "Only the vision endpoint receives the frame")
        try check(destination == "Images and question to images.example\nChat to chat.example"
                  && bridge.histories.joined().contains { $0.content == question && !$0.images.isEmpty }
                  && chat.histories.joined().contains { $0.content == question }
                  && chat.histories.joined().contains { $0.content.contains(words) },
                  "The bridge receives the question with the image, and chat receives the question and description")
        bridged.draft = "How do I add a row?"
        bridged.send()
        try await ready { !bridged.generating }
        try check(second.target == nil && bridged.selected?.messages.last?.text == different,
                  "A different written direction clears the earlier control's highlight")
        if let window = second.origin.window { bridged.releaseWorkDocument(from: window) }
        try check(!second.active && second.current == nil, "Closing the chat window ends sharing")
        for stop in [true, false] {
            let delayed = HeldWindowAnswer()
            let sink = SelfTestNativeTransport()
            let waiting = try await make(sink, bridge: delayed, profile: .textOnly)
            let live = try begin(waiting)
            waiting.draft = "Help me find View"
            waiting.send()
            try await ready { delayed.received.count == 1 }
            if stop { waiting.endWindowSharing() }
            live.receive(moved)
            delayed.finish()
            try await ready { !waiting.generating }
            try check(delayed.received.count == 1 && sink.histories.isEmpty && live.target == nil && waiting.selected?.messages.last?.state != .complete,
                      "A late observation cannot start a second request or point at a stale control")
            if stop {
                try check(live.current == nil && !live.active, "No late frames after Stop")
                guard let reply = waiting.selected?.messages.last, ReplyStatus.offersRetry(reply) else {
                    throw NativeTaskFixture.Failure.assertion("An interrupted window answer offers Retry")
                }
                waiting.retryAnswer(reply.id)
                try check(waiting.selected?.messages.last?.state == .interrupted && delayed.received.count == 1,
                          "Retry cannot restart sharing")
                waiting.newConversation()
                let elsewhere = try begin(waiting)
                waiting.retryAnswer(reply.id)
                let paused = try waiting.turnRepository?.conversationTurns().first { $0.assistantMessageID == reply.id }
                try check(elsewhere.active && paused?.state == .stopped && paused?.sharedWindowID == live.id &&
                          delayed.received.count == 1, "A new share in another chat cannot resume this question")
                waiting.select(live.origin.conversation)
                try check(!elsewhere.active && elsewhere.current == nil, "Returning to the original chat ends the other share")
                let lookalike = try begin(waiting, windowID: 2)
                waiting.retryAnswer(reply.id)
                try check(lookalike.active && waiting.selected?.messages.last?.state == .interrupted &&
                          waiting.chatConfigurationError == WindowGuidance.retry && delayed.received.count == 1,
                          "A window with the same title cannot answer a different window's question")
                waiting.endWindowSharing()
                let renewed = try begin(waiting, title: "Garden plan (edited)")
                renewed.receive(moved)
                live.receive(first)
                try check(delayed.received.count == 1 && waiting.selected?.messages.last?.state == .interrupted,
                          "Sharing again waits for an explicit Retry")
                waiting.retryAnswer(reply.id)
                try await ready { delayed.received.count == 2 || waiting.selected?.messages.last?.state == .interrupted }
                try check(delayed.received.count == 2 && delayed.received.last?.content == delayed.received.first?.content &&
                          delayed.received.last?.images == [try moved.imageURL()],
                          "Retry uses the original question and the freshly shared view")
                delayed.finish()
                try await ready { waiting.selected?.messages.last?.state == .complete }
                let saved = try waiting.turnRepository?.conversationTurns().first { $0.assistantMessageID == reply.id }
                try check(renewed.id != live.id && !live.active && live.current == nil && live.target == nil &&
                          saved?.sharedWindowID == renewed.id && waiting.selected?.messages.last?.id == reply.id &&
                          waiting.chatConfigurationError == nil && sink.histories.count == 1,
                          "Retry answers in place without reviving the stopped share")
            }
            waiting.newConversation()
            try check(!live.active, "Switching chats ends sharing")
        }
        print("WINDOW GUIDANCE SELFTEST OK")
    }
}
