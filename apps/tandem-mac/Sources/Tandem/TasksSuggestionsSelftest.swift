import Foundation
import GRDB

final class TasksSuggestionScript: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String]
    private(set) var prompts: [[NativeChatMessage]] = []
    private let after: (@Sendable () async -> Void)?

    init(_ replies: [String], after: (@Sendable () async -> Void)? = nil) {
        self.replies = replies
        self.after = after
    }

    var calls: Int { lock.withLock { prompts.count } }
    var said: String { lock.withLock { prompts.flatMap { $0.map(\.content) }.joined(separator: "\n") } }

    var model: NativeRequestAuthorizer.Transport {
        { messages in
            let reply = self.lock.withLock {
                self.prompts.append(messages)
                return self.replies.isEmpty ? "{\"suggestions\":[]}" : self.replies.removeFirst()
            }
            if let after = self.after { await after() }
            return reply
        }
    }
}

@MainActor
final class TasksSuggestionStoreBox {
    var store: ChatStore?
}

@MainActor
enum TasksSuggestionsSelftest {
    static let require = NativeTaskFixture.require
    static let chat = "suggest-chat"
    static let hidden = "suggest-hidden"
    static let hiddenWords = "the quiet orchard plan"
    static let scratch = NativeTaskDeliverySelftest.scratch
    static let on = NativeMemorySettings(enabled: true, embeddingsModel: "", extractionModel: "", bankScope: "all",
                                         searchPastChats: true, generateFromChats: false)

    static func run() async throws {
        try migration()
        try saveAndReload()
        try listing()
        try previewAndTabs()
        try offSwitches()
        try await proposing()
        try await interval()
        try await unreadable()
        try await consentWithdrawnBeforeRepair()
        try await fallbackRechecksConsent()
        try await savedTitleSourceRechecked()
        try await promptKeepsExcludedTitlesOut()
        try await openingWorkNeverProposes()
        try offClearsThePreview()
        try sourceStaysReadable()
        try deletedChatTakesItsSuggestions()
        try startRequest()
        try await researchNeedsSearch()
        try await injectedStart()
        try await realStart()
    }

    static let far = "suggest-far-chat"

    static func sample(_ title: String, chatID: String = chat, service: String? = nil, kind: TasksSuggestionKind = .research,
                       state: TasksSuggestionState = .open, created: Date = Date()) -> TasksSuggestion {
        TasksSuggestion(title: title, reason: "You asked about it this week.",
                        source: TasksSuggestionSource(chatID: chatID, chatTitle: "Garden plans", service: service),
                        steps: ["Read the saved notes", "List the choices", "Draft a plan"], kind: kind, created: created, state: state)
    }

    static func directory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func migration() throws {
        let queue = try DatabaseQueue()
        try LocalChatRepository.migrator().migrate(queue, upTo: TasksMarksStore.migration)
        try require(try queue.read { try !$0.tableExists("native_task_suggestions") }, "An older database has no suggestions yet")
        try LocalChatRepository.migrator().migrate(queue)
        try require(try queue.read { try $0.tableExists("native_task_suggestions") && $0.tableExists("native_task_suggestion_checks") },
                    "The update adds the suggestions and their last check")
        try require(try queue.read { try TasksSuggestionsStore.read($0) }.isEmpty && (try queue.read { try TasksSuggestionsStore.checkedAt($0) }) == nil,
                    "An updated database starts with no suggestions and no check")
    }

    static func saveAndReload() throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("chat.sqlite")
        let first = try LocalChatRepository(url: file, artifactDirectory: scratch)
        let mulch = sample("Order mulch")
        let swap = sample("Plan around the seed swap", service: "Calendar")
        try first.saveTaskSuggestions([mulch, swap])
        let reopened = try LocalChatRepository(url: file, artifactDirectory: scratch)
        let loaded = try reopened.taskSuggestions()
        let saved = loaded.first { $0.id == swap.id }
        try require(loaded.count == 2 && saved?.title == swap.title && saved?.reason == swap.reason && saved?.steps == swap.steps
                    && saved?.source == swap.source && saved?.state == .open,
                    "Saved suggestions read back the same after opening again")
        try reopened.dismissTaskSuggestion(id: mulch.id)
        let again = try LocalChatRepository(url: file, artifactDirectory: scratch)
        try require(try again.taskSuggestions().first { $0.id == mulch.id }?.state == .dismissed, "Dismiss lasts after opening again")
        try again.saveTaskSuggestions([mulch])
        try require(try again.taskSuggestions().first { $0.id == mulch.id }?.state == .dismissed, "A dismissed suggestion never comes back")
        let work = UUID()
        try again.markTaskSuggestionStarted(id: swap.id, reference: work)
        try require(try LocalChatRepository(url: file, artifactDirectory: scratch).taskSuggestions().first { $0.id == swap.id }?.state == .started(work),
                    "A started suggestion keeps the work it started")
    }

    static func listing() throws {
        let now = Date()
        let all = [sample("Older", created: now.addingTimeInterval(-60)), sample("Newer", created: now),
                   sample("Gone", state: .dismissed), sample("Begun", state: .started(UUID()))]
        try require(TasksSuggestionList.open(all).map(\.title) == ["Newer", "Older"], "The list leaves out dismissed and started ones, newest first")
        try require(TasksSuggestionList.visible(all, search: "OLD").map(\.title) == ["Older"], "Search matches the title")
        try require(TasksSuggestionList.visible(all, search: "this week").count == 2, "Search matches the reason")
        try require(TasksSuggestionList.empty(all, search: "zzz", allowed: true) == .noMatch("zzz"), "A search with no match says so")
        try require(TasksSuggestionList.empty([sample("Gone", state: .dismissed)], search: "", allowed: true) == .nothing,
                    "Only dismissed ones reads as nothing to suggest")
        try require(TasksSuggestionList.nothingLine == "Nothing to suggest right now.", "The empty line is plain")
        let kept = TasksSuggestionList.fresh([sample("order  MULCH"), sample("Order mulch", service: "Calendar"), sample("New idea")],
                                             existing: [sample("Order mulch", state: .dismissed)], most: 5)
        try require(kept.map(\.title) == ["Order mulch", "New idea"], "A suggestion matching one already made, by title and source, is left out")
    }

    static func previewAndTabs() throws {
        let swap = sample("Plan around the seed swap", service: "Calendar")
        let preview = swap.preview
        try require(preview.steps.count == 3 && preview.steps.allSatisfy { $0.state == .upcoming } && preview.folded == 0,
                    "The preview draws every step as not started, with nothing folded")
        try require(swap.sourceLine() == "From Calendar in Garden plans" && sample("Order mulch").sourceLine() == "From Garden plans",
                    "The source names the chat, and the service when there is one")
        try require(swap.sourceLine(chatTitle: "Spring garden") == "From Calendar in Spring garden", "The source follows a renamed chat")
        try require(TasksTab.allCases == [.all, .suggested] && TasksTab.all.title == "All" && TasksTab.suggested.title == "Suggested",
                    "All and Suggested sit at the top of the list")
        try require(TasksTab.all.filters && !TasksTab.suggested.filters, "The filter menu belongs to All only")
        try require(TasksListState().tab == .all, "The list opens on All")
    }

    static func memoryStore(_ settings: NativeMemorySettings, script: TasksSuggestionScript) throws -> ChatStore {
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil,
                              repository: try LocalChatRepository(inMemory: true, artifactDirectory: scratch),
                              nativeMemorySettings: settings, artifactPersistenceEnabled: false)
        store.taskRowsCache.suggestionModel = script.model
        store.conversations = [seeded(), excluded()]
        return store
    }

    static func seeded() -> Conversation {
        let start = Date().addingTimeInterval(-3600)
        let ask = Message(role: .user, text: "What's on for the seed swap and should I order mulch?", createdAt: start)
        var reply = Message(role: .assistant, text: "The swap is Sunday at ten. Mulch delivery is cheapest in late February.",
                            createdAt: start.addingTimeInterval(5))
        reply.toolActivities = [NativeToolActivity(id: "call-1", toolID: "server:mcp:calendar", name: "list_events", title: "Calendar: list_events",
                                                   round: 0, request: "{}", result: "Seed swap, Sunday 10:00, library", state: .succeeded,
                                                   confirmationRequired: false)]
        return Conversation(id: chat, title: "Garden plans", messages: [ask, reply], updatedAt: Date())
    }

    static func excluded() -> Conversation {
        let ask = Message(role: .user, text: "Keep \(hiddenWords) between us.")
        let reply = Message(role: .assistant, text: "Of course, \(hiddenWords) stays here.")
        var conversation = Conversation(id: hidden, title: "Private", messages: [ask, reply], updatedAt: Date())
        conversation.memoryExcluded = true
        return conversation
    }

    static func item(_ title: String, chat: String = "c1", service: String = "", steps: [String] = ["Check the time", "Sort the seeds"],
                     reason: String = "It's this Sunday.", kind: String = "research") -> [String: Any] {
        ["title": title, "reason": reason, "chat": chat, "service": service, "steps": steps, "kind": kind]
    }

    static func reply(_ items: [[String: Any]]) -> String {
        String(data: (try? JSONSerialization.data(withJSONObject: ["suggestions": items])) ?? Data(), encoding: .utf8) ?? ""
    }

    static func offSwitches() throws {
        var pastOff = on
        pastOff.searchPastChats = false
        for (settings, label) in [(NativeMemorySettings.fresh, "Memory off"), (pastOff, "Search past chats off")] {
            let script = TasksSuggestionScript([reply([item("Plan around the seed swap")])])
            let store = try memoryStore(settings, script: script)
            try require(!store.suggestionsAllowed, "\(label) turns suggestions off")
            try require(TasksSuggestionList.empty([sample("Order mulch")], search: "", allowed: store.suggestionsAllowed) == .off,
                        "\(label) shows the plain line and no list")
            try require(store.suggestionWindow().isEmpty, "\(label) reads no chats")
        }
        try require(TasksSuggestionList.offLine == "Suggestions appear here when memory and past chats are on.", "The off line is plain")
    }

    static func proposing() async throws {
        let good = item("Plan around the seed swap", service: "calendar")
        let items = [good, item("Book the library room", service: "Mail"), item("Wrong chat", chat: "c9"),
                     item("Too many steps", steps: (1...7).map { "Step \($0)" }), ["title": "No reason", "chat": "c1", "steps": ["One"], "kind": "research"],
                     item("Book a helper", kind: "companion"), item("No kind").filter { $0.key != "kind" },
                     item("Order mulch early", kind: "document")]
        let script = TasksSuggestionScript([reply(items)])
        let store = try memoryStore(on, script: script)
        try require(store.openSuggestions().isEmpty, "Nothing is suggested before the tab is opened")
        await store.proposeSuggestions()
        try require(script.calls == 1, "Opening Suggested asks once")
        let shown = store.openSuggestions()
        try require(Set(shown.map(\.title)) == ["Plan around the seed swap", "Order mulch early"],
                    "Valid suggestions are kept and anything invalid is dropped, got \(shown.map(\.title))")
        try require(shown.first { $0.title == "Order mulch early" }?.kind == .document
                    && shown.first { $0.title == "Plan around the seed swap" }?.kind == .research,
                    "Each suggestion keeps the kind of work it is, research or a document")
        try require(shown.first { $0.title == "Plan around the seed swap" }?.source.service == "Calendar",
                    "A service is named only as the chat's saved results name it")
        try require(shown.allSatisfy { $0.source.chatID == chat && $0.source.chatTitle == "Garden plans" }, "Each suggestion keeps the chat it came from")
        try require(script.said.contains("Seed swap, Sunday 10:00") && script.said.contains("cheapest in late February"),
                    "The ask reads recent turns and the saved results in them")
        try require(!script.said.contains(hiddenWords), "A chat left out of memory is never read")
        try require(store.nativeTaskReferences.isEmpty, "Proposing starts nothing")
    }

    static func interval() async throws {
        let script = TasksSuggestionScript([reply([item("Plan around the seed swap")]), reply([item("Order mulch early")]),
                                            reply([item("Plan around the seed swap"), item("Sharpen the pruners")])])
        let store = try memoryStore(on, script: script)
        let now = Date()
        await store.proposeSuggestions(now: now)
        await store.proposeSuggestions(now: now.addingTimeInterval(TasksSuggestionProposer.interval - 60))
        try require(script.calls == 1, "No second ask inside the interval")
        await store.proposeSuggestions(force: true, now: now.addingTimeInterval(120))
        try require(script.calls == 2, "Suggest now asks again at once")
        await store.proposeSuggestions(now: now.addingTimeInterval(121 + TasksSuggestionProposer.interval))
        try require(script.calls == 3, "Once the interval passes, opening asks again")
        try require(store.openSuggestions().filter { $0.title == "Plan around the seed swap" }.count == 1,
                    "A repeat of an earlier suggestion is not added twice")
        try require(TasksSuggestionProposer.defaultIntervalHours == 4 && TasksSuggestionProposer.defaultMostSuggestions == 3,
                    "The interval and the most suggestions have declared defaults")
        try require(NativeChatBudget.configured(TasksSuggestionProposer.intervalHoursSetting, 4,
                                                [TasksSuggestionProposer.intervalHoursSetting: "6"]) == 6,
                    "The interval can be tuned from the environment")
    }

    static func unreadable() async throws {
        let script = TasksSuggestionScript(["Sure, here are some ideas.", "{\"oops\": true}"])
        let store = try memoryStore(on, script: script)
        try (store.repository as? LocalChatRepository)?.saveTaskSuggestions([sample("Order mulch")])
        store.reloadSuggestions()
        await store.proposeSuggestions()
        try require(script.calls == 1 + TasksSuggestionProposer.repairAttempts, "An unreadable answer is asked again once")
        try require(store.openSuggestions().map(\.title) == ["Order mulch"] && !store.taskRowsCache.proposeFailed,
                    "An answer that still can't be read leaves Suggested as it was")
    }

    static func sourceStaysReadable() throws {
        let store = try memoryStore(on, script: TasksSuggestionScript([]))
        let mulch = sample("Order mulch")
        let swap = sample("Plan around the seed swap")
        try (store.repository as? LocalChatRepository)?.saveTaskSuggestions([mulch, swap])
        store.reloadSuggestions()
        let found = store.suggestion(mulch.id)
        try require(found != nil, "A suggestion from a readable chat is shown")
        guard let shown = found else { return }
        let line = store.suggestionSourceLine(shown)
        try require(line == "From Garden plans" && !line.contains(chat), "The source line names the chat, never its id")
        store.conversations[0].title = "Spring garden"
        try require(store.suggestionSourceLine(shown) == "From Spring garden", "The source line follows a renamed chat")
        store.conversations[0].memoryExcluded = true
        try require(store.openSuggestions().isEmpty && store.suggestion(mulch.id) == nil,
                    "Excluding the chat hides what it suggested")
        store.conversations[0].memoryExcluded = false
        try require(store.openSuggestions().count == 2, "Including it again brings them back")
        store.conversations.removeAll { $0.id == chat }
        try require(store.openSuggestions().isEmpty, "A chat that's gone shows nothing it suggested")
    }

    static func deletedChatTakesItsSuggestions() throws {
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: scratch)
        try repository.saveConversation(seeded())
        try repository.saveConversation(excluded())
        let kept = sample("Water the seedlings", chatID: hidden)
        try repository.saveTaskSuggestions([sample("Order mulch"), sample("Plan around the seed swap", state: .dismissed), kept])
        try repository.deleteConversation(chat)
        let left = try repository.taskSuggestions()
        try require(left.map(\.id) == [kept.id], "Deleting a chat deletes everything it suggested, dismissed ones too")
        try require(!left.contains { $0.source.chatID == chat }, "Nothing from the deleted chat is left")
    }

    static func consentWithdrawnBeforeRepair() async throws {
        let holder = TasksSuggestionStoreBox()
        let script = TasksSuggestionScript(["Sure, here are some ideas.", reply([item("Order mulch early")])], after: {
            await MainActor.run { holder.store?.updateNativeMemory(settings: .fresh, service: nil) }
        })
        let store = try memoryStore(on, script: script)
        holder.store = store
        await store.proposeSuggestions()
        try require(script.calls == 1, "Turning memory off while it looks stops the repair before anything else is sent")
        try require(store.taskRowsCache.suggestions.isEmpty, "Nothing is added once memory is off")
    }

    static func fallbackRechecksConsent() async throws {
        let calls = CompanionTalkBox(0)
        let checks = CompanionTalkBox(0)
        let quiet = NativeRequestAuthorizer.quiet(transport: NativeOnItsOwnRejecting(status: 400, calls: calls), model: "local-model",
                                                  before: {
            checks.value += 1
            if checks.value > 1 { throw TasksSuggestionConsentWithdrawn() }
        })
        let answer = try? await quiet([NativeChatMessage(role: "user", content: "Anything worth doing?")])
        try require(answer == nil && calls.value == 1 && checks.value == 2,
                    "A server that turns down the first ask isn't asked again once memory is off")
        let open = CompanionTalkBox(0)
        let plain = try await NativeRequestAuthorizer.quiet(transport: NativeOnItsOwnRejecting(status: 400, calls: open), model: "local-model",
                                                           before: {})([NativeChatMessage(role: "user", content: "Anything worth doing?")])
        try require(plain == "plain" && open.value == 2, "With memory on, the plain ask still follows")
    }

    static func savedTitleSourceRechecked() async throws {
        let holder = TasksSuggestionStoreBox()
        let script = TasksSuggestionScript(["Sure, here are some ideas.", reply([item("Order mulch early")])], after: {
            await MainActor.run {
                guard let store = holder.store, let index = store.conversations.firstIndex(where: { $0.id == far }) else { return }
                store.conversations[index].memoryExcluded = true
            }
        })
        let store = try memoryStore(on, script: script)
        holder.store = store
        store.conversations.append(Conversation(id: far, title: "Last spring", messages: [], updatedAt: Date.distantPast))
        try (store.repository as? LocalChatRepository)?.saveTaskSuggestions([sample("Mend the cold frame", chatID: far)])
        store.reloadSuggestions()
        await store.proposeSuggestions()
        try require(script.calls == 1 && script.said.contains("Mend the cold frame"), "A saved title from a readable chat is listed once")
        try require(store.openSuggestions().isEmpty, "Excluding that chat mid-look stops the repair before its title is sent again")
    }

    static func promptKeepsExcludedTitlesOut() async throws {
        let script = TasksSuggestionScript([reply([])])
        let store = try memoryStore(on, script: script)
        let secret = sample("Prune \(hiddenWords)", chatID: hidden, state: .dismissed)
        let visible = sample("Order mulch")
        try (store.repository as? LocalChatRepository)?.saveTaskSuggestions([secret, visible])
        store.reloadSuggestions()
        await store.proposeSuggestions()
        try require(script.calls == 1 && script.said.contains(visible.title), "Titles from readable chats are listed so they aren't repeated")
        try require(!script.said.contains(hiddenWords), "A suggestion from a chat left out of memory never reaches the ask")
    }

    static func openingWorkNeverProposes() async throws {
        let script = TasksSuggestionScript([reply([item("Order mulch early")])])
        let store = try memoryStore(on, script: script)
        try (store.repository as? LocalChatRepository)?.setTaskSuggestionsChecked(at: Date().addingTimeInterval(-2 * TasksSuggestionProposer.interval))
        store.section = .tasks
        store.tasksTab = .suggested
        store.section = .chat
        store.openInTasks(UUID())
        for _ in 0..<5 { await Task.yield() }
        try require(script.calls == 0 && store.tasksTab == .all, "Opening a piece of work goes to All and never looks for suggestions")
        store.tasksTab = .suggested
        await store.tasksOpened()?.value
        try require(script.calls == 1, "Opening the list on Suggested looks once the interval has passed")
    }

    static func offClearsThePreview() throws {
        let store = try memoryStore(on, script: TasksSuggestionScript([]))
        let mulch = sample("Order mulch")
        try (store.repository as? LocalChatRepository)?.saveTaskSuggestions([mulch])
        store.reloadSuggestions()
        store.selectedSuggestionID = mulch.id
        try require(store.suggestion(mulch.id) != nil, "A selected suggestion shows while memory is on")
        var pastOff = on
        pastOff.searchPastChats = false
        for settings in [NativeMemorySettings.fresh, pastOff] {
            store.updateNativeMemory(settings: settings, service: nil)
            try require(store.suggestion(mulch.id) == nil && store.openSuggestions().isEmpty, "With a switch off there is no preview and no Start")
            store.settleSuggestionSelection()
            try require(store.selectedSuggestionID == nil, "With a switch off the selected suggestion is cleared")
            store.updateNativeMemory(settings: on, service: nil)
            store.selectedSuggestionID = mulch.id
        }
    }

    static func startRequest() throws {
        let store = try memoryStore(on, script: TasksSuggestionScript([]))
        let research = sample("Plan around the seed swap", service: "Calendar")
        let document = sample("Write the mulch order", kind: .document)
        for suggestion in [research, document] {
            guard let request = try store.suggestionRequest(suggestion) else {
                throw NativeTaskFixture.Failure.assertion("A suggestion from a readable chat can start")
            }
            try require(request.dot == nil && request.workerType == suggestion.kind.rawValue && request.scheduleID == nil,
                        "Start runs as ordinary \(suggestion.kind.rawValue) work, never the companion's")
            try require(request.objective.contains(suggestion.reason) && request.objective.contains("Read the saved notes"),
                        "The request carries the reason and the steps")
            try require(request.objective.contains("cheapest in late February") && request.objective.contains("Seed swap, Sunday 10:00"),
                        "The request carries the source chat's text and its saved result")
            try require(!request.objective.contains(hiddenWords), "Nothing from a chat left out of memory is carried")
            try require(TasksSuggestionList.fits(request.objective, deliverables: request.deliverables), "The request fits one request's room")
        }
        let long = TasksSuggestionChat(key: "c1", id: chat, title: "Garden plans", services: [],
                                       turns: (0..<400).map { "Person: \(String(repeating: "mulch ", count: 200)) \($0)" })
        let fitted = TasksSuggestionList.objective(research, source: long)
        try require(TasksSuggestionList.fits(fitted, deliverables: research.kind.deliverables) && fitted.contains(research.reason)
                    && fitted == TasksSuggestionList.objective(research, source: long),
                    "A long chat is cut to fit, the same way every time")
        let hiddenOne = sample("Prune the orchard", chatID: hidden)
        try require(try store.suggestionRequest(hiddenOne) == nil, "A suggestion from a chat left out of memory can't start")
    }

    static func researchNeedsSearch() async throws {
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil,
                              repository: try LocalChatRepository(inMemory: true, artifactDirectory: scratch),
                              nativeMemorySettings: on, nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
        store.conversations = [seeded()]
        let research = sample("Plan around the seed swap")
        try (store.repository as? LocalChatRepository)?.saveTaskSuggestions([research])
        store.reloadSuggestions()
        let started = await store.startSuggestion(research)
        try require(started == nil && store.taskRowsCache.startProblems[research.id] == TasksSuggestionList.searchMissing,
                    "Research with no search set up says so where a failed start shows")
        try require(store.conversations.count == 1 && store.nativeTaskReferences.isEmpty && store.openSuggestions().count == 1,
                    "Research with no search starts nothing and keeps the suggestion")
        try require(TasksSuggestionList.searchMissing == "Search isn't set up. Add a search URL in Settings.", "It's the line schedules use")
    }

    static func injectedStart() async throws {
        let store = try memoryStore(on, script: TasksSuggestionScript([]))
        let mulch = sample("Order mulch")
        try (store.repository as? LocalChatRepository)?.saveTaskSuggestions([mulch])
        store.reloadSuggestions()
        var calls = 0
        store.taskRowsCache.suggestionStarter = { _ in
            calls += 1
            return .failed(TasksSuggestionList.startFailed)
        }
        let failed = await store.startSuggestion(mulch)
        try require(failed == nil && calls == 1 && store.openSuggestions().count == 1
                    && store.taskRowsCache.startProblems[mulch.id] == TasksSuggestionList.startFailed,
                    "A start that fails keeps the suggestion and says so")
        let work = UUID()
        var starts = 0
        store.taskRowsCache.suggestionStarter = { _ in
            starts += 1
            return .started(work)
        }
        let started = await store.startSuggestion(mulch)
        try require(started == work && starts == 1 && store.openSuggestions().isEmpty && store.taskRowsCache.startProblems[mulch.id] == nil,
                    "Start runs the starter once and the suggestion leaves Suggested")
        let repeated = await store.startSuggestion(mulch)
        try require(repeated == nil && starts == 1, "Pressing Start again with the same suggestion starts nothing")
        let saved = try (store.repository as? LocalChatRepository)?.taskSuggestions().first { $0.id == mulch.id }
        try require(saved?.state == .started(work), "The suggestion keeps the work it started")
        let swap = sample("Plan around the seed swap")
        try (store.repository as? LocalChatRepository)?.saveTaskSuggestions([swap])
        store.reloadSuggestions()
        store.selectedSuggestionID = swap.id
        try require(store.dismissSuggestion(swap.id) && store.openSuggestions().isEmpty && store.selectedSuggestionID == nil,
                    "Dismiss removes it from the list at once")
    }

    static func realStart() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = try LocalChatRepository(url: folder.appendingPathComponent("chat.sqlite"), artifactDirectory: scratch)
        let config = NativeChatConfig(baseURL: URL(string: "https://fixture.invalid/v1")!, apiKey: nil, model: "fixture", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: config, nativeTransport: nil, repository: repository, nativeAssistantName: "Ada",
                              nativeMemorySettings: on, nativeSearchAvailable: { true }, artifactPersistenceEnabled: false)
        await store.connect()
        store.section = .tasks
        let source = seeded()
        try repository.saveConversation(source)
        store.conversations.insert(source, at: 0)
        let swap = sample("Plan around the seed swap", service: "Calendar")
        try repository.saveTaskSuggestions([swap])
        store.reloadSuggestions()
        try require(store.taskRows().isEmpty && !store.conversations.contains { $0.title == swap.title },
                    "Nothing is started before Start")
        guard let started = await store.startSuggestion(swap) else {
            throw NativeTaskFixture.Failure.assertion("Start runs the suggestion as ordinary work: \(store.taskRowsCache.startProblems[swap.id] ?? "")")
        }
        let rows = store.taskRows().filter { $0.id == started }
        guard let row = rows.first, rows.count == 1 else { throw NativeTaskFixture.Failure.assertion("The work shows once in All") }
        try require(row.reference.request.dot == nil && row.reference.request.workerType == "research", "The work is ordinary research")
        try require(row.group == .working || row.group == .needsYou || row.group == .failed, "The started work is in All")
        let conversation = store.conversations.first { $0.id == row.reference.origin.conversationID }
        try require(conversation?.title == swap.title && conversation?.id != chat, "Start runs it in its own new chat named for it")
        try require(store.selectedTaskID == started && store.tasksTab == .all && store.selectedSuggestionID == nil,
                    "The list switches to All with the new work selected")
        try require(try repository.taskSuggestions().first { $0.id == swap.id }?.state == .started(started) && store.openSuggestions().isEmpty,
                    "The suggestion is marked started with its work and leaves Suggested")
        let again = await store.startSuggestion(swap)
        try require(again == nil && store.taskRows().count == 1, "Starting again does nothing")
    }
}
