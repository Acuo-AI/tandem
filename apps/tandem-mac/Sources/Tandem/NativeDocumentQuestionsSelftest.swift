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
    nonisolated static let base = URL(string: "https://work.test")!
    nonisolated static let two = "Write me two guides, one on saving seeds and one on drying beans."
    nonisolated static let restricted = full + " Don't mention prices."
    nonisolated static let refused = ["mention prices"]

    nonisolated static func titled(_ title: String, _ objective: String) -> [String: NativeJSONValue] {
        ["worker_type": .string("document"), "objective": .string(objective), "title": .string(title),
         NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
    }

    static func run() async throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try await editableDocument(require)
        try await canvasQuestions(require)
        try await liveCard(require)
        try await relaunchDecline(require)
        try await relaunchAllow(require)
        try await typedYes(require)
        try await nothingWaiting(require)
        try await pausedWork(require)
        try await pausedWork(require, reaches: false)
        try await deletingConversation(require)
        try await noRule(require)
        try await retriedYes(require)
        try await laterQuestion(require)
        try await relaunchMidStart(require)
        try await twoInOneReply(require)
        try await carriedRefusals(require)
        try await restoredStartRechecks(require)
        try await liveAllowOwed(require)
        try await queuedYes(require)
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

    nonisolated static func client(decisions: NativeTaskDisplayFixtureBodies? = nil, decided: NativeDocumentQuestionsBox<Data?>? = nil,
                                   gate: NativeDocumentQuestionsBox<Bool>? = nil) -> NativeTaskClient {
        NativeTaskClient { method, url, body, _ in
            while gate?.value == true { try await Task.sleep(for: .milliseconds(20)) }
            if method == "POST", url.lastPathComponent == "decision", let body, let decisions, let reply = decided.flatMap({ $0.value }) {
                await decisions.record(body)
                return (reply, 200)
            }
            guard method == "POST", url.lastPathComponent != "decision", let body,
                  let request = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw NativeTaskHTTPError.invalidResponse }
            return (try JSONSerialization.data(withJSONObject: ["id": UUID().uuidString, "worker_type": request["worker_type"] ?? "document",
                "payload": request["payload"] ?? [:], "state": "running", "checkpoint": [:], "cancel_requested": false,
                "generation": 1, "updated_at": 1.0]), 201)
        }
    }

    nonisolated static func reply(_ verdict: Verdict, hang: NativeDocumentQuestionsBox<Bool>? = nil) -> Talk.Reply {
        { user, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.waitingPrompt { return Talk.say(verdict.value) }
            if let claim = Rule.claimed(messages) { return claim }
            if hang?.value == true, user.hasPrefix(yes) { return nil }
            if Talk.answered(messages) { return Talk.say(Rule.onIt) }
            if user.hasPrefix(Rule.asked) { return Talk.hand([Rule.document()]) }
            if user.hasPrefix(full) { return Talk.hand([Talk.call(NativeTaskTools.toolName, fullArguments)]) }
            if user.hasPrefix(two) {
                return Talk.hand([Talk.call(NativeTaskTools.toolName, titled("Saving seeds", "A guide to saving seeds")),
                                  Talk.call(NativeTaskTools.toolName, titled("Drying beans", "A guide to drying beans"))])
            }
            return Talk.say(replied)
        }
    }

    static func harness(_ verdict: Verdict = Verdict(authorized), client: NativeTaskClient? = nil,
                        hang: NativeDocumentQuestionsBox<Bool>? = nil) throws -> Harness {
        let harness = try CompanionAskedWorkFixture.harness(client: client, reply: reply(verdict, hang: hang))
        harness.store.prepareRuleRecords()
        return harness
    }

    static func drop(_ harness: Harness) {
        harness.store.suspendsTurnScheduling = true
        harness.store.conversationTurnLoop?.cancel()
        harness.store.conversationTurnLoop = nil
    }

    static func reopen(_ earlier: Harness, _ verdict: Verdict = Verdict(authorized), client given: NativeTaskClient? = nil,
                       reply answer: Talk.Reply? = nil) throws -> Harness {
        let transport = CompanionAskedWorkTransport(answer ?? reply(verdict))
        let store = ChatStore(tandemAPI: TandemAPIClient(base: earlier.store.nativeTaskEngine.base ?? base), nativeConfig: NativeSessionFixture.config, nativeTransport: transport,
                              repository: earlier.repository, nativeAssistantName: nil,
                              nativeEnabledToolIDs: [NativeWebTools.researchToolID, CompanionAskedWorkFixture.notesToolID],
                              nativeToolRegistry: NativeToolRegistry(definitions: []), nativeTaskClient: given ?? client(),
                              nativeSearchAvailable: { true }, artifactPersistenceEnabled: false)
        store.conversations = try earlier.repository.listConversations()
        store.loadDotProfile()
        store.ensureCompanionThread()
        store.prepareRuleRecords()
        store.resumeConversationTurns()
        guard let threadID = store.companionThreadID, threadID == earlier.threadID else { throw fail("The reopened store finds the same companion conversation") }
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

    static func heard(_ harness: Harness, said: String) -> [String] {
        harness.transport.records.filter { $0.user.hasPrefix(said) && $0.messages.first?.content != NativeRequestAuthorizer.waitingPrompt }
            .map(\.user)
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
        let told = heard(harness, said: yes)
        try require(!told.isEmpty && told.allSatisfy { $0.contains(NativeDocumentQuestionNote.allowed(fullTitle)) }, "The reply is told the document was started")
        try require(systems(harness, said: yes).allSatisfy { !$0.contains(NativeDocumentQuestionNote.lead) }, "The note sits beside the yes, not in the instructions")
        let saved = try harness.repository.messages(conversationID: harness.threadID)
        try require(!saved.contains { $0.text.contains(NativeDocumentQuestionNote.lead) }, "The note is never saved in the chat")

        _ = try await CompanionAskedWorkFixture.send(harness, yes, typed: true)
        try require(waitingChecks(harness) == 1 && Rule.references(harness).count == 1, "A second yes checks nothing and starts nothing")
        let toldAgain = heard(harness, said: yes)
        try require(toldAgain.count > told.count && toldAgain.last?.contains(NativeDocumentQuestionNote.lead) == false, "The second reply is told nothing")

        let second = try await CompanionAskedWorkFixture.send(harness, squash, typed: true)
        let beans = try store.open(NativeDocumentHold(conversationID: harness.threadID, messageID: second.id.uuidString, title: "Bean rows",
                                                      request: beanArguments, ruleID: rule.id))
        verdict.value = notAuthorized
        _ = try await CompanionAskedWorkFixture.send(harness, other, typed: true)
        try require(waitingChecks(harness) == 2, "A new request is checked against the waiting question")
        try require(try store.hold(id: beans.id)?.state == .waiting && Rule.references(harness).count == 1,
                    "A new request answers nothing and the question still waits")
        try require(!heard(harness, said: other).contains { $0.contains(NativeDocumentQuestionNote.lead) }, "The reply to a new request is told nothing")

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
                    && !(heard(beside, said: hello).contains { $0.contains(NativeDocumentQuestionNote.lead) }), "The reply is asked the same way")
    }

    static func pausedWork(_ require: Require, reaches: Bool = true) async throws {
        let decisions = NativeTaskDisplayFixtureBodies()
        let decided = NativeDocumentQuestionsBox<Data?>(nil)
        let scripted = client(decisions: decisions, decided: decided)
        let harness = try harness(client: scripted)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let focused = try focusedChat(harness)
        let earlier = try await CompanionAskedWorkFixture.send(harness, hello, conversationID: focused, typed: true)
        guard let asked = try harness.repository.messages(conversationID: focused).last(where: { $0.role == .user }) else { throw fail("The message is saved") }
        let api = URL(string: "https://work.test/api")!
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
        if reaches { decided.value = try nativeTaskEncoded(try NativeTaskDisplayFixture.snapshot(reference, id: remote, state: "queued")) }
        guard let service = harness.store.nativeTaskService else { throw fail("The store can start work") }
        harness.store.nativeTaskTracker = NativeTaskTracker(repository: harness.repository, client: scripted, service: service, configuredBase: { api })
        let projected = try harness.repository.taskProjection(id: reference.id)?.snapshot
        let found = harness.store.waitingDocumentQuestions(conversationID: focused, besides: UUID(), sentAt: Date()).count
        try require(found == 1, "The paused question is found waiting: \(found) state \(projected.map { "\($0.state)" } ?? "none") kind \(projected?.checkpoint.pending?.kind ?? "none")")
        _ = try await CompanionAskedWorkFixture.send(harness, yes, conversationID: focused, typed: true)
        try require(waitingChecks(harness) == 1, "The paused question is checked once: \(waitingChecks(harness))")
        let sent = await decisions.values
        guard reaches else {
            let told = heard(harness, said: yes).first ?? ""
            try require(sent.isEmpty && told.contains(NativeDocumentQuestionNote.queued) && !told.contains(NativeDocumentQuestionNote.saving),
                        "When the yes can't reach the work yet, the reply is told it is recorded, not that saving started: \(told)")
            await harness.store.nativeTaskTracker?.stop()
            return
        }
        let body = sent.first.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let reply = body?["reply"] as? [String: Any]
        try require(sent.count == 1 && reply?["action"] as? String == NativeCardChoiceKind.allowOnce.rawValue && body?["decision_id"] as? String == "save-1",
                    "A clear yes answers the paused question with Allow once: \(sent.count)")
        try require(heard(harness, said: yes).first?.contains(NativeDocumentQuestionNote.saving) == true, "The reply is told the work is saving the document")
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

    static func retriedYes(_ require: Require) async throws {
        let hang = NativeDocumentQuestionsBox(false)
        let harness = try harness(hang: hang)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let focused = try focusedChat(harness)
        let store = holds(harness)
        let earlier = try await CompanionAskedWorkFixture.send(harness, hello, conversationID: focused, typed: true)
        let first = try store.open(NativeDocumentHold(conversationID: focused, messageID: earlier.id.uuidString, title: fullTitle, request: fullArguments))
        hang.value = true
        try require(harness.store.sendText(yes, conversationID: focused, fromComposer: true), "The yes is accepted")
        try await CompanionTalkControlFixture.eventually("The yes is checked and its reply is held") {
            waitingChecks(harness) == 1 && harness.transport.holding && harness.store.stoppableAnswer(in: focused) != nil
        }
        guard let yesReply = harness.store.stoppableAnswer(in: focused) else { throw fail("The reply to the yes is running") }
        let approved = try Rule.references(harness).count
        try require(try store.hold(id: first.id)?.state == .allowed && approved == 1, "The yes approves the first document: \(approved)")
        harness.store.stopAnswer(yesReply)
        try await Rule.settled(harness)
        hang.value = false
        let later = try await CompanionAskedWorkFixture.send(harness, squash, conversationID: focused, typed: true)
        let earlierClock = NativeDocumentHoldStore(database: harness.repository.database, now: { Date().addingTimeInterval(-3_600) })
        let second = try earlierClock.open(NativeDocumentHold(conversationID: focused, messageID: later.id.uuidString, title: "Bean rows", request: beanArguments))
        let checks = waitingChecks(harness)
        harness.store.retryAnswer(yesReply)
        try await CompanionTalkControlFixture.eventually("The retried reply finishes") {
            harness.store.conversationTurns.first { $0.assistantMessageID == yesReply }?.state == .complete
        }
        try require(waitingChecks(harness) == checks, "The retried yes checks nothing: \(checks) \(waitingChecks(harness))")
        let after = try Rule.references(harness).count
        try require(try store.hold(id: second.id)?.state == .waiting && after == 1, "The retried yes approves nothing for the second document: \(after)")
    }

    static func laterQuestion(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        let focused = try focusedChat(harness)
        let earlier = try await CompanionAskedWorkFixture.send(harness, hello, conversationID: focused, typed: true)
        let ahead = NativeDocumentHoldStore(database: harness.repository.database, now: { Date().addingTimeInterval(3_600) })
        let hold = try ahead.open(NativeDocumentHold(conversationID: focused, messageID: earlier.id.uuidString, title: fullTitle, request: fullArguments))
        _ = try await CompanionAskedWorkFixture.send(harness, yes, conversationID: focused, typed: true)
        try require(waitingChecks(harness) == 0 && holds(harness).hold(id: hold.id)?.state == .waiting && Rule.references(harness).isEmpty,
                    "A question that began waiting after the message was sent is not answered by it: \(waitingChecks(harness))")
    }

    static func relaunchMidStart(_ require: Require) async throws {
        let first = try harness()
        defer { first.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(first)
        let (reply, _) = try await cardUp(first, full, in: first.threadID)
        guard let hold = try holds(first).waiting().first else { throw fail("The question is kept") }
        drop(first)
        let gate = NativeDocumentQuestionsBox(true)
        let middle = try reopen(first, client: client(gate: gate))
        defer { middle.store.conversationTurnLoop?.cancel() }
        try require(middle.store.restoredDocumentQuestions[reply] != nil, "After reopening, the question is shown again")
        middle.store.answerRestoredDocumentQuestion(reply, decision: .allowOnce)
        try await CompanionTalkControlFixture.eventually("The start is under way") { ((try? Rule.references(middle)) ?? []).count == 1 }
        let pending = try holds(middle).owed()
        try require(pending.map(\.id) == [hold.id] && pending.first?.taskID == nil, "Until the start is recorded the approved start is still owed: \(pending.count)")
        drop(middle)
        let again = try reopen(first)
        defer { again.store.conversationTurnLoop?.cancel() }
        try await CompanionTalkControlFixture.eventually("The owed start is recorded") { ((try? holds(again).owed()) ?? [hold]).isEmpty }
        let linked = try holds(again).hold(id: hold.id)
        let started = try Rule.references(again)
        try require(started.count == 1 && linked?.taskID == started.first?.id.uuidString && linked?.state == .allowed,
                    "After reopening exactly one document is started and recorded: \(started.count)")
        drop(again)
        let last = try reopen(first)
        defer { last.store.conversationTurnLoop?.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        try require(try Rule.references(last).count == 1 && holds(last).owed().isEmpty, "Reopening again starts nothing more")

        let fresh = try harness()
        defer { fresh.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(fresh)
        let (freshReply, _) = try await cardUp(fresh, full, in: fresh.threadID)
        guard let freshHold = try holds(fresh).waiting().first else { throw fail("The question is kept") }
        drop(fresh)
        try require(try holds(fresh).answer(id: freshHold.id, allow: true, by: .card, owes: true) && Rule.references(fresh).isEmpty,
                    "Allowed with nothing recorded yet")
        let resumed = try reopen(fresh)
        defer { resumed.store.conversationTurnLoop?.cancel() }
        try await CompanionTalkControlFixture.eventually("The owed start runs") { ((try? Rule.references(resumed)) ?? []).count == 1 }
        try await CompanionTalkControlFixture.eventually("The owed start is recorded") { ((try? holds(resumed).owed()) ?? [freshHold]).isEmpty }
        try require(try Rule.references(resumed).first?.origin.assistantMessageID == freshReply, "The owed start belongs to the reply that asked")
        drop(resumed)
        let after = try reopen(fresh)
        defer { after.store.conversationTurnLoop?.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        let total = try Rule.references(after).count
        try require(total == 1, "Reopening again starts nothing more: \(total)")
    }

    static func twoInOneReply(_ require: Require) async throws {
        let first = try harness()
        defer { first.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(first)
        let (reply, opening) = try await cardUp(first, two, in: first.threadID)
        first.store.resolveTurnConfirmation(reply, approved: true, requestID: opening.id)
        try await CompanionTalkControlFixture.eventually("The second card comes up") {
            first.store.turnConfirmations[reply].map { $0.id != opening.id } ?? false
        }
        let waiting = try holds(first).waiting()
        try require(waiting.count == 1 && waiting.first?.start?.index == 1 && waiting.first?.title == "Drying beans",
                    "The second question keeps its place in the reply: \(waiting.first?.start?.index.map { "\($0)" } ?? "none")")
        try require(try Rule.references(first).count == 1, "The first document starts")
        drop(first)
        let again = try reopen(first)
        defer { again.store.conversationTurnLoop?.cancel() }
        try require(again.store.restoredDocumentQuestions[reply] != nil, "After reopening, the second question is shown again")
        again.store.answerRestoredDocumentQuestion(reply, decision: .allowOnce)
        try await CompanionTalkControlFixture.eventually("The second document starts") { ((try? Rule.references(again)) ?? []).count == 2 }
        let started = try Rule.references(again)
        try require(Set(started.map(\.id)).count == 2 && Set(started.compactMap(\.request.title)) == ["Saving seeds", "Drying beans"],
                    "Two distinct documents exist: \(started.compactMap(\.request.title))")
    }

    static func carriedRefusals(_ require: Require) async throws {
        func restricting(_ harness: Harness) {
            harness.transport.answerRestrictions { _ in NativeRequestAuthorizer.refusalsReply(refused) }
            harness.transport.answerRefusalChecks(NativeRequestAuthorizer.refusalCheckReply(.notRuledOut))
        }
        let live = try harness()
        defer { live.store.conversationTurnLoop?.cancel() }
        restricting(live)
        _ = try Rule.plant(live)
        let (liveReply, liveRequest) = try await cardUp(live, restricted, in: live.threadID)
        live.store.resolveTurnConfirmation(liveReply, approved: true, requestID: liveRequest.id)
        try await Rule.settled(live)
        guard let made = try Rule.references(live).first else { throw fail("The live Allow starts the document") }

        let first = try harness()
        defer { first.store.conversationTurnLoop?.cancel() }
        restricting(first)
        _ = try Rule.plant(first)
        let (reply, _) = try await cardUp(first, restricted, in: first.threadID)
        let kept = try holds(first).waiting().first?.start
        try require(kept?.refusals?.items == refused, "The question keeps what the message ruled out: \(kept?.refusals?.items ?? [])")
        drop(first)
        let again = try reopen(first)
        defer { again.store.conversationTurnLoop?.cancel() }
        again.store.answerRestoredDocumentQuestion(reply, decision: .allowOnce)
        try await CompanionTalkControlFixture.eventually("The restored document starts") { ((try? Rule.references(again)) ?? []).count == 1 }
        guard let restored = try Rule.references(again).first else { throw fail("The restored Allow starts the document") }
        let a = made.request
        let b = restored.request
        try require(a.objective == b.objective && a.deliverables == b.deliverables && a.workerType == b.workerType && a.title == b.title
                    && a.length == b.length && a.dot == b.dot && a.scheduleID == b.scheduleID,
                    "The restored start asks for the same document as a live Allow")
        try require(a.refusals == b.refusals && b.refusals?.items == refused,
                    "The restored start carries the same refusals as a live Allow: \(a.refusals?.items ?? []) \(b.refusals?.items ?? [])")
        try require(a == b && made.origin.index == restored.origin.index && made.origin.onItsOwn == restored.origin.onItsOwn,
                    "The restored request equals the live one")
    }

    static func restoredStartRechecks(_ require: Require) async throws {
        let first = try harness()
        defer { first.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(first)
        let (reply, _) = try await cardUp(first, full, in: first.threadID)
        guard let hold = try holds(first).waiting().first else { throw fail("The question is kept") }
        drop(first)
        let again = try reopen(first)
        defer { again.store.conversationTurnLoop?.cancel() }
        again.store.answerRestoredDocumentQuestion(reply, decision: .allowOnce)
        again.store.forgetDocumentQuestion(reply)
        try await Task.sleep(for: .milliseconds(500))
        let afterRetry = try Rule.references(again).count
        try require(afterRetry == 0 && holds(again).hold(id: hold.id) == nil, "A start whose approval Retry removed starts nothing: \(afterRetry)")

        let second = try harness()
        defer { second.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(second)
        let (secondReply, _) = try await cardUp(second, full, in: second.threadID)
        guard let secondHold = try holds(second).waiting().first else { throw fail("The question is kept") }
        drop(second)
        let reopened = try reopen(second)
        defer { reopened.store.conversationTurnLoop?.cancel() }
        reopened.store.answerRestoredDocumentQuestion(secondReply, decision: .allowOnce)
        var rules = NativeRules.defaults
        rules.set(.handOff, for: .documents)
        reopened.store.updateNativeRules(rules)
        try await Task.sleep(for: .milliseconds(500))
        let afterSetting = try Rule.references(reopened).count
        let settled = try holds(reopened).hold(id: secondHold.id)
        try require(afterSetting == 0 && settled?.owed == false && settled?.taskID == nil
                    && reopened.store.chatConfigurationError == NativeDocumentWorker.notAllowedMessage,
                    "A start after Settings changed to Not allowed starts nothing and is no longer owed: \(afterSetting)")
        drop(reopened)
        let last = try reopen(second)
        defer { last.store.conversationTurnLoop?.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        try require(try Rule.references(last).isEmpty, "Reopening after the refusal starts nothing")
    }

    static func liveAllowOwed(_ require: Require) async throws {
        let gate = NativeDocumentQuestionsBox(true)
        let first = try harness(client: client(gate: gate))
        defer { first.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(first)
        let (reply, request) = try await cardUp(first, full, in: first.threadID)
        guard let hold = try holds(first).waiting().first else { throw fail("The question is kept") }
        first.store.resolveTurnConfirmation(reply, approved: true, requestID: request.id)
        try await CompanionTalkControlFixture.eventually("The live start is under way") { ((try? Rule.references(first)) ?? []).count == 1 }
        let owed = try holds(first).owed()
        try require(owed.map(\.id) == [hold.id], "A live Allow stays owed until its start is recorded: \(owed.count)")
        drop(first)
        let again = try reopen(first)
        defer { again.store.conversationTurnLoop?.cancel() }
        try await CompanionTalkControlFixture.eventually("The owed live start is recorded") { ((try? holds(again).owed()) ?? [hold]).isEmpty }
        let started = try Rule.references(again)
        let linked = try holds(again).hold(id: hold.id)
        try require(started.count == 1 && linked?.taskID == started.first?.id.uuidString,
                    "After reopening exactly one document exists for the live Allow: \(started.count)")

        let normal = try harness()
        defer { normal.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(normal)
        let (normalReply, normalRequest) = try await cardUp(normal, full, in: normal.threadID)
        guard let normalHold = try holds(normal).waiting().first else { throw fail("The question is kept") }
        normal.store.resolveTurnConfirmation(normalReply, approved: true, requestID: normalRequest.id)
        try await Rule.settled(normal)
        let made = try Rule.references(normal)
        let done = try holds(normal).hold(id: normalHold.id)
        try require(made.count == 1 && done?.owed == false && done?.taskID == made.first?.id.uuidString,
                    "A live Allow that completes links its hold and owes nothing")
        drop(normal)
        let later = try reopen(normal)
        defer { later.store.conversationTurnLoop?.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        let total = try Rule.references(later).count
        try require(total == 1, "Reopening after a completed live Allow starts nothing more: \(total)")
    }

    static func loaded(_ harness: Harness, _ conversationID: String) throws {
        guard let index = harness.store.conversations.firstIndex(where: { $0.id == conversationID }) else { throw fail("The chat is listed") }
        harness.store.conversations[index].messages = try harness.repository.messages(conversationID: conversationID)
    }

    static func queuedYes(_ require: Require) async throws {
        let first = try harness()
        defer { first.store.conversationTurnLoop?.cancel() }
        let focused = try focusedChat(first)
        let earlier = try await CompanionAskedWorkFixture.send(first, hello, conversationID: focused, typed: true)
        let hold = try holds(first).open(NativeDocumentHold(conversationID: focused, messageID: earlier.id.uuidString, title: fullTitle, request: fullArguments))
        first.store.suspendsTurnScheduling = true
        try require(first.store.sendText(yes, conversationID: focused, fromComposer: true), "The yes is accepted")
        try require(first.store.conversationTurns.contains { $0.conversationID == focused && $0.state == .pending }, "The yes is waiting to run")
        drop(first)
        let again = try reopen(first)
        defer { again.store.conversationTurnLoop?.cancel() }
        try await CompanionTalkControlFixture.eventually("The queued yes runs after reopening") {
            !again.store.conversationTurns.contains { $0.conversationID == focused && ($0.state == .pending || $0.state == .running) }
        }
        let started = try Rule.references(again).count
        let answered = try holds(again).hold(id: hold.id)
        try require(waitingChecks(again) == 1 && answered?.state == .allowed && answered?.answeredBy == .typed && started == 1,
                    "A queued yes answers the one waiting question once after reopening: \(waitingChecks(again)) \(started)")

        let verdict = Verdict(notAuthorized)
        let hang = NativeDocumentQuestionsBox(false)
        let second = try harness(verdict, hang: hang)
        defer { second.store.conversationTurnLoop?.cancel() }
        let chat = try focusedChat(second)
        let asked = try await CompanionAskedWorkFixture.send(second, hello, conversationID: chat, typed: true)
        let waiting = try holds(second).open(NativeDocumentHold(conversationID: chat, messageID: asked.id.uuidString, title: fullTitle, request: fullArguments))
        hang.value = true
        try require(second.store.sendText(yes, conversationID: chat, fromComposer: true), "The yes is accepted")
        try await CompanionTalkControlFixture.eventually("The yes is checked and its reply is held") {
            waitingChecks(second) == 1 && second.transport.holding && second.store.stoppableAnswer(in: chat) != nil
        }
        guard let yesReply = second.store.stoppableAnswer(in: chat) else { throw fail("The reply to the yes is running") }
        second.store.stopAnswer(yesReply)
        try await Rule.settled(second)
        drop(second)
        let reopened = try reopen(second, Verdict(authorized))
        defer { reopened.store.conversationTurnLoop?.cancel() }
        try loaded(reopened, chat)
        reopened.store.retryAnswer(yesReply)
        try await CompanionTalkControlFixture.eventually("The retried yes finishes after reopening") {
            reopened.store.conversationTurns.first { $0.assistantMessageID == yesReply }?.state == .complete
        }
        let retriedStarts = try Rule.references(reopened).count
        try require(waitingChecks(reopened) == 0 && holds(reopened).hold(id: waiting.id)?.state == .waiting && retriedStarts == 0,
                    "A yes retried after reopening checks nothing and answers nothing: \(waitingChecks(reopened)) \(retriedStarts)")
    }
}
