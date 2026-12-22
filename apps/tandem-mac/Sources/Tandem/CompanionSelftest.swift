import AppKit

extension SelfTest {
    @MainActor
    static func runCompanion() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tandem-companion-selftest-\(UUID().uuidString.lowercased())", isDirectory: true)
        let artifacts = root.appendingPathComponent("artifacts", isDirectory: true)
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = AppLocations.scratchPreferences()
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: artifacts)
        let config = NativeChatConfig(
            baseURL: URL(string: "https://model.example/v1")!, apiKey: nil,
            model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(
            nativeConfig: config, nativeTransport: SelfTestNativeTransport(), repository: repository,
            attachmentStore: NativeAttachmentStore(directory: artifacts))
        store.companionDefaults = defaults
        await store.connect()

        try NativeTaskFixture.require(store.companionUnreadCount == 0 && store.companionSeenReplyID == nil,
                                      "unread is zero before the panel has ever been seen")

        store.newConversation()
        let otherID = store.selectedID
        let sectionBefore = store.section
        try NativeTaskFixture.require(otherID != nil, "a main conversation is selected")
        store.prepareCompanionThread()
        try NativeTaskFixture.require(store.companionThreadID != nil, "prepare creates the assistant thread")
        try NativeTaskFixture.require(store.selectedID == otherID && store.section == sectionBefore,
                                      "prepare leaves the main selection and section alone")

        store.draft = "main draft"
        store.companionDraft = "hello"
        store.prepareCompanionThread()
        store.markCompanionSeen()
        store.prepareCompanionThread()
        store.markCompanionSeen()
        try NativeTaskFixture.require(store.companionDraft == "hello", "the panel draft survives hide and show")
        try NativeTaskFixture.require(store.draft == "main draft", "hide and show leave the main draft alone")

        store.companionDraft = "from the panel"
        try NativeTaskFixture.require(store.sendCompanion(), "sending from the panel succeeds")
        guard let threadID = store.companionThreadID else { throw NativeTaskFixture.Failure.assertion("thread id after send") }
        func thread() -> Conversation? { store.conversations.first { $0.id == threadID } }
        try NativeTaskFixture.require(
            thread()?.messages.last(where: { $0.role == .user })?.text == "from the panel",
            "the panel message lands in the assistant thread")
        try NativeTaskFixture.require(store.selectedID == otherID, "sending keeps the main selection")
        try NativeTaskFixture.require(store.draft == "main draft", "sending keeps the main draft")
        try NativeTaskFixture.require(store.companionDraft.isEmpty && store.companionAttachments.isEmpty
                                      && store.companionError == nil, "sending clears the panel composer")
        let other = store.conversations.first { $0.id == otherID }
        try NativeTaskFixture.require(other?.messages.isEmpty == true, "the main conversation gets no message")

        let streamingReplies = thread()?.messages.filter { $0.role == .assistant && $0.state == .complete }.count ?? 0
        store.markCompanionSeen()
        try NativeTaskFixture.require(streamingReplies == 0 && store.companionSeenReplyID == "",
                                      "showing the panel mid-reply acknowledges only what had finished")

        func completed() -> [Message] {
            thread()?.messages.filter { $0.role == .assistant && $0.state == .complete && !$0.text.isEmpty } ?? []
        }
        func settle() async throws {
            for _ in 0..<500 {
                if thread()?.messages.contains(where: { $0.role == .assistant && $0.state == .streaming }) == false,
                   !store.turnExecutions.values.contains(where: { $0.record.conversationID == threadID }) { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            throw NativeTaskFixture.Failure.assertion("the assistant reply settles")
        }
        try await settle()
        guard let reply = thread()?.messages.last(where: { $0.role == .assistant }) else {
            throw NativeTaskFixture.Failure.assertion("an assistant reply exists")
        }
        try NativeTaskFixture.require(reply.state == .complete && !reply.text.isEmpty, "the reply completes with text")
        try NativeTaskFixture.require(store.companionUnreadCount == 2,
                                      "the opening and reply that finish after the panel was shown count as new")
        store.markCompanionSeen()
        try NativeTaskFixture.require(store.companionUnreadCount == 0 && store.companionSeenReplyID == reply.id.uuidString,
                                      "looking again acknowledges the finished reply")

        store.setCompanionSeenReplyForTesting(nil)
        try NativeTaskFixture.require(store.companionUnreadCount == 0 && store.companionSeenReplyID == nil,
                                      "a panel never seen shows nothing new even with a finished reply")

        store.setCompanionSeenReplyForTesting("")
        try NativeTaskFixture.require(store.companionUnreadCount == completed().count && completed().count == 2,
                                      "seen with no replies yet counts every finished reply")
        try NativeTaskFixture.require(defaults.string(forKey: ChatStore.companionSeenKey) == "",
                                      "the empty marker is saved")

        let rebuilt = ChatStore(
            nativeConfig: config, nativeTransport: SelfTestNativeTransport(), repository: repository,
            attachmentStore: NativeAttachmentStore(directory: artifacts))
        rebuilt.companionDefaults = defaults
        await rebuilt.connect()
        rebuilt.prepareCompanionThread()
        try NativeTaskFixture.require(rebuilt.companionThreadID == threadID, "a rebuilt store finds the same assistant thread")
        try NativeTaskFixture.require(rebuilt.companionSeenReplyID == "" && rebuilt.companionUnreadCount == 2,
                                      "a rebuilt store reads the saved marker and the same new count")

        store.markCompanionSeen()
        try NativeTaskFixture.require(store.companionUnreadCount == 0 && store.companionSeenReplyID == reply.id.uuidString,
                                      "acknowledging marks the last finished reply")
        try NativeTaskFixture.require(defaults.string(forKey: ChatStore.companionSeenKey) == reply.id.uuidString,
                                      "the acknowledged reply is saved")
        let reread = ChatStore(
            nativeConfig: config, nativeTransport: SelfTestNativeTransport(), repository: repository,
            attachmentStore: NativeAttachmentStore(directory: artifacts))
        reread.companionDefaults = defaults
        await reread.connect()
        reread.prepareCompanionThread()
        try NativeTaskFixture.require(reread.companionSeenReplyID == reply.id.uuidString && reread.companionUnreadCount == 0,
                                      "a rebuilt store keeps the acknowledged reply")

        guard let otherID else { throw NativeTaskFixture.Failure.assertion("main conversation id") }
        store.setCompanionSeenReplyForTesting("")
        store.select(threadID)
        try NativeTaskFixture.require(store.companionSeenReplyID == reply.id.uuidString,
                                      "opening the thread in the main window acknowledges it")
        try NativeTaskFixture.require(store.sendText("while open", conversationID: threadID), "a reply arrives while the thread is open")
        try await settle()
        store.select(otherID)
        try NativeTaskFixture.require(store.companionSeenReplyID == completed().last?.id.uuidString,
                                      "leaving the thread acknowledges the reply that arrived while it was open")
        try NativeTaskFixture.require(store.sendText("after leaving", conversationID: threadID), "a reply arrives after leaving")
        try await settle()
        try NativeTaskFixture.require(completed().count == 4 && store.companionUnreadCount == 1,
                                      "only the reply after leaving the thread counts as new")
        try NativeTaskFixture.require(store.selectedID == otherID, "replies in the thread keep the main selection")

        store.select(threadID)
        store.section = .memory
        let acknowledgedOnLeave = store.companionSeenReplyID
        try NativeTaskFixture.require(acknowledgedOnLeave == completed().last?.id.uuidString, "leaving the companion section acknowledges what was shown")
        try NativeTaskFixture.require(store.sendText("while on another section", conversationID: threadID), "a reply arrives while another section shows")
        try await settle()
        try NativeTaskFixture.require(store.companionUnreadCount == 1, "a reply that arrives while another section shows counts as new")
        store.select(otherID)
        try NativeTaskFixture.require(store.companionUnreadCount == 1 && store.companionSeenReplyID == acknowledgedOnLeave,
                                      "selecting another chat afterwards does not acknowledge the unseen reply")

        try NativeTaskFixture.require(!store.companionAwaitingApproval, "nothing awaits approval without a pending tool turn")

        try runCompanionMenu()
        try runMenuEscape()
        print("  companion: PASS (thread prep, draft isolation, panel send, acknowledgement, rebuild, main window, section navigation, approval)")
    }

    @MainActor
    private static func runMenuEscape() throws {
        let require = NativeTaskFixture.require
        let frame = NSRect(x: -20000, y: -20000, width: 340, height: 146)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0
        let editor = NSTextView(frame: NSRect(origin: .zero, size: frame.size))
        panel.contentView = editor
        editor.string = "An unsent question"
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        panel.makeFirstResponder(editor)
        let other = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        func key(_ window: NSWindow, _ code: UInt16, _ text: String) throws -> NSEvent {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, characters: text,
                                               charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else {
                throw NativeTaskFixture.Failure.assertion("Creating the menu key event")
            }
            return event
        }
        let letter = try key(panel, 0, "a")
        let outside = try key(other, 53, "\u{1b}")
        let escape = try key(panel, 53, "\u{1b}")
        var dismissals = 0
        func handle(_ event: NSEvent) -> NSEvent? {
            CompanionMenuHost.handle(event, in: panel) {
                dismissals += 1
                panel.orderOut(nil)
            }
        }
        try require(handle(letter) === letter && handle(outside) === outside && dismissals == 0 && panel.isVisible,
                    "Typing and Escape in another window leave the menu alone")
        try require(handle(escape) == nil && dismissals == 1 && !panel.isVisible && editor.string == "An unsent question",
                    "Escape asks the menu to dismiss once with the editor focused and leaves the draft intact")
        panel.orderBack(nil)
        try require(panel.isVisible && editor.string == "An unsent question",
                    "Reopening the companion keeps the unsent draft")
    }

    @MainActor
    private static func runCompanionMenu() throws {
        let require = NativeTaskFixture.require
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil)
        store.companionDefaults = AppLocations.scratchPreferences()
        let old = Message(role: .assistant, text: "Already read")
        store.conversations = [Conversation(id: "pinned", title: "", messages: [old], updatedAt: Date(),
                                            originType: ChatStore.companionThreadOriginType, originID: ChatStore.companionThreadOriginID)]
        store.ensureCompanionThread()
        store.menuBarPreference = true
        store.companionDraft = "Keep this draft"
        store.selectedID = "other"
        let idle = CompanionMenuSession(store: store)
        try require(idle.rows(store.conversations[0].messages).isEmpty && store.companionUnreadCount == 0,
                    "A quiet menu shows no history")
        var question = Message(role: .assistant, text: "")
        question.contentType = .checkIn
        question.checkIn = NativeCheckInRecord(scheduleTitle: "Packing", question: "Try again?")
        let result = Message(role: .assistant, text: String(repeating: "A long reply. ", count: 40))
        store.conversations[0].messages += [question, Message(role: .user, text: "Earlier request"), result]
        try require(store.companionUnreadCount == 2, "A waiting question and a finished reply each count once")
        let opened = CompanionMenuSession(store: store)
        let rows = opened.rows(store.conversations[0].messages)
        try require(rows == [question, result] && CompanionPanelView.shownText(rows[0]).contains("Try again?")
                    && CompanionPanelView.shownText(rows[1]) == result.text && store.companionUnreadCount == 0,
                    "Opening acknowledges the waiting messages and keeps both available to read")
        let response = Message(role: .user, text: "Again please")
        store.conversations[0].messages.append(response)
        try require(opened.rows(store.conversations[0].messages).last == response && store.selectedID == "other",
                    "A response stays with the waiting messages without switching chats")
        let again = CompanionMenuSession(store: store)
        try require(again.rows(store.conversations[0].messages).isEmpty && store.companionDraft == "Keep this draft",
                    "Reopening keeps the draft without replaying previous turns")
        var reply = Message(role: .assistant, text: "Working", state: .streaming)
        store.conversations[0].messages.append(reply)
        try require(store.companionUnreadCount == 0, "An unfinished reply is not a notification")
        reply.state = .complete
        guard let index = store.conversations[0].messages.firstIndex(where: { $0.id == reply.id }) else {
            throw NativeTaskFixture.Failure.assertion("The streaming reply is still in the conversation")
        }
        store.conversations[0].messages[index] = reply
        try require(store.companionUnreadCount == 1 && CompanionMenuSession(store: store).rows(store.conversations[0].messages) == [reply],
                    "A reply that completes after dismissal appears on the next open")
        var late = Message(role: .assistant, text: "Checking", state: .streaming)
        var newer = Message(role: .assistant, text: "")
        newer.contentType = .checkIn
        newer.checkIn = NativeCheckInRecord(scheduleTitle: "Plants", question: "Water now?")
        store.conversations[0].messages += [late, newer]
        let checkIn = CompanionMenuSession(store: store)
        try require(store.companionUnreadCount == 0 && checkIn.rows(store.conversations[0].messages).contains(newer),
                    "Opening the check-in acknowledges it while an earlier reply is still streaming")
        guard let earlier = store.conversations[0].messages.firstIndex(where: { $0.id == late.id }) else {
            throw NativeTaskFixture.Failure.assertion("The earlier reply started")
        }
        late.state = .complete
        late.text = "The vents are closed."
        store.conversations[0].messages[earlier] = late
        try require(store.companionUnreadCount == 1 && store.companionSeenReplyID == newer.id.uuidString,
                    "A reply finishing behind the read marker notifies once")
        let restored = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil)
        restored.companionDefaults = store.companionDefaults
        restored.conversations = store.conversations
        restored.ensureCompanionThread()
        restored.menuBarPreference = true
        try require(restored.companionUnreadCount == 1, "The late reply survives reopening the store")
        let lateMenu = CompanionMenuSession(store: restored)
        try require(lateMenu.rows(restored.conversations[0].messages) == [late] && restored.companionUnreadCount == 0,
                    "Only the late reply is shown, without replaying the check-in")
        try require(CompanionMenuSession(store: restored).rows(restored.conversations[0].messages).isEmpty,
                    "Closing and opening the menu does not replay the late reply")
        let plain = CompanionMenuIcon.image(appearance: .default, unread: 0)
        let badge = CompanionMenuIcon.image(appearance: .default, unread: 1)
        let multiple = CompanionMenuIcon.image(appearance: .default, unread: 123)
        try require(plain.isTemplate && badge.isTemplate && multiple.isTemplate && plain.size.width < badge.size.width && badge.size.width < multiple.size.width,
                    "The companion has no empty badge and the count fits multiple digits")
    }
}
