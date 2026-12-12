import Foundation
import GRDB

final class NativeDocumentQuestionsBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@MainActor
enum NativeDocumentQuestionsSelftest {
    typealias Require = NativeSpokenAskSelftest.Require
    typealias Talk = CompanionAskedWorkTransport
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Rule = NativeDocumentRuleSelftest
    typealias Verdict = NativeDocumentQuestionsBox<String>

    nonisolated static let authorized = "{\"decision\": \"authorized\"}"
    nonisolated static let notAuthorized = "{\"decision\": \"not_authorized\"}"
    nonisolated static let full = "Write me a one-page guide to saving tomato seeds with my drying notes."
    nonisolated static let fullObjective = "A guide to saving tomato seeds"
    nonisolated static let fullTitle = "Tomato seeds"
    nonisolated static let fullLength = "one page"
    nonisolated static let fullItems = ["Only cover tomatoes", "Include my drying notes"]
    nonisolated static let hello = "What should I plant next to the beans?"
    nonisolated static let squash = "What about the squash?"
    nonisolated static let corn = "And the corn?"
    nonisolated static let yes = "Yes, go ahead."
    nonisolated static let other = "Make a document called Bean rows with my spacing notes."
    nonisolated static let replied = "Peas and carrots do well there."
    nonisolated static let base = URL(string: "https://engine.test")!

    static func run() async throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try await liveCard(require)
        try await relaunchDecline(require)
        try await relaunchAllow(require)
        try await typedYes(require)
        try await nothingWaiting(require)
        try await pausedWork(require)
        try await deletingConversation(require)
        try await noRule(require)
        print("NATIVE DOCUMENT QUESTIONS SELFTEST OK (\(counter.value) checks)")
    }

    static func fail(_ message: String) -> NativeTaskFixture.Failure { NativeSpokenAskSelftest.fail(message) }

    nonisolated static var fullArguments: [String: NativeJSONValue] {
        ["worker_type": .string("document"), "objective": .string(fullObjective), "title": .string(fullTitle), "length": .string(fullLength),
         "deliverables": .array(fullItems.map { .string($0) }), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
    }

    nonisolated static var beanArguments: [String: NativeJSONValue] {
        ["worker_type": .string("document"), "objective": .string("Bean rows with my spacing notes"), "title": .string("Bean rows"),
         NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
    }

    nonisolated static func client(decisions: NativeTaskDisplayFixtureBodies? = nil, decided: NativeDocumentQuestionsBox<Data?>? = nil) -> NativeTaskClient {
        NativeTaskClient { method, url, body, _ in
            if method == "POST", url.lastPathComponent == "decision", let body, let decisions, let reply = decided.flatMap({ $0.value }) {
                await decisions.record(body)
                return (reply, 200)
            }
            guard method == "POST", url.lastPathComponent == "tasks", let body,
                  let request = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw NativeTaskHTTPError.invalidResponse }
            return (try JSONSerialization.data(withJSONObject: ["id": UUID().uuidString, "worker_type": request["worker_type"] ?? "document",
                "payload": request["payload"] ?? [:], "state": "running", "checkpoint": [:], "cancel_requested": false,
                "generation": 1, "updated_at": 1.0]), 201)
        }
    }

    nonisolated static func reply(_ verdict: Verdict) -> Talk.Reply {
        { user, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.waitingPrompt { return Talk.say(verdict.value) }
            if let claim = Rule.claimed(messages) { return claim }
            if Talk.answered(messages) { return Talk.say(Rule.onIt) }
            if user.hasPrefix(Rule.asked) { return Talk.hand([Rule.document()]) }
            if user.hasPrefix(full) { return Talk.hand([Talk.call(NativeTaskTools.toolName, fullArguments)]) }
            return Talk.say(replied)
        }
    }

    static func harness(_ verdict: Verdict = Verdict(authorized), client: NativeTaskClient? = nil) throws -> Harness {
        let harness = try CompanionAskedWorkFixture.harness(client: client, reply: reply(verdict))
        harness.store.prepareRuleRecords()
        return harness
    }

    static func drop(_ harness: Harness) {
        harness.store.suspendsTurnScheduling = true
        harness.store.conversationTurnLoop?.cancel()
        harness.store.conversationTurnLoop = nil
    }

    static func reopen(_ earlier: Harness, _ verdict: Verdict = Verdict(authorized)) throws -> Harness {
        let transport = CompanionAskedWorkTransport(reply(verdict))
        let store = ChatStore(veraAPI: VeraAPIClient(base: base), nativeConfig: NativeSessionFixture.config, nativeTransport: transport,
                              repository: earlier.repository, nativeAssistantName: nil,
                              nativeEnabledToolIDs: [NativeWebTools.researchToolID, CompanionAskedWorkFixture.notesToolID],
                              nativeToolRegistry: NativeToolRegistry(definitions: []), nativeTaskClient: client(),
                              nativeSearchAvailable: { true }, artifactPersistenceEnabled: false)
        store.conversations = try earlier.repository.listConversations()
        store.loadDotProfile()
        store.ensureVeraThread()
        store.prepareRuleRecords()
        store.resumeConversationTurns()
        guard let threadID = store.veraThreadID, threadID == earlier.threadID else { throw fail("The reopened store finds the same companion conversation") }
        return Harness(store: store, repository: earlier.repository, transport: transport, threadID: threadID, posts: earlier.posts)
    }

    static func holds(_ harness: Harness) -> NativeDocumentHoldStore {
        NativeDocumentHoldStore(database: harness.repository.database)
    }

    static func rows(_ harness: Harness) throws -> Int {
        try harness.repository.database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM native_document_holds") ?? 0 }
    }

    static func waitingChecks(_ harness: Harness) -> Int {
        harness.transport.records.filter { $0.messages.first?.content == NativeRequestAuthorizer.waitingPrompt }.count
    }

    static func systems(_ harness: Harness, said: String) -> [String] {
        harness.transport.records.filter { $0.user.hasPrefix(said) && $0.messages.first?.content != NativeRequestAuthorizer.waitingPrompt }
            .compactMap { record in record.messages.first { $0.role == "system" }?.content }
    }

    static func focusedChat(_ harness: Harness) throws -> String {
        harness.store.newConversation()
        guard let focused = harness.store.selectedID, focused != harness.threadID else { throw fail("An ordinary chat opens") }
        return focused
    }

    static func expectedTitle() -> String? {
        NativeResearchTaskRequest.documentTitle(fullTitle, objective: fullObjective)
    }

    static func cardUp(_ harness: Harness, _ text: String, in id: String, line: Int = #line) async throws -> (UUID, NativeToolConfirmationRequest) {
        let accepted: Bool = harness.store.sendText(text, conversationID: id, fromComposer: true)
        try NativeTaskFixture.require(accepted, "The message is accepted: \(text)")
        for _ in 0..<1500 where harness.store.turnConfirmations.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        guard let (reply, request) = harness.store.turnConfirmations.first else {
            let saved = (try? harness.repository.messages(conversationID: id)) ?? []
            let last = saved.last.map { message in
                "state \(message.state) text \(message.text.prefix(200)) failure \(message.failure ?? "none") activities "
                    + message.toolActivities.map { "\($0.name) \($0.state) \($0.result?.prefix(300) ?? "none")" }.joined(separator: " | ")
            } ?? "no message"
            let turns = harness.store.conversationTurns.filter { $0.conversationID == id }.map { "\($0.state)" }.joined(separator: ",")
            let users = harness.transport.records.suffix(4).map { "\($0.user.prefix(80)) / \($0.messages.first?.content.prefix(60) ?? "")" }.joined(separator: " || ")
            throw fail("The card comes up (line \(line)): \(last); turns \(turns); calls \(users); error \(harness.store.chatConfigurationError ?? "none")")
        }
        return (reply, request)
    }

    static func liveCard(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        let rule = try Rule.plant(harness)
        let store = holds(harness)
        let (allowReply, allowRequest) = try await cardUp(harness, full, in: harness.threadID)
        let opened = try store.waiting(conversationID: harness.threadID)
        try require(opened.count == 1 && opened[0].messageID == allowReply.uuidString && opened[0].request == ChatStore.documentArguments(allowRequest.request)
                    && opened[0].request == fullArguments && opened[0].ruleID == rule.id && opened[0].title == fullTitle,
                    "With the card up a waiting question is kept with what was asked for and the rule: \(opened.count)")
        harness.store.resolveTurnConfirmation(allowReply, approved: true, requestID: allowRequest.id)
        try await Rule.settled(harness)
        let allowed = try store.hold(id: opened[0].id)
        try require(allowed?.state == .allowed && allowed?.answeredBy == .card, "Allow on the card answers the kept question")
        try require(try Rule.references(harness).count == 1, "Allow on the card starts one document")

        let (declineReply, declineRequest) = try await cardUp(harness, Rule.asked, in: harness.threadID)
        guard let declined = try store.waiting(conversationID: harness.threadID).first(where: { $0.messageID == declineReply.uuidString }) else {
            throw fail("The second card keeps its question")
        }
        harness.store.resolveTurnConfirmation(declineReply, approved: false, requestID: declineRequest.id)
        try await Rule.settled(harness)
        let answered = try store.hold(id: declined.id)
        try require(answered?.state == .declined && answered?.answeredBy == .card, "Decline on the card answers the kept question")
        try require(try Rule.references(harness).count == 1, "Decline starts nothing")

        let (stopReply, _) = try await cardUp(harness, Rule.asked, in: harness.threadID)
        guard let stopping = try store.waiting(conversationID: harness.threadID).first(where: { $0.messageID == stopReply.uuidString }) else {
            throw fail("The third card keeps its question")
        }
        harness.store.stopAnswer(stopReply, by: .person)
        try await Rule.settled(harness)
        try require(try store.hold(id: stopping.id) == nil, "Stopping the reply removes its question")

        let (retryReply, _) = try await cardUp(harness, Rule.asked, in: harness.threadID)
        guard let retrying = try store.waiting(conversationID: harness.threadID).first(where: { $0.messageID == retryReply.uuidString }) else {
            throw fail("The fourth card keeps its question")
        }
        harness.store.stopAnswer(retryReply)
        try await Rule.settled(harness)
        try require(try store.hold(id: retrying.id)?.state == .waiting, "A reply the app ended leaves its question waiting")
        harness.store.retryAnswer(retryReply)
        try require(try store.hold(id: retrying.id) == nil, "Retrying the reply removes its question")
        try await CompanionTalkControlFixture.eventually("The retried reply asks again") { harness.store.turnConfirmations[retryReply] != nil }
        if let again = harness.store.turnConfirmations[retryReply] {
            harness.store.resolveTurnConfirmation(retryReply, approved: false, requestID: again.id)
        }
        try await Rule.settled(harness)
        try require(try Rule.references(harness).count == 1, "Nothing else was started")
    }

    static func relaunchDecline(_ require: Require) async throws {
        let first = try harness()
        defer { first.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(first)
        let (reply, live) = try await cardUp(first, full, in: first.threadID)
        drop(first)
        let again = try reopen(first)
        defer { again.store.conversationTurnLoop?.cancel() }
        guard let restored = again.store.restoredDocumentQuestions[reply] else { throw fail("After reopening, the question is shown again for its reply") }
        try require(again.store.turnConfirmations.isEmpty && again.store.restoredDocumentQuestions.count == 1, "Only the kept question comes back")
        let sentence = NativeToolConfirmationBar.sentence(for: restored, actor: "Sam")
        try require(sentence == NativeToolConfirmationBar.sentence(for: live, actor: "Sam") && sentence == Rule.expectedSentence(live),
                    "The question reads the same as before: \(sentence)")
        try require(restored.choices.map(\.kind) == [.decline, .allowOnce] && restored.choices.map(\.title) == ["Decline", "Allow"]
                    && restored.subject?.spokenAsk == true && restored.subject?.action == .documents,
                    "Under a rule said in conversation it offers exactly Decline and Allow: \(restored.choices.map(\.title))")
        try require(ChatStore.documentArguments(restored.request) == ChatStore.documentArguments(live.request) && restored.toolID == live.toolID
                    && restored.name == live.name, "It asks about the same request")
        again.store.answerRestoredDocumentQuestion(reply, decision: .decline)
        try require(again.store.restoredDocumentQuestions[reply] == nil, "After Decline the question is gone")
        try await Task.sleep(for: .milliseconds(200))
        try require(try Rule.references(again).isEmpty, "Decline starts nothing")
        let kept = try holds(again).waiting()
        try require(kept.isEmpty, "Nothing is left waiting")
    }

    static func relaunchAllow(_ require: Require) async throws {
        let first = try harness()
        defer { first.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(first)
        let (reply, _) = try await cardUp(first, full, in: first.threadID)
        guard let hold = try holds(first).waiting().first else { throw fail("The question is kept") }
        drop(first)
        let again = try reopen(first)
        defer { again.store.conversationTurnLoop?.cancel() }
        try require(again.store.restoredDocumentQuestions[reply] != nil, "After reopening, the question is shown again")
        again.store.answerRestoredDocumentQuestion(reply, decision: .allowOnce)
        try require(again.store.restoredDocumentQuestions[reply] == nil, "After Allow the question is gone")
        try await CompanionTalkControlFixture.eventually("The document starts") { ((try? Rule.references(again)) ?? []).count == 1 }
        let started = try Rule.references(again)
        guard let made = started.first, started.count == 1 else { throw fail("Exactly one document starts") }
        try require(made.request.workerType == "document" && made.request.objective == fullObjective && made.request.title == expectedTitle()
                    && made.request.length == fullLength && made.request.deliverables == fullItems,
                    "It starts with the saved title, length and requirements")
        try require(made.origin.conversationID == first.threadID && made.origin.assistantMessageID == reply, "It belongs to the reply that asked")
        try require(try holds(again).hold(id: hold.id)?.state == .allowed && holds(again).hold(id: hold.id)?.answeredBy == .card,
                    "The kept question is answered from the card")
        again.store.answerRestoredDocumentQuestion(reply, decision: .allowOnce)
        try require(!(try holds(again).answer(id: hold.id, allow: true, by: .card)), "The question can't be answered twice")
        try await Task.sleep(for: .milliseconds(200))
        try require(try Rule.references(again).count == 1, "Answering again starts nothing")
    }

    static func typedYes(_ require: Require) async throws {
        let verdict = Verdict(authorized)
        let harness = try harness(verdict)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let rule = try Rule.plant(harness)
        let store = holds(harness)
        let earlier = try await CompanionAskedWorkFixture.send(harness, hello, typed: true)
        try require(waitingChecks(harness) == 0, "With nothing waiting no question is checked")
        let hold = try store.open(NativeDocumentHold(conversationID: harness.threadID, messageID: earlier.id.uuidString, title: fullTitle,
                                                     request: fullArguments, ruleID: rule.id))
        _ = try await CompanionAskedWorkFixture.send(harness, yes, typed: true)
        try require(waitingChecks(harness) == 1, "A typed message is checked once against the one waiting question")
        let answered = try store.hold(id: hold.id)
        try require(answered?.state == .allowed && answered?.answeredBy == .typed, "A clear yes answers the question by typing")
        let started = try Rule.references(harness)
        try require(started.count == 1 && started.first?.request.title == expectedTitle() && started.first?.request.length == fullLength
                    && started.first?.request.deliverables == fullItems && started.first?.origin.assistantMessageID == earlier.id,
                    "A clear yes starts one document from what was asked for: \(started.count)")
        let told = systems(harness, said: yes)
        try require(!told.isEmpty && told.allSatisfy { $0.contains(NativeDocumentQuestionNote.allowed) }, "The reply is told the document was allowed")
        let saved = try harness.repository.messages(conversationID: harness.threadID)
        try require(!saved.contains { $0.text.contains(NativeDocumentQuestionNote.allowed) }, "The note is never saved in the chat")

        _ = try await CompanionAskedWorkFixture.send(harness, yes, typed: true)
        try require(waitingChecks(harness) == 1 && Rule.references(harness).count == 1, "A second yes checks nothing and starts nothing")
        let toldAgain = systems(harness, said: yes)
        try require(toldAgain.count > told.count && toldAgain.last?.contains(NativeDocumentQuestionNote.allowed) == false, "The second reply is told nothing")

        let second = try await CompanionAskedWorkFixture.send(harness, squash, typed: true)
        let beans = try store.open(NativeDocumentHold(conversationID: harness.threadID, messageID: second.id.uuidString, title: "Bean rows",
                                                      request: beanArguments, ruleID: rule.id))
        verdict.value = notAuthorized
        _ = try await CompanionAskedWorkFixture.send(harness, other, typed: true)
        try require(waitingChecks(harness) == 2, "A new request is checked against the waiting question")
        try require(try store.hold(id: beans.id)?.state == .waiting && Rule.references(harness).count == 1,
                    "A new request answers nothing and the question still waits")
        try require(!systems(harness, said: other).contains { $0.contains(NativeDocumentQuestionNote.allowed) }, "The reply to a new request is told nothing")

        let third = try await CompanionAskedWorkFixture.send(harness, corn, typed: true)
        try require(waitingChecks(harness) == 3 && store.hold(id: beans.id)?.state == .waiting,
                    "A message that is not a yes is checked and answers nothing: \(waitingChecks(harness))")
        verdict.value = authorized
        let cornHold = try store.open(NativeDocumentHold(conversationID: harness.threadID, messageID: third.id.uuidString, title: "Corn rows",
                                                     request: beanArguments, ruleID: rule.id))
        _ = try await CompanionAskedWorkFixture.send(harness, yes, typed: true)
        try require(waitingChecks(harness) == 3, "With two questions waiting nothing is checked: \(waitingChecks(harness))")
        try require(try store.hold(id: beans.id)?.state == .waiting && store.hold(id: cornHold.id)?.state == .waiting
                    && Rule.references(harness).count == 1, "With two questions waiting neither is answered")
    }

    static func nothingWaiting(_ require: Require) async throws {
        let plain = try harness()
        defer { plain.store.conversationTurnLoop?.cancel() }
        _ = try await CompanionAskedWorkFixture.send(plain, hello, typed: true)
        let beside = try harness()
        defer { beside.store.conversationTurnLoop?.cancel() }
        let elsewhere = try NativeTaskFixture.origin(beside.repository)
        _ = try holds(beside).open(NativeDocumentHold(conversationID: elsewhere.conversationID, messageID: elsewhere.assistantMessageID.uuidString,
                                                      title: fullTitle, request: fullArguments))
        _ = try await CompanionAskedWorkFixture.send(beside, hello, typed: true)
        try require(waitingChecks(plain) == 0 && waitingChecks(beside) == 0, "With nothing waiting in this chat no question is checked")
        try require(plain.transport.records.count == beside.transport.records.count,
                    "A plain message makes the same requests with or without a question waiting elsewhere: \(plain.transport.records.count) \(beside.transport.records.count)")
        try require(systems(plain, said: hello).count == systems(beside, said: hello).count
                    && !(systems(beside, said: hello).contains { $0.contains(NativeDocumentQuestionNote.allowed) }), "The reply is asked the same way")
    }

    static func pausedWork(_ require: Require) async throws {
        let decisions = NativeTaskDisplayFixtureBodies()
        let decided = NativeDocumentQuestionsBox<Data?>(nil)
        let scripted = client(decisions: decisions, decided: decided)
        let harness = try harness(client: scripted)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let focused = try focusedChat(harness)
        let earlier = try await CompanionAskedWorkFixture.send(harness, hello, conversationID: focused, typed: true)
        guard let asked = try harness.repository.messages(conversationID: focused).last(where: { $0.role == .user }) else { throw fail("The message is saved") }
        let api = URL(string: "https://engine.test/api")!
        let engine = try NativeTaskEngineIdentity(api)
        let origin = NativeTaskOrigin(conversationID: focused, userMessageID: asked.id, assistantMessageID: earlier.id)
        let request = try NativeResearchTaskRequest(objective: "Save the seed notes", deliverables: [])
        let reference = try harness.repository.prepareTaskReference(origin: origin, engine: engine, request: request, profile: nil)
        let remote = UUID().uuidString
        let paused = try NativeTaskDisplayFixture.snapshot(reference, id: remote, state: "needs_decision",
            decision: ["id": "save-1", "prompt": "Save the document?", "choices": ["decline", "approve"]],
            checkpoint: ["pending": ["kind": NativeCompanionWorker.documentKind, "title": "\"Seed notes\""]])
        _ = try harness.repository.acknowledgeTaskReference(id: reference.id, snapshot: paused)
        _ = try harness.repository.projectTask(id: reference.id, snapshot: paused)
        decided.value = try nativeTaskEncoded(try NativeTaskDisplayFixture.snapshot(reference, id: remote, state: "queued"))
        guard let service = harness.store.nativeTaskService else { throw fail("The store can start work") }
        harness.store.nativeTaskTracker = NativeTaskTracker(repository: harness.repository, client: scripted, service: service, configuredBase: { api })
        let projected = try harness.repository.taskProjection(id: reference.id)?.snapshot
        let found = harness.store.waitingDocumentQuestions(conversationID: focused, besides: UUID()).count
        try require(found == 1, "The paused question is found waiting: \(found) state \(projected.map { "\($0.state)" } ?? "none") kind \(projected?.checkpoint.pending?.kind ?? "none")")
        _ = try await CompanionAskedWorkFixture.send(harness, yes, conversationID: focused, typed: true)
        try require(waitingChecks(harness) == 1, "The paused question is checked once: \(waitingChecks(harness))")
        let sent = await decisions.values
        let body = sent.first.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let reply = body?["reply"] as? [String: Any]
        try require(sent.count == 1 && reply?["action"] as? String == NativeCardChoiceKind.allowOnce.rawValue && body?["decision_id"] as? String == "save-1",
                    "A clear yes answers the paused question with Allow once: \(sent.count)")
        try require(systems(harness, said: yes).first?.contains(NativeDocumentQuestionNote.allowed) == true, "The reply is told the document was allowed")
        _ = try await CompanionAskedWorkFixture.send(harness, yes, conversationID: focused, typed: true)
        let again = await decisions.values
        try require(waitingChecks(harness) == 1 && again.count == 1, "A second yes answers nothing")
        await harness.store.nativeTaskTracker?.stop()
    }

    static func deletingConversation(_ require: Require) async throws {
        let first = try harness()
        defer { first.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(first)
        let focused = try focusedChat(first)
        let (reply, _) = try await cardUp(first, full, in: focused)
        drop(first)
        let again = try reopen(first)
        defer { again.store.conversationTurnLoop?.cancel() }
        try require(again.store.restoredDocumentQuestions[reply] != nil, "After reopening, the question in the ordinary chat is shown again")
        again.store.deleteConversation(focused, confirmed: true)
        try require(again.store.restoredDocumentQuestions[reply] == nil, "Deleting the chat removes its question")
        try require(try holds(again).waiting(conversationID: focused).isEmpty && rows(again) == 0, "Nothing is kept for the deleted chat")
    }

    static func noRule(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        let reply = try await CompanionAskedWorkFixture.send(harness, Rule.asked, typed: true)
        let start = reply.toolActivities.first { $0.toolID == NativeTaskTools.toolID }
        try require(start?.confirmationRequired == false && Rule.references(harness).count == 1, "With the defaults the document starts without a question")
        try require(try rows(harness) == 0, "With the defaults nothing is kept")
        drop(harness)
        let again = try reopen(harness)
        defer { again.store.conversationTurnLoop?.cancel() }
        try require(again.store.restoredDocumentQuestions.isEmpty && rows(again) == 0, "With the defaults nothing comes back after reopening")
    }
}
