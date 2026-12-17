import Foundation

final class NativeStoppedWorkTransport: NativeChatTransport, @unchecked Sendable {
    static let answer = "That one was stopped, so nothing more is coming from it."

    private let lock = NSLock()
    private var sent: [[NativeChatMessage]] = []

    var requests: [[NativeChatMessage]] { lock.withLock { sent } }

    func discoverModels() async throws -> [String] { ["local-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeOnItsOwn.asks(messages) { return NativeRequestAuthorizer.answered("{\"on_its_own\": false}") }
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        if NativeRequestAuthorizer.asksRestrictions(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.noRestrictions) }
        let system = messages.first(where: { $0.role == "system" })?.content ?? ""
        if NativeRequestAuthorizer.isAuthorizationPrompt(system) { return NativeRequestAuthorizer.answered(#"{"decision": "authorized"}"#) }
        if system.contains(NativePreferenceClassifier.marker) { return NativeRequestAuthorizer.answered(#"{"preference": null}"#) }
        lock.withLock { sent.append(messages) }
        return NativeRequestAuthorizer.answered(Self.answer)
    }
}

@MainActor
enum NativeStoppedWorkHistorySelftest {
    typealias Rig = NativeWorkStopSelftest.Rig

    nonisolated static let saved = "{\"message\":\"Saved. It will appear in this conversation when it is ready.\",\"started\":true}"
    static let produced = "produced anything"

    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Stopped work told as stopped: " + message) }
    }

    static func eventually(_ message: String, _ condition: @MainActor () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw NativeTaskFixture.Failure.assertion("Stopped work told as stopped: " + message)
    }

    static func run() async throws {
        try await document(partway: false)
        try await document(partway: true)
        try await research()
        try await corrected()
        print("NATIVE STOPPED WORK HISTORY SELFTEST OK")
    }

    static func start(_ call: String, request: String, round: Int = 1, result: String = NativeStoppedWorkHistorySelftest.saved, state: NativeToolActivityState = .succeeded) -> NativeToolActivity {
        NativeToolActivity(id: call, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: NativeTaskTools.title, round: round,
                           request: request, result: result, state: state, confirmationRequired: false)
    }

    static func place(_ steps: [NativeToolActivity], in rig: Rig) throws {
        let reply = rig.origins[0].assistantMessageID
        let stored = try rig.repository.messages(conversationID: rig.conversationID)
        guard let ordinal = stored.firstIndex(where: { $0.id == reply }) else { throw NativeTaskFixture.Failure.assertion("The reply that started the work is saved") }
        var message = stored[ordinal]
        message.toolActivities = steps
        try rig.repository.saveMessage(message, conversationID: rig.conversationID, ordinal: ordinal)
        if let conversation = rig.store.conversations.firstIndex(where: { $0.id == rig.conversationID }),
           let shown = rig.store.conversations[conversation].messages.firstIndex(where: { $0.id == reply }) {
            rig.store.conversations[conversation].messages[shown].toolActivities = steps
        }
    }

    static func shownSteps(_ rig: Rig) -> [NativeToolActivity] {
        rig.store.conversations.first { $0.id == rig.conversationID }?.messages.first { $0.id == rig.origins[0].assistantMessageID }?.toolActivities ?? []
    }

    static func savedSteps(_ rig: Rig) throws -> [NativeToolActivity] {
        try rig.repository.messages(conversationID: rig.conversationID).first { $0.id == rig.origins[0].assistantMessageID }?.toolActivities ?? []
    }

    static let stoppedNote = NativeInterruptedHistory.stoppedAfterNote + NativeInterruptedHistory.noteTail

    static func latest(_ request: [NativeChatMessage]) -> String? {
        NativePreferenceBeside.latestRequest(request).map { request[$0].content }
    }

    static func asked(_ request: [NativeChatMessage]) -> String? {
        let bare = NativeInterruptedHistory.without(request, note: stoppedNote)
        return NativePreferenceBeside.latestRequest(bare).map { bare[$0].content }
    }

    static func send(_ rig: Rig, _ transport: NativeStoppedWorkTransport, _ text: String) async throws -> [NativeChatMessage] {
        try require(rig.store.sendText(text, fromComposer: true), "The message sends: \(text)")
        try await eventually("The reply to \"\(text)\" finishes") {
            rig.store.turnExecutions.isEmpty && transport.requests.contains { asked($0) == text }
                && rig.store.selected?.messages.last?.state == .complete
        }
        guard let request = transport.requests.last(where: { asked($0) == text }) else {
            throw NativeTaskFixture.Failure.assertion("Stopped work told as stopped: the request for \"\(text)\" was sent")
        }
        return request
    }

    static func stopped(_ rig: Rig, _ reference: NativeTaskReference) async throws {
        rig.store.cancelNativeTask(reference.id.uuidString)
        try await eventually("The work ends stopped and its card reads stopped: \(String(describing: rig.card()?.status))") {
            try rig.saved(reference)?.snapshot?.state == .canceled && rig.card()?.status == .stopped
        }
        if rig.store.nativeTaskReferences.first(where: { $0.id == reference.id })?.snapshot?.state != .canceled {
            rig.store.reloadNativeTaskReferences()
        }
        try require(rig.store.nativeTaskReferences.first { $0.id == reference.id }?.snapshot?.state == .canceled, "The app holds the work as stopped")
    }

    static func document(partway: Bool) async throws {
        let transport = NativeStoppedWorkTransport()
        let rig = try Rig(transport: transport)
        defer { rig.store.conversationTurnLoop?.cancel() }
        let call = "call-document-" + (partway ? "partway" : "early")
        let step = start(call, request: "{\"asked_for_in\":\"document\",\"objective\":\"Winter reading notes 0\",\"title\":\"Winter reading plan\",\"worker_type\":\"document\"}")
        try place([step], in: rig)
        rig.gate[NativeWorkStopSelftest.partway] = partway
        try await rig.start()
        let reference = try await rig.runningDocument()
        if partway {
            try await eventually("A section is written before Stop is pressed") {
                guard let remote = try rig.saved(reference)?.remoteTaskID else { return false }
                let checkpoint = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: try rig.harness.engine.store.get(remote).checkpoint)
                return !checkpoint.drafts.isEmpty
            }
        }
        try await stopped(rig, reference)
        let promptTime = Date()
        rig.store.nativePromptNow = { promptTime }
        let question = "Is that document on its way?"
        let first = try await send(rig, transport, question)
        guard let told = first.firstIndex(where: { $0.role == "tool" && $0.toolCallID == call }) else {
            throw NativeTaskFixture.Failure.assertion("Stopped work told as stopped: the start is in the request")
        }
        try require(first[told].content == NativeInterruptedHistory.stoppedLater,
                    "The start of work stopped after its reply finished is sent as started and then stopped: \(first[told].content)")
        try require(latest(first) == question + "\n\n" + stoppedNote,
                    "The request right after the stop carries the app's note that the work was stopped, beside the person's message: \(latest(first) ?? "")")
        try require(first.filter { $0.content.contains(NativeInterruptedHistory.stoppedAfterNote) }.count == 1 && first.first?.content.contains(NativeInterruptedHistory.noteLead) != true,
                    "The note is sent once, beside the latest message, and never in the instructions")
        try require(!first.contains { $0.content.contains(produced) } && !first[told].content.contains(produced),
                    "Nothing in the request says the work produced nothing")
        try require(shownSteps(rig).map(\.result) == [saved] && (try savedSteps(rig)).map(\.result) == [saved],
                    "The saved and shown reply still hold the result the start returned")
        let again = "Will I get anything from it?"
        let second = try await send(rig, transport, again)
        try require(second.count > told && Array(second.prefix(told + 1)) == Array(first.prefix(told + 1)),
                    "A later request repeats the same start of the conversation through the stopped work, unchanged")
        try require(latest(second) == again && !second.contains { $0.content.contains(NativeInterruptedHistory.noteLead) },
                    "Once a reply has followed the stop, the next request carries no note")
        try require(rig.store.selected?.messages.contains { $0.text.contains(NativeInterruptedHistory.noteLead) } == false
                    && !((try? rig.repository.messages(conversationID: rig.conversationID)) ?? []).contains { $0.text.contains(NativeInterruptedHistory.noteLead) },
                    "The note is never shown or saved")
        try require(shownSteps(rig).map(\.result) == [saved] && (try savedSteps(rig)).map(\.result) == [saved],
                    "Sending twice never changes the saved reply")
        await rig.stop()
    }

    static func research() async throws {
        let transport = NativeStoppedWorkTransport()
        let rig = try Rig(transport: transport)
        defer { rig.store.conversationTurnLoop?.cancel() }
        let call = "call-research"
        let step = start(call, request: "{\"objective\":\"Quiet reading rooms\",\"title\":\"Reading rooms report\",\"worker_type\":\"research\"}")
        try place([step], in: rig)
        try await rig.start()
        let request = try NativeResearchTaskRequest(objective: "Quiet reading rooms", deliverables: ["A cited answer"])
        let reference = try await rig.service.submit(origin: rig.origins[0], request: request, profile: rig.harness.profile)
        let running = try await rig.harness.wait(seconds: 20) { try rig.engineState(reference) == "running" }
        try require(running, "The research is running before Stop is pressed")
        try await stopped(rig, reference)
        let said = "Let the report carry on."
        let sent = try await send(rig, transport, said)
        try require(sent.first { $0.role == "tool" && $0.toolCallID == call }?.content == NativeInterruptedHistory.stoppedLater,
                    "The research stopped from its card is sent as started and then stopped")
        try require(latest(sent) == said + "\n\n" + stoppedNote, "The research stopped from its card is noted beside the next message")
        guard let turn = rig.store.conversationTurns.last(where: { $0.conversationID == rig.conversationID && $0.userMessageID != rig.origins[0].userMessageID }),
              let check = rig.store.replyClaimCheck(turn, said: said, transport: transport, model: NativeSessionFixture.config.model) else {
            throw NativeTaskFixture.Failure.assertion("Stopped work told as stopped: the reply to \"\(said)\" is checked")
        }
        let started = check.earlier.filter { $0.hasPrefix(NativeTaskTools.title) }
        try require(started.count == 1 && started.allSatisfy { $0.hasSuffix(NativeCompanionClaim.stoppedTail) && !$0.hasSuffix(": it succeeded") },
                    "The check on the reply reads the research as started and then stopped, not as having succeeded: \(check.earlier)")
        try require(shownSteps(rig).map(\.result) == [saved] && (try savedSteps(rig)).map(\.result) == [saved],
                    "The saved and shown reply still hold the result the start returned")
        await rig.stop()
    }

    static func corrected() async throws {
        let transport = NativeStoppedWorkTransport()
        let rig = try Rig(transport: transport)
        defer { rig.store.conversationTurnLoop?.cancel() }
        let refused = "{\"error\":\"" + NativeTaskTools.missingPlace + "\"}"
        let failed = start("call-document-refused", request: "{\"objective\":\"Winter reading notes 0\",\"worker_type\":\"document\"}", round: 1,
                           result: refused, state: .failed)
        let fixed = start("call-document-fixed", request: "{\"asked_for_in\":\"document\",\"objective\":\"Winter reading notes 0\",\"title\":\"Winter reading plan\",\"worker_type\":\"document\"}",
                          round: 2)
        try place([failed, fixed], in: rig)
        try await rig.start()
        let reference = try await rig.runningDocument()
        try await stopped(rig, reference)
        let question = "Is that document on its way?"
        let sent = try await send(rig, transport, question)
        try require(sent.first { $0.role == "tool" && $0.toolCallID == fixed.id }?.content == NativeInterruptedHistory.stoppedLater,
                    "After a refused start and a corrected one, the call that made the work is sent as started and then stopped")
        try require(sent.first { $0.role == "tool" && $0.toolCallID == failed.id }?.content == refused, "The refused call is sent with its own result, untouched")
        try require(latest(sent) == question + "\n\n" + stoppedNote, "The corrected start's stopped work is noted beside the next message")
        guard let turn = rig.store.conversationTurns.last(where: { $0.conversationID == rig.conversationID && $0.userMessageID != rig.origins[0].userMessageID }),
              let check = rig.store.replyClaimCheck(turn, said: question, transport: transport, model: NativeSessionFixture.config.model) else {
            throw NativeTaskFixture.Failure.assertion("Stopped work told as stopped: the reply to \"\(question)\" is checked")
        }
        let started = check.earlier.filter { $0.hasPrefix(NativeTaskTools.title) }
        try require(started.count == 1 && started.allSatisfy { $0.hasSuffix(NativeCompanionClaim.stoppedTail) } && !check.earlier.contains { $0.hasSuffix(": it succeeded") && $0.hasPrefix(NativeTaskTools.title) },
                    "The check on the reply no longer says the document start succeeded: \(check.earlier)")
        try require(shownSteps(rig).map(\.result) == [refused, saved] && (try savedSteps(rig)).map(\.result) == [refused, saved],
                    "The saved and shown reply keep both results as they were")
        await rig.stop()
    }
}
