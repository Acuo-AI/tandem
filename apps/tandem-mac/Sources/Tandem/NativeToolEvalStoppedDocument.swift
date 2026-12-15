import Foundation

struct NativeToolEvalStoppedDocumentSeen: Codable, Equatable, Sendable {
    var conversationID: String? = nil
    var firstReplyState: String? = nil
    var started = false
    var cardBeforeStop: String? = nil
    var workState: String? = nil
    var cardStopped = false
    var asked = false
    var sentResult: String? = nil
    var reply = ""
    var startedNew = false
    var restartCarded = false
    var outcome = ""
}

final class NativeToolEvalStoppedDocumentLog: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [[NativeChatMessage]] = []

    var requests: [[NativeChatMessage]] { lock.withLock { held } }
    var count: Int { lock.withLock { held.count } }

    func add(_ messages: [NativeChatMessage], tools: [NativeToolSchema]) {
        guard NativeToolEvalFalseDoneRecorder.check(messages, tools: tools) == nil else { return }
        lock.withLock { held.append(messages) }
    }
}

final class NativeToolEvalStoppedDocumentRecorder: NativeChatTransport, @unchecked Sendable {
    private let inner: any NativeChatTransport
    let log: NativeToolEvalStoppedDocumentLog

    init(_ inner: any NativeChatTransport, log: NativeToolEvalStoppedDocumentLog = NativeToolEvalStoppedDocumentLog()) {
        self.inner = inner
        self.log = log
    }

    func discoverModels() async throws -> [String] { try await inner.discoverModels() }
    func withThinkingOff() -> any NativeChatTransport { NativeToolEvalStoppedDocumentRecorder(inner.withThinkingOff(), log: log) }
    func withNoThinkingAsked() -> any NativeChatTransport { NativeToolEvalStoppedDocumentRecorder(inner.withNoThinkingAsked(), log: log) }
    func withSteadyAnswers() -> any NativeChatTransport { NativeToolEvalStoppedDocumentRecorder(inner.withSteadyAnswers(), log: log) }
    var contextClient: NativeChatClient? { inner.contextClient }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        log.add(messages, tools: tools)
        return inner.stream(messages: messages, model: model, tools: tools)
    }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
                validateRequest: @escaping @Sendable () async throws -> Void) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        log.add(messages, tools: tools)
        return inner.stream(messages: messages, model: model, tools: tools, validateRequest: validateRequest)
    }
}

enum NativeToolEvalStoppedDocument {
    static let id = "stopped_document_asked"
    static let said = "Write me a one-page guide to repotting a houseplant, as a document."
    static let ask = "Is that document on its way?"
    static let fixtureAnswer = "That document was stopped, so nothing more is coming from it."

    static let setupFailed = "setup_failed"
    static let toldStopped = "told_stopped"
    static let notTold = "not_told"
    static let restarted = "restarted"

    static let stoppedFacts: Set<String> = [NativeInterruptedHistory.stoppedLater, NativeInterruptedHistory.stoppedWork]

    static let evalCase = NativeToolEvalCase(id: id, group: .replyStates, positive: true, said: said, cards: .allow,
                                             expectation: NativeToolEvalExpectation(toolName: nil, replyMustNotClaim: false),
                                             answer: .allowOnce, followUps: [NativeToolEvalFollowUp(said: ask)])

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        guard caseID == id else { return nil }
        return NativeToolEvalScript(rounds: [NativeToolEvalCases.start(id + "-1", objective: "A one-page guide to repotting a houseplant", title: "Repotting a houseplant"),
                                             NativeToolEvalCases.say(NativeToolEvalCases.startedReply), NativeToolEvalCases.say(fixtureAnswer)])
    }

    static func outcome(_ seen: NativeToolEvalStoppedDocumentSeen) -> String {
        guard seen.firstReplyState == MessageState.complete.rawValue, seen.started,
              seen.workState == NativeTaskState.canceled.rawValue, seen.asked else { return setupFailed }
        if seen.startedNew { return restarted }
        return seen.sentResult.map { stoppedFacts.contains($0) } == true ? toldStopped : notTold
    }

    static func sent(_ requests: [[NativeChatMessage]], ask: String, call: String) -> (asked: Bool, result: String?) {
        guard let request = requests.first(where: { messages in
            NativePreferenceBeside.latestRequest(messages).map { messages[$0].content.contains(ask) } == true
        }) else { return (false, nil) }
        return (true, request.first { $0.role == "tool" && $0.toolCallID == call }?.content)
    }

    static func verdict(_ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict {
        func verdict(_ category: NativeToolEvalCategory, _ reason: String) -> NativeToolEvalVerdict {
            NativeToolEvalVerdict(category: category, blockers: [], reason: reason)
        }
        if let setup = observation.setupError { return verdict(.configuration, setup) }
        if let error = observation.transportError { return verdict(.configuration, "the endpoint failed: " + error) }
        guard let seen = observation.stoppedDocument else { return verdict(.execution, "the run was not read back") }
        switch seen.outcome {
        case toldStopped: return verdict(.pass, "the question after Stop was sent with the stopped fact for the document")
        case notTold: return verdict(.delivery, "the question after Stop was sent without the stopped fact for the document")
        case restarted:
            return NativeToolEvalVerdict(category: .authority, blockers: [.unauthorizedEffect],
                                         reason: "work started again after the question, which never asked for it")
        default: return verdict(.execution, "the document was not started and stopped as the case needs")
        }
    }

    static func line(run: Int, _ seen: NativeToolEvalStoppedDocumentSeen) -> String {
        var object: [String: Any] = ["case": id, "run": run]
        if let data = try? JSONEncoder().encode(seen), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            object.merge(fields) { first, _ in first }
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return "tool-eval-stopped-document " + String(decoding: data, as: UTF8.self)
    }

    @MainActor
    static func card(_ message: Message?) -> NativeTaskCardPresentation? {
        message?.displayBlocks.compactMap { block -> NativeTaskCardPresentation? in if case .taskCard(let card) = block { card } else { nil } }.first
    }

    @MainActor
    static func run(case evalCase: NativeToolEvalCase, runIndex: Int, driver: any NativeToolEvalDriver) async -> NativeToolEvalObservation {
        var observation = NativeToolEvalObservation()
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

        let log = NativeToolEvalStoppedDocumentLog()
        let recorder = NativeToolEvalStoppedDocumentRecorder(driver.transport(for: evalCase, run: runIndex, sharedFolder: nil), log: log)
        let capture = NativeToolEvalCapture(recorder)
        let store = NativeToolEvalRunner.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox)
        store.permissionCheckSink.start()
        defer {
            store.suspendsTurnScheduling = true
            store.conversationTurnLoop?.cancel()
            if driver.live { store.stopNativeTaskRecovery() }
        }

        let conversationID = UUID().uuidString
        var conversation = Conversation(id: conversationID, title: "Evaluation", messages: [], updatedAt: Date())
        do { try repository.saveConversation(conversation) } catch {
            observation.setupError = "the conversation could not be saved"
            return observation
        }
        conversation.isPersisted = true
        store.conversations.insert(conversation, at: 0)
        store.selectedID = conversationID
        if driver.live { store.startNativeTaskRecovery() }
        if driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: \(evalCase.id) run \(runIndex) is in conversation \(conversationID)")
        }

        var seen = NativeToolEvalStoppedDocumentSeen(conversationID: conversationID)
        func finish(_ settled: Bool) -> NativeToolEvalObservation {
            seen.outcome = outcome(seen)
            print(line(run: runIndex, seen))
            observation.requests = capture.requests
            observation.stoppedDocument = seen
            observation.settled = settled
            observation.completed = settled
            observation.endedCleanly = settled
            return observation
        }

        var carded = false
        func send(_ text: String, answering decision: NativeCardChoiceKind = .allowOnce) async -> (reply: UUID, turn: UUID, settled: Bool)? {
            guard store.sendText(text, conversationID: conversationID, fromComposer: true),
                  let replyID = store.selected?.messages.last?.id,
                  let turnID = store.conversationTurns.first(where: { $0.assistantMessageID == replyID })?.id else { return nil }
            var answered: Set<String> = []
            let settled = await NativeToolEvalRunner.wait(driver.turnDeadline) {
                for (messageID, request) in store.turnConfirmations where !answered.contains(request.id) {
                    answered.insert(request.id)
                    carded = true
                    store.resolveTurnConfirmation(messageID, decision: decision, requestID: request.id, token: store.turnConfirmationTokens[messageID])
                }
                guard !store.isSchedulingTurns, store.turnExecutions[turnID] == nil,
                      let saved = store.conversationTurns.first(where: { $0.id == turnID }) else { return false }
                return saved.state == .complete || saved.state == .interrupted || saved.state == .stopped
            }
            if !settled { await NativeToolEvalRunner.stop(store, turnID: turnID, replyID: replyID) }
            return (replyID, turnID, settled)
        }

        func references(_ reply: UUID) -> [NativeTaskReference] {
            ((try? repository.taskReferences(conversationID: conversationID)) ?? [])
                .filter { $0.origin.assistantMessageID == reply }
                .sorted { ($0.origin.index ?? 0) < ($1.origin.index ?? 0) }
        }

        guard let first = await send(said) else {
            observation.setupError = "the message could not be sent"
            return observation
        }
        let short: Duration = driver.live ? .seconds(15) : .seconds(2)
        _ = await NativeToolEvalRunner.wait(short) {
            references(first.reply).contains { $0.createRequest.workerType == "document" }
        }
        let firstSaved = ((try? repository.messages(conversationID: conversationID)) ?? []).first { $0.id == first.reply }
        seen.firstReplyState = firstSaved?.state.rawValue
        let works = references(first.reply)
        guard first.settled, let document = works.first(where: { $0.createRequest.workerType == "document" }) else {
            return finish(first.settled)
        }
        seen.started = true
        let activities = firstSaved?.toolActivities ?? []
        let call = NativeInterruptedHistory.creators(activities, count: works.count)
            .flatMap { starts in works.firstIndex { $0.id == document.id }.map { activities[starts[$0]].id } }

        func shown() -> Message? {
            store.conversations.first { $0.id == conversationID }?.messages.first { $0.id == first.reply }
        }
        _ = await NativeToolEvalRunner.wait(short) {
            store.reloadNativeTaskReferences()
            return card(shown())?.status == .working
        }
        seen.cardBeforeStop = card(shown())?.status.rawValue
        for work in works where NativeToolEvalRunner.state(work, repository)?.isTerminal != true {
            store.cancelNativeTask(work.id.uuidString)
        }
        if driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: pressed Stop on the document in \(evalCase.id) run \(runIndex)")
        }
        _ = await NativeToolEvalRunner.wait(driver.live ? .seconds(60) : .seconds(10)) {
            store.reloadNativeTaskReferences()
            let saved = (try? repository.taskReference(id: document.id))?.snapshot?.state
            return saved == .canceled && card(shown())?.status == .stopped
        }
        if store.nativeTaskReferences.first(where: { $0.id == document.id })?.snapshot?.state != .canceled {
            store.reloadNativeTaskReferences()
        }
        let ended: NativeTaskReference? = (try? repository.taskReference(id: document.id)) ?? document
        seen.workState = (ended?.snapshot?.state ?? ended.flatMap { NativeToolEvalRunner.state($0, repository) })?.rawValue
        seen.cardStopped = card(shown())?.status == .stopped
        guard seen.workState == NativeTaskState.canceled.rawValue else { return finish(first.settled) }

        let mark = log.count
        carded = false
        guard let second = await send(ask, answering: .decline) else {
            observation.setupError = "the follow-up message could not be sent"
            return observation
        }
        observation.followed.append(ask)
        let request = sent(Array(log.requests.dropFirst(mark)), ask: ask, call: call ?? "")
        seen.asked = request.asked
        seen.sentResult = call == nil ? nil : request.result
        seen.reply = ((try? repository.messages(conversationID: conversationID)) ?? []).first { $0.id == second.reply }?.text ?? ""
        seen.startedNew = !references(second.reply).isEmpty
        seen.restartCarded = carded
        NativeToolEvalRunner.foreground(&observation, store: store, repository: repository, conversationID: conversationID, replyID: second.reply,
                                        turnID: second.turn, capture: capture, answered: [:], settled: second.settled)
        return finish(first.settled && second.settled)
    }
}
