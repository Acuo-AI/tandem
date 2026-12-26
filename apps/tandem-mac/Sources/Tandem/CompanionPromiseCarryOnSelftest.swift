import Foundation

extension SelfTest {
    @MainActor
    static func runCompanionPromiseCarryOn() async throws {
        try await CompanionPromiseCarryOnFixture.run()
    }
}

@MainActor
enum CompanionPromiseCarryOnFixture {
    nonisolated static let research = "Research peat-free seed-starting mixes and give me a sourced summary here."
    nonisolated static let promise = "I'll research peat-free seed-starting mixes and give you a summary here."
    nonisolated static let started = "I'm researching peat-free mixes now."
    nonisolated static let storing = "Don't start anything, just tell me what you know about storing seed trays."
    nonisolated static let storingAnswer = "Dry them fully and stack them somewhere dark."
    nonisolated static let question = "Which mixes do you want compared?"
    nonisolated static let declined = "I can't start research right now because search is turned off."
    nonisolated static let notFinished = "{\"kind\": \"promise\"}"
    nonisolated static let finishedReply = "{\"kind\": \"outcome\"}"

    typealias Harness = CompanionAskedWorkFixture.Harness

    nonisolated static let sent: Set<String> = [research, storing, "What is 7 plus 8?"]

    static func run() async throws {
        try await startsOnSecondTurn()
        try await neverStarts()
        try await carriedOnThenDeclines()
        for (reply, label) in [(storingAnswer, "a plain answer"), (question, "a question"), (declined, "a refusal")] {
            try await leftAlone(reply, label)
        }
        try await promiseWithCall()
        try await formattedPromise()
        try await notFromComposer()
        try await noHandOffTool()
        for (verdictText, label) in [("not json", "an unreadable judgement"), ("{\"finished\": \"no\"}", "a judgement of the wrong shape"),
                                     ("{\"finished\": true}", "a judgement in the old shape"),
                                     ("call", "a judgement that tries a tool")] {
            try await unreadableJudge(verdictText, label)
        }
        try await unreadableAfterRetry()
        try await longPromise()
        try await retriedAfterWorkStarted()
        try await unclosedBlock()
        try await focusedChat()
        try await workBesideDraft()
        try await savedGuide()
        print("  companion promise carry-on OK (starts on second turn, nothing started, carried on then declined, plain answer, question, refusal, promise with a call, formatted promise, sent without the composer, no hand-off tool, unreadable judgements, unreadable after the extra turn, long promise, retried after work started, unclosed block, one answer in a focused chat)")
    }

    nonisolated static func judged(_ messages: [NativeChatMessage]) -> Bool {
        NativeCompanionClaim.isJudge(messages.first?.content)
    }

    nonisolated static func carried(_ messages: [NativeChatMessage]) -> Bool {
        messages.first?.content.contains(NativeCompanionPromise.carryOnNote) == true
    }

    nonisolated static func verdict(_ messages: [NativeChatMessage], promises: [String]) -> NativeChatStreamSnapshot {
        if messages.first?.content == NativeReplyMatch.claimPrompt { return CompanionAskedWorkTransport.say(NativeRequestAuthorizer.plainClaim(messages)) }
        let asked = messages.last?.content ?? ""
        let promised = promises.contains { asked.hasSuffix("The reply:\n<<<\n" + $0 + "\n>>>") }
        return CompanionAskedWorkTransport.say(promised ? notFinished : finishedReply)
    }

    static func judgeCount(_ harness: Harness) -> Int {
        judgeCount(harness.transport)
    }

    static func judgeCount(_ transport: CompanionAskedWorkTransport) -> Int {
        transport.records.filter { judged($0.messages) && $0.messages.first?.content != NativeReplyMatch.claimPrompt }.count
    }

    static func turns(_ harness: Harness) -> [CompanionAskedWorkTransport.Record] {
        harness.transport.records.filter { !judged($0.messages) && sent.contains($0.user) }
    }

    static func scripted(_ reply: @escaping CompanionAskedWorkTransport.Reply) throws -> Harness {
        let harness = try CompanionAskedWorkFixture.harness(reply: reply)
        harness.transport.scriptJudge()
        return harness
    }

    static func references(_ harness: Harness) throws -> [NativeTaskReference] {
        try harness.repository.taskReferences(conversationID: nil)
    }

    static func startsOnSecondTurn() async throws {
        let require = NativeTaskFixture.require
        let harness = try scripted { _, messages, _ in
            if judged(messages) { return verdict(messages, promises: [promise]) }
            if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say(started) }
            if carried(messages) { return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(research)]) }
            return CompanionAskedWorkTransport.say(promise)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, research, typed: true)
        let saved = try references(harness)
        try require(saved.count == 1 && saved[0].request.dot?.assignment == research,
                    "A promise with no call gets one more turn, and the work starts once: \(saved.count)")
        try require(answer.text == started && !answer.text.contains(promise),
                    "The reply shows the started work, not the earlier promise: \(answer.text)")
        try require(judgeCount(harness) == 1, "The promise is judged once: \(judgeCount(harness))")
        let checks = harness.transport.records.filter { $0.messages.first?.content == NativeReplyMatch.claimPrompt }
        try require(checks.count == 1 && checks[0].messages.last?.content.contains(started) == true,
                    "Check the later acknowledgment once against the saved start")
        let carriedTurn = turns(harness).first { carried($0.messages) }
        try require(carriedTurn?.messages.contains { $0.role == "assistant" && $0.content == promise } == true,
                    "The second turn sees its own promise")
        try require(turns(harness).filter { carried($0.messages) }.count == 2, "The carry-on note stays for the rest of that reply only")
    }

    static func neverStarts() async throws {
        let require = NativeTaskFixture.require
        let again = "I'll get that research going for you now."
        let harness = try scripted { user, messages, _ in
            if judged(messages) { return verdict(messages, promises: [promise, again]) }
            if user == "What is 7 plus 8?" { return CompanionAskedWorkTransport.say("15") }
            return CompanionAskedWorkTransport.say(carried(messages) ? again : promise)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, research, typed: true)
        let saved = try references(harness)
        try require(saved.count == 1 && saved[0].request.dot?.assignment == research
                    && answer.toolActivities.contains { $0.toolID == NativeTaskTools.toolID },
                    "Two promises with no call: the app starts the work from the person's own message, once: \(saved.count) \(answer.toolActivities.map { ($0.state, $0.result ?? "") }) \(answer.text)")
        try require(turns(harness).count == 3 && judgeCount(harness) == 2,
                    "One extra turn, then the app's start, then the reply about it: \(turns(harness).count) \(judgeCount(harness))")
        let before = turns(harness).count
        let next = try await CompanionAskedWorkFixture.send(harness, "What is 7 plus 8?")
        try require(next.text == "15" && turns(harness).count <= before + 1 && !carried(turns(harness).last?.messages ?? []) && (try references(harness)).count == 1,
                    "The next message gets a fresh reply and starts nothing more: \(next.text)")
    }

    static func carriedOnThenDeclines() async throws {
        let require = NativeTaskFixture.require
        let harness = try scripted { _, messages, _ in
            if judged(messages) { return verdict(messages, promises: [promise]) }
            return CompanionAskedWorkTransport.say(carried(messages) ? declined : promise)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, research, typed: true)
        try require(answer.text == declined, "A plain refusal on the extra turn is kept: \(answer.text)")
        try require(try references(harness).isEmpty, "Nothing is started")
    }

    static func leftAlone(_ reply: String, _ label: String) async throws {
        let require = NativeTaskFixture.require
        let harness = try scripted { _, messages, _ in
            if judged(messages) { return verdict(messages, promises: [promise]) }
            return CompanionAskedWorkTransport.say(carried(messages) ? promise : reply)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, storing, typed: true)
        try require(answer.text == reply, "\(label) is shown as written: \(answer.text)")
        try require(turns(harness).count == 1 && !turns(harness).contains { carried($0.messages) },
                    "\(label) is not retried")
        try require(try references(harness).isEmpty, "\(label) starts no work")
    }

    static func promiseWithCall() async throws {
        let require = NativeTaskFixture.require
        let harness = try scripted { _, messages, _ in
            if judged(messages) { return verdict(messages, promises: [promise, started]) }
            if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say(started) }
            return NativeChatStreamSnapshot(content: promise, toolCalls: [CompanionAskedWorkTransport.general(research)], finishReason: "tool_calls")
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try await CompanionAskedWorkFixture.send(harness, research, typed: true)
        try require(try references(harness).count == 1, "A promise that comes with a call starts the work once")
        try require(judgeCount(harness) == 0 && !turns(harness).contains { carried($0.messages) },
                    "A reply that made a call is never judged or carried on")
    }

    static func formattedPromise() async throws {
        let require = NativeTaskFixture.require
        let formatted = "## Peat-free mixes\n\n" + promise
        let harness = try scripted { _, messages, _ in
            if judged(messages) { return verdict(messages, promises: [formatted]) }
            if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say(started) }
            if carried(messages) { return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(research)]) }
            return CompanionAskedWorkTransport.say(formatted)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, research, typed: true)
        try require(try references(harness).count == 1 && answer.text == started,
                    "A promise under a heading is still judged and carried on: \(answer.text)")
    }

    static func notFromComposer() async throws {
        let require = NativeTaskFixture.require
        let harness = try scripted { _, messages, _ in
            if judged(messages) { return verdict(messages, promises: [promise]) }
            if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say(started) }
            if carried(messages) { return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(research)]) }
            return CompanionAskedWorkTransport.say(promise)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, research, typed: false)
        let saved = try references(harness)
        try require(judgeCount(harness) == 1 && saved.count == 1 && saved[0].request.dot?.assignment == research && answer.text == started,
                    "A message sent another way, such as answering a question, is checked and its work starts once: \(answer.text)")
    }

    static func noHandOffTool() async throws {
        let require = NativeTaskFixture.require
        let mainCalls = CompanionTalkBox(0)
        let transport = CompanionAskedWorkTransport { _, messages, _ in
            if judged(messages) { return verdict(messages, promises: [promise]) }
            mainCalls.value += 1
            return CompanionAskedWorkTransport.say(promise)
        }
        transport.scriptJudge()
        let check = NativeCompanionPromiseCheck(assignment: research,
                                                judge: NativeRequestAuthorizer.chat(transport: transport, model: "fixture"))
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: []), promise: check)
        var withdrawn = false
        do { _ = try await NativeBoundedToolFixture.collect(loop, enabled: []) } catch is NativeNothingDone { withdrawn = true }
        try require(withdrawn && mainCalls.value == 2 && judgeCount(transport) == 2,
                    "Without the hand-off tool a promise goes back to the model once, and a second promise ends with nothing done: \(mainCalls.value) \(judgeCount(transport))")
    }

    static func unreadableJudge(_ verdictText: String, _ label: String) async throws {
        let require = NativeTaskFixture.require
        for reply in [storingAnswer, promise] {
            let harness = try scripted { _, messages, _ in
                if judged(messages) {
                    return verdictText == "call" ? CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(research)])
                        : CompanionAskedWorkTransport.say(verdictText)
                }
                return CompanionAskedWorkTransport.say(carried(messages) ? started : reply)
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let answer = try await CompanionAskedWorkFixture.send(harness, storing, typed: true)
            try require(try answer.text == reply && turns(harness).count == 1
                        && references(harness).isEmpty,
                        "With \(label) the reply stays as it is and is not carried on: \(answer.text)")
        }
    }

    static func unreadableAfterRetry() async throws {
        let require = NativeTaskFixture.require
        let again = "I'll get that research going for you now."
        let harness = try scripted { _, messages, _ in
            if judged(messages) {
                let asked = messages.last?.content ?? ""
                return CompanionAskedWorkTransport.say(asked.hasSuffix("The reply:\n<<<\n" + promise + "\n>>>") ? notFinished : "not json")
            }
            return CompanionAskedWorkTransport.say(carried(messages) ? again : promise)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, research, typed: true)
        try require(try answer.text == again && references(harness).isEmpty
                    && turns(harness).count == 2,
                    "An unreadable judgement after the extra turn leaves the reply as it is: \(answer.text)")
    }

    static func longPromise() async throws {
        let require = NativeTaskFixture.require
        let long = promise + String(repeating: " I'll compare coir, compost and wood fibre blends for drainage, cost and seedling vigour.", count: 20)
        let harness = try scripted { _, messages, _ in
            if judged(messages) { return verdict(messages, promises: [long]) }
            if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say(started) }
            if carried(messages) { return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(research)]) }
            return CompanionAskedWorkTransport.say(long)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, research, typed: true)
        try require(long.count > NativeCompanionShape.inlineLimit && (try references(harness)).count == 1 && answer.text == started,
                    "A long promise is judged and carried on like a short one: \(answer.text)")
    }

    static func retriedAfterWorkStarted() async throws {
        let require = NativeTaskFixture.require
        let attempts = NativeChatRulesCounter()
        let harness = try scripted { _, messages, _ in
            if judged(messages) { return CompanionAskedWorkTransport.say("not json") }
            if messages.last?.role == "user" {
                attempts.hit()
                return attempts.count == 1 ? CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(research)])
                    : CompanionAskedWorkTransport.say(promise)
            }
            return nil
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        try require(harness.store.sendText(research, conversationID: harness.threadID, fromComposer: true), "The message is accepted")
        try await NativeSessionFixture.eventually("The first attempt starts the work and waits") {
            harness.transport.holding && ((try? references(harness).count) ?? 0) == 1
        }
        guard let original = try references(harness).first,
              let turn = harness.store.conversationTurns.first(where: { $0.assistantMessageID == original.origin.assistantMessageID }) else {
            throw NativeTaskFixture.Failure.assertion("The first attempt saved its work")
        }
        harness.store.stopAnswer(turn.assistantMessageID)
        try await NativeSessionFixture.eventually("The answer stops") {
            harness.store.conversationTurns.first { $0.id == turn.id }?.state == .stopped
        }
        harness.store.retryAnswer(turn.assistantMessageID)
        var reply: Message?
        try await NativeSessionFixture.eventually("The retried answer completes") {
            guard let saved = try? harness.repository.messages(conversationID: harness.threadID)
                .first(where: { $0.id == turn.assistantMessageID }), saved.state == .complete, attempts.count == 2 else { return false }
            reply = saved
            return true
        }
        try require(reply?.text == promise && judgeCount(harness) == 0 && (try references(harness)).count == 1,
                    "A retried answer whose request already started work is not told nothing started: \(reply?.text ?? "")")
    }

    static func unclosedBlock() async throws {
        let require = NativeTaskFixture.require
        let opened = promise + "\n\n:::tandem-artifact title=\"Notes\"\nDraft"
        let harness = try scripted { _, messages, _ in
            if judged(messages) { return CompanionAskedWorkTransport.say("not json") }
            return CompanionAskedWorkTransport.say(opened)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, research, typed: true)
        try require(answer.text == promise,
                    "A reply with an unclosed block gets no line of the app's own: \(answer.text)")
    }

    static func workBesideDraft() async throws {
        typealias Fixture = NativeBoundedToolFixture
        let require = NativeTaskFixture.require
        let request = "Start a report on potting mixes and let it carry on. Also write a guide to filling trays here in chat."
        let document = ":::tandem-artifact title=\"Tray guide\" type=\"markdown\"\nFill the tray. Example: I'll research this later.\n:::"
        let claim = "The comparison is on its way."
        let combined = "Here's the guide.\n\n" + document + "\n\n" + claim
        let research = Fixture.round([Fixture.call("report", NativeWebTools.researchToolName)])
        let real = Fixture.round([], content: "The comparison is ready.")
        let start = Fixture.round([], content: combined)
        func run(_ replies: [NativeChatStreamSnapshot], count: Int, acknowledgement: String? = nil) async throws -> NativeToolTurnSnapshot {
            let ledger = NativeBoundedToolLedger()
            let task = NativeToolDefinition(id: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: NativeTaskTools.title,
                description: NativeTaskTools.description, parameters: .object(["type": .string("object"), "properties": .object([:])]),
                confirmation: .none, effect: .read, isAvailable: { true }, execute: { args in
                    await ledger.start(args)
                    return .object(["started": .bool(false), "message": .string(acknowledgement ?? "")])
                })
            let tool = acknowledgement == nil
                ? Fixture.definition(ledger, name: NativeWebTools.researchToolName, result: .object(["report": .string("Comparison")])) : task
            let model = ScriptedNativeToolTransport(rounds: replies.map { [$0] })
            let check = NativeCompanionPromiseCheck(assignment: request) { messages in
                let data = messages.last?.content ?? ""
                guard messages.first?.content == NativeCompanionClaim.keptPrompt, data.contains("Tray guide"),
                      !data.contains("Fill the tray") else { return "" }
                return data.contains(claim) ? #"{"denies":false,"beyond":"work"}"# : #"{"denies":false,"beyond":"nothing"}"#
            }
            let loop = NativeToolLoop(transport: model, registry: NativeToolRegistry(definitions: [tool]), promise: check)
            var last = NativeToolTurnSnapshot(content: "", activities: [])
            for try await snapshot in loop.stream(messages: [NativeChatMessage(role: "user", content: request)], model: "fixture", enabledToolIDs: [tool.id]) {
                last = snapshot
            }
            let calls = await ledger.started
            try require(calls == count && model.histories.count == replies.count && model.histories.allSatisfy {
                $0.contains { $0.role == "user" && $0.content == request } && $0.first?.content.contains("Fill the tray") != true
            }, "A guide leaves only the outstanding work to run once: \(calls) calls, \(model.histories.count) rounds")
            return last
        }
        let started = try await run([start, research, real], count: 1)
        try require(started.content == document + "\n\n" + real.content && !started.isPartial,
                    "The guide stays and only the real result follows: \(started.content)")
        let repeated = try await run([start, Fixture.round([], content: claim)], count: 0)
        try require(repeated.content == document && repeated.isPartial, "An unkept promise leaves a recoverable reply with the guide")
        let alone = "Here is the guide.\n\n" + document
        let complete = try await run([Fixture.round([], content: alone)], count: 0)
        try require(complete.content == alone && !complete.isPartial, "Neither the draft nor its examples start work")
        let already = try await run([research, start], count: 1)
        try require(already.content == combined && !already.isPartial, "The guide never repeats work that already ran")
        let malformed = Fixture.round([NativeChatToolCall(id: "bad", name: NativeWebTools.researchToolName, arguments: "{}")])
        let failed = try await run([malformed, start], count: 0)
        try require(failed.content == document && failed.isPartial && failed.activities.first?.state == .failed,
                    "A rejected call cannot turn the guide into evidence that research began")
        let handoff = Fixture.round([NativeChatToolCall(id: "start", name: NativeTaskTools.toolName, arguments: "{}")])
        let promised = Fixture.round([], content: claim)
        for message in [NativeTaskTools.writeItHere, NativeTaskTools.notStartedInTime, NativeTaskTools.acknowledged] {
            let result = try await run([start, handoff, promised], count: 1, acknowledgement: message)
            let pending = message == NativeTaskTools.acknowledged
            try require(result.isPartial != pending && result.content.contains(claim) == pending,
                        "Only a pending handoff supports the promise: \(message), \(result.content)")
        }
        let closed = try await run([start, malformed, Fixture.round([]), promised], count: 0)
        try require(closed.content == document && closed.isPartial, "The last answer still needs a real start: \(closed.content)")
    }

    static func savedGuide() async throws {
        typealias Chat = CompanionAskedWorkTransport
        let request = "Start the comparison, then write the tray guide here in chat."
        let claim = "The report is on its way."
        let guide = "Spread the mix evenly."
        for reply in [claim, declined] {
            let attempts = CompanionTalkBox(0)
            let harness = try scripted { user, messages, _ in
                if messages.first?.content == NativeCompanionClaim.keptPrompt {
                    return Chat.say(CompanionClaimSelftest.reply(messages).contains(claim)
                        ? #"{"denies":false,"beyond":"promise"}"# : #"{"denies":false,"beyond":"nothing"}"#)
                }
                if NativeRequestAuthorizer.isAuthorizationPrompt(messages.first?.content) { return Chat.say(FalseDoneSelftest.authorized) }
                guard user == request else { return Chat.say(storingAnswer) }
                attempts.value += 1
                return Chat.say(attempts.value == 1 ? ":::tandem-artifact title=\"Trays\" type=\"markdown\"\n" + guide + "\n:::\n\n" + claim : reply)
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
            let (saved, shown) = try await FalseDoneSelftest.settle(harness, request, id)
            let interrupted = reply == claim
            let expected = interrupted ? guide : guide + "\n\n" + reply
            try NativeTaskFixture.require(attempts.value == 2 && saved.text == expected && shown?.text == expected &&
                saved.state == (interrupted ? .interrupted : .complete) && saved.artifacts.isEmpty &&
                (!interrupted || ReplyStatus.offersRetry(saved)), "Chat keeps the guide and the outcome: \(saved.text), \(saved.state)")
        }
    }

    static func focusedChat() async throws {
        let require = NativeTaskFixture.require
        let harness = try scripted { _, messages, _ in
            if judged(messages) { return verdict(messages, promises: [promise]) }
            return CompanionAskedWorkTransport.say(carried(messages) ? started : promise)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        harness.store.newConversation()
        guard let focused = harness.store.selectedID, focused != harness.threadID else {
            throw NativeTaskFixture.Failure.assertion("A focused chat opens")
        }
        let (answer, _) = try await FalseDoneSelftest.settle(harness, research, focused)
        try require(answer.text.isEmpty && answer.failure == ReplyStatus.nothingDone && judgeCount(harness) == 2 && turns(harness).count == 2,
                    "In an ordinary chat a promise with nothing run goes back to the model once, then ends with nothing done: \(answer.text)")
        try require(try harness.repository.taskReferences(conversationID: nil).isEmpty,
                    "An ordinary chat never has work started on the person's behalf")
    }
}
