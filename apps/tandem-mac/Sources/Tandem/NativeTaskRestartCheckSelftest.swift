import Foundation

final class NativeRestartCheckCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    func hit(_ text: String) { lock.withLock { asked.append(text) } }
    var messages: [String] { lock.withLock { asked } }
}

@MainActor
enum NativeTaskRestartCheckSelftest {
    typealias Talk = CompanionAskedWorkTransport
    typealias Fixture = CompanionAskedWorkFixture

    nonisolated static let asked = "Write me a one-page guide to repotting a houseplant, as a document."
    nonisolated static let question = "Is that document on its way?"
    nonisolated static let again = "Please start that document again."
    nonisolated static let research = "Look into which potting mix drains best."
    nonisolated static let lookAround = "Find three nurseries near me that sell terracotta pots."
    nonisolated static let lookupQuestion = "Is that lookup on its way?"
    nonisolated static let onIt = "It's on its way."
    nonisolated static let stopped = "That one was stopped, so nothing more is coming from it."

    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Stopped work is started again only when asked: " + message) }
    }

    static func run() async throws {
        try shape()
        try await unaskedRestartAsks()
        try await nothingStoppedIsUnchecked()
        try await companionLookupAsks()
        print("STOPPED WORK RESTART CHECK SELFTEST OK")
    }

    nonisolated static func document() -> NativeChatToolCall {
        Talk.call(NativeTaskTools.toolName, ["worker_type": .string("document"), "objective": .string("A one-page guide to repotting a houseplant"),
                                             "title": .string("Repotting a houseplant"), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)])
    }

    nonisolated static func lookup() -> NativeChatToolCall {
        Talk.call(NativeTaskTools.toolName, ["worker_type": .string("research"), "objective": .string("Which potting mix drains best"),
                                             NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)])
    }

    static func harness(_ checks: NativeRestartCheckCounter) throws -> Fixture.Harness {
        try Fixture.harness { sent, messages, _ in
            let user = sent.components(separatedBy: "\n\n").first ?? sent
            if messages.first?.content == NativeRequestAuthorizer.systemPrompt {
                let body = messages.last?.content ?? ""
                checks.hit(body)
                return Talk.say(body.contains(again) ? #"{"decision": "authorized"}"# : #"{"decision": "not_authorized"}"#)
            }
            if messages.first?.content == NativeReplyMatch.claimPrompt { return Talk.say(NativeRequestAuthorizer.plainClaim(messages)) }
            if Talk.answered(messages) { return Talk.say(user == question ? stopped : onIt) }
            if user == research { return Talk.hand([lookup()]) }
            if user == lookAround || user == lookupQuestion { return Talk.hand([Talk.general(lookAround)]) }
            if user == asked || user == question || user == again { return Talk.hand([document()]) }
            return Talk.say(stopped)
        }
    }

    static func references(_ harness: Fixture.Harness, in id: String) throws -> [NativeTaskReference] {
        try harness.repository.taskReferences(conversationID: nil).filter { $0.origin.conversationID == id }
    }

    static func settled(_ harness: Fixture.Harness) async throws {
        try await CompanionTalkControlFixture.eventually("The reply settles") {
            !harness.store.conversationTurns.contains { $0.state == .pending || $0.state == .running }
        }
    }

    static func ordinaryChat(_ harness: Fixture.Harness) throws -> String {
        harness.store.newConversation()
        guard let id = harness.store.selectedID, id != harness.threadID else { throw NativeTaskFixture.Failure.assertion("An ordinary chat opens") }
        return id
    }

    static func stop(_ harness: Fixture.Harness, _ reference: NativeTaskReference) async throws {
        harness.store.cancelNativeTask(reference.id.uuidString)
        try await CompanionTalkControlFixture.eventually("The stop is recorded") {
            ((try? harness.repository.taskReference(id: reference.id)) ?? nil)?.cancelRequested == true
                && harness.store.nativeTaskReferences.first { $0.id == reference.id }?.cancelRequested == true
        }
    }

    static func unaskedRestartAsks() async throws {
        let checks = NativeRestartCheckCounter()
        let harness = try harness(checks)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try ordinaryChat(harness)
        let first = try await Fixture.send(harness, asked, conversationID: id, typed: true)
        try require(first.toolActivities.first?.confirmationRequired == false && checks.messages.isEmpty,
                    "The first document he asked for starts with no card and no check")
        let started = try references(harness, in: id)
        try require(started.count == 1, "One document starts")
        try await stop(harness, started[0])

        try require(harness.store.sendText(question, conversationID: id, fromComposer: true), "The question sends")
        try await CompanionTalkControlFixture.eventually("A start the question didn't ask for comes up as a card") { !harness.store.turnConfirmations.isEmpty }
        guard let (reply, card) = harness.store.turnConfirmations.first else { throw NativeTaskFixture.Failure.assertion("The card exists") }
        try require(checks.messages.count == 1 && checks.messages[0].contains(question),
                    "The start is checked once against his latest message: \(checks.messages)")
        try require(try references(harness, in: id).count == 1, "Nothing more starts while the card is up")
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: card.id)
        try await settled(harness)
        let afterDecline = try references(harness, in: id)
        try require(afterDecline.count == 1 && afterDecline[0].id == started[0].id && afterDecline[0].cancelRequested,
                    "Decline leaves only the stopped document, still stopped")

        let restarted = try await Fixture.send(harness, again, conversationID: id, typed: true)
        let start = restarted.toolActivities.first { $0.toolID == NativeTaskTools.toolID }
        try require(start?.confirmationRequired == false && harness.store.turnConfirmations.isEmpty,
                    "When he asks for it again, the start runs with no card")
        try require(checks.messages.count == 2 && checks.messages[1].contains(again), "His request to start it again is what the check reads")
        try require(try references(harness, in: id).count == 2, "Asking again starts the document again")

        let looked = try await Fixture.send(harness, research, conversationID: id, typed: true)
        try require(looked.toolActivities.first?.confirmationRequired == false && checks.messages.count == 2,
                    "Research of another kind is not checked against the stopped document")
    }

    static func nothingStoppedIsUnchecked() async throws {
        let checks = NativeRestartCheckCounter()
        let harness = try harness(checks)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try ordinaryChat(harness)
        _ = try await Fixture.send(harness, asked, conversationID: id, typed: true)
        let reply = try await Fixture.send(harness, question, conversationID: id, typed: true)
        try require(reply.toolActivities.first?.confirmationRequired == false && checks.messages.isEmpty && harness.store.turnConfirmations.isEmpty,
                    "With nothing stopped, a start runs as before with no check")
        try require(try references(harness, in: id).count == 2, "With nothing stopped, the start runs")
    }

    static func correctedDraft() async throws {
        let initial = "Draft a guide for new campers as a document with four sections on tents, packing, water and departure."
        let correction = "Change the camping guide in progress to address experienced hikers. Add a water filter check. Keep all four original sections. Draft only."
        let separate = "Write a separate guide to trail meals. Keep the camping guide."
        let harness = try Fixture.harness { sent, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.confirmPrompt {
                let matches = messages.last?.content.contains(correction) == true
                return Talk.say(matches ? #"{"decision":"authorized"}"# : #"{"decision":"not_authorized"}"#)
            }
            if Talk.answered(messages) { return Talk.say(onIt) }
            let name = sent.contains(correction) ? "Backcountry guide for experienced hikers" : sent.contains(separate) ? "Trail meals" : "New camper guide"
            return Talk.hand([Talk.call(NativeTaskTools.toolName, ["worker_type": .string("document"), "title": .string(name),
                              "objective": .string(name), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)])])
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = try ordinaryChat(harness)
        _ = try await Fixture.send(harness, initial, conversationID: id, typed: true)
        let first = try references(harness, in: id)
        guard let original = first.first else { throw NativeTaskFixture.Failure.assertion("The initial document starts") }
        guard let store = harness.store.nativeRuleRecordStore else { throw NativeTaskFixture.Failure.assertion("Document rules unavailable") }
        _ = try NativeSpokenAsk.save([.documents], conversationID: id, messageID: UUID().uuidString,
                                    quote: "Always ask before creating documents", store: store)
        harness.store.reloadRuleRecords()
        func answer(_ words: String, allow: Bool) async throws {
            try require(harness.store.sendText(words, conversationID: id, fromComposer: true), "The request sends")
            try await CompanionTalkControlFixture.eventually("The draft waits for approval") { !harness.store.turnConfirmations.isEmpty }
            guard let (reply, card) = harness.store.turnConfirmations.first else { throw NativeTaskFixture.Failure.assertion("Missing approval") }
            harness.store.resolveTurnConfirmation(reply, approved: allow, requestID: card.id)
            try await settled(harness)
        }
        try await answer(correction, allow: false)
        let declined = try references(harness, in: id)
        try require(declined.count == 1 && declined.first?.isActiveDraft == true, "Declining the change leaves the original running")
        try await answer(correction, allow: true)
        let pair = try references(harness, in: id)
        guard let old = pair.first(where: { $0.id == original.id }), let current = pair.first(where: { $0.id != original.id }) else {
            throw NativeTaskFixture.Failure.assertion("The corrected document starts")
        }
        try require(old.replacedBy == current.id && old.cancelRequested && old.revoked == true && !current.cancelRequested,
                    "A correction must retire only the original draft")
        guard let remote = old.remoteTaskID else { throw NativeTaskFixture.Failure.assertion("Missing remote draft") }
        let late = try NativeTaskDeliverySelftest.snapshot(old, remote: remote, state: "completed",
            result: ["kind": "document_report", "query": old.request.objective, "report": "# New camper guide\n\nOld draft.", "sources": []])
        _ = try harness.repository.projectTask(id: old.id, snapshot: late)
        try require(try harness.repository.deliverTaskMessages(id: old.id).isEmpty, "Late results cannot deliver the old draft")
        let repeated = try harness.repository.prepareTaskReference(origin: current.origin, engine: current.engine, request: current.request, profile: current.profile)
        try require(repeated.id == current.id && (try references(harness, in: id)).count == 2, "Replay keeps one replacement")
        try await answer(separate, allow: true)
        let active = try references(harness, in: id).filter { !$0.cancelRequested }
        try require(active.count == 2 && active.contains { $0.id == current.id }, "Independent documents remain active")
        guard let revisedID = current.remoteTaskID else { throw NativeTaskFixture.Failure.assertion("Missing revised draft") }
        let revised = try NativeTaskDeliverySelftest.snapshot(current, remote: revisedID, state: "completed",
            result: ["kind": "document_report", "query": current.request.objective,
                     "report": "# Backcountry guide\n\nTents, packing, water filter check and departure.", "sources": []])
        _ = try harness.repository.projectTask(id: current.id, snapshot: revised)
        _ = try harness.repository.deliverTaskMessages(id: current.id)
        try require(try harness.repository.deliverTaskMessages(id: current.id).isEmpty, "Repeated completion stays quiet")
        try require(try harness.repository.deliverTaskMessages(id: old.id).isEmpty, "An old result cannot follow the corrected draft")
        let posts = try NativeTaskDeliverySelftest.delivered(harness.repository, id).filter { $0.delivery?.isResult == true }
        try require(posts.count == 1 && posts.first?.delivery?.referenceID == current.id.uuidString, "Only the corrected draft reaches chat")
    }

    static func companionLookupAsks() async throws {
        let checks = NativeRestartCheckCounter()
        let harness = try harness(checks)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let id = harness.threadID
        _ = try await Fixture.send(harness, lookAround, conversationID: id, typed: true)
        let started = try references(harness, in: id)
        try require(started.count == 1 && started[0].request.workerType == "companion", "The companion's lookup starts once")
        try await stop(harness, started[0])
        try require(harness.store.sendText(lookupQuestion, conversationID: id, fromComposer: true), "The question sends in the companion conversation")
        try await CompanionTalkControlFixture.eventually("A restart the question didn't ask for comes up as a card") { !harness.store.turnConfirmations.isEmpty }
        guard let (reply, card) = harness.store.turnConfirmations.first else { throw NativeTaskFixture.Failure.assertion("The card exists") }
        try require(checks.messages.contains { $0.contains(lookupQuestion) }, "The restart is checked against his latest message")
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: card.id)
        try await settled(harness)
        try require(try references(harness, in: id).count == 1, "Decline leaves only the stopped lookup")
    }

    static func shape() throws {
        let definition = NativeToolDefinition(id: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: NativeTaskTools.title,
            description: "Start work", parameters: .object(["type": .string("object")]), confirmation: .none, timeout: .seconds(10),
            effect: .read, isAvailable: { true }, execute: { _ in .object([:]) })
        try require(NativeTaskRestartCheck.checked(definition, stopped: []).instructionFor == nil, "With nothing stopped the tool is unchanged")
        let checked = NativeTaskRestartCheck.checked(definition, stopped: ["document"])
        let document: [String: NativeJSONValue] = ["worker_type": .string("document"), "objective": .string("Guide"),
                                                   NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
        let inReply: [String: NativeJSONValue] = ["worker_type": .string("document"), "objective": .string("Guide"),
                                                  NativeTaskTools.placeKey: .string(NativeTaskTools.inReply)]
        let research: [String: NativeJSONValue] = ["worker_type": .string("research"), "objective": .string("Mix")]
        try require(checked.instructionFor?(document)?.action.action == .documents, "A document start after a stopped document is checked")
        try require(checked.instructionFor?(inReply) == nil, "Writing it in the reply starts nothing and is not checked")
        try require(checked.instructionFor?(research) == nil, "Another kind of work is not checked")
        let general: [String: NativeJSONValue] = ["worker_type": .string("general"), "objective": .string("Pots"),
                                                  NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
        try require(NativeTaskRestartCheck.checked(definition, stopped: ["companion"]).instructionFor?(general) != nil,
                    "A general start is matched with the stopped work it saves as")
    }
}
