import Foundation
import GRDB

@MainActor
enum NativeResearchHandoffSelftest {
    typealias Chat = CompanionAskedWorkFixture
    typealias Talk = CompanionAskedWorkTransport
    typealias Delivery = NativeTaskDeliverySelftest
    typealias Calls = NativeBoundedToolFixture

    static let require = NativeTaskFixture.require
    nonisolated static let request = "@Research Compare quiet reading spaces in three public libraries. Use at most two searches. Give me a short report here with links to their websites. Don't save a file."
    nonisolated static let question = "What color is the fictional moon?"
    nonisolated static let answer = "The fictional moon is blue."
    nonisolated static let objective = "Find quiet reading rooms at three public libraries and cite the libraries' own websites."
    nonisolated static let duplicate = "Here is my own report about reading spaces."

    nonisolated static func research() -> NativeChatToolCall {
        Talk.call(NativeTaskTools.toolName, ["worker_type": .string("research"), "objective": .string(objective),
            "deliverables": .array([.string("A brief comparison with links")]), NativeTaskTools.placeKey: .string(NativeTaskTools.inReply)])
    }

    nonisolated static func missingPlace() -> NativeChatToolCall {
        Talk.call(NativeTaskTools.toolName, ["worker_type": .string("research"), "objective": .string(objective)])
    }

    static func searchTool(_ searches: NativeBoundedToolLedger) -> NativeToolDefinition {
        var search = Calls.definition(searches)
        search.effect = .read
        return search
    }

    static func run() async throws {
        try await fragmentedSearches()
        try await initialSearches()
        try await oneReport()
        try await batchedAndRepaired()
        try await interruptedDraft()
        try await rejectedDraft()
        try await separateQuestion()
        try await missingStart()
        try await decision()
        try await stopped()
        try receipts()
    }

    static func fragmentedSearches() async throws {
        let search = searchTool(NativeBoundedToolLedger())
        let work = NativeToolDefinition(id: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start", description: "Start research",
            parameters: .object([:]), confirmation: .none, isAvailable: { true }, execute: { _ in throw NativeToolError.unavailable })
        let request = NativeTrustedRequest.typed(NativeTypedWords(typed: Self.request), messageID: UUID(), conversationID: "research")
        let said = Self.request
        for newline in [false, true] {
            for accepted in [true, false] {
                var deltas = NativeChatDeltaAccumulator()
                var frames: [NativeChatStreamSnapshot] = []
                if newline {
                    frames.append(try deltas.consume(#"{"choices":[{"delta":{"content":"\n"}}]}"#))
                }
                frames.append(try deltas.consume(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"web_","arguments":""}}]}}]}"#))
                let end = try deltas.consume(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"search","arguments":"{\"query\":\"first\"}"}},{"index":1,"id":"b","function":{"name":"web_search","arguments":"{\"query\":\"second\"}"}}]},"finish_reason":"tool_calls"}]}"#)
                frames.append(end)
                let check = NativeCompanionPromiseCheck(assignment: said, judge: { _ in
                    accepted ? NativeEffectProposal.canonicalArguments(.object(["research": .string(said)])) : "unreadable"
                })
                let stream = AsyncThrowingStream<NativeChatStreamSnapshot, Error> { continuation in
                    for frame in frames { continuation.yield(frame) }
                    continuation.finish()
                }
                var proposals = [[NativeChatToolCall]]()
                for try await frame in NativeResearchSelection.selecting(stream, request: request, offered: [search, work], promise: check) {
                    if !frame.toolCalls.isEmpty { proposals.append(frame.toolCalls) }
                }
                try require(proposals.count == 1 && (accepted ? proposals.first?.map(\.name) == [work.name] : proposals.first == end.toolCalls),
                            "Only a complete proposal is considered, even with leading whitespace or a split tool name")
            }
        }
    }

    static func initialSearches() async throws {
        let original = "Start the research now while I keep chatting. Write a short report in under 450 words comparing Hubble and Webb for looking at dusty star-forming regions. Give their primary mirror diameters, the wavelengths each observes and one reason the difference matters. Link an actual NASA source and an actual ESA source. State one limit of the comparison. Do not create a file."
        let paraphrase = "While I keep chatting, investigate the two telescope designs using both agencies’ publications. Bring a brief comparison with links back here."
        let quick = "Use web search and answer in under 120 words. Compare the primary mirror diameters of the Hubble and James Webb space telescopes in meters. Give the difference and link the NASA page or pages you used. Answer directly here without starting separate work."
        let mixed = "Look up the library hours here. Separately, investigate the telescopes and return a cited comparison."
        let page = "Open https://science.nasa.gov/mission/webb/ and tell me when Webb launched. Give the date and link the source. If you cannot read it, say so."
        for (typed, decision, count) in [
            (original, original, 2),
            (paraphrase, paraphrase, 1),
            (quick, "", 2),
            (page, page, 1),
            (mixed, "investigate the telescopes and return a cited comparison.", 1)
        ] {
            let client = NativeWebFixtureClient()
            let address = "https://science.nasa.gov/mission/webb/"
            client.page(address, .init(body: "<p>Webb launched on December 25, 2021.</p>"))
            client.respond(json: #"{"results":[{"title":"Test page","url":"https://example.org/facts","content":"Published facts"}]}"#)
            let web = NativeWebTools.definitions(searchBase: { URL(string: "https://search.example") },
                                                 searchClient: client.search, fetchClient: client.fetch)
            let image = NativeToolDefinition(id: NativeImageTools.toolID, name: NativeImageTools.toolName, title: "Image", description: "Make an image",
                parameters: .object(["type": .string("object"), "properties": .object([:])]), confirmation: .none,
                isAvailable: { true }, execute: { _ in throw NativeToolError.unavailable })
            let expected = typed == original || typed == paraphrase
            let enabled = Set([NativeImageTools.toolID, NativeWebTools.fetchToolID, NativeWebTools.researchToolID, NativeWebTools.searchToolID])
            let harness = try Chat.harness(enabled: enabled, extra: web + [image]) { _, messages, tools in
                if tools.isEmpty {
                    return Talk.say(messages.first?.content == NativeResearchHandoff.scopePrompt ? #"{"covered":true}"# : NativeEffectProposal.canonicalArguments(.object(["research": .string(decision)])))
                }
                if messages.contains(where: { $0.role == "tool" }) {
                    if typed == mixed && messages.filter({ $0.role == "tool" }).count == 1 {
                        return Talk.hand([Talk.call(NativeTaskTools.toolName, ["worker_type": .string("research"),
                            "objective": .string("Investigate the telescopes and return a cited comparison."),
                            NativeTaskTools.placeKey: .string(NativeTaskTools.inReply)])])
                    }
                    return Talk.say("Here is what I found [1].")
                }
                if typed == page { return Talk.hand([Talk.call(NativeWebTools.fetchToolName, ["url": .string(address), "max_chars": .number(5000)])]) }
                let queries = typed == mixed ? ["library hours"] : typed == quick ?
                    ["site:nasa.gov Hubble primary mirror diameter 2.4 meters", "site:nasa.gov James Webb primary mirror diameter 6.5 meters"] :
                    ["Hubble vs Webb compare wavelengths infrared dusty star formation site:nasa.gov", "Webb primary mirror 6.5 m infrared wavelength coverage site:esa.int"]
                return Talk.hand(queries.prefix(count).map {
                    Talk.call(NativeWebTools.searchToolName, ["query": .string($0), "max_results": .number(5)])
                })
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
            let saved = try await Chat.send(harness, typed, conversationID: id, typed: true)
            let starts = try Chat.references(harness)
            let actual = client.searchCount
            let first = harness.transport.records.first { !$0.tools.isEmpty }
            try require(Set([NativeImageTools.toolName, NativeWebTools.fetchToolName, NativeTaskTools.toolName, NativeWebTools.searchToolName]).isSubset(of: Set(first?.tools.map(\.name) ?? [])),
                        "Search, page, image and research must all be available together")
            try require(actual == (expected || typed == page ? 0 : count) && starts.count == (expected || typed == mixed ? 1 : 0),
                        "Choose research before searching while preserving independent lookups. \(actual) searches, \(starts.count) starts for \(typed)")
            if typed == page {
                try require(client.pageCount == 1 && saved.toolActivities.map(\.state) == [.succeeded] && saved.toolActivities.first?.name == NativeWebTools.fetchToolName,
                            "A known page stays in chat")
            }
            if expected {
                try require(starts.first?.request.objective == typed && starts.first?.origin.conversationID == id &&
                            saved.toolActivities.map(\.name) == [NativeTaskTools.toolName] && saved.text == NativeResearchHandoff.acknowledgement,
                            "A single research start carries the entire request and only the accepted start is shown")
            }
        }
    }

    static func oneReport() async throws {
        let searches = NativeBoundedToolLedger()
        let harness = try Chat.harness(enabled: [NativeWebTools.researchToolID, NativeWebTools.searchToolID],
                                       extra: [searchTool(searches)]) { _, messages, tools in
            if tools.isEmpty && messages.first?.content == NativeResearchHandoff.scopePrompt { return Talk.say(#"{"covered":true}"#) }
            switch messages.filter({ $0.role == "tool" }).count {
            case 0: return Talk.hand([research()])
            case 1: return Talk.hand([Calls.call("one", query: "library study rooms"), Calls.call("two", query: "library quiet spaces")])
            default: return Talk.say(duplicate)
            }
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
        let saved = try await Chat.send(harness, request, conversationID: id, typed: true)
        let starts = try Chat.references(harness)
        let count = await searches.started
        let shown = harness.store.selected?.messages.first { $0.id == saved.id }
        try require(count == 0 && saved.toolActivities.map(\.name) == [NativeTaskTools.toolName] &&
                    !harness.transport.records.contains { Talk.answered($0.messages) },
                    "Chat must end without doing any of the research. Got \(count) searches and \(saved.text)")
        try require(starts.count == 1 && harness.posts.count == 1 && starts.first?.origin.conversationID == id &&
                    starts.first?.request.objective == objective, "One research request starts in the right conversation")
        try require(shown?.text == saved.text && saved.text == "I’ve started the research." &&
                    saved.sources.isEmpty && Chat.results(saved).first?.contains("\"started\":true") == true,
                    "Only the confirmed start is shown and saved: \(saved.text)")
        let checked = harness.transport.records.filter { $0.tools.isEmpty && $0.user.contains(objective) }
        try require(checked.count == 1 && checked[0].user.contains(request), "The check compares the original request with what was started")
        guard let reference = starts.first, let remote = reference.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("The research is saved")
        }
        let work = Delivery.Work(reference: reference, remote: remote)
        if let update = try Delivery.save(harness.repository, work, Delivery.snapshot(reference, remote: remote, state: "running")) {
            harness.store.applyNativeTaskUpdates([update])
        }
        try require(Delivery.card(try Delivery.replyMessage(harness.repository, work))?.canCancel == true,
                    "The running research keeps Stop on its original reply")
        if let update = try Delivery.save(harness.repository, work, Delivery.research(work)) {
            harness.store.applyNativeTaskUpdates([update, update])
        }
        let delivered = try Delivery.delivered(harness.repository, id)
        try require(delivered.count == 1 && delivered[0].text.contains("Bates Hall") &&
                    harness.store.selected?.messages.filter { $0.delivery != nil }.map(\.id) == delivered.map(\.id),
                    "One linked report arrives")
        let directory = try Delivery.libraryScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("chat.sqlite")
        try harness.repository.database.backup(to: LocalChatRepository(url: url).database)
        let reopened = try LocalChatRepository(url: url)
        let again = try reopened.deliverTaskMessages(id: reference.id)
        let replies = try reopened.messages(conversationID: id).filter { $0.role == .assistant }
        try require(again.isEmpty && replies.map(\.text) == [saved.text, delivered[0].text],
                    "Reopening keeps one acknowledgement and one result")
    }

    static func batchedAndRepaired() async throws {
        for index in 0...3 {
            let repair = index == 3
            let searches = NativeBoundedToolLedger()
            let harness = try Chat.harness(enabled: [NativeWebTools.researchToolID, NativeWebTools.searchToolID],
                                           extra: [searchTool(searches)]) { _, messages, tools in
                if tools.isEmpty { return Talk.say("unreadable") }
                let count = messages.filter { $0.role == "tool" }.count
                if repair && count == 0 { return Calls.round([missingPlace()], content: "I’ve started the research.") }
                let pending = [Calls.call("one", query: "library study rooms"), Calls.call("two", query: "library quiet spaces")]
                if count == (repair ? 1 : 0) {
                    var batch = repair ? [] : pending
                    batch.insert(research(), at: index == 1 ? 1 : 0)
                    if index == 2 { batch.insert(research(), at: 1) }
                    return Talk.hand(batch)
                }
                return count == 2 ? Talk.hand(pending) : Talk.say(duplicate)
            }
            if repair {
                harness.transport.failAfterStreaming { $0.first?.content == NativeResearchHandoff.scopePrompt ||
                    $0.first?.content == NativeResearchHandoff.separatePrompt }
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
            let reply = try await Chat.send(harness, request, conversationID: id, typed: true)
            let count = await searches.started
            try require(count == 0 && reply.toolActivities.map(\.state) == (repair ? [.failed, .succeeded] : [.succeeded]) &&
                        reply.text == "I’ve started the research." && harness.posts.count == 1 &&
                        (try Chat.references(harness)).count == 1, "Only confirmed research runs, even after a repair or with extra calls: \(reply.text)")
        }
    }

    static func interruptedDraft() async throws {
        let fact = "The telescope launched in 2021."
        let story = "I started school in 2018."
        for (asked, draft, expected) in [(request, "I’ve started the research.", ""),
                                        (request, "Your new assignment is running.", ""),
                                        ("Write a first-person memoir.", story, story),
                                        ("When was the telescope launched?", fact, fact),
                                        ("What did the researchers say?", fact, fact),
                                        (request, fact + " I’ve started the research.", fact)] {
            let harness = try Chat.harness { _, _, _ in nil }
            defer { harness.store.conversationTurnLoop?.cancel() }
            harness.transport.streamBeforeHold(draft)
            let id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
            try require(harness.store.sendText(asked, conversationID: id, fromComposer: true), "The question sends")
            try await NativeSessionFixture.eventually("The first words arrived") {
                harness.transport.holding && harness.store.turnExecutions.values.first?.written != nil
            }
            guard let reply = harness.store.selected?.messages.last else { throw NativeTaskFixture.Failure.assertion("The reply exists") }
            try require(reply.text == expected, "Keep the answer while a start is unconfirmed: \(reply.text)")
            harness.store.stopAnswer(reply.id, by: .person)
            try await NativeSessionFixture.eventually("Stop finishes") { harness.store.turnExecutions.isEmpty }
            let saved = try harness.repository.messages(conversationID: id).last
            try require(try Chat.references(harness).isEmpty && saved?.state == .interrupted && saved?.text == expected,
                        "Stop keeps the answer without claiming a start: \(saved?.text ?? "")")
        }
    }

    static func rejectedDraft() async throws {
        let harness = try Chat.harness { _, messages, _ in
            if messages.first?.content == NativeReplyMatch.claimPrompt {
                return Talk.say(messages.last?.content.contains("I’ve started") == true ? #"{"claims":true}"# : #"{"claims":false}"#)
            }
            if messages.first?.content == NativeReplyMatch.sentencesPrompt { return Talk.say(#"{"unsupported":[0],"supported":[1]}"#) }
            if messages.contains(where: { $0.role == "tool" }) { return Talk.say("The research didn’t start.") }
            return Calls.round([missingPlace()], content: "I’ve started the research.")
        }
        harness.transport.scriptJudge()
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
        let reply = try await Chat.send(harness, request, conversationID: id, typed: true)
        try require(try Chat.references(harness).isEmpty && reply.toolActivities.first?.state == .failed &&
                    !reply.text.contains("I’ve started") && harness.store.selected?.messages.last?.text == reply.text,
                    "A rejected proposal cannot leave its introduction in the answer: \(reply.text)")
    }

    static func separateQuestion() async throws {
        for verdict in [#"{"covered":false}"#, #"{"covered":"true"}"#, "unknown", "unreadable", "related", nil] {
            let mixed = verdict != nil
            let related = verdict == "related"
            let batch = verdict == "unknown" || related
            let searches = NativeBoundedToolLedger()
            let harness = try Chat.harness(enabled: [NativeWebTools.researchToolID, NativeWebTools.searchToolID],
                                           extra: [searchTool(searches)]) { _, messages, tools in
                if tools.isEmpty && messages.first?.content == NativeResearchHandoff.scopePrompt { return Talk.say(verdict ?? "") }
                if tools.isEmpty && messages.first?.content == NativeResearchHandoff.separatePrompt {
                    return Talk.say(verdict == #"{"covered":"true"}"# ? #"{"separate":"What color is the fictional moon?"}"# : "unreadable")
                }
                let count = messages.filter { $0.role == "tool" }.count
                let lookup = Calls.call("separate", query: related ? "public library opening hours" : "fictional moon color")
                if mixed && count == 0 { return Talk.hand(batch ? [research(), lookup] : [research()]) }
                if count == (mixed ? 1 : 0) { return Talk.hand([lookup]) }
                return Talk.say(related ? "The libraries open at ten." : answer)
            }
            defer { harness.store.conversationTurnLoop?.cancel() }
            let id = try ReplyClaimEveryChatSelftest.chat(harness, .project)
            let lookup = batch ? " Look this up now. " : " Also search the web now. "
            let extra = related ? " Separately, look up the opening hours of those libraries now." : lookup + question
            let text = mixed ? request + extra : question
            let reply = try await Chat.send(harness, text, conversationID: id, typed: true)
            let checks = harness.transport.records.filter { $0.messages.first?.content == NativeResearchHandoff.scopePrompt }
            try require(checks.count == (mixed ? 1 : 0), "A quick lookup needs no scope check")
            let searchesMade = await searches.started
            try require(searchesMade == 1 && reply.text.contains(related ? "open at ten" : answer) && (try Chat.references(harness)).count == (mixed ? 1 : 0),
                        "A separate lookup still works with or without a handoff: \(reply.text)")
        }
    }

    static func missingStart() async throws {
        let harness = try Chat.harness(search: false) { _, messages, _ in
            if messages.first?.content == NativeReplyMatch.claimPrompt { return Talk.say(#"{"claims":true}"#) }
            if messages.contains(where: { $0.role == "tool" }) { return Talk.say("I’ve started the research.") }
            return Talk.hand([research()])
        }
        harness.transport.scriptJudge()
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
        let reply = try await Chat.send(harness, request, conversationID: id, typed: true)
        try require(try Chat.references(harness).isEmpty && reply.toolActivities.first?.state == .failed &&
                    !reply.text.contains("I’ve started"), "A failed start cannot be reported as a success: \(reply.text)")
    }

    static func decision() async throws {
        let harness = try Chat.harness { _, messages, _ in
            if messages.first?.content == NativeReplyMatch.claimPrompt { return Talk.say(#"{"claims":true}"#) }
            if messages.contains(where: { $0.role == "tool" }) { return Talk.say("I’ve started the research.") }
            return Calls.round([research()], content: "I’ve started the research.")
        }
        harness.transport.scriptJudge()
        harness.store.nativeTurnToolTransform = { tool in
            var copy = tool
            if tool.id == NativeTaskTools.toolID { copy.confirmationFor = { _ in true } }
            return copy
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
        try require(harness.store.sendText(request, conversationID: id, fromComposer: true), "The request sends")
        try await NativeSessionFixture.eventually("The permission card appears") { !harness.store.turnConfirmations.isEmpty }
        guard let (reply, card) = harness.store.turnConfirmations.first else {
            throw NativeTaskFixture.Failure.assertion("The permission is pending")
        }
        try require(try Chat.references(harness).isEmpty && harness.store.selected?.messages.last?.text == "",
                    "A pending permission cannot claim the research started")
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: card.id)
        try await NativeSessionFixture.eventually("The declined turn completes") { harness.store.turnExecutions.isEmpty }
        let saved = try harness.repository.messages(conversationID: id).last
        try require(try Chat.references(harness).isEmpty && saved?.toolActivities.first?.state == .failed &&
                    saved?.text.contains("I’ve started") == false && harness.store.selected?.messages.last?.text == saved?.text,
                    "A decline cannot be reported as a start: \(saved?.text ?? "")")
    }

    static func stopped() async throws {
        let harness = try Chat.harness { _, messages, _ in
            if messages.first?.content == NativeResearchHandoff.scopePrompt { return nil }
            return Talk.hand([research()])
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try ReplyClaimEveryChatSelftest.chat(harness, .ordinary)
        try require(harness.store.sendText(request, conversationID: id, fromComposer: true), "The request sends")
        try await NativeSessionFixture.eventually("The scope check waits") { harness.transport.holding }
        guard let started = try Chat.references(harness).first else { throw NativeTaskFixture.Failure.assertion("The research start was recorded") }
        harness.store.stopAnswer(started.origin.assistantMessageID, by: .person)
        try await NativeSessionFixture.eventually("Stop reaches the research") {
            ((try? harness.repository.taskReference(id: started.id)) ?? nil)?.cancelRequested == true
        }
        let stopped = try harness.repository.messages(conversationID: id).last
        try require(stopped?.state == .interrupted && stopped?.text.contains("I’ve started") == false,
                    "Stopping during the check cannot produce a late acknowledgement")
    }

    static func receipts() throws {
        try require(!NativeResearchHandoff.accountedFor(request + " Remind me to return my book at noon.", by: objective) &&
                    !NativeResearchHandoff.accountedFor(request + " Remind me to visit the public libraries at noon.", by: objective) &&
                    !NativeResearchHandoff.accountedFor("@Research Compare public libraries and remind me to call a friend at noon.", by: objective) &&
                    !NativeResearchHandoff.accountedFor(request + " " + question, by: objective) &&
                    NativeResearchHandoff.accountedFor(request, by: objective), "Only requests covered by the research can end here")
        let call = research()
        let result = try NativeToolLoop.serializedResult(.object(["started": .bool(true), "message": .string(NativeTaskTools.acknowledged)]))
        var item = NativeToolActivity(id: call.id, toolID: NativeTaskTools.toolID, name: call.name, title: NativeTaskTools.title,
                                      round: 1, request: call.arguments, result: result, state: .succeeded, confirmationRequired: false)
        try require(NativeResearchHandoff.confirmed(item), "The app's own receipt confirms the start")
        for state in [NativeToolActivityState.pending, .failed, .canceled] {
            item.state = state
            try require(!NativeResearchHandoff.confirmed(item), "Only a successful call can confirm the start")
        }
        item.state = .succeeded
        item.unconfirmed = true
        try require(!NativeResearchHandoff.confirmed(item), "An uncertain start stays uncertain")
        item.unconfirmed = nil
        for field in [NativeJSONValue.bool(false), .null, .number(1), .string("true")] {
            item.result = try NativeToolLoop.serializedResult(.object(["started": field, "message": .string(NativeTaskTools.acknowledged)]))
            try require(!NativeResearchHandoff.confirmed(item), "Saved text alone cannot confirm a start")
        }
    }
}
