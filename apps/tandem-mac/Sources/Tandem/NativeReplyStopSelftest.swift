import Darwin
import Foundation
import GRDB

@MainActor
enum NativeReplyStopSelftest {
    typealias Rig = NativeWorkStopSelftest.Rig
    static let require = NativeTaskFixture.require

    @discardableResult
    static func turn(_ rig: Rig, _ index: Int = 0) throws -> NativeConversationTurn {
        let origin = rig.origins[index]
        var turn = NativeConversationTurn(id: UUID(), conversationID: origin.conversationID,
            userMessageID: origin.userMessageID, assistantMessageID: origin.assistantMessageID, mode: .chat,
            profile: "fixture", enabledToolIDs: [], persona: "", userScope: "", instructions: "",
            grounding: [], memorySettings: .fresh, createdAt: Date(), history: [])
        turn.state = .running
        turn.attempt = UUID()
        turn.ownerPID = getpid()
        turn.ownerBirth = NativeConversationTurn.processBirth(getpid())
        try rig.repository.database.write { db in try LocalChatRepository.writeTurn(turn, db: db) }
        return turn
    }

    static func saved(_ rig: Rig, _ turn: NativeConversationTurn) throws -> NativeConversationTurn? {
        try rig.repository.database.read { db in try LocalChatRepository.readTurn(turn.id, db: db) }
    }

    static func press(_ rig: Rig, _ index: Int = 0, by ender: ReplyEnder = .person) {
        rig.store.stopAnswer(rig.origins[index].assistantMessageID, by: ender)
    }

    static func run() async throws {
        try words()
        try await researchAfterStop()
        try await shortReport(carryOn: false)
        try await shortReport(carryOn: true)
        try await shortReport(carryOn: false, guideFirst: true)
        try await shortReport(carryOn: true, guideFirst: true)
        try await stopsItsWork()
        try await staysStoppingUntilConfirmed()
        try await onItsOwnKeepsGoing()
        try await toolRecordsOnItsOwn()
        try await documentQuestionOnItsOwn()
        try await checkedRequestKeepsGoing()
        try await otherWorkQuoteDoesNotCount()
        try await quietCheck()
        try await permissionChecksQuiet()
        try await checkOverlapsStart()
        try await earlierWorkUntouched()
        try await lateStartRefused()
        try await appInterruptStopsNothing()
        try await quitBeforeConfirmation()
        try await retryStartsNothingNew()
        print("NATIVE REPLY STOP SELFTEST OK")
    }

    static func words() throws {
        func hasCandidate(_ answer: String, said: String) -> Bool {
            NativeOnItsOwn.candidate(answer, said: said) != nil
        }
        let said = "Start the report.  Let it carry on by itself while I keep talking."
        try require(hasCandidate("{\"on_its_own\": true, \"work\": \"Start the report\", \"words\": \"let it carry on by itself\"}", said: said)
                    && hasCandidate("Sure.\n{\"on_its_own\":true,\"work\": \"Start the report\", \"words\":\"Let it  carry on by itself while I keep talking.\"}\n", said: said),
                    "a yes counts when its quote is his own words, whatever the case and spacing")
        try require(!hasCandidate("{\"on_its_own\": true}", said: said) && !hasCandidate("{\"on_its_own\": true, \"work\": \"Start the report\", \"words\": \"\"}", said: said)
                    && !hasCandidate("{\"on_its_own\": true, \"work\": \"Start the report\", \"words\": \"send me a copy later\"}", said: said),
                    "a yes with no quote, an empty quote or words he didn't type is no")
        try require(!hasCandidate("{\"on_its_own\": true, \"work\": \"Start the report\", \"words\": \"a\"}", said: "Start the report. A.")
                    && !hasCandidate("{\"on_its_own\": true, \"work\": \"Start the report\", \"words\": \"art the rep\"}", said: "Start the report.")
                    && !hasCandidate("{\"on_its_own\": true, \"work\": \"Start the report\", \"words\": \"carry\"}", said: "Start the report. Let it carry on.")
                    && !hasCandidate("{\"on_its_own\": true, \"work\": \"Start the report\", \"words\": \"...\"}", said: "Start the report. Let it carry on..."),
                    "a single word, part of a word or bare punctuation isn't his request")
        try require(!hasCandidate("{\"on_its_own\": false, \"words\": \"let it carry on by itself\"}", said: said) && !hasCandidate("yes", said: said)
                    && !hasCandidate("{\"on_its_own\": \"true\", \"work\": \"Start the report\", \"words\": \"let it carry on by itself\"}", said: said) && !hasCandidate("", said: said),
                    "only a plain yes from the check counts as on its own")
        try require(CompanionCurrentWork.stopping(title: " Winter reading plan ") == "Stopping Winter reading plan"
                    && CompanionCurrentWork.stopping(title: "") == "Stopping", "the companion's line says the work is stopping")
    }

    static func researchAfterStop(writing: NativeWritingComparison = .standard) async throws {
        let launch = NativeTurnAuthorityFixture.researchTitle + " now"
        let request = "\(launch). Write a short report on how the Hubble and Webb telescopes see distant stars. Include two NASA sources. Do not create files or contact anyone."
        let notes = " Use these notes only to choose a topic. The following details are general context only. "
            + String(repeating: "A star may be easier to find using infrared light. Dust may obscure it. ", count: 18)
        let permission = " If I stop this reply, keep the research running independently."
        let start = #"{"on_its_own":true,"work":"Write a short report","words":"\#(launch)"}"#
        let keep = #"{"on_its_own":true,"work":"Write a short report","words":"If I stop this reply, keep the research running independently"}"#
        try await shortReport(carryOn: false, message: request, decision: start, writing: writing)
        try await shortReport(carryOn: false, message: request + notes, decision: start, writing: writing)
        try await shortReport(carryOn: true, message: request + permission, decision: keep, writing: writing)
    }

    static func shortReport(carryOn: Bool, guideFirst: Bool = false, message: String? = nil, decision: String? = nil,
                            writing: NativeWritingComparison = .standard) async throws {
        typealias Chat = CompanionAskedWorkTransport
        let request = message ?? ("Please start a short research report comparing coir and peat for starting pepper seeds."
            + (carryOn ? " Please let it carry on by itself while I keep talking." : "")
            + (guideFirst ? " Once you have started the report, also write 1,000 words here in chat about how to prepare a seed tray." : ""))
        let subject = message == nil ? "Compare coir and peat for starting pepper seeds" : "How Hubble and Webb see distant stars"
        let answer = "A seed tray is a shallow container for starting seeds."
        let attempts = CompanionTalkBox(0)
        let transport = Chat { user, messages, tools in
            if messages.first?.content == NativeCompanionClaim.keptPrompt {
                return Chat.say(#"{"denies":false,"beyond":"promise"}"#)
            }
            if NativeRequestAuthorizer.asksClaim(messages) { return Chat.say(NativeRequestAuthorizer.plainClaim(messages)) }
            if Chat.answered(messages) || messages.first?.content == NativeResearchHandoff.scopePrompt { return nil }
            guard user == request, tools.contains(where: { $0.name == NativeTaskTools.toolName }) else { return Chat.say(answer) }
            attempts.value += 1
            if guideFirst && attempts.value == 1 {
                return Chat.say("I'll start the report.\n\n:::tandem-artifact title=\"Seed trays\" type=\"markdown\"\nFill the tray.\n:::\n\nThe report is on its way.")
            }
            return Chat.hand([Chat.call(NativeTaskTools.toolName, [
                "worker_type": .string("research"), "objective": .string(subject),
                "title": .string(subject), NativeTaskTools.placeKey: .string(NativeTaskTools.inReply)
            ])])
        }
        transport.scriptJudge()
        let rig = try Rig(origins: 0, transport: transport, research: true, writing: writing)
        let store = rig.store
        store.requestAuthorization = { messages in
            if NativeRequestAuthorizer.asksRestrictions(messages) { return NativeRequestAuthorizer.noRestrictions }
            if messages.first?.content == NativeOnItsOwn.verificationPrompt {
                let expected = message == nil ? "let it carry on by itself while I keep talking" : "If I stop this reply, keep the research running independently"
                return messages.last?.content == NativeOnItsOwn.fragment + "\"\(expected)\"" ? #"{"continue":true}"# : #"{"continue":false}"#
            }
            if NativeOnItsOwn.asks(messages) {
                if let decision { return decision }
                return carryOn ? #"{"on_its_own":true,"work":"start a short research report","words":"let it carry on by itself while I keep talking"}"# : #"{"on_its_own":false}"#
            }
            return #"{"decision":"authorized"}"#
        }
        try await rig.start()
        defer { store.conversationTurnLoop?.cancel() }
        do {
            store.newConversation()
            try require(store.sendText("What is a seed tray? One sentence please.", fromComposer: true), "The opening question sends")
            let ready = try await rig.harness.wait(seconds: 10) {
                store.turnExecutions.isEmpty && store.selected?.messages.last?.state == .complete && store.selected?.messages.last?.text == answer
            }
            try require(ready && store.sendText(request, fromComposer: true), "The short report request follows the seed tray answer")
            try await stopShortReport(rig, transport: transport, carryOn: carryOn)
            try require(attempts.value == (guideFirst ? 2 : 1), "The request runs once with a correction only for the missing report")
            if guideFirst {
                let saved = try rig.repository.messages(conversationID: store.selectedID ?? "").first { $0.interruptionNote == ReplyStatus.stopped }
                let shown = store.selected?.messages.first { $0.id == saved?.id }
                try require(saved?.text == "Fill the tray." && shown?.text == saved?.text && saved?.artifacts.isEmpty == true,
                            "Stop preserves the requested inline guide in the transcript and saved reply: \(saved?.text ?? "missing")")
            }
        } catch {
            await rig.stop()
            throw error
        }
        await rig.stop()
    }

    static func stopShortReport(_ rig: Rig, transport: CompanionAskedWorkTransport, carryOn: Bool) async throws {
        typealias Delivery = NativeTaskDeliverySelftest
        let store = rig.store
        guard let id = store.selectedID else { throw NativeTaskFixture.Failure.assertion("The chat stays selected") }
        let started = try await rig.harness.wait(seconds: 15) {
            guard transport.holding, let reference = try rig.repository.taskReferences(conversationID: id).first else { return false }
            return try rig.engineState(reference) == "running" && Delivery.card(Delivery.shownReply(store, reference.origin))?.status == .working
        }
        let starts = try rig.repository.taskReferences(conversationID: id)
        guard started, starts.count == 1, let reference = starts.first,
              let reply = store.selected.flatMap({ store.stoppableAnswer(in: $0.id) }), reply == reference.origin.assistantMessageID,
              let turn = try rig.repository.conversationTurns().first(where: { $0.assistantMessageID == reply && $0.state == .running }) else {
            throw NativeTaskFixture.Failure.assertion("Stop answer targets the reply that started the short report. Starts \(starts.count), held \(transport.holding), states \(try rig.engineStates())")
        }
        func card() -> NativeTaskCardPresentation? { Delivery.card(Delivery.shownReply(store, reference.origin)) }
        try require(store.turnExecutions[turn.id] != nil && Delivery.shownReply(store, reference.origin)?.state == .streaming,
                    "The reply is still being written when Stop answer is pressed")
        try require(card()?.statusTitle == "Researching" && (reference.origin.onItsOwn == true) == carryOn,
                    "The running report records whether it can carry on")
        rig.gate[NativeWorkStopSelftest.down] = !carryOn
        store.stopAnswer(reply, by: .person)
        let stopped = try saved(rig, turn)
        try require(stopped?.state == .stopped && stopped?.stoppedByPerson == true && store.stoppableAnswer(in: id) == nil && store.turnExecutions[turn.id] == nil
                    && (try rig.saved(reference))?.cancelRequested == !carryOn,
                    "Stopping the reply records a stop for the report only without permission to carry on")
        guard let shown = Delivery.shownReply(store, reference.origin), shown.interruptionNote == ReplyStatus.stopped, ReplyStatus.offersRetry(shown) else {
            throw NativeTaskFixture.Failure.assertion("The reply shows that it stopped and offers Retry")
        }
        if carryOn {
            try require(card()?.status == .working, "The independent report keeps running")
            rig.gate[NativeWorkStopSelftest.release] = true
        } else {
            let stopping = try await rig.harness.wait(seconds: 5) { card()?.statusTitle == "Stopping research" }
            try require(stopping && (try rig.engineState(reference)) == "running", "The card waits for confirmation before saying the research stopped")
            rig.gate[NativeWorkStopSelftest.down] = false
        }
        let ended = try await rig.harness.wait(seconds: 20) {
            if carryOn {
                return try rig.engineState(reference) == "completed" && store.selected?.messages.last?.contentType == .deliveredResult
            }
            return try rig.engineState(reference) == "canceled" && card()?.statusTitle == "Research stopped"
        }
        let results = try rig.repository.messages(conversationID: id).filter { $0.contentType == .deliveredResult }
        let visible = store.selected?.messages.filter { $0.contentType == .deliveredResult } ?? []
        let cancellations = try rig.eventKinds(reference).filter { $0 == "canceled" }
        try require(ended && cancellations.count == (carryOn ? 0 : 1) && results.count == (carryOn ? 1 : 0) && visible.map(\.id) == results.map(\.id),
                    "The report ends once as requested. Carry on \(carryOn), cancellations \(cancellations.count), results \(results.count)")
        if carryOn {
            try require(results.first?.delivery?.finished == true && results.first?.text.contains("](https://fictional.test/") == true,
                        "The independent report arrives with a source link")
        }
    }

    static func stopsItsWork() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        let turn = try turn(rig)
        press(rig)
        try require(try rig.saved(reference)?.cancelRequested == true && (try saved(rig, turn))?.state == .stopped
                    && (try saved(rig, turn))?.stoppedByPerson == true,
                    "Stopping the reply asks its work to stop in the same write")
        let ended = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" && rig.card()?.status == .stopped }
        let results = try rig.repository.messages(conversationID: rig.conversationID).filter { $0.contentType == .deliveredResult }
        try require(ended && results.isEmpty, "The work ends stopped and no document arrives: \(String(describing: rig.card()?.status))")
        try RuntimeBehaviorSelftest.stopped(independent: false, canceledByReply: rig.saved(reference)?.cancelRequested == true,
                                           stillRunning: rig.engineState(reference) == "running", canceled: ended, deliveries: results.count)
        print("  attached document OK (reply Stop canceled the work without delivery)")
        await rig.stop()
    }

    static func staysStoppingUntilConfirmed() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        try turn(rig)
        rig.gate[NativeWorkStopSelftest.down] = true
        press(rig)
        let stopping = try await rig.harness.wait(seconds: 5) { rig.card()?.status == .stopping }
        try await Task.sleep(for: .milliseconds(500))
        try require(stopping && rig.card()?.status == .stopping && (try rig.engineState(reference)) == "running",
                    "Until the stop is confirmed the card reads stopping, never stopped: \(String(describing: rig.card()?.status))")
        rig.gate[NativeWorkStopSelftest.down] = false
        let ended = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" && rig.card()?.status == .stopped }
        try require(ended, "Once confirmed it reads stopped")
        await rig.stop()
    }

    static func onItsOwnKeepsGoing() async throws {
        let rig = try Rig()
        try await rig.start()
        var origin = rig.origins[0]
        origin.onItsOwn = true
        let request = try NativeResearchTaskRequest(objective: "Winter reading notes", deliverables: ["One page"], workerType: "document", title: "Winter reading plan")
        let reference = try await rig.service.submit(origin: origin, request: request, profile: rig.harness.profile)
        let started = try await rig.harness.wait(seconds: 20) { rig.card()?.status == .working }
        try require(started && (try rig.saved(reference))?.origin.onItsOwn == true, "Work asked to run on its own is saved that way")
        try turn(rig)
        press(rig)
        try await Task.sleep(for: .milliseconds(500))
        try require(try rig.saved(reference)?.cancelRequested == false && (try rig.engineState(reference)) == "running" && rig.card()?.status == .working,
                    "Stopping the reply leaves work on its own running and findable: \(String(describing: rig.card()?.status))")
        let canceledByReply = try rig.saved(reference)?.cancelRequested == true
        let running = try rig.engineState(reference) == "running"
        rig.store.cancelNativeTask(reference.id.uuidString)
        let ended = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" && rig.card()?.status == .stopped }
        try require(ended, "Its own Stop stops it")
        let results = try rig.repository.messages(conversationID: rig.conversationID).filter { $0.contentType == .deliveredResult }
        try RuntimeBehaviorSelftest.stopped(independent: true, canceledByReply: canceledByReply, stillRunning: running,
                                           canceled: ended, deliveries: results.count)
        print("  independent document OK (kept running until its own Stop, no delivery)")
        await rig.stop()
    }

    static func checkOverlapsStart() async throws {
        let rig = try Rig(origins: 1)
        try await rig.start()
        let pause = Duration.seconds(2)
        let tool = NativeTaskTools.definition(service: rig.service, origin: rig.origins[0], profile: rig.harness.profile,
                                              refusals: { try await Task.sleep(for: pause); return NativeCarriedRefusals(items: []) },
                                              onItsOwn: { _ in try? await Task.sleep(for: pause); return true }, didSave: { _ in })
        let raw = "{\"worker_type\":\"document\",\"objective\":\"Winter reading notes\",\"\(NativeTaskTools.placeKey)\":\"\(NativeTaskTools.asDocument)\"}"
        let began = ContinuousClock.now
        _ = try await tool.execute(try tool.validatedArguments(raw))
        let took = began.duration(to: .now)
        let saved = try rig.repository.taskReferences(conversationID: rig.conversationID)
        try require(saved.count == 1 && saved[0].origin.onItsOwn == true && took < pause * 2,
                    "The check runs alongside the start's other steps, so a slow check doesn't push the start past its limit: \(took)")
        await rig.stop()
    }

    static func permissionChecksQuiet() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, nativeAssistantName: "Ada", artifactPersistenceEnabled: false)
        let seen = CompanionTalkBox<[String: Bool]>([:])
        let authorizer = store.turnAuthorizer(transport: NativePermissionQuietRecorder(seen: seen), model: "local-model")
        let listed = try await authorizer.refusals("Write it up, and don't email it to anyone.")
        let ruled = try await authorizer.rulesOut("Write it up, and don't email it to anyone.", refusals: ["email it to anyone"], action: "Send a note")
        let confirmed = try await authorizer.confirms(said: "Stop looking into the libraries.", action: "Stop this one thing", earlier: nil)
        let answered = try await authorizer.answersYes(said: "Yes, save it.", question: "Save the document \"Garden plan\"")
        try require(listed.items == ["email it to anyone"] && ruled.decision == .ruledOut && confirmed && answered,
                    "Each permission check still reads its answer")
        let typed = try await authorizer.decide(try NativePermissionCheckRecordFixture.request(), NativePermissionCheckRecordFixture.action())
        try require(typed.verdict == .authorized, "The typed-word check still reads its answer")
        try require(seen.value[NativeRequestAuthorizer.restrictionPrompt] == true && seen.value[NativeRequestAuthorizer.systemPrompt] == true
                    && seen.value[NativeRequestAuthorizer.waitingPrompt] == true,
                    "The refusal list, the typed-word check and the waiting question ask the server to skip thinking: \(seen.value)")
        try require(seen.value[NativeRequestAuthorizer.refusalCheckPrompt] == false && seen.value[NativeRequestAuthorizer.confirmPrompt] == false,
                    "Whether a step is ruled out and whether a request to stop or change a rule is confirmed are still asked as before, with thinking: \(seen.value)")
    }

    static func quietCheck() async throws {
        let config = NativeChatConfig(baseURL: URL(string: "http://127.0.0.1:9/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let client = NativeChatClient(config: config)
        let prompt = NativeOnItsOwn.messages("Let it carry on by itself while I keep talking.", work: "Notes")
        func kwargs(_ transport: any NativeChatTransport) throws -> [String: Any]? {
            guard let quiet = transport as? NativeChatClient, let data = try quiet.request(messages: prompt, model: "local-model").httpBody,
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NativeTaskFixture.Failure.assertion("The check builds a JSON request")
            }
            return object["chat_template_kwargs"] as? [String: Any]
        }
        try require(try kwargs(client.withNoThinkingAsked())?["enable_thinking"] as? Bool == false,
                    "The check asks the server to skip thinking even when the profile sends no template settings")
        try require(try kwargs(client.withThinkingOff()) == nil, "Other quick checks still send nothing the profile doesn't")
        let set = NativeChatClient(config: NativeChatConfig(baseURL: config.baseURL, apiKey: nil, model: "local-model",
                                                            chatTemplateKwargs: "{\"enable_thinking\": true, \"keep\": 1}"))
        let carried = try kwargs(set.withNoThinkingAsked())
        try require(carried?["enable_thinking"] as? Bool == false && carried?["keep"] as? Int == 1,
                    "A profile's own template settings are kept, with thinking turned off")
        for (status, retried) in [(400, true), (422, true), (401, false), (429, false)] {
            let calls = CompanionTalkBox(0)
            let transport = NativeOnItsOwnRejecting(status: status, calls: calls)
            let answer = try? await NativeRequestAuthorizer.quiet(transport: transport, model: "local-model")(prompt)
            try require((answer == "plain") == retried && calls.value == (retried ? 2 : 1),
                        "A server that rejects the request (\(status)) \(retried ? "is asked once more without the setting" : "isn't asked again")")
        }
    }

    static func otherWorkQuoteDoesNotCount() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, nativeAssistantName: "Ada", artifactPersistenceEnabled: false)
        let turn = NativeConversationTurn(id: UUID(), conversationID: UUID().uuidString, userMessageID: UUID(), assistantMessageID: UUID(),
            mode: .chat, profile: "", enabledToolIDs: [], persona: "", userScope: "", instructions: "", grounding: [],
            memorySettings: store.nativeMemorySettings, createdAt: Date(), history: [])
        var live = turn
        live.state = .running
        store.conversationTurns.append(live)
        let said = "Start a short report comparing coir and peat, and keep going on the essay by itself while I talk."
        let sent = CompanionTalkBox<[String]>([])
        store.requestAuthorization = { messages in
            if messages.first?.content == NativeOnItsOwn.verificationPrompt { return #"{"continue":true}"# }
            guard NativeOnItsOwn.asks(messages) else { return "" }
            let asked = messages.last?.content ?? ""
            sent.value.append(asked)
            return asked.hasSuffix(NativeOnItsOwn.workLabel + "\nThe essay") ? "{\"on_its_own\": true, \"work\": \"essay\", \"words\": \"by itself while I talk\"}" : "{\"on_its_own\": false}"
        }
        let report = await store.decideOnItsOwn(turn, said: said, work: "Comparing coir and peat")
        let essay = await store.decideOnItsOwn(turn, said: said, work: "The essay")
        let again = await store.decideOnItsOwn(turn, said: said, work: "comparing  coir and peat")
        try require(!report && essay && !again, "Words about other work in the same message don't keep the report going: report \(report), essay \(essay)")
        try require(sent.value.count == 2 && sent.value[0].contains(NativeOnItsOwn.workLabel + "\nComparing coir and peat") && sent.value[0].contains(said),
                    "Each piece of work is asked about once, with his message and that work's brief: \(sent.value.count) checks")
    }

    static func checkedRequestKeepsGoing() async throws {
        for (index, answer) in [(0, true), (1, false)] {
            let rig = try Rig(origins: 2)
            try await rig.start()
            let asked = CompanionTalkBox(0)
            rig.store.requestAuthorization = { messages in
                asked.value += 1
                if messages.first?.content == NativeOnItsOwn.verificationPrompt { return #"{"continue":true}"# }
                guard NativeOnItsOwn.asks(messages) else { return "" }
                return answer ? "{\"on_its_own\": true, \"work\": \"winter reading notes\", \"words\": \"let it carry on by itself while I keep talking\"}" : "{\"on_its_own\": false}"
            }
            let reply = try turn(rig, index)
            let said = answer ? "Start my winter reading notes and let it carry on by itself while I keep talking." : "Start my winter reading notes."
            let tool = NativeTaskTools.definition(service: rig.service, origin: rig.origins[index], profile: rig.harness.profile,
                                                  onItsOwn: rig.store.onItsOwnChecks(reply, said: said), didSave: { _ in })
            let raw = "{\"worker_type\":\"document\",\"objective\":\"Winter reading notes\",\"\(NativeTaskTools.placeKey)\":\"\(NativeTaskTools.asDocument)\"}"
            _ = try await tool.execute(try tool.validatedArguments(raw))
            let saved = try rig.repository.taskReferences(conversationID: rig.conversationID)
            try require(saved.count == 1 && (saved[0].origin.onItsOwn == true) == answer && asked.value == (answer ? 2 : 1),
                        "The app's own check of his message decides, with no flag from the model (answer \(answer), \(asked.value) checks)")
            let working = try await rig.harness.wait(seconds: 20) {
                try rig.gate[NativeWorkStopSelftest.drafting] && rig.card(index)?.status == .working && rig.engineState(saved[0]) == "running"
            }
            try require(working, "The document is being drafted before Stop is pressed (answer \(answer)): \(String(describing: rig.card(index)?.status))")
            press(rig, index)
            try require(try rig.saved(saved[0])?.cancelRequested == !answer, "Stop asks the work to stop only when he didn't ask it to carry on (answer \(answer))")
            if answer {
                try await Task.sleep(for: .milliseconds(500))
                let state = try rig.engineState(saved[0])
                let card = rig.card(index)?.status
                try require(try rig.saved(saved[0])?.cancelRequested == false && state == "running" && card == .working,
                            "Work he asked to carry on by itself keeps going when the reply is stopped: saved state \(String(describing: state)), card \(String(describing: card))")
            } else {
                let ended = try await rig.harness.wait(seconds: 10) { try rig.engineState(saved[0]) == "canceled" && rig.card(index)?.status == .stopped }
                try require(ended, "Work he didn't ask to carry on stops with the reply: \(String(describing: try rig.engineState(saved[0])))")
            }
            await rig.stop()
        }
    }

    static func documentQuestionOnItsOwn() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, nativeAssistantName: "Ada", artifactPersistenceEnabled: false)
        let turn = NativeConversationTurn(id: UUID(), conversationID: UUID().uuidString, userMessageID: UUID(), assistantMessageID: UUID(),
            mode: .chat, profile: "", enabledToolIDs: [], persona: "", userScope: "", instructions: "", grounding: [],
            memorySettings: store.nativeMemorySettings, createdAt: Date(), history: [])
        func activity(_ flag: Bool) -> NativeToolActivity {
            let extra = flag ? ",\"\(NativeOnItsOwn.argument)\":true" : ""
            return NativeToolActivity(id: "call-\(flag)", toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 0,
                                      request: "{\"worker_type\":\"document\",\"objective\":\"Winter reading notes\",\"\(NativeTaskTools.placeKey)\":\"\(NativeTaskTools.asDocument)\"\(extra)}", result: nil,
                                      state: .pending, confirmationRequired: true)
        }
        let said = "Write my winter reading notes as a document and let it carry on by itself while I keep talking."
        let asked = CompanionTalkBox(0)
        store.requestAuthorization = { messages in
            asked.value += 1
            if messages.first?.content == NativeOnItsOwn.verificationPrompt { return #"{"continue":true}"# }
            return NativeOnItsOwn.asks(messages) ? "{\"on_its_own\": true, \"work\": \"winter reading notes\", \"words\": \"let it carry on by itself while I keep talking\"}" : ""
        }
        let unflagged = await store.documentStart(activity(false), turn: turn, said: said, restrictions: nil)
        try require(unflagged.onItsOwn == true, "A document he asked to carry on by itself is held that way when the model left the flag out")
        store.requestAuthorization = { _ in throw NativeChatClient.ClientError.server("down") }
        let started = await store.decideOnItsOwn(turn, said: said, work: "Winter reading notes")
        try require(started && asked.value == 2, "Allowing the card starts the document with the same answer, without asking again: \(asked.value) checks")
        let other = NativeConversationTurn(id: UUID(), conversationID: turn.conversationID, userMessageID: UUID(), assistantMessageID: UUID(),
            mode: .chat, profile: "", enabledToolIDs: [], persona: "", userScope: "", instructions: "", grounding: [],
            memorySettings: store.nativeMemorySettings, createdAt: Date(), history: [])
        store.requestAuthorization = { messages in NativeOnItsOwn.asks(messages) ? "{\"on_its_own\": false}" : "" }
        let claimed = await store.documentStart(activity(true), turn: other, said: "Write my winter reading notes as a document.", restrictions: nil)
        try require(claimed.onItsOwn != true, "A model that says on its own without his asking doesn't make it so")
    }

    static func toolRecordsOnItsOwn() async throws {
        let asked = CompanionTalkBox(0)
        let agree: @Sendable (String) async -> Bool = { _ in asked.value += 1; return true }
        let disagree: @Sendable (String) async -> Bool = { _ in asked.value += 1; return false }
        for (index, check, says, expected) in [(0, Optional(agree), "true", true), (1, Optional(disagree), "true", false), (2, Optional(agree), nil, true),
                                               (3, nil as (@Sendable (String) async -> Bool)?, "true", false), (4, Optional(disagree), nil, false),
                                               (5, Optional(agree), "false", true)] {
            let rig = try Rig(origins: 6)
            try await rig.start()
            let before = asked.value
            let tool = NativeTaskTools.definition(service: rig.service, origin: rig.origins[index], profile: rig.harness.profile,
                                                  onItsOwn: check, didSave: { _ in })
            let flag = says.map { ",\"\(NativeOnItsOwn.argument)\":\($0)" } ?? ""
            let raw = "{\"worker_type\":\"document\",\"objective\":\"Winter reading notes\",\"\(NativeTaskTools.placeKey)\":\"\(NativeTaskTools.asDocument)\"\(flag)}"
            _ = try await tool.execute(try tool.validatedArguments(raw))
            let saved = try rig.repository.taskReferences(conversationID: rig.conversationID)
            try require(saved.count == 1 && (saved[0].origin.onItsOwn == true) == expected && (asked.value - before == (check != nil ? 1 : 0)),
                        "On its own is decided by the app's check of the typed message on every start, whatever the model sent (case \(index)): \(String(describing: saved.first?.origin.onItsOwn))")
            try turn(rig, index)
            press(rig, index)
            try require(try rig.saved(saved[0])?.cancelRequested == !expected,
                        "Stopping the reply stops the work unless he asked for it to carry on by itself (case \(index))")
            await rig.stop()
        }
        let failing = NativeOnItsOwn.check(said: "Write it while I keep talking", work: "Notes", ask: { _ in throw NativeChatClient.ClientError.server("down") })
        let unclear = NativeOnItsOwn.check(said: "Write it while I keep talking", work: "Notes", ask: { _ in "I can't tell." })
        let proposed = #"{"on_its_own":true,"work":"Write it","words":"while I keep talking"}"#
        let yes = NativeOnItsOwn.check(said: "Write it while I keep talking", work: "Notes", ask: { messages in
            NativeOnItsOwn.asks(messages) ? proposed : #"{"continue":true}"#
        })
        let uncertain = NativeOnItsOwn.check(said: "Write it while I keep talking", work: "Notes", ask: { _ in proposed })
        let continued = await uncertain?() ?? true
        try require(!continued, "A missing independent confirmation leaves the work tied to Stop")
        let slow = NativeOnItsOwn.check(said: "Write it while I keep talking", work: "Notes", ask: { _ in
            try await Task.sleep(for: .seconds(NativeOnItsOwn.seconds + 30))
            return "{\"on_its_own\": true, \"work\": \"Write it\", \"words\": \"while I keep talking\"}"
        })
        let began = ContinuousClock.now
        let late = await slow?() ?? true
        try require(!late && began.duration(to: .now) < .seconds(NativeOnItsOwn.seconds + 1) && NativeOnItsOwn.seconds < 10,
                    "A check that takes too long is no, and it gives up well inside the time a start may take")
        let failed = await failing?() ?? true
        let unsure = await unclear?() ?? true
        let agreed = await yes?() ?? false
        try require(!failed && !unsure && agreed && NativeOnItsOwn.check(said: "  ", work: "Notes", ask: { _ in "{\"on_its_own\": true}" }) == nil
                    && NativeOnItsOwn.check(said: "Write it", work: "Notes", ask: nil) == nil,
                    "A check that fails or is unclear is no, and a turn with no typed message is never on its own")
    }

    static func earlierWorkUntouched() async throws {
        let rig = try Rig(origins: 2)
        try await rig.start()
        let earlier = try await rig.runningDocument(0)
        try turn(rig, 1)
        press(rig, 1)
        try await Task.sleep(for: .milliseconds(500))
        try require(try rig.saved(earlier)?.cancelRequested == false && (try rig.engineState(earlier)) == "running" && rig.card(0)?.status == .working,
                    "Work from an earlier reply is untouched by Stop on the current one")
        await rig.stop()
    }

    static func lateStartRefused() async throws {
        let rig = try Rig()
        try await rig.start()
        try turn(rig)
        press(rig)
        var refused = false
        do { _ = try await rig.document() } catch NativeTaskError.replyStopped { refused = true }
        try require(refused && (try rig.repository.taskReferences(conversationID: rig.conversationID)).isEmpty && (try rig.engineStates()).isEmpty,
                    "A start from the stopped reply that lands after the press is not saved and does not run")
        await rig.stop()
    }

    static func appInterruptStopsNothing() async throws {
        let rig = try Rig()
        try await rig.start()
        let reference = try await rig.runningDocument()
        let turn = try turn(rig)
        press(rig, by: .app)
        try await Task.sleep(for: .milliseconds(500))
        try require((try saved(rig, turn))?.state == .stopped && (try saved(rig, turn))?.stoppedByPerson != true
                    && (try rig.saved(reference))?.cancelRequested == false && (try rig.engineState(reference)) == "running" && rig.card()?.status == .working,
                    "A reply the app interrupts stops no work, and the work can be found")
        await rig.stop()
    }

    static func quitBeforeConfirmation() async throws {
        let file = try NativeWorkStopSelftest.savedFile()
        let first = try Rig(saved: file)
        try await first.start()
        let reference = try await first.runningDocument()
        try turn(first)
        first.gate[NativeWorkStopSelftest.down] = true
        press(first)
        try require(try first.saved(reference)?.cancelRequested == true, "The stop is saved before the app is quit")
        await first.stop()
        let reopened = try Rig(saved: file, reopening: first)
        try await reopened.start()
        let ended = try await reopened.harness.wait(seconds: 15) { try reopened.engineState(reference) == "canceled" && reopened.card()?.status == .stopped }
        try require(ended, "After reopening the work ends stopped with no further press: \(String(describing: reopened.card()?.status))")
        await reopened.stop()
    }

    static func retryStartsNothingNew() async throws {
        let rig = try Rig(origins: 2)
        try await rig.start()
        let reference = try await rig.runningDocument(0)
        let stopped = try turn(rig, 0)
        press(rig, 0)
        _ = try await rig.harness.wait(seconds: 10) { try rig.engineState(reference) == "canceled" }
        try rig.repository.retryTurn(stopped.id, profile: stopped.profile)
        let again = try await rig.document(0)
        try require(again.id == reference.id && again.cancelRequested && (try rig.engineStates()) == ["canceled"]
                    && (try saved(rig, stopped))?.stoppedByPerson == nil,
                    "After a stop that cancelled the work, trying again starts nothing new: \(try rig.engineStates())")
        let bare = try turn(rig, 1)
        press(rig, 1)
        try rig.repository.retryTurn(bare.id, profile: bare.profile)
        let made = try await rig.document(1)
        let same = try await rig.document(1)
        try require(made.id == same.id && (try rig.repository.taskReferences(conversationID: rig.conversationID)).count == 2,
                    "After a stop where nothing was cancelled, trying again does not make a second copy")
        await rig.stop()
    }
}

final class NativeOnItsOwnRejecting: NativeChatTransport, @unchecked Sendable {
    let status: Int
    let calls: CompanionTalkBox<Int>
    let quiet: Bool

    init(status: Int, calls: CompanionTalkBox<Int>, quiet: Bool = false) {
        self.status = status
        self.calls = calls
        self.quiet = quiet
    }

    func discoverModels() async throws -> [String] { ["local-model"] }
    func withNoThinkingAsked() -> any NativeChatTransport { NativeOnItsOwnRejecting(status: status, calls: calls, quiet: true) }
    func withSteadyAnswers() -> any NativeChatTransport { NativeOnItsOwnRejecting(status: status, calls: calls, quiet: true) }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        calls.value += 1
        let quiet = self.quiet
        let status = self.status
        return AsyncThrowingStream { continuation in
            if quiet {
                continuation.finish(throwing: NativeChatClient.ClientError.http(status, "unsupported"))
            } else {
                continuation.yield(NativeChatStreamSnapshot(content: "plain", toolCalls: [], finishReason: "stop"))
                continuation.finish()
            }
        }
    }
}

final class NativePermissionQuietRecorder: NativeChatTransport, @unchecked Sendable {
    let seen: CompanionTalkBox<[String: Bool]>
    let quiet: Bool

    init(seen: CompanionTalkBox<[String: Bool]>, quiet: Bool = false) {
        self.seen = seen
        self.quiet = quiet
    }

    func discoverModels() async throws -> [String] { ["local-model"] }
    func withThinkingOff() -> any NativeChatTransport { self }
    func withNoThinkingAsked() -> any NativeChatTransport { NativePermissionQuietRecorder(seen: seen, quiet: true) }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let prompt = messages.first?.content ?? ""
        seen.value[prompt] = quiet
        let answer: String
        switch prompt {
        case NativeRequestAuthorizer.restrictionPrompt: answer = "{\"refusals\": [\"email it to anyone\"]}"
        case NativeRequestAuthorizer.refusalCheckPrompt: answer = "{\"decision\": \"ruled_out\"}"
        default: answer = "{\"decision\": \"authorized\"}"
        }
        return NativeRequestAuthorizer.answered(answer)
    }
}
