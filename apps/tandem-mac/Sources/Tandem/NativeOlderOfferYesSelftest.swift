import Foundation

@MainActor
enum NativeOlderOfferYesSelftest {
    typealias Require = NativeSpokenAskSelftest.Require
    typealias Questions = NativeDocumentQuestionsSelftest
    typealias Rule = NativeDocumentRuleSelftest
    typealias Talk = CompanionAskedWorkTransport
    typealias Harness = CompanionAskedWorkFixture.Harness

    nonisolated static let offer = "Basil loves this heat. I could write you a short guide to keeping basil bushy. Want me to start that?"
    nonisolated static let basil = "A short guide to keeping basil bushy"
    nonisolated static let claimed = "I've started the basil guide too, and I'll write it here."
    nonisolated static let onlyMint = "Your tomato seed guide has started."
    nonisolated static let work = "{\"kind\": \"work\"}"

    static func run() async throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try notes(require)
        try steadyRequest(require)
        try await steadyRouting(require)
        try await relaunched(require)
        try await showing(require)
        try await claimedOffer(require)
        try await plainOffer(require)
        print("NATIVE OLDER OFFER YES SELFTEST OK (\(counter.value) checks)")
    }

    nonisolated static func reply(claims: Bool = false) -> Talk.Reply {
        { user, messages, tools in
            if messages.first?.content == NativeRequestAuthorizer.waitingPrompt { return Talk.say(Questions.authorized) }
            if NativeCompanionClaim.isJudge(messages.first?.content) {
                return Talk.say(messages.last?.content.contains(claimed) == true ? work : NativeRequestAuthorizer.plainClaim(messages))
            }
            if let claim = Rule.claimed(messages) { return claim }
            if Talk.answered(messages) { return Talk.say(Rule.onIt) }
            if user.hasPrefix(Questions.hello) { return Talk.say(offer) }
            if user.hasPrefix(Questions.full) { return Talk.hand([Talk.call(NativeTaskTools.toolName, Questions.fullArguments)]) }
            if user.hasPrefix(Questions.yes) {
                if messages.contains(where: { $0.content.hasPrefix(NativeCompanionClaim.workCarryOnNote) }) { return Talk.say(onlyMint) }
                if claims { return Talk.say(claimed) }
                if tools.contains(where: { $0.name == NativeTaskTools.toolName }) {
                    return Talk.hand([Talk.general(basil, place: NativeTaskTools.inReply)])
                }
                return Talk.say(onlyMint)
            }
            return Talk.say(Questions.replied)
        }
    }

    static func harness(claims: Bool = false) throws -> Harness {
        let harness = try CompanionAskedWorkFixture.harness(client: Questions.client(), reply: reply(claims: claims))
        if claims { harness.transport.scriptJudge() }
        harness.store.prepareRuleRecords()
        return harness
    }

    static func offered(_ harness: Harness) async throws {
        let earlier = try await CompanionAskedWorkFixture.send(harness, Questions.hello, typed: true)
        try NativeTaskFixture.require(earlier.text == offer, "The older reply offers other work and nobody answers it")
    }

    static func yesRequests(_ harness: Harness) -> [CompanionAskedWorkTransport.Record] {
        harness.transport.records.filter { $0.user.hasPrefix(Questions.yes) && $0.messages.first?.content != NativeRequestAuthorizer.waitingPrompt
            && !NativeCompanionClaim.isJudge($0.messages.first?.content) }
    }

    static func onlyTheDocument(_ require: Require, _ harness: Harness, _ label: String) async throws {
        try await Rule.settled(harness)
        try await Task.sleep(for: .milliseconds(200))
        let references = try Rule.references(harness)
        try require(references.count == 1 && references.allSatisfy { $0.request.workerType == "document" },
                    "\(label): only the document the card asked about starts, and nothing from the older offer: \(references.map(\.request.workerType))")
        let sent = yesRequests(harness)
        try require(!sent.isEmpty && sent.allSatisfy { !$0.tools.contains { $0.name == NativeTaskTools.toolName } },
                    "\(label): the reply to the yes is not offered a way to start work")
        try require(sent.allSatisfy { record in !record.messages.contains { $0.role == "system" && $0.content.contains(NativeTaskTools.toolName) } },
                    "\(label): the reply to the yes is not told about starting work")
        try require(sent.last?.user.contains(NativeDocumentQuestionNote.only) == true,
                    "\(label): the note beside the yes says it answers only that question")
        try require(harness.store.turnConfirmations.isEmpty, "\(label): nothing is asked")
    }

    static func notes(_ require: Require) throws {
        try require(NativeDocumentQuestionNote.allowed("Mint").hasSuffix(NativeDocumentQuestionNote.only)
                    && NativeDocumentQuestionNote.card("The app wants to run a command.").hasSuffix(NativeDocumentQuestionNote.only)
                    && NativeDocumentQuestionNote.saved("Mint").hasSuffix(NativeDocumentQuestionNote.only)
                    && NativeDocumentQuestionNote.waiting("Mint").hasSuffix(NativeDocumentQuestionNote.only),
                    "Every note for a typed yes says the yes answers only that question")
        try require(!NativeDocumentQuestionNote.only.contains("Tell them"),
                    "The added line is a fact from the app, not words for the reply")
    }

    static func steadyRequest(_ require: Require) throws {
        let client = NativeChatClient(config: NativeSessionFixture.config)
        let messages = [NativeChatMessage(role: "user", content: "yes")]
        func temperature(_ transport: any NativeChatTransport) throws -> Any? {
            guard let chat = transport as? NativeChatClient, let body = try chat.request(messages: messages, model: "local-model").httpBody,
                  let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw Questions.fail("The request is built") }
            return object["temperature"]
        }
        try require((try temperature(client.withNoThinkingAsked().withSteadyAnswers()) as? Int) == 0,
                    "A steady request asks for temperature 0")
        try require(try temperature(client.withNoThinkingAsked()) == nil && (try temperature(client)) == nil,
                    "Other requests send no temperature of their own")
    }

    static func steadyRouting(_ require: Require) async throws {
        let seen = NativeDocumentQuestionsBox<[Bool]>([])
        let quiet = NativeRequestAuthorizer.quiet(transport: NativeSteadyProbe(seen: seen), model: "local-model")
        _ = try await quiet(NativeRequestAuthorizer.waitingMessages(said: "yes", question: "Write the document \"Mint\""))
        _ = try await quiet(NativeRequestAuthorizer.talkMessages(said: "yes", action: "Write the document \"Mint\"", earlier: nil))
        _ = try await quiet([NativeChatMessage(role: "system", content: NativeRequestAuthorizer.restrictionPrompt),
                             NativeChatMessage(role: "user", content: "yes")])
        try require(seen.value == [true, false, false], "Only the check that reads a yes to a waiting question asks for steady answers: \(seen.value)")
        let fallback = NativeDocumentQuestionsBox<[Bool]>([])
        let refusing = NativeRequestAuthorizer.quiet(transport: NativeSteadyProbe(seen: fallback, refusesQuiet: true), model: "local-model")
        _ = try await refusing(NativeRequestAuthorizer.waitingMessages(said: "yes", question: "Write the document \"Mint\""))
        _ = try await refusing(NativeRequestAuthorizer.talkMessages(said: "yes", action: "Write the document \"Mint\"", earlier: nil))
        try require(fallback.value == [true, false],
                    "When the endpoint refuses the thinking setting, the yes check still asks for steady answers on the retry: \(fallback.value)")
    }

    static func relaunched(_ require: Require) async throws {
        let first = try harness()
        defer { first.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(first)
        try await offered(first)
        let (reply, _) = try await Questions.cardUp(first, Questions.full, in: first.threadID)
        guard let hold = try Questions.holds(first).waiting().first else { throw Questions.fail("The question is kept") }
        Questions.drop(first)
        try NativeTypedYesReplySelftest.closeAsAfterQuit(first, reply: reply)
        let again = try Questions.reopen(first, reply: Self.reply())
        defer { again.store.conversationTurnLoop?.cancel() }
        try Questions.loaded(again, first.threadID)
        try require(again.store.restoredDocumentQuestions[reply] != nil, "After reopening, the question is shown again")
        _ = try await CompanionAskedWorkFixture.send(again, Questions.yes, typed: true)
        try require(try Questions.holds(again).hold(id: hold.id)?.answeredBy == .typed, "The typed yes answers the kept question")
        try await onlyTheDocument(require, again, "After a relaunch")
    }

    static func showing(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(harness)
        try await offered(harness)
        let (reply, _) = try await Questions.cardUp(harness, Questions.full, in: harness.threadID)
        try require(harness.store.sendText(Questions.yes, conversationID: harness.threadID, fromComposer: true), "The yes is accepted")
        try await CompanionTalkControlFixture.eventually("The yes answers the showing card") { harness.store.turnConfirmations[reply] == nil }
        try await onlyTheDocument(require, harness, "With the card showing")
    }

    static func claimedOffer(_ require: Require) async throws {
        let harness = try harness(claims: true)
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(harness)
        try await offered(harness)
        let (reply, _) = try await Questions.cardUp(harness, Questions.full, in: harness.threadID)
        try require(harness.store.sendText(Questions.yes, conversationID: harness.threadID, fromComposer: true), "The yes is accepted")
        try await CompanionTalkControlFixture.eventually("The yes answers the showing card") { harness.store.turnConfirmations[reply] == nil }
        try await Rule.settled(harness)
        try await Task.sleep(for: .milliseconds(200))
        try require(try Rule.references(harness).count == 1,
                    "A reply to the yes that says it started the older offer does not make the app start it: \(try Rule.references(harness).count)")
        let saved = try harness.repository.messages(conversationID: harness.threadID).last
        try require(saved?.state == .complete && saved?.text == onlyMint,
                    "The reply is written again to match what ran: \(saved?.text ?? "none")")
    }

    static func plainOffer(_ require: Require) async throws {
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        try await offered(harness)
        _ = try await CompanionAskedWorkFixture.send(harness, Questions.yes, typed: true)
        try await Rule.settled(harness)
        try require(yesRequests(harness).first?.tools.contains { $0.name == NativeTaskTools.toolName } == true,
                    "With no question waiting, a yes to an offer can still start it")
        try require(try Rule.references(harness).count == 1, "That offer starts once")
    }
}

struct NativeSteadyProbe: NativeChatTransport {
    let seen: NativeDocumentQuestionsBox<[Bool]>
    var refusesQuiet = false
    var quiet = false
    var steady = false

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if refusesQuiet && quiet {
            return AsyncThrowingStream { $0.finish(throwing: NativeChatClient.ClientError.http(400, "enable_thinking is not supported")) }
        }
        seen.value.append(steady)
        return NativeRequestAuthorizer.answered(NativeDocumentQuestionsSelftest.authorized)
    }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
                validateRequest: @escaping @Sendable () async throws -> Void) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        stream(messages: messages, model: model, tools: tools)
    }

    func withThinkingOff() -> any NativeChatTransport { self }
    func withNoThinkingAsked() -> any NativeChatTransport { NativeSteadyProbe(seen: seen, refusesQuiet: refusesQuiet, quiet: true, steady: steady) }
    func withSteadyAnswers() -> any NativeChatTransport { NativeSteadyProbe(seen: seen, refusesQuiet: refusesQuiet, quiet: quiet, steady: true) }
}
