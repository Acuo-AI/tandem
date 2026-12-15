import Foundation

@MainActor
enum TasksChatSelftest {
    typealias Delivery = NativeTaskDeliverySelftest
    static let require = NativeTaskFixture.require
    static let chat = "work-chat-selftest"
    static let elsewhere = "work-chat-elsewhere"

    static func run() throws {
        try targets()
        try openChat()
        try goneChat()
        try reply()
        try companionReply()
        try cardLink()
        try companionCards()
        try linksInsidePane()
        try answersApart()
        try finishedLink()
        try allWork()
    }

    static func makeStore(_ repository: LocalChatRepository) -> ChatStore {
        let store = TasksActionsSelftest.makeStore(repository)
        store.suspendsTurnScheduling = true
        return store
    }

    static func listed(_ store: ChatStore, _ id: UUID) throws -> TasksRow {
        guard let row = store.taskRows().first(where: { $0.id == id }) else {
            throw NativeTaskFixture.Failure.assertion("The work is listed before it is opened")
        }
        return row
    }

    static func messages(_ store: ChatStore, _ conversationID: String) -> [Message] {
        store.conversations.first { $0.id == conversationID }?.messages ?? []
    }

    static func targets() throws {
        let reference = try OngoingWorkFixture.reference(conversationID: chat, title: "Seed swap", state: "running")
        let origin = reference.origin
        let ask = Message(id: origin.userMessageID, role: .user, text: "Plan the seed swap.", createdAt: Date())
        let answer = Message(id: origin.assistantMessageID, role: .assistant, text: "I'll plan the seed swap.", createdAt: Date())
        let plain = Conversation(id: chat, title: "Garden", messages: [ask, answer], updatedAt: Date())
        let expected = TasksChatTarget(taskID: reference.id, conversationID: chat, messageID: origin.assistantMessageID)
        try require(TasksChat.target(reference, conversations: [plain]) == expected,
                    "Open chat goes to the chat that started the work, at the reply that started it")

        var later = Message(role: .assistant, text: "", createdAt: Date())
        later.displayBlocks = [.taskCard(TasksList.row(reference, order: 0).card)]
        let carded = Conversation(id: chat, title: "Garden", messages: [ask, answer, later], updatedAt: Date())
        try require(TasksChat.target(reference, conversations: [carded])?.messageID == later.id,
                    "When the card sits in a later message, Open chat goes to that message")
        try require(TasksChat.target(reference, conversations: []) == nil, "With its chat gone there is no chat to open")

        try require(TasksChat.showing(expected, selected: reference.id) == expected && TasksChat.showing(expected, selected: UUID()) == nil
                    && TasksChat.showing(expected, selected: nil) == nil && TasksChat.showing(nil, selected: reference.id) == nil,
                    "The chat shows only while its own work stays selected")

        try require(!TasksChat.canSend("") && !TasksChat.canSend("  \n  ") && TasksChat.canSend(" Add prices "), "An empty reply can't be sent")
        try require(TasksChat.reply("  \n ", title: "Seed swap", target: expected, card: answer) == nil,
                    "An empty reply makes nothing to send")
        try require(TasksChat.reply("  Add prices  ", title: "Seed swap", target: expected, card: answer)
                    == TasksReply(text: "Add prices", quote: PendingReply(messageID: origin.assistantMessageID, quote: "I'll plan the seed swap.")),
                    "The reply keeps its own words and quotes the card's message the way replying to a message does")
        var bare = answer
        bare.text = ""
        try require(TasksChat.reply("Add prices", title: "Seed swap", target: expected, card: bare)?.quote?.quote == "Seed swap",
                    "A card message with no words of its own is quoted by the work's title")
        let unnamed = TasksChatTarget(taskID: reference.id, conversationID: chat, messageID: nil)
        try require(TasksChat.reply("Add prices", title: "Seed swap", target: unnamed, card: nil) == TasksReply(text: "Add prices", quote: nil),
                    "With no message to answer, the reply goes without a quote")
        try require([TasksChat.openTitle, TasksChat.backTitle, TasksChat.backLabel, TasksChat.replyTitle]
                    == ["Open chat", "Back", "Back to the details", "Reply"], "The new controls read plainly")
    }

    static func openChat() throws {
        let repository = try Delivery.memoryRepository()
        let work = try Delivery.work(repository, title: "Quiet reading spaces", conversationID: chat)
        let other = try Delivery.work(repository, title: "Reading room hours", conversationID: chat)
        try repository.saveConversation(Conversation(id: elsewhere, title: "Elsewhere", messages: [], updatedAt: Date()))
        let store = makeStore(repository)
        store.selectedID = elsewhere
        store.draft = "A note I was writing"
        store.section = .tasks
        store.selectedTaskID = work.reference.id
        let row = try listed(store, work.reference.id)

        let target = store.taskChatTarget(row)
        try require(target?.conversationID == chat && target?.messageID == work.reference.origin.assistantMessageID,
                    "Open chat is offered for the chat that started the work, at its card")
        try require(store.shownTaskChat == nil, "The details show first")
        try require(store.screenshotTarget(in: nil) == nil, "The details pane cannot receive a screenshot")
        try require(store.openTaskChat(row), "Open chat opens")
        try require(store.screenshotTarget(in: nil)?.conversation == chat, "The open conversation receives the screenshot")
        try require(store.shownTaskChat == target && store.selectedID == chat && store.section == .tasks
                    && store.selectedTaskID == work.reference.id, "The pane shows the work's own chat and the list keeps its selection")
        try require(store.pendingScrollMessageID == work.reference.origin.assistantMessageID, "The chat scrolls to the work's card")
        try require(store.drafts[elsewhere] == "A note I was writing", "A draft in the chat that was open is kept")

        store.closeTaskChat()
        try require(store.shownTaskChat == nil && store.selectedTaskID == work.reference.id, "Back returns to the details with the same row selected")

        try require(store.openTaskChat(row), "Open chat opens again")
        store.selectedTaskID = other.reference.id
        try require(store.shownTaskChat == nil, "Choosing another row shows that row's details")
        store.closeTaskChat()
        store.selectedTaskID = work.reference.id
        try require(store.shownTaskChat == nil, "Coming back to the first row shows its details")
    }

    static func goneChat() throws {
        let repository = try Delivery.memoryRepository()
        let work = try Delivery.work(repository, title: "Quiet reading spaces", conversationID: chat)
        let store = makeStore(repository)
        store.section = .tasks
        store.selectedTaskID = work.reference.id
        let row = try listed(store, work.reference.id)
        store.conversations.removeAll { $0.id == chat }
        try require(store.taskChatTarget(row) == nil, "With its chat deleted, Open chat and the reply box aren't offered")
        try require(!store.openTaskChat(row) && store.shownTaskChat == nil, "Nothing opens for a chat that's gone")
        try require(!store.replyToTask(row, text: "Still there?"), "A reply can't go to a chat that's gone")
    }

    static func reply() throws {
        let repository = try Delivery.memoryRepository()
        let work = try Delivery.work(repository, title: "Quiet reading spaces", conversationID: chat)
        try repository.saveConversation(Conversation(id: elsewhere, title: "Elsewhere", messages: [], updatedAt: Date()))
        let store = makeStore(repository)
        store.selectedID = elsewhere
        store.section = .tasks
        store.selectedTaskID = work.reference.id
        let row = try listed(store, work.reference.id)
        try require(!row.title.isEmpty, "The work has a title to quote")

        let before = messages(store, chat).count
        try require(!store.replyToTask(row, text: "  \n "), "An empty reply sends nothing")
        try require(messages(store, chat).count == before && store.shownTaskChat == nil && store.selectedID == elsewhere,
                    "An empty reply leaves the chat and the details as they were")

        try require(store.replyToTask(row, text: "Can you add opening hours?"), "The reply sends")
        let sent = messages(store, chat).last { $0.role == .user }
        let card = messages(store, chat).first { $0.id == work.reference.origin.assistantMessageID }
        let quote = TasksChat.quote(row.title, card: card)
        let expected = MessageReply(answeredID: work.reference.origin.assistantMessageID, quote: quote)
        try require(sent?.text == "Can you add opening hours?", "The reply goes into the work's own chat in its own words: \(sent?.text ?? "")")
        try require(sent.flatMap { store.companionMarks.replies[$0.id] } == expected, "It carries a quote of the card's message")
        try require(try repository.messages(conversationID: chat).contains { $0.id == sent?.id }, "The reply is saved in that chat")
        try require(try sent.flatMap { try repository.messageMarks(conversationID: chat).replies[$0.id] } == expected, "The quote is saved with it")
        if let sent, let turn = store.conversationTurns.first(where: { $0.userMessageID == sent.id }) {
            let asked = store.companionRequestMessages(messages(store, chat), turn: turn).first { $0.id == sent.id }
            try require(asked?.text == MessageReplyCopy.replyLead(quote) + "\n\nCan you add opening hours?",
                        "The model reads the quote as a lead in before the message, as in the companion's chat: \(asked?.text ?? "")")
        } else {
            throw NativeTaskFixture.Failure.assertion("The reply started an answer")
        }
        let reopened = makeStore(repository)
        reopened.select(chat)
        try require(sent.flatMap { reopened.companionMarks.replies[$0.id] } == expected, "The quote is still there after the app opens its saved chats again")
        try require(messages(store, elsewhere).isEmpty, "Nothing goes into the chat that was open before")
        try require(store.shownTaskChat?.conversationID == chat && store.selectedID == chat && store.section == .tasks
                    && store.selectedTaskID == work.reference.id && store.pendingScrollMessageID == nil,
                    "After sending, the pane shows that chat at its newest message with the row still selected")
    }

    static func companionReply() throws {
        let repository = try Delivery.memoryRepository()
        let thread = UUID().uuidString
        try repository.saveConversation(Conversation(id: thread, title: "Companion", messages: [], updatedAt: Date(),
                                                     originType: ChatStore.companionThreadOriginType, originID: ChatStore.companionThreadOriginID))
        let work = try Delivery.work(repository, workerType: "companion", conversationID: thread)
        let store = makeStore(repository)
        store.ensureCompanionThread()
        try require(store.isCompanionThread(thread), "The fixture's chat is the companion's")
        store.section = .tasks
        store.selectedTaskID = work.reference.id
        let row = try listed(store, work.reference.id)
        try require(store.taskChatTarget(row)?.conversationID == thread, "Work the companion does opens the companion's chat")
        let card = messages(store, thread).first { $0.id == work.reference.origin.assistantMessageID }
        try require(store.replyToTask(row, text: "Check one more library."), "The reply sends in the companion's chat")
        let sent = messages(store, thread).last { $0.role == .user }
        try require(sent?.text == "Check one more library.", "In the companion's chat the reply keeps its own words")
        let answered = sent.flatMap { store.companionMarks.replies[$0.id] }
        try require(answered?.answeredID == work.reference.origin.assistantMessageID && answered?.quote == TasksChat.quote(row.title, card: card)
                    && !(card?.text ?? "").isEmpty && answered?.quote == card.map(MessageReplyQuote.source),
                    "It answers the card's message the same way a reply to a message does")
        try require(store.shownTaskChat?.conversationID == thread && store.selectedID == thread && store.section == .tasks,
                    "After sending, the pane shows the companion's chat")
    }

    static func cardLink() throws {
        let repository = try Delivery.memoryRepository()
        let work = try Delivery.work(repository, title: "Quiet reading spaces", conversationID: chat)
        let scheduled = try Delivery.work(repository, title: "Daily check", conversationID: chat, scheduleID: "daily-check")
        let store = makeStore(repository)
        store.select(chat)
        let link = store.tasksCardLink
        try require(link.target(work.reference.id.uuidString) == work.reference.id, "A started card in a chat links to its work")
        try require(link.target(work.reference.id.uuidString.lowercased()) == work.reference.id, "The link reads the card's id in any case")
        try require(link.target(scheduled.reference.id.uuidString) == nil, "Scheduled runs aren't listed, so their cards have no link")
        try require(link.target("not-an-id") == nil, "A card with no matching work has no link")
        try require(TasksLinks.cardTarget(work.reference.id.uuidString, references: store.nativeTaskReferences, removed: [work.reference.id]) == nil,
                    "Deleted work has no link")
        try require(TasksLinks.label("Quiet reading spaces") == TasksLinks.openInTasks + ", Quiet reading spaces"
                    && TasksLinks.label("  ") == TasksLinks.openInTasks && TasksLinks.label(nil) == TasksLinks.openInTasks,
                    "The link names the work it opens when it can")

        store.section = .tasks
        let row = try listed(store, work.reference.id)
        store.selectedTaskID = row.id
        try require(store.openTaskChat(row) && store.shownTaskChat != nil, "The chat is open before the link is used")
        link.open(work.reference.id)
        try require(store.section == .tasks && store.selectedTaskID == work.reference.id && store.shownTaskChat == nil,
                    "The card's link opens the list with that work selected and its details showing")
        store.select(chat)
        link.open(work.reference.id)
        try require(store.section == .tasks && store.selectedTaskID == work.reference.id, "It works from an ordinary chat")
    }

    static func companionCards() throws {
        let repository = try Delivery.memoryRepository()
        let thread = UUID().uuidString
        try repository.saveConversation(Conversation(id: thread, title: "Companion", messages: [], updatedAt: Date(),
                                                     originType: ChatStore.companionThreadOriginType, originID: ChatStore.companionThreadOriginID))
        func failedDelivery(_ conversationID: String, _ title: String) throws -> (Delivery.Work, Message) {
            let work = try Delivery.work(repository, workerType: "document", title: title, conversationID: conversationID)
            _ = try Delivery.save(repository, work, try TasksActionsSelftest.failedDocument(work))
            _ = try repository.deliverTaskMessages(id: work.reference.id)
            guard let message = try Delivery.delivered(repository, conversationID).first(where: {
                $0.displayBlocks.contains { TasksMarksStore.showsCard($0, id: work.reference.id) }
            }) else { throw NativeTaskFixture.Failure.assertion("The unfinished document arrives as a card in \(title)") }
            return (work, message)
        }
        let companionFailed = try failedDelivery(thread, "Winter reading plan")
        let ordinaryFailed = try failedDelivery(chat, "Spring reading plan")
        let companionRunning = try OngoingWorkFixture.reference(conversationID: thread, title: "Autumn reading plan", workerType: "document",
                                                                state: "running", checkpoint: ["phase": "draft"])
        let ordinaryRunning = try OngoingWorkFixture.reference(conversationID: chat, title: "Summer reading plan", workerType: "document",
                                                               state: "running", checkpoint: ["phase": "draft"])
        let store = makeStore(repository)
        store.ensureCompanionThread()
        store.nativeTaskReferences += [companionRunning, ordinaryRunning]
        try require(store.isCompanionThread(thread) && !store.isCompanionThread(chat), "One chat is the companion's and one is ordinary")

        func link(_ cardID: String, in conversationID: String) -> UUID? {
            store.tasksCardLink(companionConversation: store.isCompanionThread(conversationID)).flatMap { $0.target(cardID) }
        }
        let runningCard = TasksList.row(companionRunning, order: 0).card
        try require(NativeDisplayBlocksView.documentCard(runningCard) && NativeTaskDelivery.arrivesAsCard(companionFailed.1),
                    "Both cards are drawn in their ordinary card form even in the companion's chat")
        try require(link(runningCard.id, in: thread) == nil, "A running document card in the companion's chat has no link")
        try require(link(companionFailed.0.reference.id.uuidString, in: thread) == nil,
                    "An unfinished document that arrived as a card in the companion's chat has no link")
        let ordinaryCard = TasksList.row(ordinaryRunning, order: 0).card
        try require(link(ordinaryCard.id, in: chat) == ordinaryRunning.id, "The same running document card in an ordinary chat links to its work")
        try require(link(ordinaryFailed.0.reference.id.uuidString, in: chat) == ordinaryFailed.0.reference.id,
                    "The same unfinished document card in an ordinary chat links to its work")
    }

    static func linksInsidePane() throws {
        let repository = try Delivery.memoryRepository()
        let work = try Delivery.work(repository, title: "Quiet reading spaces", conversationID: chat)
        let store = makeStore(repository)
        let id = work.reference.id
        let link = store.tasksCardLink
        try require(TasksLinks.cardOpens(id.uuidString, link: link, hidden: false) == id, "A card in an ordinary chat links to its work")
        try require(TasksLinks.cardOpens(id.uuidString, link: link, hidden: true) == nil,
                    "Shown beside the work's own details, a chat's cards don't link back to where they already are")
        let line = NativeTaskDelivery.lineMessage(referenceID: id, text: "Two of the three pages are read.", now: Date())
        try require(TasksLinks.shown(store.tasksTarget(delivered: line), hidden: false) == id
                    && TasksLinks.shown(store.tasksTarget(delivered: line), hidden: true) == nil,
                    "Lines about the work don't link back there either")
    }

    static func answersApart() throws {
        let fixture = OngoingWorkFixture.self
        let question: [String: Any] = ["id": "sample", "prompt": "Did the cedar kit sample arrive?", "choices": ["it_happened", "it_did_not"]]
        let waiting = TasksList.row(try fixture.reference(conversationID: chat, title: "Compare raised bed kits", state: "needs_decision",
                                                          decision: question), order: 0)
        let offered = TasksActions.offered(waiting)
        let card = TasksActions.answerCard(waiting)
        try require(card != nil && card.flatMap { CardQuestion.make(choices: $0.offeredChoices, stop: nil)?.decline } != nil,
                    "A question with two answers gets its own row of two answer buttons, drawn as on its card")
        try require(offered.filter(\.answers).count == 2 && !TasksActions.menu(offered).contains(where: \.answers)
                    && TasksActions.menu(offered).first == .markDone,
                    "The other actions keep their own row without the answers")
        let running = TasksList.row(try fixture.reference(conversationID: chat, title: "Lumber prices", state: "running"), order: 0)
        try require(TasksActions.answerCard(running) == nil, "Work with no question has no answer row")
    }

    static func finishedLink() throws {
        let repository = try Delivery.memoryRepository()
        let work = try Delivery.work(repository, title: "Quiet reading spaces", conversationID: chat)
        _ = try Delivery.save(repository, work, try Delivery.research(work))
        _ = try repository.deliverTaskMessages(id: work.reference.id)
        let store = makeStore(repository)
        store.select(chat)
        let finished = try Delivery.delivered(repository, chat).first { $0.contentType == .deliveredResult }
        try require(finished.flatMap { store.tasksTarget(delivered: $0) } == work.reference.id, "The finished result links to its work")
        let line = NativeTaskDelivery.lineMessage(referenceID: work.reference.id, text: "Two of the three pages are read.", now: Date())
        try require(store.tasksTarget(delivered: line) == work.reference.id, "A line about the work links to it too")
        try require(store.tasksTarget(delivered: Message(role: .assistant, text: "Hello", createdAt: Date())) == nil, "An ordinary reply has no link")
        var carded = line
        carded.displayBlocks = [.taskCard(TasksList.row(work.reference, order: 0).card)]
        try require(store.tasksTarget(delivered: carded) == nil, "A message that already shows the card links from the card instead")
        let unlisted = NativeTaskDelivery.lineMessage(referenceID: UUID(), text: "Something else.", now: Date())
        try require(store.tasksTarget(delivered: unlisted) == nil, "A line for work that isn't listed has no link")

        if let id = finished.flatMap({ store.tasksTarget(delivered: $0) }) { store.openInTasks(id) }
        try require(store.section == .tasks && store.selectedTaskID == work.reference.id, "The finished line's link opens the list with that work selected")
    }

    static func allWork() throws {
        let repository = try Delivery.memoryRepository()
        let work = try Delivery.work(repository, title: "Quiet reading spaces", conversationID: chat)
        let store = makeStore(repository)
        store.select(chat)
        store.openInTasks(nil)
        try require(store.section == .tasks && store.selectedTaskID == nil, "View all work opens the full list")
        store.select(chat)
        store.openInTasks(work.reference.id)
        try require(store.section == .tasks && store.selectedTaskID == work.reference.id, "Going to one piece opens the list with it selected")
    }
}
