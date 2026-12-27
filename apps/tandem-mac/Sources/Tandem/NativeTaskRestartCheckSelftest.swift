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

    enum RetryReply {
        case handoff, preamble, bare, textOnly, compound, bareCompound, invalidFirst, aliases, articles, restoredArticle, singleLookup, pairedLookup, laterLookup, laterAlias, pendingSibling
    }

    nonisolated static let falseStart = "I've started checking."

    nonisolated static func judge(_ messages: [NativeChatMessage]) -> String {
        guard messages.first?.content == NativeReplyMatch.claimPrompt,
              let data = messages.last?.content, case .string(let reply)? = NativeToolActivityText.fields(data)?["reply"]
        else { return NativeRequestAuthorizer.plainClaim(messages) }
        return reply.contains("I've started checking") ? #"{"claims":true}"# : #"{"claims":false}"#
    }

    static func retryStatuses() async throws {
        for approved in [true, false] {
            try await retryStatus(approved: approved, response: .handoff)
            for rephrased in [false, true] {
                try await retryStatus(approved: approved, response: .preamble, rephrased: rephrased)
                try await retryStatus(approved: approved, response: .bare, rephrased: rephrased)
                try await retryStatus(approved: approved, response: .compound, rephrased: rephrased)
            }
            try await retryStatus(approved: approved, response: .preamble, phrasing: "Are the kitchen lights on")
            try await retryStatus(approved: approved, response: .bareCompound)
        }
        for confirmed in [true, false] {
            try await retryStatus(approved: true, response: .textOnly, confirmed: confirmed)
        }
        try await retryStatus(approved: true, response: .handoff, confirmed: false)
        try await retryStatus(approved: true, response: .handoff, incomplete: "objective")
        try await retryStatus(approved: true, response: .handoff, incomplete: NativeTaskTools.placeKey)
        try await retryStatus(approved: true, response: .invalidFirst)
        try await retryStatus(approved: true, response: .aliases)
        try await retryStatus(approved: true, response: .aliases, incomplete: NativeTaskTools.placeKey)
        try await retryStatus(approved: true, response: .articles)
        try await retryStatus(approved: true, response: .restoredArticle)
        try await retryStatus(approved: true, response: .singleLookup)
        try await retryStatus(approved: true, response: .pairedLookup)
        try await retryStatus(approved: true, response: .laterLookup)
        for sentence in ["Quick check. Are the kitchen lights on?", "Can you check if the kitchen lights are on? Thanks.",
                         "Can you check, are the kitchen lights on?",
                         "What is seven plus five? Can you check if the kitchen lights are on?"] {
            try await retryStatus(approved: true, response: .pairedLookup, phrasing: sentence)
            try await retryStatus(approved: true, response: .laterLookup, phrasing: sentence)
        }
        try await retryStatus(approved: true, response: .laterAlias)
        try await retryStatus(approved: true, response: .pendingSibling)
        for replay in DeliveredRetry.allCases { try await deliveredRetry(replay) }
        for replay in [SiblingRetry.text, .kitchenOnly, .shifted, .reworded, .shorter, .paused, .inProgress, .completed] {
            try await sibling(replay)
        }
        try await heldSubmission()
        try await Fixture.retriedReply(reordered: true)
        for field in [NativeTaskTools.placeKey, "objective", "worker_type"] { try await correctedLookup(omitting: field) }
        try await correctedLookup(omitting: NativeTaskTools.placeKey, alone: true)
        try await correctedLookup(omitting: NativeTaskTools.placeKey, alone: true, sharedVerb: true)
        try await correctedLookup(omitting: NativeTaskTools.placeKey, alone: true, sharedVerb: true, battery: true)
        try await correctedLookup(omitting: NativeTaskTools.placeKey, repeated: true)
        let lights = [Correction("Porch", "Check the porch thermometer."), Correction("Kitchen", "Check the kitchen lights."),
                      Correction("Office", "Check the office lights.")]
        let weather = [Correction("Today", "What is the weather today?"), Correction("Tomorrow", "What is the weather tomorrow?")]
        let tasks = [lights[0]] + weather
        try await distinctCorrections(tasks.map(\.objective).joined(separator: " "), tasks, stopped: 0, order: [0, 1, 2])
        try await distinctCorrections(weather.map(\.objective).joined(separator: " "), weather, stopped: 0, order: [0, 1], separateRounds: true)
        try await distinctCorrections("Check the weather today and tomorrow.", weather, stopped: 0, order: [0, 1], separateRounds: true)
        for order in [[2, 1, 0], [1, 2, 0], [2, 1], [1, 2]] {
            try await distinctCorrections(lights.map(\.objective).joined(separator: " "), lights, stopped: 0, order: order)
        }
        try await distinctCorrections("Check the porch thermometer. Check the kitchen lights.", Array(lights.prefix(2)),
                                      stopped: 0, order: [0, 1], separateRounds: true)
        try await distinctCorrections("Check the porch thermometer. Check the kitchen lights.",
                                      [lights[0], Correction("Kitchen", "Check the kitchen lights now.")], stopped: 0, order: [0, 1], separateRounds: true)
        try await distinctCorrections("Check the kitchen lights. Check the porch thermometer.",
                                      [lights[1], Correction("Porch", "Check the porch thermometer now.")], stopped: 0, order: [0, 1], separateRounds: true)
        try await distinctCorrections("Check the porch thermometer and its battery.",
                                      [lights[0], Correction("Battery", "Check the porch thermometer battery.")], stopped: 1, order: [0])
        try await distinctCorrections("Check the porch thermometer and its battery.",
                                      [lights[0], Correction("Battery", "Check the porch thermometer battery.")], stopped: 0,
                                      order: [0, 1], separateRounds: true)
        try await distinctCorrections("Check the porch thermometer and its battery.",
                                      [Correction("Battery", "Check the porch thermometer battery."), lights[0]], stopped: 0,
                                      order: [0, 1], separateRounds: true)
        let poles = ["North pole", "South pole"]
        try await distinctCorrections("Please research lunar ice in separate reports for the north and south poles.",
                                      poles.map { Correction($0, "Research lunar ice", [$0]) }, stopped: 1, order: [0])
        for coverage in [["South pole", "North pole"], ["North pole", "South  pole"]] {
            try await distinctCorrections("Research lunar ice at both poles.", [Correction("Ice", "Research lunar ice", poles)],
                                          stopped: 0, order: [0], coverage: coverage)
        }
        let report = "Research lunar ice at both poles."
        let mix = "Which potting mix drains best"
        try await distinctCorrections(mix + "?", [Correction("Potting mix", mix, [])], stopped: 0, order: [0], route: "general")
        try await distinctCorrections(mix + "?", [Correction("Potting mix", mix)], stopped: 0, order: [0], route: "research")
        try await distinctCorrections(report, [Correction("Ice", report, poles)], stopped: 0, order: [0], coverage: [])
        try await distinctCorrections(report, [Correction("Ice", report, [])], stopped: 0, order: [0], coverage: poles)
        try await distinctCorrections(report, [Correction("Ice", report, poles)], stopped: 0, order: [0, 0], coverage: [])
        for first in [poles, []] {
            for split in [true, false] {
                try await distinctCorrections("Check the porch thermometer. " + report, [lights[0], Correction("Ice", report, first)],
                                              stopped: 0, order: [1, 1], coverage: first.isEmpty ? poles : [], separateRounds: split)
            }
        }
        try await distinctCorrections("Write a one page and a five page guide to lunar ice.",
                                      [Correction("Short guide", "Write a guide to lunar ice", poles, length: "one page"),
                                       Correction("Long guide", "Write a guide to lunar ice", poles, length: "five pages")],
                                      stopped: 1, order: [0])
        try await distinctCorrections("Check the porch thermometer. Write a one page guide to lunar ice.",
                                      [lights[0], Correction("Short guide", "Write a guide to lunar ice", poles, length: "one page")],
                                      stopped: 0, order: [1, 1])
        try await distinctCorrections("Write a one-page guide to lunar ice.",
                                      [Correction("Short guide", "Write a guide to lunar ice", poles, length: "one page")],
                                      stopped: 0, order: [0], inferLength: true)
    }

    struct Correction {
        let name: String
        let objective: String
        let kind: String
        let items: [String]
        let length: String?

        init(_ name: String, _ objective: String, _ items: [String]? = nil, length: String? = nil) {
            self.name = name
            self.objective = objective
            self.kind = length != nil ? "document" : (items == nil ? "general" : "research")
            self.items = items ?? []
            self.length = length
        }

        func call(incomplete: Bool = false, coverage: [String]? = nil, implicitLength: Bool = false, route: String? = nil) -> NativeChatToolCall {
            let chosen = route ?? kind
            var arguments: [String: NativeJSONValue] = ["worker_type": .string(chosen), "title": .string(name), "objective": .string(objective)]
            if chosen != "general" { arguments["deliverables"] = .array((coverage ?? items).map(NativeJSONValue.string)) }
            if let length, !implicitLength { arguments["length"] = .string(length) }
            if !incomplete { arguments[NativeTaskTools.placeKey] = .string(NativeTaskTools.asDocument) }
            return Talk.call(NativeTaskTools.toolName, arguments)
        }
    }

    static func distinctCorrections(_ question: String, _ requests: [Correction], stopped: Int, order: [Int], coverage: [String]? = nil,
                                    separateRounds: Bool = false, inferLength: Bool = false, route: String? = nil) async throws {
        let original = requests.indices.prefix(separateRounds && order.first == stopped ? 1 : 2).map { requests[$0].call(incomplete: $0 != stopped) }
        let corrected = order.enumerated().map { offset, index in
            requests[index].call(coverage: order.count == 1 || offset > 0 ? coverage : nil,
                                 implicitLength: inferLength || order.prefix(offset).contains(index), route: route)
        }
        let explanation = order.map { requests[$0].name + ($0 == stopped ? " stayed stopped." : " started.") }.joined(separator: " ")
        let retrying = NativeTaskSelftestSwitch()
        let anotherRound = NativeTaskSelftestSwitch()
        let creations = NativeChatRulesCounter()
        let harness = try Fixture.harness(onCreate: { creations.hit() }) { _, messages, _ in
            if Talk.answered(messages) {
                if !retrying.isSet { return nil }
                if separateRounds && !anotherRound.isSet {
                    anotherRound.set()
                    return Talk.hand([corrected[1]])
                }
                return Talk.say(explanation)
            }
            if separateRounds && retrying.isSet { return Talk.hand([corrected[0]]) }
            return Talk.hand(retrying.isSet ? corrected : original)
        }
        let store = harness.store
        let repository = harness.repository
        let id = harness.threadID
        defer { store.conversationTurnLoop?.cancel() }
        try require(store.sendText(question, conversationID: id, fromComposer: true), "The request sends")
        func allow(_ reply: UUID) {
            guard let card = store.turnConfirmations[reply] else { return }
            store.resolveTurnConfirmation(reply, approved: true, requestID: card.id)
        }
        try await CompanionTalkControlFixture.eventually("Only the complete request starts for \(question)") {
            if let id = store.turnConfirmations.keys.first { allow(id) }
            return harness.transport.holding
        }
        let earlier = try Fixture.references(harness)
        guard earlier.count == 1, let first = earlier.first, let remote = first.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("Only one request was saved")
        }
        let reply = first.origin.assistantMessageID
        store.stopAnswer(reply, by: .person)
        let canceled = try NativeTaskDeliverySelftest.snapshot(first, remote: remote, state: "canceled", canceled: true)
        _ = try repository.acknowledgeTaskCancellation(id: first.id, snapshot: canceled)
        store.reloadNativeTaskReferences()
        retrying.set()
        store.retryAnswer(reply)
        try await CompanionTalkControlFixture.eventually("The retry finishes for \(question)") {
            allow(reply)
            return store.conversations.first { $0.id == id }?.messages.first { $0.id == reply }?.state == .complete
        }
        try await savedRetry(harness, reply)
        let after = try Fixture.references(harness)
        let saved = try repository.messages(conversationID: id)
        let count = requests.count
        try require(after.count == count && creations.count == count && Set(after.map(\.id)).count == count &&
                    !saved.contains { $0.delivery != nil }, "Each request has its own submission with no extra delivery after \(question)")
        for request in after {
            let index = request.origin.index ?? 0
            try require(requests.indices.contains(index), "Only requested corrections have positions")
            let expected = requests[index]
            try require(request.request.objective == expected.objective &&
                        request.request.deliverables == expected.items && request.request.length == expected.length &&
                        (request.id == first.id) == (index == stopped) && request.snapshot?.state == (index == stopped ? .canceled : .running),
                        "The recorded outcome belongs to \(expected.name)")
        }
        guard let visible = store.conversations.first(where: { $0.id == id })?.messages.first(where: { $0.id == reply }),
              let reopened = saved.first(where: { $0.id == reply }) else { throw NativeTaskFixture.Failure.assertion("The correction is saved") }
        for message in [visible, reopened] {
            let rows = ReplyWorkModel.rows(message.toolActivities).flatMap { Array(repeating: $0.line, count: $0.count) }
            try require(rows.count == order.count && message.text.contains(explanation), "The saved explanation matches \(question): \(message.text)")
            for (row, index) in zip(rows, order) {
                let status = after[index].id == first.id ? "Request stopped" : "Started work"
                try require(row.hasPrefix(status) && row.contains(requests[index].name), "The live and saved rows agree with \(requests[index].name): \(rows)")
            }
        }
    }

    static func savedRetry(_ harness: Fixture.Harness, _ reply: UUID) async throws {
        try await CompanionTalkControlFixture.eventually("The retried answer is visible and saved") {
            let live = harness.store.conversations.first { $0.id == harness.threadID }?.messages.first { $0.id == reply }
            let saved = try? harness.repository.messages(conversationID: harness.threadID).first { $0.id == reply }
            return live?.state == .complete && saved?.state == .complete
        }
        try await settled(harness)
    }

    enum DeliveredRetry: CaseIterable { case exact, rephrased, mixed, joined, missing, different, sameOpening, declined }

    static func deliveredRetry(_ replay: DeliveredRetry) async throws {
        let heading = replay == .sameOpening ? "What's the temperature?" : "Is the seed tray warm? Read the nursery thermometer."
        let mixed = replay == .mixed || replay == .joined
        let question = heading + " Give only the temperature." + (mixed ? " What is seven plus five?" : "")
        let result = "The seed tray is at 75 degrees."
        let answer = "Seven plus five is twelve."
        let denial = "I couldn't get that reading to start."
        let pending = "No new lookup started."
        let retrying = NativeTaskSelftestSwitch()
        let looked = NativeTaskSelftestSwitch()
        let creations = NativeChatRulesCounter()
        let harness = try Fixture.harness(onCreate: { creations.hit() }) { sent, messages, _ in
            if NativeCompanionClaim.isJudge(messages.first?.content) || messages.first?.content == NativeReplyMatch.sentencesPrompt {
                return Talk.say(judge(messages))
            }
            if NativeRequestAuthorizer.isAuthorizationPrompt(messages.first?.content) {
                return Talk.say(retrying.isSet ? #"{"decision":"not_authorized"}"# : #"{"decision":"authorized"}"#)
            }
            if sent.hasPrefix(lookAround) { return Talk.answered(messages) ? Talk.say(onIt) : Talk.hand([Talk.general(lookAround)]) }
            if Talk.answered(messages) {
                guard retrying.isSet else { return nil }
                if replay == .declined { return Talk.say(falseStart) }
                if replay == .different || replay == .missing || replay == .sameOpening { return Talk.say(pending) }
                if !looked.isSet {
                    looked.set()
                    return Talk.hand([Talk.call(NativeChatLookBack.toolName, ["search": .string("nursery thermometer")])])
                }
                if replay == .joined { return Talk.say(String(answer.dropLast()) + ", but I couldn’t get that reading to start.") }
                return Talk.say(mixed ? answer + " " + denial : denial)
            }
            let opening = retrying.isSet && replay == .different ? "Read the seed tray moisture." : heading
            let detail: String
            if replay == .sameOpening {
                detail = retrying.isSet ? "Read the porch thermometer." : "Read the nursery thermometer."
            } else {
                detail = retrying.isSet && replay != .exact ? "Report a single reading in degrees." : "Just return its temperature."
            }
            return Talk.hand([Talk.general(opening + "\n\n" + detail, place: NativeTaskTools.inReply)])
        }
        let store = harness.store
        let repository = harness.repository
        let id = harness.threadID
        defer { store.conversationTurnLoop?.cancel() }
        _ = try await Fixture.send(harness, lookAround, typed: true)
        guard let seed = try Fixture.references(harness).first else { throw NativeTaskFixture.Failure.assertion("The first lookup starts") }
        try await stop(harness, seed)
        try require(store.sendText(question, conversationID: id, fromComposer: true), "The new question sends")
        try await CompanionTalkControlFixture.eventually("A separate lookup runs while its reply stays open") { harness.transport.holding }
        guard let request = try Fixture.references(harness).first(where: { $0.id != seed.id }), let remote = request.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("The separate lookup starts")
        }
        let reply = request.origin.assistantMessageID
        store.stopAnswer(reply, by: .app)
        let work = NativeTaskDeliverySelftest.Work(reference: request, remote: remote)
        let completed = try NativeTaskDeliverySelftest.companionResult(work, report: result, keep: false)
        _ = try NativeTaskDeliverySelftest.save(repository, work, completed)
        if replay != .missing { _ = try repository.deliverTaskMessages(id: request.id) }
        guard let index = store.conversations.firstIndex(where: { $0.id == id }) else {
            throw NativeTaskFixture.Failure.assertion("The original conversation is present")
        }
        store.conversations[index].messages = try repository.messages(conversationID: id)
        store.reloadNativeTaskReferences()
        store.chatClearedResults[id] = "earlier-reading"
        let sent = try repository.messages(conversationID: id).filter { $0.delivery?.referenceID == request.id.uuidString }
        try require(sent.count == (replay == .missing ? 0 : 1), "The earlier answer has the expected delivery count")
        retrying.set()
        harness.transport.scriptJudge()
        store.retryAnswer(reply)
        try await CompanionTalkControlFixture.eventually("Retry asks about the separate lookup") { store.turnConfirmations[reply] != nil }
        guard let card = store.turnConfirmations[reply] else { throw NativeTaskFixture.Failure.assertion("An approval is pending") }
        store.resolveTurnConfirmation(reply, approved: replay != .declined, requestID: card.id)
        try await savedRetry(harness, reply)
        let saved = try repository.messages(conversationID: id)
        let live = store.conversations.first { $0.id == id }?.messages ?? []
        let expected: String
        let outcome: NativeTaskTools.Outcome
        switch replay {
        case .declined:
            expected = "You declined that request."
            outcome = .declined
        case .exact:
            expected = NativeTaskTools.answered
            outcome = .answered
        case .missing:
            expected = pending
            outcome = .notStarted
        default:
            expected = (mixed ? answer + "\n\n" : "") + NativeTaskTools.earlierAnswer
            outcome = .notStarted
        }
        for messages in [live, saved] {
            guard let shown = messages.first(where: { $0.id == reply }), let call = shown.toolActivities.first else {
                throw NativeTaskFixture.Failure.assertion("The retried reply can be reopened")
            }
            let received = messages.filter { $0.delivery?.referenceID == request.id.uuidString }
            try require(received.map(\.id) == sent.map(\.id) && received.allSatisfy { $0.text.contains(result) },
                        "The original answer remains visible exactly once")
            try require(shown.text == expected && NativeTaskTools.outcome(call) == outcome,
                        "Retry reports the earlier delivery only when it belongs to this lookup after \(replay): \(shown.text) \(call.result ?? "")")
            let status = replay == .declined ? "Declined" : (replay == .exact ? "Answer already sent" : "No new work started")
            try require(ReplyWorkModel.step(call).line == status, "Only an exact match gets credit for the earlier answer")
            if mixed || replay == .exact || replay == .rephrased {
                try require(shown.toolActivities.last?.toolID == NativeChatLookBack.toolID && shown.toolActivities.last?.state == .succeeded &&
                            looked.isSet, "Consulting history cannot erase the earlier answer")
            }
        }
        let after = try Fixture.references(harness)
        try require(creations.count == 2 && Set(after.map(\.id)) == [seed.id, request.id] &&
                    after.first(where: { $0.id == request.id })?.snapshot?.state == .completed,
                    "Retry creates no other work and keeps the completed request")
    }

    static func correctedLookup(omitting field: String, alone: Bool = false, sharedVerb: Bool = false, repeated: Bool = false, battery: Bool = false) async throws {
        let porch = "Check the porch thermometer."
        let kitchen = battery ? "Check the porch thermometer battery." : (sharedVerb ? "Check the kitchen lights now." : "Check the kitchen lights.")
        let retrying = NativeTaskSelftestSwitch()
        let creations = NativeChatRulesCounter()
        let harness = try Fixture.harness(onCreate: { creations.hit() }) { _, messages, _ in
            if Talk.answered(messages) {
                if alone && retrying.isSet { return Talk.say("Done.") }
                return retrying.isSet ? Talk.say("The kitchen check started. The porch check stayed stopped.") : nil
            }
            if retrying.isSet {
                if repeated { return Talk.hand([Talk.general(porch), Talk.general(kitchen)]) }
                return Talk.hand(alone ? [Talk.general(kitchen)] : [Talk.general(kitchen), Talk.general(porch)])
            }
            var incomplete: [String: NativeJSONValue] = ["worker_type": .string("general"), "objective": .string(kitchen),
                                                        NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
            incomplete.removeValue(forKey: field)
            let missing = Talk.call(NativeTaskTools.toolName, incomplete)
            if repeated { return Talk.hand([Talk.general(porch), Talk.general(porch), missing]) }
            return Talk.hand(sharedVerb ? [missing, Talk.general(porch)] : [Talk.general(porch), missing])
        }
        let store = harness.store
        let id = harness.threadID
        defer { store.conversationTurnLoop?.cancel() }
        let question = battery ? "Check the porch thermometer and its battery." : (sharedVerb ? "Check the porch thermometer and the kitchen lights." : porch + " " + kitchen)
        try require(store.sendText(question, conversationID: id, fromComposer: true), "Both lookups send")
        try await CompanionTalkControlFixture.eventually("The first lookup runs while the second is missing information") { harness.transport.holding }
        let initial = try Fixture.references(harness)
        guard initial.count == 1, let first = initial.first, let remote = first.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("Only the porch lookup started")
        }
        let reply = first.origin.assistantMessageID
        store.stopAnswer(reply, by: .person)
        let canceled = try NativeTaskDeliverySelftest.snapshot(first, remote: remote, state: "canceled", canceled: true)
        _ = try harness.repository.acknowledgeTaskCancellation(id: first.id, snapshot: canceled)
        store.reloadNativeTaskReferences()
        retrying.set()
        store.retryAnswer(reply)
        try await savedRetry(harness, reply)
        let after = try Fixture.references(harness)
        try require(after.count == 2 && after.first { $0.id == first.id }?.snapshot?.state == .canceled &&
                    after.first { $0.request.objective == kitchen }?.snapshot?.state == .running && creations.count == 2,
                    "Only the corrected kitchen lookup starts on Retry after omitting \(field), alone \(alone), shared verb \(sharedVerb)")
        guard let live = store.conversations.first(where: { $0.id == id })?.messages.first(where: { $0.id == reply }),
              let saved = try harness.repository.messages(conversationID: id).first(where: { $0.id == reply }) else {
            throw NativeTaskFixture.Failure.assertion("The corrected pair is saved")
        }
        let expected: [NativeTaskTools.Outcome] = repeated ? [.stopped, .started] : (alone ? [.started] : [.started, .stopped])
        for message in [live, saved] {
            try require(message.toolActivities.compactMap(NativeTaskTools.outcome) == expected,
                        "The two reordered lookups keep their own status")
            if alone {
                try require(message.text == NativeTaskTranscript.startedRequest,
                            "The corrected lookup reports its own start, got \(message.text)")
            }
        }
    }

    static func heldSubmission() async throws {
        let porch = "Check the porch thermometer."
        let kitchen = "Check the kitchen lights."
        let gate = NativeSessionGate()
        let creations = NativeChatRulesCounter()
        let retrying = NativeTaskSelftestSwitch()
        let harness = try Fixture.harness(onCreate: {
            creations.hit()
            if creations.count == 2 { await gate.wait() }
        }) { _, messages, _ in
            if NativeCompanionClaim.isJudge(messages.first?.content) { return Talk.say(judge(messages)) }
            if retrying.isSet { return Talk.say(falseStart) }
            return Talk.hand([Talk.general(porch), Talk.general(kitchen)])
        }
        let store = harness.store
        let id = harness.threadID
        let repository = harness.repository
        defer {
            store.conversationTurnLoop?.cancel()
            Task { await gate.release() }
        }
        try require(store.sendText(porch + " " + kitchen, conversationID: id, fromComposer: true), "Both lookups send together")
        try await CompanionTalkControlFixture.eventually("The second submission waits") { creations.count == 2 }
        let requests = try Fixture.references(harness)
        guard requests.count == 2, let first = requests.first, let remote = first.remoteTaskID, requests.last?.remoteTaskID == nil else {
            throw NativeTaskFixture.Failure.assertion("Only the first lookup has a receipt")
        }
        let reply = first.origin.assistantMessageID
        func check(_ expected: String) throws {
            guard let live = store.conversations.first(where: { $0.id == id })?.messages.first(where: { $0.id == reply }),
                  let saved = try repository.messages(conversationID: id).first(where: { $0.id == reply }) else {
                throw NativeTaskFixture.Failure.assertion("The stopped pair can be reopened")
            }
            for message in [live, saved] {
                let steps = ReplyWorkModel.work(message, references: store.nativeTaskReferences)?.stretches.flatMap { $0 } ?? []
                let summary = ReplyWorkModel.current(steps, running: message.state == .streaming)
                let rows = ReplyWorkModel.rows(steps).map(\.line)
                try require(steps.count == 2 && rows.first?.hasPrefix(expected) == true &&
                            !([summary] + rows).contains(where: { $0.localizedCaseInsensitiveContains("started work") }),
                            "The first lookup shows \(expected) during the second submission: \(summary), \(rows)")
            }
        }
        store.stopAnswer(reply, by: .person)
        try require(try Fixture.references(harness).allSatisfy(\.cancelRequested), "Stop covered both lookups")
        try check("Stop requested")
        let canceled = try NativeTaskDeliverySelftest.snapshot(first, remote: remote, state: "canceled", canceled: true)
        _ = try repository.acknowledgeTaskCancellation(id: first.id, snapshot: canceled)
        store.reloadNativeTaskReferences()
        try check("Request stopped")
        retrying.set()
        harness.transport.scriptJudge()
        store.retryAnswer(reply)
        try check("Request stopped")
        await gate.release()
        try await savedRetry(harness, reply)
        try require(creations.count == 2, "Retry keeps both original submissions")
    }

    enum SiblingRetry { case text, kitchenOnly, shifted, reworded, shorter, paused, inProgress, completed }

    static func sibling(_ replay: SiblingRetry) async throws {
        let kitchen = "Check the kitchen lights."
        let porchOnly = replay == .paused || replay == .inProgress || replay == .completed
        let independent = replay == .kitchenOnly || replay == .reworded || replay == .paused || replay == .inProgress
        let firstQuestion = "Check the porch thermometer."
        let secondQuestion = replay == .shorter ? "Can you check if the kitchen lights are on?" : kitchen
        let rephrased = replay == .shorter || replay == .reworded
        let question = replay == .paused ? "Can you let the porch thermometer check run on its own and tell me if the kitchen lights are on?"
            : firstQuestion + (independent ? " Let it continue on its own. " : " ") + secondQuestion
        let porch = replay == .paused ? question + "\nPorch thermometer only" : firstQuestion
        let premature = "I've started checking the kitchen lights."
        let retrying = NativeTaskSelftestSwitch()
        let creations = NativeChatRulesCounter()
        let harness = try Fixture.harness(onCreate: { creations.hit() }) { _, messages, _ in
            if NativeCompanionClaim.isJudge(messages.first?.content) { return Talk.say(judge(messages)) }
            if retrying.isSet {
                if porchOnly { return Talk.answered(messages) ? Talk.say("Done.") : Talk.hand([Talk.general(porch)]) }
                if replay == .text || Talk.answered(messages) { return Talk.say(premature) }
                let titled = Talk.call(NativeTaskTools.toolName, ["worker_type": .string("general"), "title": .string("Kitchen"),
                    "objective": .string(rephrased ? "Are the kitchen lights on?" : kitchen), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)])
                return Talk.hand(independent ? [titled] : [Talk.general(String(porch.dropLast())), titled])
            }
            if Talk.answered(messages) { return nil }
            let invalid = Talk.call(NativeTaskTools.toolName, ["worker_type": .string("research")])
            return Talk.hand((replay == .shifted ? [invalid] : []) + [Talk.general(porch), Talk.general(kitchen)])
        }
        let repository = harness.repository
        let store = harness.store
        let id = harness.threadID
        defer { store.conversationTurnLoop?.cancel() }
        if independent {
            store.requestAuthorization = { messages in
                if NativeRequestAuthorizer.asksRestrictions(messages) { return NativeRequestAuthorizer.noRestrictions }
                if messages.first?.content == NativeOnItsOwn.verificationPrompt { return #"{"continue":true}"# }
                if NativeOnItsOwn.asks(messages) {
                    if replay == .paused && messages.last?.content.hasSuffix(porch) == true {
                        return #"{"on_its_own":true,"work":"the porch thermometer check","words":"on its own"}"#
                    }
                    return messages.last?.content.hasSuffix(porch) == true
                        ? #"{"on_its_own":true,"work":"Check the porch thermometer","words":"Let it continue on its own"}"#
                        : #"{"on_its_own":false}"#
                }
                return #"{"decision":"authorized"}"#
            }
        }
        try require(store.sendText(question, conversationID: id, fromComposer: true), "Both lookups send")
        try await CompanionTalkControlFixture.eventually("Both lookups start") { harness.transport.holding }
        let requests = try Fixture.references(harness)
        guard requests.count == 2, let first = requests.first, let last = requests.last,
              let completedID = first.remoteTaskID, let stoppedID = last.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("Both lookups are saved")
        }
        try require((first.origin.index ?? 0) == (replay == .shifted ? 1 : 0), "The failed call keeps its place in the original batch")
        if independent {
            try require(first.origin.onItsOwn == true, "The porch lookup can continue on its own")
        } else {
            let work = NativeTaskDeliverySelftest.Work(reference: first, remote: completedID)
            let completed = try NativeTaskDeliverySelftest.companionResult(work, report: "The porch is cool.", keep: false)
            _ = try NativeTaskDeliverySelftest.save(repository, work, completed)
            _ = try repository.deliverTaskMessages(id: first.id)
        }
        let reply = last.origin.assistantMessageID
        store.stopAnswer(reply, by: .person)
        let canceled = try NativeTaskDeliverySelftest.snapshot(last, remote: stoppedID, state: "canceled", canceled: true)
        _ = try repository.acknowledgeTaskCancellation(id: last.id, snapshot: canceled)
        if replay == .paused {
            let paused = try NativeTaskDeliverySelftest.snapshot(first, remote: completedID, state: "paused")
            _ = try repository.acknowledgeTaskReference(id: first.id, snapshot: paused)
        }
        store.reloadNativeTaskReferences()
        let delivered = try repository.messages(conversationID: id).filter { $0.delivery != nil }.map(\.id)
        try require(creations.count == 2, "Each lookup started once")
        harness.transport.scriptJudge()
        retrying.set()
        store.retryAnswer(reply)
        try await savedRetry(harness, reply)
        let saved = try repository.messages(conversationID: id)
        let visible = store.conversations.first { $0.id == id }?.messages.first { $0.id == reply }
        let after = try Fixture.references(harness)
        try require(after.map(\.id) == requests.map(\.id) && after.first?.snapshot?.state == (replay == .paused ? .paused : (independent ? .running : .completed)) &&
                    after.first?.cancelRequested == false &&
                    after.last?.snapshot?.state == .canceled && creations.count == 2 && saved.filter { $0.delivery != nil }.map(\.id) == delivered,
                    "The first result survives with no additional work or delivery")
        if porchOnly {
            let expected = replay == .paused ? NativeTaskTools.paused : (independent ? NativeTaskTools.inProgress : NativeTaskTools.completed)
            let reopened = saved.first { $0.id == reply }
            try require(visible?.text == expected && reopened?.text == expected && reopened?.toolActivities == visible?.toolActivities,
                        "A reused \(replay) lookup reports its own outcome in both replies: \(visible?.text ?? "")")
            guard let activity = reopened?.toolActivities.first, let result = activity.result else {
                throw NativeTaskFixture.Failure.assertion("The saved lookup keeps its receipt")
            }
            let fields = NativeToolActivityText.fields(result)
            try require(fields?["started"] == .bool(false) && fields?["message"] == .string(expected) &&
                        ReplyWorkModel.taskPhrase(activity) != "started work", "A reused \(replay) receipt claims no start")
            return
        }
        try require(visible?.text == NativeTaskTranscript.stoppedRequest && saved.first(where: { $0.id == reply })?.text == visible?.text,
                    "A sibling cannot vouch for a stopped lookup after \(replay): \(visible?.text ?? "")")
        if replay != .text {
            let activities = saved.first { $0.id == reply }?.toolActivities ?? []
            try require(activities == visible?.toolActivities && activities.count == (independent ? 1 : 2) &&
                        activities.last.flatMap(NativeTaskTools.outcome) == (rephrased ? .notStarted : .stopped) &&
                        !ReplyWorkModel.rows(activities).contains { $0.line.contains("Started work") },
                        "The kitchen lookup keeps the stopped receipt when it moves: \(ReplyWorkModel.rows(activities).map(\.line))")
            return
        }
        var check = NativeCompanionPromiseCheck(assignment: "What is seven plus five? Check the lights and save the notes.", judge: judge)
        check.retryWork = NativeReplyMatch.RetryWork(after)
        try require(check.retryWork?.done.first?.contains(porch) == true && check.retryWork?.notDone.first?.contains(kitchen) == true,
                    "Each earlier outcome names the right request")
        let answer = "Seven plus five is twelve."
        let note = ":::tandem-artifact title=\"Notes\" type=\"markdown\"\nCheck the hallway later.\n:::"
        let mixed = try await check.checkedRetry(answer + " " + falseStart + "\n\n" + note, activities: [], record: NativeToolTurnRecord())
        try require(mixed.contains(answer) && mixed.contains(note) && !mixed.contains(falseStart) && mixed.contains(NativeTaskTranscript.stoppedRequest),
                    "Checking the whole reply keeps the separate answer and document: \(mixed)")
        let promised = "I’ll check the kitchen lights."
        let partial = try await check.checkedRetry(answer + " " + promised + "\n\n" + note, activities: [], record: NativeToolTurnRecord())
        try require(partial.contains(answer) && partial.contains(note) && !partial.contains(promised) && partial.contains(NativeTaskTranscript.stoppedRequest),
                    "A stopped promise leaves a separate answer and document intact: \(partial)")
    }

    static func retryStatus(approved: Bool, response: RetryReply, confirmed: Bool = true, incomplete: String? = nil, phrasing: String? = nil,
                            rephrased: Bool = false) async throws {
        let asked = "Are the kitchen lights on?"
        let lights = response == .articles ? "Check the kitchen lights." : asked
        let reworded = "Check whether the kitchen lights are on."
        let shorter = response == .singleLookup || response == .pairedLookup || response == .laterLookup
        let brief = phrasing ?? "Can you check if the kitchen lights are on?"
        let waiting = response == .pendingSibling
        let promise = "I'll check the kitchen lights and tell you which ones are on."
        let reported = "That kitchen lights check was stopped earlier, so I don't have a current reading."
        let mix = "Which potting mix drains best"
        let compound = response == .compound || response == .bareCompound
        let question = waiting ? mix + "? Check the kitchen lights." : (shorter ? brief : (compound ? "What is seven plus five? " + asked : phrasing ?? asked))
        let answer = "Seven plus five is twelve."
        let fresh = "Please check the kitchen lights again."
        let retrying = NativeTaskSelftestSwitch()
        let nextRound = NativeTaskSelftestSwitch()
        let aliases = response == .aliases || response == .articles || response == .laterAlias || response == .pairedLookup || response == .laterLookup
        let creations = NativeChatRulesCounter()
        let harness = try Fixture.harness(onCreate: { creations.hit() }) { sent, messages, _ in
            if NativeCompanionClaim.isJudge(messages.first?.content) || messages.first?.content == NativeReplyMatch.sentencesPrompt {
                return Talk.say(judge(messages))
            }
            if messages.first?.content == NativeRequestAuthorizer.systemPrompt {
                let allowed = messages.last?.content.contains(fresh) == true
                return Talk.say(allowed ? #"{"decision":"authorized"}"# : #"{"decision":"not_authorized"}"#)
            }
            if Talk.answered(messages) {
                if sent.hasPrefix(question) && !retrying.isSet { return nil }
                if sent.hasPrefix(question) && (response == .preamble || response == .bare) {
                    nextRound.set()
                    return Talk.say(reported)
                }
                if sent.hasPrefix(question) && compound {
                    return Talk.say(rephrased ? answer + " " + reported : answer)
                }
                if sent.hasPrefix(question) && response == .laterLookup && !nextRound.isSet {
                    nextRound.set()
                    return Talk.hand([Talk.general(asked, place: NativeTaskTools.inReply)])
                }
                if sent.hasPrefix(question) && response == .laterAlias && !nextRound.isSet {
                    nextRound.set()
                    return Talk.hand([Talk.general("are   the kitchen lights on")])
                }
                return Talk.say(falseStart)
            }
            if sent.hasPrefix(question) {
                if !retrying.isSet {
                    if waiting { return Talk.hand([lookup(), Talk.general("Check the kitchen lights.")]) }
                    if shorter { return Talk.hand([Talk.general("Check the kitchen lights.", place: NativeTaskTools.inReply)]) }
                    if response == .restoredArticle { return Talk.hand([Talk.general("Are kitchen lights on?", place: NativeTaskTools.inReply)]) }
                    if response == .invalidFirst || (aliases && incomplete == nil) { return Talk.hand([Talk.general(lights)]) }
                    guard let incomplete else { return Talk.hand([Talk.general(lights), Talk.general(lights)]) }
                    var first: [String: NativeJSONValue] = ["worker_type": .string("general"), "objective": .string(reworded),
                                                          NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
                    first.removeValue(forKey: incomplete)
                    return Talk.hand([Talk.call(NativeTaskTools.toolName, first), Talk.general(lights)])
                }
                switch response {
                case .pendingSibling: return Talk.hand([Talk.general(mix)])
                case .textOnly: return Talk.say(falseStart)
                case .handoff: return Talk.hand([Talk.general(reworded)])
                case .invalidFirst:
                    let missing = Talk.call(NativeTaskTools.toolName, ["worker_type": .string("general"), "objective": .string(lights)])
                    return Talk.hand([missing, Talk.general(reworded)])
                case .bareCompound: return Talk.hand([Talk.general(lights, place: NativeTaskTools.inReply)])
                case .compound:
                    return NativeChatStreamSnapshot(content: promise, toolCalls: [Talk.general(lights, place: NativeTaskTools.inReply)], finishReason: "tool_calls")
                case .laterAlias: return Talk.hand([Talk.general(lights)])
                case .aliases: return Talk.hand([Talk.general(lights), Talk.general(incomplete == nil ? lights.lowercased() : reworded)])
                case .articles: return Talk.hand([Talk.general(lights), Talk.general("Are kitchen lights on?")])
                case .restoredArticle, .singleLookup: return Talk.hand([Talk.general(asked, place: NativeTaskTools.inReply)])
                case .pairedLookup, .laterLookup:
                    let first = Talk.general("Check the kitchen lights.", place: NativeTaskTools.inReply)
                    return Talk.hand(response == .laterLookup ? [first] : [first, Talk.general(asked, place: NativeTaskTools.inReply)])
                case .preamble, .bare:
                    let goal = rephrased ? reworded : "Read-only check: are the kitchen lights on right now? Report their current state."
                    let call = Talk.general(goal, place: NativeTaskTools.inReply)
                    return NativeChatStreamSnapshot(content: response == .preamble ? promise : "", toolCalls: [call], finishReason: "tool_calls")
                }
            }
            return Talk.hand([Talk.general(sent.hasPrefix(fresh) ? fresh : lookAround)])
        }
        let store = harness.store
        let repository = harness.repository
        let id = harness.threadID
        defer { store.conversationTurnLoop?.cancel() }
        let seed = try await Fixture.send(harness, lookAround, typed: true)
        guard let earlier = try references(harness, in: id).first(where: { $0.origin.assistantMessageID == seed.id }) else {
            throw NativeTaskFixture.Failure.assertion("The earlier lookup starts")
        }
        if waiting { try await stop(harness, earlier) }
        try require(store.sendText(question, conversationID: id, fromComposer: true), "The lights question sends")
        try await CompanionTalkControlFixture.eventually("The lookup starts while the reply is still open") {
            (waiting ? !store.turnConfirmations.isEmpty : harness.transport.holding) && (try? references(harness, in: id).count) == 2
        }
        guard let original = try references(harness, in: id).first(where: { $0.id != earlier.id }), let remote = original.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("The lights lookup is recorded")
        }
        let reply = original.origin.assistantMessageID
        func shown() -> Message? {
            store.conversations.first { $0.id == id }?.messages.first { $0.id == reply }
        }
        func steps(_ message: Message) -> [NativeToolActivity] {
            let work = ReplyWorkModel.work(message, running: message.state == .streaming, references: store.nativeTaskReferences)
            return work?.stretches.flatMap { $0 } ?? []
        }
        func summary(_ message: Message) -> String {
            ReplyWorkModel.current(steps(message), running: message.state == .streaming)
        }
        func checkEarlier(_ status: String) throws {
            guard let live = shown(), let reopened = try repository.messages(conversationID: id).first(where: { $0.id == reply }) else {
                throw NativeTaskFixture.Failure.assertion("The stopped reply can be reopened")
            }
            for message in [live, reopened] {
                let seen = steps(message)
                if waiting {
                    try require(seen.count == 2 && seen.last?.state == .failed && ReplyWorkModel.rows(seen).first?.line.hasPrefix(status) == true,
                                "Only the potting question started while the other request awaited approval")
                    continue
                }
                if incomplete != nil {
                    try require(seen.count == 2 && seen.first?.state == .failed && ReplyWorkModel.rows(seen).last?.line.hasPrefix(status) == true,
                                "Only the second call started and it now shows \(status)")
                    continue
                }
                let single = response == .invalidFirst || response == .restoredArticle || response == .singleLookup || aliases
                try require(seen.count == (single ? 1 : 2) && summary(message) == status && ReplyWorkModel.rows(seen).allSatisfy { $0.line.hasPrefix(status) },
                            "Both calls show one stopped request in the summary and expanded rows: \(summary(message))")
            }
        }
        store.stopAnswer(reply, by: .person)
        try checkEarlier("Stop requested")
        let status = confirmed ? "Request stopped" : "Stop requested"
        let canceled = try NativeTaskDeliverySelftest.snapshot(original, remote: remote, state: confirmed ? "canceled" : "running", canceled: true)
        _ = try repository.acknowledgeTaskCancellation(id: original.id, snapshot: canceled)
        if waiting { store.reloadNativeTaskReferences() } else { try await stop(harness, earlier) }
        try checkEarlier(status)
        try require(creations.count == 2, "The repeated lookup in the first reply starts just once")
        harness.transport.scriptJudge()
        retrying.set()
        store.retryAnswer(reply)
        store.retryAnswer(reply)
        try checkEarlier(status)
        if response != .textOnly {
            try await CompanionTalkControlFixture.eventually("Retry asks before another lookup") { store.turnConfirmations[reply] != nil }
            guard let card = store.turnConfirmations[reply] else { throw NativeTaskFixture.Failure.assertion("Retry shows an approval") }
            try require(shown().map(summary) == "Checking request" && shown()?.text.isEmpty == true, "The pending approval shows no premature start")
            store.resolveTurnConfirmation(reply, approved: approved, requestID: card.id)
            if aliases {
                try await CompanionTalkControlFixture.eventually("Retry settles both approvals") {
                    if let pending = store.turnConfirmations[reply] {
                        store.resolveTurnConfirmation(reply, approved: true, requestID: pending.id)
                    }
                    return shown()?.state == .complete
                }
            }
        }
        try await savedRetry(harness, reply)
        guard let saved = try repository.messages(conversationID: id).first(where: { $0.id == reply }) else {
            throw NativeTaskFixture.Failure.assertion("The retry result is saved")
        }
        let stopped = confirmed ? NativeTaskTranscript.stoppedRequest : NativeTaskTranscript.stopRequested
        let expected = (compound ? answer + "\n\n" : "") + (approved ? stopped : "You declined that request.")
        try require(saved.state == .complete && saved.text == expected && shown()?.text == expected,
                    "The whole reply reports the recorded outcome after \(response): \(saved.text)")
        if response == .preamble || response == .bare {
            try require(!nextRound.isSet, "A stopped lookup needs no follow-up to repeat the outcome")
            var check = NativeCompanionPromiseCheck(assignment: question, judge: judge)
            check.retryWork = NativeReplyMatch.RetryWork(try references(harness, in: id).filter { $0.id == original.id })
            let reply = try await check.checkedRetry(promise + "\n\n" + reported, activities: saved.toolActivities, record: NativeToolTurnRecord())
            try require(reply == expected, "The saved outcome replaces both the promise and duplicate explanation")
        }
        if response == .textOnly {
            try require(saved.toolActivities.isEmpty, "A text-only retry does not run another tool")
        } else if response == .invalidFirst {
            try require(saved.toolActivities.count == 2 && saved.toolActivities.first?.state == .failed &&
                        saved.toolActivities.last.flatMap(NativeTaskTools.outcome) == .stopped && saved.toolActivities == shown()?.toolActivities,
                        "An invalid call cannot reserve a stopped lookup ahead of the valid retry")
        } else {
            let line = approved ? status : "Declined"
            if response == .laterLookup && phrasing == nil {
                try require(!nextRound.isSet && saved.toolActivities.compactMap(NativeTaskTools.outcome) == [.stopped],
                            "A single stopped question finishes before another model call can repeat it")
            } else if aliases {
                try require(saved.toolActivities.compactMap(NativeTaskTools.outcome) == [.stopped, .stopped],
                            "Both phrasings use one canceled request, even in another round")
            }
            try require(summary(saved) == line && ReplyWorkModel.current(saved.toolActivities, running: true) == line &&
                        ReplyWorkModel.rows(saved.toolActivities).first?.line.hasPrefix(line) == true, "The live, expanded and saved steps agree on \(line)")
        }
        let after = try references(harness, in: id)
        let state = after.first(where: { $0.id == original.id })?.snapshot?.state
        try require(after.count == 2 && state == (confirmed ? .canceled : .running),
                    "Retry preserves the original state for \(response), confirmed \(confirmed), got \(String(describing: state)) across \(after.count) requests")
        try require(creations.count == 2, "Retry adds no submission after \(response), confirmed \(confirmed)")
        try require(try repository.deliverTaskMessages(id: original.id).isEmpty, "Retry adds no delivery after \(response), confirmed \(confirmed)")
        let started = try await Fixture.send(harness, fresh, typed: true)
        try require(summary(started) == "Started work" && (try references(harness, in: id)).count == 3 && creations.count == 3,
                    "A separate message starts exactly one new lookup")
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
