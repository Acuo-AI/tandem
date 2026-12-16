import Foundation
import GRDB

@MainActor
enum TasksActionsSelftest {
    typealias Delivery = NativeTaskDeliverySelftest
    static let require = NativeTaskFixture.require
    static let chat = "work-actions-chat"
    static let elsewhere = "work-actions-elsewhere"
    static let markColumns: Set<String> = ["archived_at", "done_at", "display_name"]

    static func run() async throws {
        try migration()
        try marksPersist()
        try grouping()
        try offeredActions()
        try decisionContext()
        try renaming()
        try renamingDelivered()
        try deletingDeliveredResult()
        try staleUpdate()
        try await failuresShow()
        try await deleting()
        try refreshAfterStop()
        try await deletingRunningWork()
    }

    static func columns(_ db: Database) throws -> Set<String> {
        Set(try db.columns(in: "native_task_outbox").map(\.name))
    }

    static func makeStore(_ repository: LocalChatRepository) -> ChatStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              attachmentStore: NativeAttachmentStore(directory: directory), nativeTaskClient: .live,
                              artifactPersistenceEnabled: false)
        loadMessages(store, repository)
        store.reloadNativeTaskReferences()
        store.reloadTaskMarks()
        return store
    }

    static func loadMessages(_ store: ChatStore, _ repository: LocalChatRepository) {
        var loaded = (try? repository.listConversations()) ?? []
        for index in loaded.indices { loaded[index].messages = (try? repository.messages(conversationID: loaded[index].id)) ?? [] }
        store.conversations = loaded
    }

    static func savedCards(_ repository: LocalChatRepository, id: UUID) throws -> [NativeTaskCardPresentation] {
        try repository.listConversations().flatMap { conversation in
            try repository.messages(conversationID: conversation.id).flatMap { message in
                message.displayBlocks.compactMap { block -> NativeTaskCardPresentation? in
                    if case .taskCard(let card) = block, card.id == id.uuidString { return card }
                    return nil
                }
            }
        }
    }

    static func shownCards(_ store: ChatStore, id: UUID) -> [NativeTaskCardPresentation] {
        store.conversations.flatMap(\.messages).flatMap { message in
            message.displayBlocks.compactMap { block -> NativeTaskCardPresentation? in
                if case .taskCard(let card) = block, card.id == id.uuidString { return card }
                return nil
            }
        }
    }

    static func outbox(_ repository: LocalChatRepository, _ id: UUID) throws -> (orphaned: Bool, conversation: String?, saved: Bool) {
        try repository.database.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT orphaned, conversation_id, reference_json IS NOT NULL AS saved FROM native_task_outbox WHERE id = ?
                """, arguments: [id.uuidString]) else { return (false, nil, false) }
            let orphaned: Bool = row["orphaned"]
            let conversation: String? = row["conversation_id"]
            let saved: Bool = row["saved"]
            return (orphaned, conversation, saved)
        }
    }

    static func migration() throws {
        let queue = try DatabaseQueue()
        try LocalChatRepository.migrator().migrate(queue, upTo: NativeDocumentHoldStore.rebuildMigration)
        let id = UUID()
        try queue.write { db in
            try db.execute(sql: "INSERT INTO native_task_outbox(id, intent_key, conversation_id, reference_json) VALUES (?, ?, ?, NULL)",
                           arguments: [id.uuidString, "earlier-work", chat])
        }
        try require(try queue.read { try columns($0) }.isDisjoint(with: markColumns), "An older database has no marks yet")
        try LocalChatRepository.migrator().migrate(queue)
        try require(try queue.read { try columns($0) }.isSuperset(of: markColumns), "The update adds the archived, done and name columns")
        let table = try queue.read { try TasksMarksStore.read($0) }
        try require(table.marks[id] == nil && table.removed.isEmpty, "Saved work from before the update reads as not archived, not done and not renamed")
    }

    static func marksPersist() throws {
        let file = try NativeWorkStopSelftest.savedFile()
        let first = try LocalChatRepository(url: file, artifactDirectory: Delivery.scratch)
        let work = try Delivery.work(first, workerType: "document", title: "Winter reading plan", conversationID: chat)
        let id = work.reference.id
        let doneAt = Date(timeIntervalSince1970: 1_800_000_000)
        let archivedAt = Date(timeIntervalSince1970: 1_800_000_500)
        try first.setTaskDone(id: id, at: doneAt)
        try first.setTaskArchived(id: id, at: archivedAt)
        _ = try first.setTaskName(id: id, name: "  Reading list for January  ")
        let reopened = try LocalChatRepository(url: file, artifactDirectory: Delivery.scratch)
        let marks = try reopened.taskMarksTable().marks[id]
        try require(marks?.doneAt == doneAt.timeIntervalSince1970 && marks?.archivedAt == archivedAt.timeIntervalSince1970,
                    "Done and archived stay set after the app opens its saved data again")
        try require(marks?.name == "Reading list for January", "The new name is kept, trimmed, after opening again")
        try reopened.setTaskDone(id: id, at: nil)
        try reopened.setTaskArchived(id: id, at: nil)
        _ = try reopened.setTaskName(id: id, name: "")
        try require(try first.taskMarksTable().marks[id] == nil, "Clearing every mark leaves the work as it was")
    }

    static func grouping() throws {
        let fixture = OngoingWorkFixture.self
        let waiting = try fixture.reference(conversationID: chat, title: "Pick a supplier", state: "needs_decision",
                                            decision: TasksSelftest.choice, updatedAt: 3)
        let finished = try fixture.reference(conversationID: chat, title: "Quick answer", workerType: "companion", state: "completed",
                                             result: TasksSelftest.answer("Quick answer"), updatedAt: 2)
        let working = try fixture.reference(conversationID: chat, title: "Lumber prices", state: "running", updatedAt: 1)
        let plain = TasksList.rows([waiting, finished, working])
        try require(plain.map(\.group) == [.needsYou, .done, .working], "With no marks each piece keeps its own group")

        let marked = TasksMarksTable(marks: [waiting.id: TasksMarks(doneAt: 1), finished.id: TasksMarks(archivedAt: 1, doneAt: 1),
                                             working.id: TasksMarks(archivedAt: 1)])
        let rows = TasksList.rows([waiting, finished, working], marks: marked)
        try require(rows[0].group == .done && rows[0].card.status == .needsInput && rows[0].state == plain[0].state,
                    "A question marked as done moves to Done unanswered and its own state stays the same")
        try require(rows[1].group == .archived, "Archived wins over done")
        try require(rows[2].group == .archived, "Archived running work is in Archived")
        guard case .grouped(let sections) = TasksList.listing(rows) else {
            throw NativeTaskFixture.Failure.assertion("Marked work stays grouped")
        }
        try require(sections.map(\.group) == [.done, .archived], "Archived comes last and Needs your answer is gone once its only piece is done")
        try require(TasksGroup.archived.title == "Archived" && TasksFilter.archived.group == .archived && TasksFilter.archived.title == "Archived",
                    "Archived is a group and a filter with the same name")
        try require(TasksGroup.foldedAtFirst == [.archived], "Archived starts folded")
        try require(TasksList.ordered(TasksList.listing(rows), folded: TasksGroup.foldedAtFirst).map(\.id) == [waiting.id],
                    "A folded Archived group is skipped by the arrow keys")
        try require(TasksFilter.archived.unfolding(TasksGroup.foldedAtFirst).isEmpty, "Choosing Archived opens it")
        guard case .grouped(let onlyArchived) = TasksList.listing(rows, filter: .archived) else {
            throw NativeTaskFixture.Failure.assertion("The Archived filter keeps groups")
        }
        try require(onlyArchived.map(\.group) == [.archived] && onlyArchived.first?.rows.count == 2, "The Archived filter shows only archived work")
        guard case .grouped(let none) = TasksList.listing(plain) else {
            throw NativeTaskFixture.Failure.assertion("Plain work stays grouped")
        }
        try require(!none.contains { $0.group == .archived }, "Archived is shown only when something is in it")

        let removed = TasksList.rows([waiting, finished], marks: TasksMarksTable(removed: [finished.id]))
        try require(removed.map(\.id) == [waiting.id], "Deleted work is left out of the list")
    }

    static func offeredActions() throws {
        let fixture = OngoingWorkFixture.self
        func row(_ reference: NativeTaskReference, _ marks: TasksMarks = TasksMarks()) -> TasksRow {
            TasksList.row(reference, order: 0, marks: marks)
        }
        let always: [TasksAction] = [.rename, .archive, .delete]
        let running = row(try fixture.reference(conversationID: chat, title: "Lumber prices", state: "running"))
        try require(TasksActions.offered(running) == [.stop] + always && TasksActions.disabled(running).isEmpty,
                    "Running work offers Stop and never Mark as done")
        let preparing = row(try fixture.reference(conversationID: chat, title: "Starting", state: nil))
        try require(TasksActions.offered(preparing) == [.stop] + always, "Work that is starting offers Stop")
        let stopping = row(try fixture.reference(conversationID: chat, title: "Stopping", state: "running", cancelRequested: true))
        try require(TasksActions.offered(stopping) == [.stop] + always && TasksActions.disabled(stopping) == [.stop],
                    "Work already stopping shows Stop without letting it be pressed again")

        let waiting = row(try fixture.reference(conversationID: chat, title: "Pick a supplier", state: "needs_decision", decision: TasksSelftest.choice))
        let stopHere = NativeTaskCardPresentation.choiceTitle("stop") ?? ""
        try require(TasksActions.offered(waiting) == [.answer(choice: "stop", title: stopHere), .markDone] + always,
                    "A question offers its own answer with the card's words, then Mark as done")
        try require(TasksActions.menu(TasksActions.offered(waiting)) == [.markDone] + always,
                    "A row's menu never answers a question, so an answer is only given where its details show")
        let twoChoices: [String: Any] = ["id": "happened", "prompt": "Did the delivery arrive?", "choices": ["it_happened", "it_did_not"]]
        let asked = row(try fixture.reference(conversationID: chat, title: "Delivery", state: "needs_decision", decision: twoChoices))
        let question = CardQuestion.make(choices: ["it_happened", "it_did_not"], stop: nil)
        try require(TasksActions.answers(TasksActions.card(asked, chat: nil))
                    == [.answer(choice: "it_did_not", title: question?.answers.declineTitle ?? ""),
                        .answer(choice: "it_happened", title: question?.answers.allowTitle ?? "")],
                    "Two answers follow the card's own order and words")
        try require(TasksActions.offered(waiting, connected: false) == [.markDone] + always,
                    "With nothing connected a question offers no answers, as its card does")
        var savedCard = waiting.card
        savedCard.choices = []
        try require(TasksActions.offered(waiting, chat: savedCard) == [.markDone] + always,
                    "An answer already given in the chat is not offered again")

        let retryDecision: [String: Any] = ["id": "again", "prompt": "Try again?", "choices": ["retry"]]
        let failed = row(try fixture.reference(conversationID: chat, title: "Seed order", state: "needs_decision", decision: retryDecision))
        try require(TasksActions.offered(failed) == [.retry, .markDone] + always, "Work its card offers to retry offers Retry")
        try require(TasksAction.retry.title == NativeTaskCardPresentation.choiceTitle("retry"), "Retry uses the card's word")
        let gaveUp = row(try fixture.reference(conversationID: chat, title: "Failed", state: "failed"))
        try require(TasksActions.offered(gaveUp) == [.markDone] + always, "Work that couldn't finish with no retry on its card offers no Retry")

        let finished = row(try fixture.reference(conversationID: chat, title: "Quick answer", workerType: "companion", state: "completed",
                                                 result: TasksSelftest.answer("Quick answer")))
        try require(TasksActions.offered(finished) == always, "Finished work is already in Done, so it isn't offered Mark as done")
        let stopped = row(try fixture.reference(conversationID: chat, title: "Halted", state: "canceled"))
        try require(TasksActions.offered(stopped) == [.markDone] + always, "Stopped work offers Mark as done")
        let markedDone = row(try fixture.reference(conversationID: chat, title: "Halted", state: "canceled"), TasksMarks(doneAt: 1))
        try require(TasksActions.offered(markedDone) == [.markNotDone] + always, "Work marked as done offers Mark as not done")
        let archived = row(try fixture.reference(conversationID: chat, title: "Quick answer", workerType: "companion", state: "completed",
                                                 result: TasksSelftest.answer("Quick answer")), TasksMarks(archivedAt: 1))
        try require(TasksActions.offered(archived) == [.markDone, .rename, .unarchive, .delete], "Archived work offers Unarchive")
        let archivedRunning = row(try fixture.reference(conversationID: chat, title: "Lumber prices", state: "running"), TasksMarks(archivedAt: 1))
        try require(TasksActions.offered(archivedRunning) == [.stop, .rename, .unarchive, .delete], "Archived running work can still be stopped")

        try require(TasksAction.delete.destructive && !TasksAction.rename.destructive, "Only Delete is marked destructive")
        try require([TasksAction.stop, .markDone, .markNotDone, .rename, .archive, .unarchive, .delete].map(\.title)
                    == ["Stop", "Mark as done", "Mark as not done", "Rename", "Archive", "Unarchive", "Delete"], "Each action reads plainly")
        try require(TasksActions.deleteQuestion("Garden plan") == "Delete \u{201C}Garden plan\u{201D}?", "The confirmation names what it deletes")
    }

    static func renaming() throws {
        let repository = try Delivery.memoryRepository()
        let work = try Delivery.work(repository, workerType: "document", title: "Winter reading plan", conversationID: chat)
        let id = work.reference.id
        let store = makeStore(repository)
        try require(shownCards(store, id: id).map(\.title) == ["Winter reading plan"], "The chat shows the card with its own title first")

        try require(store.renameTask(id, to: "Reading list for January"), "Saving a new name succeeds")
        let row = store.taskRows().first { $0.id == id }
        try require(row?.title == "Reading list for January", "The new name is the row's title")
        let detail = row.map(TasksStepsModel.detail)
        try require(detail?.title == "Reading list for January", "The detail shows the new name")
        try require(TasksList.visible(store.taskRows(), filter: .all, search: "january", name: nil).map(\.id) == [id], "Search finds the new name")
        try require(shownCards(store, id: id).map(\.title) == ["Reading list for January"], "The card in the chat shows the new name")
        try require(try savedCards(repository, id: id).map(\.title) == ["Reading list for January"], "The saved card has the new name")

        try require(store.renameTask(id, to: "   "), "Saving an empty name succeeds")
        let cleared = store.taskRows().first { $0.id == id }
        try require(cleared?.title == "Winter reading plan" && cleared.map(TasksStepsModel.detail)?.title == "Winter reading plan",
                    "Clearing the name brings back the original in the list and the detail")
        try require(shownCards(store, id: id).map(\.title) == ["Winter reading plan"]
                    && (try savedCards(repository, id: id).map(\.title)) == ["Winter reading plan"],
                    "Clearing the name brings back the original on the card")

        let cardBefore = shownCards(store, id: id)
        let savedBefore = try savedCards(repository, id: id)
        try require(store.markTask(id, done: true) && store.taskRows().first { $0.id == id }?.group == .done
                    && store.taskRows().first { $0.id == id }.flatMap(store.taskProblem) == nil, "Mark as done moves it at once with no problem line")
        try require(shownCards(store, id: id) == cardBefore && (try savedCards(repository, id: id)) == savedBefore
                    && store.taskRows().first { $0.id == id }?.card.status == TasksList.row(work.reference, order: 0).card.status,
                    "Mark as done leaves the work and its card alone")
        store.archiveTask(id, archived: true)
        try require(store.taskRows().first { $0.id == id }?.group == .archived, "Archive moves it at once")
        store.archiveTask(id, archived: false)
        store.markTask(id, done: false)
        try require(store.taskRows().first { $0.id == id }?.group == TasksList.row(work.reference, order: 0).group,
                    "Unarchive and Mark as not done return it to its own group")
    }

    static func decisionContext() throws {
        let fixture = OngoingWorkFixture.self
        let details = "Run a command\ncommand: ls -la\nfolder: ~/Garden"
        let notice = "This runs on your Mac."
        let approval: [String: Any] = ["id": "run", "prompt": "Run this command?", "choices": ["approve", "decline"],
                                       "details": details, "notice": notice]
        let asking = TasksList.row(try fixture.reference(conversationID: chat, title: "Tidy the garden folder", workerType: "companion",
                                                         state: "needs_decision", decision: approval), order: 0)
        let context = TasksActions.decision(asking)
        try require(context?.details == details && context?.notice == notice,
                    "A command approval shows the same details and notice in the detail as on its card")
        try require(TasksActions.offered(asking).prefix(2).map(\.id) == ["answer.decline", "answer.approve"],
                    "The approval's Decline and Allow follow the details")
        let finished = TasksList.row(try fixture.reference(conversationID: chat, title: "Quick answer", workerType: "companion", state: "completed",
                                                           result: TasksSelftest.answer("Quick answer")), order: 0)
        try require(TasksActions.decision(finished) == nil, "Work with no question shows no decision details")
    }

    static func failedDocument(_ work: Delivery.Work) throws -> NativeTaskSnapshot {
        try Delivery.snapshot(work.reference, remote: work.remote, state: "failed",
                              checkpoint: ["phase": "draft", "outline": TasksSelftest.outline(["Week one", "Week two"]),
                                           "drafts": ["Two short novels to start."]])
    }

    static func deliveredCards(_ repository: LocalChatRepository, _ work: Delivery.Work) throws -> [NativeTaskCardPresentation] {
        try Delivery.delivered(repository, work.conversationID).flatMap { message in
            message.displayBlocks.compactMap { block -> NativeTaskCardPresentation? in
                if case .taskCard(let card) = block, card.id == work.reference.id.uuidString { return card }
                return nil
            }
        }
    }

    static func renamingDelivered() throws {
        let repository = try Delivery.memoryRepository()
        let failed = try Delivery.work(repository, workerType: "document", title: "Winter reading plan", conversationID: chat)
        _ = try Delivery.save(repository, failed, try failedDocument(failed))
        _ = try repository.deliverTaskMessages(id: failed.reference.id)
        try require(try deliveredCards(repository, failed).map(\.title) == ["Winter reading plan"], "The unfinished document arrives as its own card")
        let store = makeStore(repository)
        try require(store.renameTask(failed.reference.id, to: "January reading"), "Renaming finished work succeeds")
        try require(try deliveredCards(repository, failed).map(\.title) == ["January reading"]
                    && shownCards(store, id: failed.reference.id).map(\.title).allSatisfy { $0 == "January reading" }
                    && !shownCards(store, id: failed.reference.id).isEmpty,
                    "Renaming updates a card that already arrived in the chat")
        try require(store.renameTask(failed.reference.id, to: ""), "Clearing the name succeeds")
        try require(try deliveredCards(repository, failed).map(\.title) == ["Winter reading plan"],
                    "Clearing the name restores the arrived card's original title")

        let later = try Delivery.work(repository, workerType: "document", title: "Spring reading plan", conversationID: chat)
        _ = try repository.setTaskName(id: later.reference.id, name: "April reading")
        _ = try Delivery.save(repository, later, try failedDocument(later))
        _ = try repository.deliverTaskMessages(id: later.reference.id)
        try require(try deliveredCards(repository, later).map(\.title) == ["April reading"], "A card that arrives after a rename uses the new name")
    }

    static func deletingDeliveredResult() throws {
        let repository = try Delivery.memoryRepository()
        let read = try Delivery.work(repository, title: "Quiet reading rooms", conversationID: chat)
        _ = try Delivery.save(repository, read, try Delivery.research(read))
        _ = try repository.deliverTaskMessages(id: read.reference.id)
        let seen = try Delivery.delivered(repository, read.conversationID).filter { !$0.text.isEmpty }
        try require(!seen.isEmpty, "The finished report arrives in its chat before anything is deleted")
        _ = try repository.deleteTask(id: read.reference.id, pressedAt: Date())
        let kept = try repository.messages(conversationID: read.conversationID)
        try require(seen.allSatisfy { report in kept.contains { $0.id == report.id && $0.text == report.text } },
                    "A report delivered before Delete was pressed stays in the chat as it was seen")
        try require(kept.allSatisfy { message in !message.displayBlocks.contains { TasksMarksStore.showsCard($0, id: read.reference.id) } },
                    "The deleted work's card is gone from the chat")

        let racing = try Delivery.work(repository, title: "Reading room hours", conversationID: chat)
        let pressed = Date()
        _ = try Delivery.save(repository, racing, try Delivery.research(racing))
        _ = try repository.deliverTaskMessages(id: racing.reference.id)
        let late = try Delivery.delivered(repository, racing.conversationID).filter { $0.delivery?.referenceID == racing.reference.id.uuidString }.map(\.id)
        let deletion = try repository.deleteTask(id: racing.reference.id, pressedAt: pressed)
        let after = try repository.messages(conversationID: racing.conversationID).map(\.id)
        try require(!late.isEmpty && Set(late).isSubset(of: deletion.removedMessages) && Set(after).isDisjoint(with: late),
                    "A result that arrives after Delete was pressed is removed with the work")
        let before = try repository.messages(conversationID: racing.conversationID).map(\.id)
        _ = try repository.deliverTaskMessages(id: racing.reference.id)
        try require(try repository.messages(conversationID: racing.conversationID).map(\.id) == before,
                    "Nothing from deleted work is delivered afterwards")
    }

    static func staleUpdate() throws {
        let fixture = OngoingWorkFixture.self
        let race = "work-actions-race"
        let first = try fixture.reference(conversationID: race, title: "Compare seed catalogs", state: "running")
        let second = try fixture.reference(conversationID: race, title: "Price raised beds", state: "running")
        let firstCard = TasksList.row(first, order: 0).card
        var secondCard = TasksList.row(second, order: 1).card
        var reply = Message(role: .assistant, text: "", createdAt: Date(), state: .complete)
        reply.displayBlocks = [.taskCard(secondCard)]
        let store = makeStore(try Delivery.memoryRepository())
        store.conversations = [Conversation(id: race, title: "Two pieces", messages: [reply], updatedAt: Date())]
        store.taskRowsCache.marks.removed = [first.id]
        secondCard.milestone = "Reading the third catalog."
        let stale = NativeTaskMessageUpdate(conversationID: race, messageID: reply.id,
                                            blocks: [.taskCard(firstCard), .taskCard(secondCard)], referenceID: second.id)
        store.applyNativeTaskUpdates([stale])
        try require(shownCards(store, id: first.id).isEmpty, "A late update for other work never brings back a deleted card")
        try require(shownCards(store, id: second.id).map(\.milestone) == ["Reading the third catalog."], "The other work's own update still lands")
        let filtered = TasksMarksStore.withoutRemoved([stale, NativeTaskMessageUpdate(conversationID: race, messageID: reply.id, blocks: [],
                                                                                         referenceID: first.id)], removed: [first.id])
        try require(filtered.count == 1 && filtered.first?.blocks.count == 1, "Updates for deleted work are dropped and its cards are taken out of others")
    }

    static func failuresShow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil,
                              attachmentStore: NativeAttachmentStore(directory: directory), nativeTaskClient: .live,
                              artifactPersistenceEnabled: false)
        let reference = try OngoingWorkFixture.reference(conversationID: chat, title: "Quick answer", workerType: "companion",
                                                         state: "completed", result: TasksSelftest.answer("Quick answer"))
        store.nativeTaskReferences = [reference]
        store.section = .tasks
        let row = TasksList.row(reference, order: 0)
        try require(!store.markTask(reference.id, done: true) && store.taskProblem(row) == TasksActions.saveFailed
                    && store.selectedTaskID == reference.id, "A mark that can't be saved says so in the detail")
        try require(!store.archiveTask(reference.id, archived: true) && store.taskProblem(row) == TasksActions.saveFailed,
                    "An archive that can't be saved says so")
        try require(!store.renameTask(reference.id, to: "Pruning notes"), "A name that can't be saved is reported to the sheet")
        let deleted = await store.deleteTask(reference.id, waiting: .milliseconds(100))
        try require(!deleted && store.taskProblem(row) == TasksActions.saveFailed && store.taskRows().contains { $0.id == reference.id },
                    "A delete that can't be saved keeps the work and says so")
    }

    static func deleting() async throws {
        let repository = try Delivery.memoryRepository()
        let work = try Delivery.work(repository, workerType: "document", title: "Winter reading plan", conversationID: chat)
        let id = work.reference.id
        _ = try Delivery.save(repository, work, try Delivery.snapshot(work.reference, remote: work.remote, state: "canceled", canceled: true))
        try repository.saveConversation(Conversation(id: elsewhere, title: "Elsewhere", messages: [], updatedAt: Date()))
        var copy = Message(role: .assistant, text: "", createdAt: Date(), state: .complete)
        copy.displayBlocks = try savedCards(repository, id: id).map { NativeDisplayBlock.taskCard($0) }
        try repository.saveMessage(copy, conversationID: elsewhere, ordinal: 0)
        let mirrored = [copy.id.uuidString, id.uuidString, elsewhere]
        try await repository.database.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO native_task_card_mirrors(message_id, reference_id, conversation_id) VALUES(?, ?, ?)",
                           arguments: StatementArguments(mirrored))
        }
        let finishing = try Delivery.work(repository, workerType: "research", title: "Quiet reading spaces", conversationID: chat)
        _ = try Delivery.save(repository, finishing, try Delivery.research(finishing))
        let queued = try Delivery.work(repository, workerType: "document", title: "Spring reading plan", conversationID: chat)

        do {
            _ = try repository.deleteTask(id: queued.reference.id, pressedAt: Date())
            throw NativeTaskFixture.Failure.assertion("Work that hasn't confirmed its stop can't be deleted")
        } catch TasksMarksError.stillRunning {}
        try require(try !outbox(repository, queued.reference.id).orphaned && !(try savedCards(repository, id: queued.reference.id)).isEmpty,
                    "Refusing to delete running work leaves its row and card alone")

        let store = makeStore(repository)
        store.selectedTaskID = id
        try require(store.taskRows().contains { $0.id == id } && shownCards(store, id: id).count == 2,
                    "Before deleting, the stopped work is listed and its card shows in both chats")

        let kept = await store.deleteTask(queued.reference.id, waiting: .milliseconds(300))
        try require(!kept && store.taskRows().contains { $0.id == queued.reference.id } && !shownCards(store, id: queued.reference.id).isEmpty,
                    "When the stop can't be confirmed the work and its card stay")
        let keptRow = store.taskRows().first { $0.id == queued.reference.id }
        try require(keptRow.flatMap(store.taskProblem) == ChatStore.workStopFailed && !(try outbox(repository, queued.reference.id).orphaned),
                    "It says it couldn't be stopped, with the card's own words, and stays attached to its chat")
        try require(keptRow.map { store.disabledTaskActions($0).contains(.delete) } == false, "Delete can be pressed again once it has finished trying")

        let deleted = await store.deleteTask(id)
        try require(deleted && !store.taskRows().contains { $0.id == id } && store.selectedTaskID == nil,
                    "Stopped work deletes straight away and leaves the list and the selection")
        let saved = try outbox(repository, id)
        try require(saved.orphaned && saved.conversation == nil, "The saved row is detached from its chat")
        try require(try savedCards(repository, id: id).isEmpty && shownCards(store, id: id).isEmpty, "Its card is gone from every chat")
        try require(try repository.messages(conversationID: elsewhere).isEmpty && !store.conversations.flatMap(\.messages).contains { $0.id == copy.id },
                    "A copy of its card in another chat is removed")
        try require(try repository.messages(conversationID: chat).contains { $0.id == work.reference.origin.assistantMessageID },
                    "The reply that started it stays in the chat")
        try require(try repository.projectTask(id: id, snapshot: nil) == nil && (try savedCards(repository, id: id)).isEmpty,
                    "Later progress never puts the card back")
        try require(try repository.taskMarksTable().removed.contains(id), "Deleted work is remembered as removed")

        let finished = await store.deleteTask(finishing.reference.id)
        let done = try outbox(repository, finishing.reference.id)
        try require(finished && done.orphaned && !done.saved, "Finished work is cleared as soon as it is deleted")
        try require(!store.taskRows().contains { $0.id == finishing.reference.id }, "Deleted finished work leaves the list")
    }

    static func refreshAfterStop() throws {
        let repository = try Delivery.memoryRepository()
        func stopping() throws -> (Delivery.Work, NativeTaskSnapshot, NativeTaskSnapshot) {
            let work = try Delivery.work(repository)
            let id = work.reference.id
            let running = try Delivery.snapshot(work.reference, remote: work.remote, state: "running")
            _ = try Delivery.save(repository, work, running)
            let requested = try repository.requestTaskCancellation(id: id)
            try require(!TasksMarksStore.stopConfirmed(requested), "Pressing Stop alone cannot confirm a stop")
            do {
                _ = try repository.deleteTask(id: id, pressedAt: Date())
                throw NativeTaskFixture.Failure.assertion("A local stop request allowed deletion before confirmation")
            } catch TasksMarksError.stillRunning {}
            let stopping = try Delivery.snapshot(work.reference, remote: work.remote, state: "running", canceled: true)
            let ack = try repository.acknowledgeTaskCancellation(id: id, snapshot: stopping)
            try require(TasksMarksStore.stopConfirmed(ack) && !ack.cancelDelivered, "Stop is acknowledged while final status is pending")
            return (work, running, stopping)
        }

        let (work, running, confirmed) = try stopping()
        let id = work.reference.id
        _ = try repository.projectTask(id: id, snapshot: nil)
        try require(try repository.taskReference(id: id)?.snapshot == confirmed && repository.taskProjection(id: id)?.snapshot == confirmed,
                    "Refreshing the card preserves the stop acknowledgment")
        _ = try repository.projectTask(id: id, snapshot: running)
        let late = try repository.acknowledgeTaskReference(id: id, snapshot: running)
        try require(try late.snapshot == confirmed && repository.taskProjection(id: id)?.snapshot == confirmed,
                    "A delayed running update cannot undo an acknowledged stop")
        _ = try repository.deleteTask(id: id, pressedAt: Date())
        let detached = try outbox(repository, id)
        try require(detached.orphaned && detached.conversation == nil && detached.saved,
                    "After confirmation deletion detaches the row while final status is pending")
        let canceled = try Delivery.snapshot(work.reference, remote: work.remote, state: "canceled", canceled: true)
        _ = try repository.acknowledgeTaskCancellation(id: id, snapshot: canceled)
        try require(try !outbox(repository, id).saved, "The final status retires the detached work")

        let (finishing, old, _) = try stopping()
        let result = try Delivery.research(finishing)
        _ = try repository.projectTask(id: finishing.reference.id, snapshot: result)
        _ = try repository.projectTask(id: finishing.reference.id, snapshot: old)
        try require(try repository.taskReference(id: finishing.reference.id)?.snapshot == result,
                    "A terminal result survives a stop acknowledgment and a late update")

        let (retry, prior, _) = try stopping()
        let next = NativeTaskSnapshot(id: prior.id, workerType: prior.workerType, payload: prior.payload, state: .running,
                                      checkpoint: prior.checkpoint, result: nil, decision: nil, cancelRequested: false,
                                      generation: prior.generation + 1, updatedAt: prior.updatedAt + 1)
        _ = try repository.acknowledgeTaskReference(id: retry.reference.id, snapshot: next)
        _ = try repository.projectTask(id: retry.reference.id, snapshot: nil)
        try require(try repository.taskReference(id: retry.reference.id)?.snapshot == next,
                    "Refreshing the card keeps a later run independent of the earlier stop")
    }

    static func stopThenDetach(_ repository: LocalChatRepository, _ id: UUID) throws -> (orphaned: Bool, stopReached: Bool) {
        try repository.database.read { db in
            let orphaned = try Bool.fetchOne(db, sql: "SELECT orphaned FROM native_task_outbox WHERE id = ?", arguments: [id.uuidString]) ?? false
            let reached = try Bool.fetchOne(db, sql: """
                SELECT cancel_requested = 1 OR state = 'canceled' FROM native_engine_tasks WHERE creation_key = ?
                """, arguments: [id.uuidString]) ?? false
            return (orphaned, reached)
        }
    }

    static func deletingRunningWork() async throws {
        let rig = try NativeWorkStopSelftest.Rig(origins: 2)
        try await rig.start()
        func research(_ index: Int, _ title: String) async throws -> NativeTaskReference {
            let request = try NativeResearchTaskRequest(objective: "Compare \(title.lowercased())", deliverables: ["A short comparison"], title: title)
            let reference = try await rig.service.submit(origin: rig.origins[index], request: request, profile: rig.harness.profile)
            let started = try await rig.harness.wait(seconds: 20) { rig.card(index)?.status == .working }
            try require(started, "The research is running before it is deleted: \(String(describing: rig.card(index)?.status))")
            return reference
        }

        let unreachable = try await research(0, "Quiet reading rooms")
        rig.gate[NativeWorkStopSelftest.down] = true
        let refused = await rig.store.deleteTask(unreachable.id, waiting: .milliseconds(800))
        try require(!refused && rig.store.taskRows().contains { $0.id == unreachable.id } && rig.card(0) != nil,
                    "When the stop can't reach the work, it stays listed with its card")
        try require(rig.store.taskRows().first { $0.id == unreachable.id }.flatMap(rig.store.taskProblem) == ChatStore.workStopFailed
                    && !(try outbox(rig.repository, unreachable.id).orphaned), "It says it couldn't be stopped and stays in its chat")
        rig.gate[NativeWorkStopSelftest.down] = false

        let reference = try await research(1, "Library study rooms")
        let deliveredBefore = try Delivery.delivered(rig.repository, rig.conversationID).map(\.id)
        let deleting = Task { await rig.store.deleteTask(reference.id) }
        var detachedFirst = false
        var detached = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !detached && ContinuousClock.now < deadline {
            let seen = try stopThenDetach(rig.repository, reference.id)
            if seen.orphaned {
                detached = true
                detachedFirst = !seen.stopReached
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        let deleted = await deleting.value
        try require(deleted, "Deletion succeeds once the stop is confirmed")
        try require(detached, "The stopped work leaves the chat")
        try require(!detachedFirst, "The stop reaches the running work before its row is detached")
        let stopped = try await rig.harness.wait(seconds: 15) { try rig.engineState(reference) == "canceled" }
        try require(stopped, "The running work stops: \(String(describing: try rig.engineState(reference)))")
        rig.gate[NativeWorkStopSelftest.release] = true
        try await Task.sleep(for: .milliseconds(1500))

        try require(try Delivery.delivered(rig.repository, rig.conversationID).map(\.id) == deliveredBefore,
                    "Nothing from the deleted work arrives in its chat after it is deleted")
        try require(try savedCards(rig.repository, id: reference.id).isEmpty && shownCards(rig.store, id: reference.id).isEmpty,
                    "No card for the deleted work comes back in any chat")
        try require(try outbox(rig.repository, reference.id).orphaned, "The saved row stays detached")
        rig.store.reloadNativeTaskReferences()
        rig.store.reloadTaskMarks()
        try require(!rig.store.taskRows().contains { $0.id == reference.id }, "The deleted work isn't listed again")
        await rig.stop()
    }
}
