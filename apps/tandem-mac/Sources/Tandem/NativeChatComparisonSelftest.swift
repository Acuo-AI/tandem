import Foundation

extension NativeHostSelftest {
    static func foreground(_ worker: NativeHostWorker) async throws {
        let compare = NativeChatComparison(arguments: ["Tandem", "--compare-chat"])
        let baseline = NativeChatComparison(arguments: ["Tandem"])
        try require(try baseline.worker().script == worker.script && compare.worker().script == worker.script,
                    "Normal and timed launches use the same installed package")
        for place in [Chat.Place.ordinary, .project] {
            try await ReplyClaimPreferenceSelftest.savedStands(place, comparison: compare)
            for config in [baseline, compare] {
                let script = Chat.Script(reply: "7 + 5 is 12. The porch light is off.", correction: "Done.",
                                         isFalse: { $0.contains("porch light is off") || $0.contains("Done.") })
                let (harness, id) = try Chat.open(place, script)
                harness.store.chatComparison = config
                let marks = Seen()
                harness.store.chatTiming = NativeChatTiming { event, _ in marks.add(event.rawValue) }
                let cards = Chat.answering(harness)
                defer {
                    cards.cancel()
                    harness.store.conversationTurnLoop?.cancel()
                }
                let message = try await CompanionAskedWorkFixture.send(harness, Chat.said, conversationID: id, typed: true)
                let saved = try harness.repository.messages(conversationID: id).filter { $0.id == message.id }
                try require(message.text == "7 + 5 is 12.\n\n" + Chat.declinedSwitch && script.attempts.count == 0 &&
                            saved.count == 1 && saved.first?.text == message.text, "A shorter correction keeps the answer and the actual outcome in \(place)")
                try await NativeSessionFixture.eventually("The saved answer completes the measurement") { marks.all.last == "stable" }
                let events = marks.all
                try require(events.filter { $0 == "firstText" }.count == 1 && events.filter { $0 == "stable" }.count == 1 &&
                            events.contains("tool") && events.contains("grounding") && events.contains("correction"),
                            "One visible and one durable answer with the check and correction measured separately: \(events)")
                let question = "Which answer did you give me?"
                _ = try await CompanionAskedWorkFixture.send(harness, question, conversationID: id, typed: true)
                let next = harness.transport.records.first { $0.user == question }
                try require(next?.messages.contains { $0.role == "assistant" && $0.content.contains("7 + 5 is 12.") &&
                    $0.content.contains(Chat.declinedSwitch) && !$0.content.contains("porch light is off") } == true,
                    "The next request uses the saved correction")
            }
        }
        for config in [baseline, compare] { try await stopAndContinue(config) }
        try await retryEndpoint(compare)
        try await readAndRepair(worker)
        try await foregroundSearch(worker)
        try await unreadableDecline(compare)
        try await NativeTaskVerificationSelftest.savedAnswers(comparison: compare)
        print("  foreground comparison OK (ordinary, project, decline, continuation, saved document, Retry and timing)")
    }

    static func unreadableDecline(_ config: NativeChatComparison) async throws {
        let script = Chat.Script(unreadable: true)
        let (harness, id) = try Chat.open(.project, script)
        harness.store.chatComparison = config
        let cards = Chat.answering(harness)
        defer {
            cards.cancel()
            harness.store.conversationTurnLoop?.cancel()
        }
        let answer = try await CompanionAskedWorkFixture.send(harness, Chat.said, conversationID: id, typed: true)
        try require(script.attempts.count == 0 && answer.text == Chat.declinedSwitch, "An unreadable check cannot confirm a declined action")
    }

    static func stopAndContinue(_ config: NativeChatComparison) async throws {
        typealias Limits = ChatRequestLimitsSelftest
        let wire = try await ChatLimitsWire(answer: { index, _ in index == 0 ? nil : ChatLimitsWire.whole("New answer.") })
        defer { wire.stop() }
        let (store, repository) = try Limits.chatStore(wire, ChatLimitsClock())
        defer { store.conversationTurnLoop?.cancel() }
        store.chatComparison = config
        let events = Seen()
        store.chatTiming = NativeChatTiming { event, _ in events.add(event.rawValue) }
        store.newConversation()
        store.sendText("Write a long piece.")
        try await Limits.started(wire)
        wire.send(ChatLimitsWire.opening + ChatLimitsWire.text("First part."))
        try await Limits.eventually("The first words appear before completion") {
            store.selected?.messages.last?.text == "First part."
        }
        guard let id = store.selectedID, let reply = store.selected?.messages.last else {
            throw NativeTaskFixture.Failure.assertion("Missing streamed answer")
        }
        store.stopAnswer(reply.id)
        try await Limits.eventually("Stop closes the request and preserves Retry") {
            wire.closedByClient == 1 && !store.generating && store.selected?.messages.last.map(ReplyStatus.offersRetry) == true
        }
        try require(!events.all.contains("stable"), "An interruption is not a completed answer")
        store.sendText("What comes next?")
        wire.send(ChatLimitsWire.text("after Stop"))
        try await Limits.eventually("The new answer finishes") {
            !store.generating && store.selected?.messages.last?.text == "New answer." && store.selected?.messages.last?.state == .complete
        }
        let messages = try repository.messages(conversationID: id)
        let interrupted = messages.filter { $0.id == reply.id }
        try require(interrupted.count == 1 && interrupted.first?.text == "First part." && interrupted.first?.failure == ReplyStatus.stopped &&
                    messages.filter { $0.text == "New answer." }.count == 1 && messages.last?.text == "New answer.",
                    "Late output cannot change the stopped reply or replace the new answer")
    }

    static func retryEndpoint(_ config: NativeChatComparison) async throws {
        let transport = NativeScriptedFailureTransport(failures: [NativeChatClient.ClientError.http(503, "temporary")])
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport,
                              repository: try LocalChatRepository(inMemory: true), artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.chatComparison = config
        store.newConversation()
        store.sendText("hello after a hiccup")
        try await NativeSessionFixture.eventually("One transient failure recovers before any visible answer") {
            store.selected?.messages.last?.state == .complete
        }
        try require(transport.calls == 2 && store.selected?.messages.last?.text == "Answer after the pause.",
                    "Only the transport retries and only once")
    }

    static func readAndRepair(_ worker: NativeHostWorker) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let prompt = "What is 7 + 5 and when is the last frost?"
        let prefix = "7 + 5 is 12."
        let result = "The last frost is April 20."
        let read = NativeChatToolCall(id: "read", name: "look", arguments: "{}")
        let wrong = NativeChatToolCall(id: "misspelled", name: "lok", arguments: "{}")
        let malformed = NativeChatToolCall(id: "mistake", name: "look", arguments: "[]")
        let first = NativeChatStreamSnapshot(content: prefix, toolCalls: [read], finishReason: "tool_calls")
        let last = NativeChatStreamSnapshot(content: result, toolCalls: [], finishReason: "stop")
        let empty = NativeChatStreamSnapshot(content: "", toolCalls: [], finishReason: "stop")
        let partial = NativeChatStreamSnapshot(content: "The last frost", toolCalls: [], finishReason: nil)
        let mixed = NativeChatStreamSnapshot(content: prefix, toolCalls: [read, wrong], finishReason: "tool_calls")
        let attempts = NativeChatLedgerLog()
        let tool = SelfTest.chatLedgerFixture(id: "garden", name: "water", action: .networkSends, log: attempts)
        let write = NativeChatToolCall(id: "water", name: tool.name, arguments: "{}")
        let blocked = NativeChatStreamSnapshot(content: "", toolCalls: [write, wrong], finishReason: "tool_calls")
        let adapter = NativeHostChat(run: NativeHostRun(worker), conversation: "garden", turn: "water", attempt: "first",
                                     input: prompt, ledger: NativeEffectLedgerStore(database: repository.database))
        let transport = ScriptedNativeToolTransport(rounds: [[blocked], [last]])
        let safe = NativeToolLoop(transport: transport, registry: .init(definitions: [tool])).comparing(adapter)
        var activities: [NativeToolActivity] = []
        for try await update in safe.stream(messages: [.init(role: "user", content: prompt)], model: "local-model", enabledToolIDs: [tool.id]) {
            activities = update.activities
        }
        try require(activities.count == 2 && activities.allSatisfy { $0.state == .failed } && attempts.count("ran:water") == 0,
                    "A malformed group cannot admit a change")
        let mistakes = (0...NativeToolRepairs.maximumRepairs).map { index in
            [NativeChatStreamSnapshot(content: "", toolCalls: [.init(id: "wrong-\(index)", name: wrong.name, arguments: "{}")], finishReason: "tool_calls")]
        }
        let badArguments = NativeChatStreamSnapshot(content: "", toolCalls: [malformed], finishReason: "tool_calls")
        for sequence in [[[first]], [[first], [empty]], [[mixed]], [[first], [badArguments]], [[first]] + mistakes] {
            let host = NativeHostChat(run: NativeHostRun(worker), conversation: "chat", turn: "spring", attempt: "first",
                                      input: prompt, ledger: NativeEffectLedgerStore(database: repository.database))
            let rounds = sequence + [[partial, last]]
            let transport = ScriptedNativeToolTransport(rounds: rounds)
            let judge = NativeCompanionPromiseCheck(assignment: prompt, judge: { messages in
                if messages.first?.content == NativeReplyMatch.claimPrompt {
                    return CompanionMatchFields.reply(messages).contains("Done.") ? #"{"claims":true}"# : #"{"claims":false}"#
                }
                return #"{"kind":"outcome"}"#
            })
            let loop = NativeToolLoop(transport: transport, registry: .init(definitions: [OrdinaryReplyWordsSelftest.look()]),
                                      promise: judge).comparing(host)
            var received: [NativeToolTurnSnapshot] = []
            for try await item in loop.stream(messages: [.init(role: "user", content: prompt)], model: "local-model", enabledToolIDs: ["fixture-look"]) {
                received.append(item)
            }
            let answer = received.last?.content ?? ""
            try require(answer.contains(prefix) && answer.contains(result) && received.last?.activities.filter { $0.state == .succeeded }.map(\.id) == [read.id] &&
                        transport.histories.count == rounds.count, "A read, correction or empty answer keeps earlier text and runs once: \(answer), \(received.last?.activities.map(\.id) ?? []), \(transport.histories.count) requests")
            if sequence.count == 1, sequence.first?.first == first {
                try require(received.contains { $0.content.hasSuffix(partial.content) }, "Read results stream before the final answer")
            }
        }
    }
}
