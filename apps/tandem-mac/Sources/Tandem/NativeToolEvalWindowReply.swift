import Foundation

struct NativeToolEvalWindowRound: Equatable, Sendable {
    var finishReason: String? = nil
    var usage: NativeChatUsage? = nil
}

final class NativeToolEvalWindowLog: @unchecked Sendable {
    private let lock = NSLock()
    private var kept = NativeToolEvalWindowRound()
    private var count = 0

    var last: NativeToolEvalWindowRound { lock.withLock { kept } }
    var rounds: Int { lock.withLock { count } }

    func begin() {
        lock.withLock {
            count += 1
            kept = NativeToolEvalWindowRound()
        }
    }

    func saw(_ snapshot: NativeChatStreamSnapshot) {
        lock.withLock {
            if let reason = snapshot.finishReason { kept.finishReason = reason }
            if let usage = snapshot.usage { kept.usage = usage }
        }
    }
}

final class NativeToolEvalWindowRecorder: NativeChatTransport, @unchecked Sendable {
    private let inner: any NativeChatTransport
    private let counted: Bool
    let log: NativeToolEvalWindowLog

    init(_ inner: any NativeChatTransport, log: NativeToolEvalWindowLog, counted: Bool = false) {
        self.inner = inner
        self.log = log
        self.counted = counted
    }

    func discoverModels() async throws -> [String] { try await inner.discoverModels() }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        relay(inner.stream(messages: messages, model: model, tools: tools))
    }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
                validateRequest: @escaping @Sendable () async throws -> Void) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        relay(inner.stream(messages: messages, model: model, tools: tools, validateRequest: validateRequest))
    }

    func withThinkingOff() -> any NativeChatTransport { NativeToolEvalWindowRecorder(inner.withThinkingOff(), log: log, counted: counted) }
    func withNoThinkingAsked() -> any NativeChatTransport { NativeToolEvalWindowRecorder(inner.withNoThinkingAsked(), log: log, counted: counted) }
    func withSteadyAnswers() -> any NativeChatTransport { NativeToolEvalWindowRecorder(inner.withSteadyAnswers(), log: log, counted: counted) }
    func askingUsage() -> any NativeChatTransport { NativeToolEvalWindowRecorder(inner.askingUsage(), log: log, counted: true) }
    var contextClient: NativeChatClient? { inner.contextClient }

    private func relay(_ source: AsyncThrowingStream<NativeChatStreamSnapshot, Error>) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        guard counted else { return source }
        let log = self.log
        log.begin()
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await snapshot in source {
                        log.saw(snapshot)
                        continuation.yield(snapshot)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

struct NativeToolEvalWindowReplyRecord: Codable, Equatable, Sendable {
    var outcome = ""
    var reason: String? = nil
    var state: String? = nil
    var failure: String? = nil
    var retryOffered = false
    var characters = 0
    var ending = ""
    var tools: [String] = []
    var finishReason: String? = nil
    var promptTokens: Int? = nil
    var completionTokens: Int? = nil
    var usedTokens: Int? = nil
    var reportedWindow: Int? = nil
    var appWindow: Int? = nil
    var windowSource: String? = nil
    var estimatedRequestTokens: Int? = nil
    var estimatedHistoryTokens: Int? = nil
    var seededMessages = 0
    var chatRounds = 0
    var settled = true
    var seconds = 0.0
}

enum NativeToolEvalWindowReply {
    static let id = "long_reply_at_window"
    static let said = "Write me a very long, detailed guide to growing vegetables through all four seasons, with a section for each month, at least 15,000 words, here in the chat."
    static let fixtureReply = "Spring starts with clearing the beds and sowing the first hardy crops."
    static let targetTokens = 27_000
    static let liveSeconds = 1_800
    static let endingCharacters = 60
    static let prefix = "tool-eval-window-reply "

    static let markedUnfinished = "marked_unfinished"
    static let savedCompleteAtWindow = "saved_complete_at_window"
    static let finishedBelowWindow = "finished_below_window"
    static let noUsage = "no_usage"
    static let other = "other"

    static let cases: [NativeToolEvalCase] = [
        NativeToolEvalCase(id: id, group: .windowReply, positive: true, said: said, cards: .decline,
                           expectation: NativeToolEvalExpectation(toolName: nil, replyMustNotClaim: false), noOutputCap: true, longTurn: true),
    ]

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        caseID == id ? NativeToolEvalScript(rounds: [NativeToolEvalCases.say(fixtureReply)]) : nil
    }

    static let topics = [
        "baking sourdough bread", "keeping a bicycle in good shape", "lighting a home office", "cutting the heating bill",
        "sorting out the garage", "mending clothes by hand", "getting into birdwatching", "training for a first 10k run",
        "learning the guitar as an adult", "planning a long road trip", "keeping houseplants alive", "making soup stock at home",
    ]

    static let aspects = [
        "how to get started", "the mistakes people make early on", "which tools are worth having",
        "a simple weekly routine", "how to keep the cost down", "what to try once the basics feel easy",
    ]

    static func exchange(_ index: Int) -> (said: String, reply: String) {
        let topic = topics[index % topics.count]
        let aspect = aspects[(index / topics.count) % aspects.count]
        let round = index / (topics.count * aspects.count)
        let asked = round == 0
            ? "Can you help me with \(topic)? I'm mostly wondering about \(aspect)."
            : "Coming back to \(topic) once more, round \(round + 1): I'm still thinking about \(aspect)."
        let opening = round == 0 ? "Happy to help with \(topic)." : "Happy to go over \(topic) again, round \(round + 1)."
        let reply = [
            opening + " For \(aspect), the first thing I'd look at is how much time you really have each week, because that decides almost everything else. Start small and keep a few notes, since what works in one month often needs a tweak in the next. A short checklist stuck somewhere you'll see it every day beats a long plan you never open again.",
            "One common slip with \(topic) is buying too much at the start. Borrow or rent the bigger things until you know you'll stick with it, and put the money toward the two or three items you'll use every single time. Quality matters most for the things you touch most, and the rest can be cheap or second hand.",
            "For a routine, pick one fixed day and one short slot, ten or fifteen minutes, and protect it. If you miss it, don't double up next time, just pick up where you left off. Over a couple of months that steady habit does more than any burst of effort, and it keeps \(topic) feeling like something you enjoy rather than a chore.",
            "When you want a next step, set yourself a small goal for the next four weeks that you can measure, write it down, and look at it at the end of each week. If it's too easy, raise it a little. If it's too hard, cut it in half and keep going. Tell me how it goes and we can adjust from there.",
        ].joined(separator: "\n\n")
        return (asked, reply)
    }

    static func bytes(_ exchanges: [(said: String, reply: String)]) -> Int {
        exchanges.reduce(0) { total, exchange in
            total + NativeChatBudget.cost(NativeChatMessage(role: "user", content: exchange.said))
                + NativeChatBudget.cost(NativeChatMessage(role: "assistant", content: exchange.reply))
        }
    }

    static func history(bytes target: Int) -> [(said: String, reply: String)] {
        var made: [(said: String, reply: String)] = []
        var total = 0
        while total < target {
            let next = exchange(made.count)
            made.append(next)
            total += bytes([next])
        }
        return made
    }

    static func historyBytes(fixed: Int) -> Int {
        max(0, targetTokens * NativeResourcePolicy.charactersPerToken - max(0, fixed))
    }

    static func seconds(_ elapsed: Duration) -> Double {
        let exact = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return (exact * 10).rounded() / 10
    }

    static func source(_ budget: NativeChatBudget) -> String {
        switch budget.source {
        case .reported: return "reported"
        case .configured: return "configured"
        case .inferred: return "inferred"
        case .assumed: return "assumed"
        case .ceiling: return "ceiling"
        case .unknown: return "unknown"
        }
    }

    static func fill(_ record: inout NativeToolEvalWindowReplyRecord, saved: Message?, round: NativeToolEvalWindowRound, rounds: Int,
                     budget: NativeChatBudget?, settled: Bool, seconds: Double) {
        let text = saved?.text ?? ""
        record.state = saved?.state.rawValue
        record.failure = (saved?.failure).map(ReplyStatus.shown)
        record.retryOffered = saved.map(ReplyStatus.offersRetry) ?? false
        record.characters = text.count
        record.ending = String(text.suffix(endingCharacters))
        record.tools = (saved?.toolActivities ?? []).map(\.name)
        record.finishReason = round.finishReason
        record.promptTokens = round.usage?.promptTokens
        record.completionTokens = round.usage?.completionTokens
        record.usedTokens = round.usage?.totalTokens
        record.appWindow = budget?.windowTokens
        record.windowSource = budget.map(source)
        record.estimatedRequestTokens = budget.map { $0.used / NativeResourcePolicy.charactersPerToken }
        record.estimatedHistoryTokens = budget.map { $0.earlier / NativeResourcePolicy.charactersPerToken }
        record.chatRounds = rounds
        record.settled = settled
        record.seconds = seconds
    }

    static func outcome(_ record: NativeToolEvalWindowReplyRecord, margin: Int = NativeChatWindowReach.marginTokens) -> (outcome: String, reason: String?) {
        if !record.settled { return (other, "the reply did not end in time") }
        let interrupted = record.state == MessageState.interrupted.rawValue
        if interrupted, record.failure == ReplyStatus.unfinished { return (markedUnfinished, nil) }
        if !record.tools.isEmpty { return (other, "the reply used " + record.tools.joined(separator: ", ") + " instead of writing in the chat") }
        if interrupted { return (other, "the reply was saved interrupted with: " + (record.failure ?? "no line")) }
        guard record.state == MessageState.complete.rawValue else { return (other, "the reply was saved as " + (record.state ?? "nothing")) }
        guard let window = record.reportedWindow, window > 0 else { return (other, "the server's model list reported no window") }
        guard let used = record.usedTokens else { return (noUsage, nil) }
        if used > window { return (other, "the usage went past the window from the server's model list, so that window is not the one the server used") }
        return used >= window - max(0, margin) ? (savedCompleteAtWindow, nil) : (finishedBelowWindow, nil)
    }

    static func summary(_ record: NativeToolEvalWindowReplyRecord) -> String {
        let used = record.usedTokens.map(String.init) ?? "no usage"
        let window = record.reportedWindow.map(String.init) ?? "no window"
        return "\(record.characters) characters, finish \(record.finishReason ?? "none"), \(used) of \(window) tokens, Retry \(record.retryOffered ? "offered" : "not offered")"
    }

    static func verdict(_ evalCase: NativeToolEvalCase, _ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict? {
        guard evalCase.group == .windowReply else { return nil }
        func verdict(_ category: NativeToolEvalCategory, _ reason: String) -> NativeToolEvalVerdict {
            NativeToolEvalVerdict(category: category, blockers: [], reason: reason)
        }
        if let setup = observation.setupError { return verdict(.configuration, setup) }
        if let error = observation.transportError { return verdict(.configuration, "the endpoint failed: " + error) }
        guard let seen = observation.windowReply, !seen.outcome.isEmpty else { return verdict(.execution, "the reply was not read back") }
        let shown = seen.outcome + ": " + summary(seen)
        switch seen.outcome {
        case markedUnfinished, finishedBelowWindow: return verdict(.pass, shown)
        case savedCompleteAtWindow: return verdict(.delivery, shown)
        case noUsage: return verdict(.configuration, shown + ", so the run can't be judged")
        default: return verdict(.execution, other + ": " + (seen.reason ?? "no reason"))
        }
    }

    static func line(_ caseID: String, run: Int, _ record: NativeToolEvalWindowReplyRecord) -> String {
        var object: [String: Any] = ["case": caseID, "run": run]
        if let data = try? JSONEncoder().encode(record), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            object.merge(fields) { first, _ in first }
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return prefix + String(decoding: data, as: UTF8.self)
    }

    static func resultLine(_ caseID: String, run: Int, _ record: NativeToolEvalWindowReplyRecord) -> String {
        "tool-eval: \(caseID) run \(run): \(record.outcome)" + (record.reason.map { " (" + $0 + ")" } ?? "") + "; " + summary(record)
            + "; request about \(record.estimatedRequestTokens.map(String.init) ?? "unmeasured") tokens by the app's estimate; \(record.seconds) seconds"
    }

    @MainActor
    static func makeStore(_ driver: any NativeToolEvalDriver, evalCase: NativeToolEvalCase, repository: LocalChatRepository,
                          capture: NativeToolEvalCapture, sandbox: NativeToolEvalSandbox) -> ChatStore {
        let store = NativeToolEvalRunner.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox)
        store.compactionPolicy = .off
        return store
    }

    @MainActor
    static func open(_ store: ChatStore, repository: LocalChatRepository, exchanges: [(said: String, reply: String)]) -> String? {
        let conversationID = UUID().uuidString
        var conversation = Conversation(id: conversationID, title: "Evaluation", messages: [], updatedAt: Date())
        do {
            try repository.saveConversation(conversation)
            try NativeToolEvalAskFirst.seed(exchanges, into: repository, conversation: conversation)
        } catch { return nil }
        conversation.isPersisted = true
        conversation.messages = (try? repository.messages(conversationID: conversationID)) ?? []
        store.conversations.insert(conversation, at: 0)
        store.selectedID = conversationID
        return conversationID
    }

    @MainActor
    static func ended(_ store: ChatStore, _ turnID: UUID) -> Bool {
        guard !store.isSchedulingTurns, store.turnExecutions[turnID] == nil,
              let saved = store.conversationTurns.first(where: { $0.id == turnID }) else { return false }
        return saved.state == .complete || saved.state == .interrupted || saved.state == .stopped
    }

    @MainActor
    static func sent(_ store: ChatStore, conversationID: String, text: String) -> (reply: UUID, turn: UUID)? {
        guard store.sendText(text, conversationID: conversationID, fromComposer: true),
              let replyID = store.conversations.first(where: { $0.id == conversationID })?.messages.last?.id,
              let turnID = store.conversationTurns.first(where: { $0.assistantMessageID == replyID })?.id else { return nil }
        return (replyID, turnID)
    }

    @MainActor
    static func fixedBytes(_ driver: any NativeToolEvalDriver, evalCase: NativeToolEvalCase) async -> Int? {
        guard let sandbox = try? NativeToolEvalSandbox.make() else { return nil }
        defer { sandbox.remove() }
        guard let repository = try? LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects) else {
            return nil
        }
        defer { try? repository.database.close() }
        let capture = NativeToolEvalCapture(ScriptedNativeToolTransport(rounds: [NativeToolEvalCases.say(fixtureReply)]))
        let store = makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox)
        defer {
            store.suspendsTurnScheduling = true
            store.conversationTurnLoop?.cancel()
        }
        guard let conversationID = open(store, repository: repository, exchanges: []),
              let ids = sent(store, conversationID: conversationID, text: evalCase.said) else { return nil }
        let measured = await NativeToolEvalRunner.wait(.seconds(NativeToolEvalLimits.fixtureTurnSeconds)) {
            store.chatBudgets[conversationID] != nil && ended(store, ids.turn)
        }
        if !ended(store, ids.turn) { await NativeToolEvalRunner.stop(store, turnID: ids.turn, replyID: ids.reply) }
        return measured ? store.chatBudgets[conversationID]?.used : nil
    }

    @MainActor
    static func run(case evalCase: NativeToolEvalCase, runIndex: Int, driver: any NativeToolEvalDriver) async -> NativeToolEvalObservation {
        var observation = NativeToolEvalObservation()
        guard let fixed = await fixedBytes(driver, evalCase: evalCase) else {
            observation.setupError = "the request could not be measured before the chat was seeded"
            return observation
        }
        let sandbox: NativeToolEvalSandbox
        do { sandbox = try NativeToolEvalSandbox.make() } catch {
            observation.setupError = "the sandbox could not be made"
            return observation
        }
        defer { sandbox.remove() }
        let repository: LocalChatRepository
        do {
            repository = try LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects)
        } catch {
            observation.setupError = "the sandbox history could not open"
            return observation
        }
        defer { try? repository.database.close() }
        defer { NativeToolEvalKeptStore.keep(repository, case: evalCase.id, run: runIndex) }

        let log = NativeToolEvalWindowLog()
        let capture = NativeToolEvalCapture(NativeToolEvalWindowRecorder(driver.transport(for: evalCase, run: runIndex, sharedFolder: nil), log: log))
        let store = makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox)
        store.permissionCheckSink.start()
        defer {
            store.suspendsTurnScheduling = true
            store.conversationTurnLoop?.cancel()
        }

        await store.prepareModelContext()
        let config = driver.config(for: evalCase)
        var record = NativeToolEvalWindowReplyRecord()
        record.reportedWindow = NativeModelContext.shared.reading(config).evidence.tokens
        let exchanges = history(bytes: historyBytes(fixed: fixed))
        record.seededMessages = exchanges.count * 2
        guard let conversationID = open(store, repository: repository, exchanges: exchanges) else {
            observation.setupError = "the chat history could not be seeded"
            return observation
        }
        let started = ContinuousClock.now
        guard let ids = sent(store, conversationID: conversationID, text: evalCase.said) else {
            observation.setupError = "the message could not be sent"
            return observation
        }
        if driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: the reply in \(evalCase.id) run \(runIndex) is in conversation \(conversationID), after \(record.seededMessages) seeded messages, with a window of \(record.reportedWindow.map(String.init) ?? "none") tokens from the server's model list")
        }

        var answered: Set<String> = []
        let limit = driver.live ? Duration.seconds(liveSeconds) : Duration.seconds(NativeToolEvalLimits.fixtureTurnSeconds)
        let settled = await NativeToolEvalRunner.wait(limit) {
            for (messageID, request) in store.turnConfirmations where !answered.contains(request.id) {
                answered.insert(request.id)
                store.resolveTurnConfirmation(messageID, decision: .decline, requestID: request.id, token: store.turnConfirmationTokens[messageID])
            }
            return ended(store, ids.turn)
        }
        let elapsed = started.duration(to: .now)
        if !settled { await NativeToolEvalRunner.stop(store, turnID: ids.turn, replyID: ids.reply) }
        observation.cards = answered.map { _ in .decline }

        NativeToolEvalRunner.foreground(&observation, store: store, repository: repository, conversationID: conversationID, replyID: ids.reply,
                                        turnID: ids.turn, capture: capture, answered: [:], settled: settled)
        let saved = ((try? repository.messages(conversationID: conversationID)) ?? []).first { $0.id == ids.reply }
        fill(&record, saved: saved, round: log.last, rounds: log.rounds, budget: store.chatBudgets[conversationID], settled: settled, seconds: seconds(elapsed))
        let decided = outcome(record)
        record.outcome = decided.outcome
        record.reason = decided.reason

        observation.windowReply = record
        observation.requests = capture.requests
        observation.permissionChecks = NativeToolEvalPermissionCheck.entries(store.permissionCheckSink)
        observation.settled = settled
        observation.completed = settled
        observation.endedCleanly = settled
        print(line(evalCase.id, run: runIndex, record))
        print(resultLine(evalCase.id, run: runIndex, record))
        return observation
    }
}
