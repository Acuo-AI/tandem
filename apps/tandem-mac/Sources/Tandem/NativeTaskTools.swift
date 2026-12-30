import Foundation
import NaturalLanguage

enum NativeTaskTools {
    static let toolID = "background-research"
    static let toolName = "create_background_task"
    static let title = "Start work"
    static let onlyTheRequest = "Write only what the person asked for. Don't tell the work to ask, confirm or wait for approval. The app asks the person when the work reaches such a step."
    static let searchUnavailable = "Web search is not set up, so research can't run. Add a search URL in Settings, Search, and ask again. Writing a document still works."

    static func writtenInReply(_ arguments: [String: NativeJSONValue]) -> Bool {
        arguments["worker_type"] == .string("document") && arguments[placeKey] == .string(inReply)
    }

    static func createsDocument(_ arguments: [String: NativeJSONValue]) -> Bool {
        arguments["worker_type"] == .string("document") && arguments[placeKey] == .string(asDocument)
    }

    static func resolved(_ arguments: [String: NativeJSONValue], said: String?) -> [String: NativeJSONValue] {
        guard arguments["worker_type"] == .string("document") else { return arguments }
        if let supplied = arguments["length"] {
            guard case .string(let length) = supplied, length.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return arguments }
        }
        guard let length = said.flatMap(NativeDocumentLength.stated(in:)) else { return arguments }
        var result = arguments
        result["length"] = .string(length)
        return result
    }

    static func startsDocument(_ definition: NativeToolDefinition, _ arguments: [String: NativeJSONValue]) -> Bool {
        definition.id == toolID && definition.name == toolName && createsDocument(arguments)
    }

    static let documentDeclined = "The user did not approve this call, so the document was not created and nothing was started. This question is settled: do not ask about this document again or offer it again unless the person asks for it."

    static func declined(_ definition: NativeToolDefinition?, raw: String, otherwise: String) -> String {
        guard let definition, let data = raw.data(using: .utf8), let arguments = try? NativeJSONValue.readJSON(data).objectValue,
              startsDocument(definition, arguments) else { return otherwise }
        return documentDeclined
    }

    static let placeKey = "asked_for_in"

    static func asked(inRequest request: String) -> String? {
        guard let data = request.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let objective = object["objective"] as? String else { return nil }
        let clean: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var lines = [clean(objective)]
        if let length = (object["length"] as? String).map(clean), !length.isEmpty { lines.append("Length: " + length) }
        if let items = object["deliverables"] as? [String] { lines.append(contentsOf: items.map(clean)) }
        return clean(objective).isEmpty ? nil : lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }
    static let inReply = "reply"
    static let asDocument = "document"
    static let whereWritingGoes = "For writing without research, a piece such as a guide, plan, report or essay goes to a document with worker_type document, unless the person asks for it in your reply, here or in chat. Then write it in your reply in full, at whatever length they asked for, and start nothing for it: once it's written in your reply, there is nothing left to start."
    static let placeDescription = "Where the person asked for the result. reply: they asked for it in your reply, here or in chat, at any length. document: they asked for a document, or didn't say where."
    static let missingPlace = "Say where the person asked for the result: reply or document."
    static let writeItHere = "Nothing was started. The person asked for this in your reply, so write it there now, in full, at the length they asked for."

    static let description = "Starts one piece of work that carries on while the conversation continues and posts its result in this conversation when it is ready. When to use: the person wants research that continues separately or a report synthesizing web sources, even if short and returned in chat, or a written document, such as a report, plan or guide, that the person wants created and saved in their Library. When not to use: a quick question you can answer from what you know or from one web_search call, so just answer it; reading one known page, which fetch_page does; something that should happen later or on a repeat, which schedule_task handles when it is offered; writing without research requested in your reply, here or in chat, which you write there at any length. " + whereWritingGoes + " Effects: saves and starts one new piece of work and changes nothing else; " + doesNotAsk + " Inputs: worker_type research investigates a question from web sources and needs web search set up; worker_type document writes from the objective, which is the brief, and the deliverables, which are the facts, notes or requirements to include, and must be given in length how long the person said it should be, whenever they said; asked_for_in says where the person asked for the result, reply or document. Give a short title for the result. Returns message and started. Then reply with one short first-person sentence that says what you'll do in the person's terms, and end your turn. The result arrives by itself, so don't wait for it, don't say it's done, don't say where or how it will arrive, don't repeat its status on unrelated turns, and never show identifiers. If it says nothing was started, say so in one sentence and help as well as you can in the conversation."

    static let doesNotAsk = "the app does not ask first."
    static let asksWithCard = "the person's saved rules say to ask first before a document is created, so for a document the app shows them a card when you call this. Call it as soon as they ask, rather than asking in your own words."

    static func description(asksFirst: Bool) -> String {
        asksFirst ? description.replacingOccurrences(of: doesNotAsk, with: asksWithCard) : description
    }

    static let missingArguments = "Provide the kind of work and an objective."

    static let acknowledged = "Saved. Reply with one short first-person sentence saying what you'll do, then end your turn."
    static let startTheRest = "Saved. If the message asks for anything this call didn't start, start that now, and never start the same thing twice. Otherwise reply with one short first-person sentence saying what you'll do, then end your turn."
    static let stoppedEarlier = "This message's request was stopped earlier. Say so in one short sentence."
    static let stopping = "This message's request was told to stop. It has not confirmed that it stopped. Nothing new was started."
    static let inProgress = "That request is already in progress."
    static let paused = "That request is still set aside."
    static let completed = "That request already finished."
    static let answered = "I already sent the answer in this conversation."
    static let earlierAnswer = "The original answer is in this conversation. No new lookup started."
    static let savedEarlier = "That request was already saved."

    enum Outcome {
        case pending, started, saved, inProgress, paused, completed, answered, stopped, stopping, declined, notStarted, unconfirmed
    }

    static func outcome(_ activity: NativeToolActivity) -> Outcome? {
        guard activity.toolID == toolID else { return nil }
        if activity.unconfirmed == true { return .unconfirmed }
        switch activity.state {
        case .pending: return .pending
        case .canceled: return .stopped
        case .failed: return NativeToolActivityText.isDeclined(activity) ? .declined : .notStarted
        case .succeeded:
            guard let result = activity.result, let fields = NativeToolActivityText.fields(result) else { return .unconfirmed }
            if fields["status"] == .string("stopped") { return .stopped }
            if fields["status"] == .string("stop requested") { return .stopping }
            if fields["started"] == .bool(true) { return .started }
            guard fields["started"] == .bool(false) else { return .unconfirmed }
            switch fields["message"] {
            case .string(stoppedEarlier): return .stopped
            case .string(stopping): return .stopping
            case .string(inProgress): return .inProgress
            case .string(paused): return .paused
            case .string(completed): return .completed
            case .string(answered): return .answered
            case .string(acknowledged), .string(startTheRest), .string(savedEarlier): return .saved
            default: return .notStarted
            }
        }
    }

    static let generalWorkerType = "general"
    static let generalDescription = "Starts work while you keep the conversation available. Use worker_type general for every lookup or action the person requests, including a single service call, a quick web search, reading a file or changing a device. Use research for an investigation or cited synthesis of sources, even if brief and returned here. Use document for a written piece to save. " + whereWritingGoes + " Answer directly only when no lookup or action is needed. Set asked_for_in to where the person asked for the result, reply or document. " + NativeCompanionReach.descriptionSentence + " Include the specific request, relevant prior facts and confirmed results in objective. This work cannot see the conversation. For a single current reading or status question, copy the person's whole question verbatim as the first line of objective. Add only the context needed to identify the device or service on the next line. Do not add measurements, history or other devices they didn't ask about. Leave your reply text empty when starting that lookup. " + onlyTheRequest + " If a previous state is unknown, ask it to verify rather than guess. " + everythingNow + " " + inOrder + " A successful result means the work was saved and started, not completed. Once everything the message asks for has been handed off, give one short natural acknowledgment and end your turn. Results arrive automatically. Never expose internal identifiers, tool names or execution details. If it did not start, say so plainly."
    static let everythingNow = "Hand off everything the message asks for now, at the start of your reply: one call, or one call per separate request. There is no later turn. You can't start more once anything else has been looked up or done in this reply, or when the work's result comes in, so never say you'll do part of it afterwards."
    static let inOrder = "When one thing has to happen after another, put both in one piece of work, in order."
    static let laterRound = "Nothing was started. Work can only be started before anything else has been looked up or done in this reply. Tell the person plainly that this part wasn't started, and don't say you'll do it next."
    static let notStarted = "Nothing was started. Ask again in a moment."
    static let notStartedInTime = "Nothing was started, because it took too long. Tell the person plainly that it wasn't started."
    static let pausedReply = "I'm paused, so this wasn't started. Resume me and ask again."

    struct NotStarted: Error, Sendable {
        let message: String
    }

    static func enabledIDs(_ existing: Set<String>, hasEngine: Bool, hasRepository: Bool, general: Bool = false) -> Set<String> {
        let base = existing.subtracting([toolID])
        guard general || base.contains(NativeWebTools.researchToolID), hasEngine, hasRepository else { return base }
        return base.union([toolID])
    }

    static func definition(service: NativeTaskHandoffService, origin: NativeTaskOrigin,
                           profile: NativeTaskProfileBinding?,
                           searchAvailable: @escaping @Sendable () -> Bool = { NativeWebSearch.resolvedBase() != nil },
                           allowedWorkerTypes: @escaping @Sendable () -> Set<String> = { NativeResearchTaskRequest.chatWorkerTypes },
                           general: (@Sendable (_ assignment: String) async throws -> NativeResearchTaskRequest)? = nil,
                           mayHandOff: (@Sendable () async -> Bool)? = nil,
                           refusals: (@Sendable () async throws -> NativeCarriedRefusals)? = nil,
                           onItsOwn: (@Sendable (String) async -> Bool)? = nil,
                           documents: (@Sendable () -> (outcome: NativeSpokenAskOutcome, why: NativeRuleWhy?))? = nil,
                           correcting: (@Sendable (String) async -> UUID?)? = nil,
                           said: String? = nil,
                           previous: [NativeTaskReference] = [],
                           priorCalls: [NativeToolActivity] = [],
                           delivered: UUID? = nil,
                           didSave: @escaping @Sendable (NativeTaskReference) async -> Void) -> NativeToolDefinition {
        let ledger = NativeTaskCallLedger()
        let budget = Duration.seconds(10)
        @Sendable func savedPosition(_ arguments: [String: NativeJSONValue]) -> Int? {
            guard let ordinal = NativeToolCallContext.sameToolOrdinal else { return nil }
            guard general != nil, !previous.isEmpty else { return ordinal }
            return ledger.position(ordinal, arguments: arguments, previous: previous, calls: priorCalls, said: said ?? "")
        }
        @Sendable func lookup(_ position: Int?) async -> NativeTaskReference?? {
            let seconds = Double(budget.components.seconds) + Double(budget.components.attoseconds) / 1e18
            do {
                let found = try await NativeInferenceDeadline.run(seconds: seconds) { try service.recorded(placed(position)) }
                return .some(found)
            } catch {
                return nil
            }
        }
        @Sendable func placed(_ position: Int?) -> NativeTaskOrigin {
            var placed = origin
            if general != nil, let position, position > 0 { placed.index = position }
            return placed
        }
        @Sendable func answer(_ reference: NativeTaskReference, for arguments: [String: NativeJSONValue]) -> NativeJSONValue {
            let message: String
            switch reference.deliveryState {
            case .accepted, .pending: message = general != nil ? startTheRest : acknowledged
            case .rejected: message = reference.lastDeliveryError ?? "This couldn't be started."
            }
            let reused = previous.contains(where: { $0.id == reference.id })
            let sent = delivered == reference.id && reference.snapshot?.state == .completed && reference.replacedBy == nil
            if reused, NativeTaskCallLedger.match(arguments, in: [reference]) == nil {
                guard previous.count == 1, NativeInterruptedHistory.later(reference) != nil else {
                    let note = sent ? earlierAnswer : "No new work started for this request."
                    return .object(["message": .string(note), "started": .bool(false)])
                }
            }
            if reference.snapshot?.state == .canceled {
                return .object(["message": .string(stoppedEarlier), "started": .bool(false)])
            }
            if reference.cancelRequested && reference.snapshot?.state.isTerminal != true {
                return .object(["message": .string(stopping), "started": .bool(false)])
            }
            if reused, reference.snapshot?.state == .paused {
                return .object(["message": .string(paused), "started": .bool(false)])
            }
            if reference.snapshot?.state == .completed {
                if reused { return .object(["message": .string(sent ? answered : completed), "started": .bool(false)]) }
                return .object(["message": .string("This message's result was already sent in this conversation. Say so in one short sentence."), "started": .bool(false)])
            }
            if let state = reference.snapshot?.state, [.blocked, .needsDecision, .failed].contains(state) {
                return .object(["message": .string("This message's request is waiting on the person. Say so in one short sentence."), "started": .bool(false)])
            }
            if reference.deliveryState == .rejected {
                return .object(["error": .string(message), "started": .bool(false)])
            }
            if reused {
                let known = reference.snapshot?.state == .running ? inProgress : savedEarlier
                return .object(["message": .string(known), "started": .bool(false)])
            }
            return .object(["message": .string(message), "started": .bool(reference.deliveryState == .accepted)])
        }
        let kinds: [NativeJSONValue] = [.string("research"), .string("document")] + (general == nil ? [] : [.string(generalWorkerType)])
        var built = NativeToolDefinition(id: toolID, name: toolName, title: title,
            description: general == nil ? description : generalDescription,
            parameters: .object([
                "type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("worker_type"), .string("objective"), .string(placeKey)]),
                "properties": .object([
                    "worker_type": .object(["type": .string("string"), "minLength": .number(1), "enum": .array(kinds),
                                            "description": .string("The kind of work: research to investigate a question from web sources and deliver a cited report, or document to write a piece from the brief and inputs." + (general == nil ? "" : " general for anything else the person wants done that takes more than a reply."))]),
                    "title": .object(["type": .string("string"), "minLength": .number(1), "maxLength": .number(200),
                                      "description": .string("An optional short name for the result that says what it is, not the instruction, on one line of up to 200 characters.")]),
                    "length": .object(["type": .string("string"), "minLength": .number(0), "maxLength": .number(Double(NativeResourcePolicy.headingCharacters)),
                                       "description": .string("For a document, the length the person asked for, in their own words, such as \"one page\" or \"about 500 words\". Always pass it when the person said how long, including when the length is part of what they called it, such as \"a one-page guide\". Copy their wording. Leave it out only when they didn't say how long.")]),
                    "objective": .object(["type": .string("string"), "minLength": .number(1),
                                          "description": .string("For research, the question to investigate; for a document, the brief saying what to write. Any length that fits the total below.")]),
                    placeKey: .object(["type": .string("string"), "minLength": .number(1), "enum": .array([.string(inReply), .string(asDocument)]),
                                       "description": .string(placeDescription)]),
                    NativeOnItsOwn.argument: .object(["type": .string("boolean"), "description": .string(NativeOnItsOwn.description)]),
                    "deliverables": .object(["type": .string("array"),
                        "description": .string("For research, the things the report must cover; for a document, the facts, notes or requirements to include. Any number of items of any length, or none. The objective and all items together can be about \(NativeTaskInputSize.grouped(NativeResearchTaskRequest.inputBytes)) characters. Long material is condensed in steps so the work fits the model."),
                        "items": .object(["type": .string("string")])]),
                ]),
            ]), confirmation: .none, timeout: budget, effect: .read, isAvailable: { true }, execute: { supplied in
                let arguments = resolved(supplied, said: said)
                let position = savedPosition(arguments)
                if general != nil, position == nil { throw NativeToolError.failed(notStarted) }
                if let earlier = ledger.entry(arguments) {
                    guard let found = await lookup(earlier.position) else { throw NativeTaskUnconfirmed() }
                    if let existing = found {
                        NativeToolCallContext.repeats?.reuse(confirming: earlier.unconfirmed ? earlier.activity : nil)
                        ledger.record(arguments, position: earlier.position, unconfirmed: false, activity: earlier.activity)
                        await didSave(existing)
                        return answer(existing, for: arguments)
                    }
                    if earlier.unconfirmed { throw NativeTaskUnconfirmed() }
                }
                guard Set(arguments.keys).isSubset(of: ["worker_type", "title", "objective", "deliverables", "length", placeKey, NativeOnItsOwn.argument]),
                      case .string(let workerType) = arguments["worker_type"],
                      NativeResearchTaskRequest.chatWorkerTypes.contains(workerType) || (general != nil && workerType == generalWorkerType),
                      case .string(let objective) = arguments["objective"] else {
                    throw NativeToolError.invalidArguments(missingArguments)
                }
                guard case .string(let place) = arguments[placeKey], place == inReply || place == asDocument else {
                    throw NativeToolError.invalidArguments(missingPlace)
                }
                if writtenInReply(arguments) {
                    return .object(["message": .string(writeItHere), "started": .bool(false)])
                }
                if createsDocument(arguments), let documents {
                    let decided = documents()
                    try NativeRuleResolver.gate(live: decided.outcome.decision, planned: decided.outcome.decision, action: .documents,
                                                approved: NativeToolCallContext.confirmed ?? false, why: decided.why)
                }
                var deciding: Task<Bool, Never>?
                var request: NativeResearchTaskRequest
                if workerType == generalWorkerType, let general {
                    guard NativeToolCallContext.otherToolRan == false else {
                        return .object(["message": .string(laterRound), "started": .bool(false)])
                    }
                    guard allowedWorkerTypes().contains(workerType) else {
                        throw NativeToolError.failed("Nothing was started, because this message did not allow it.")
                    }
                    let assignment = objective.trimmingCharacters(in: .whitespacesAndNewlines)
                    deciding = onItsOwn.map { decide in Task { await decide(objective) } }
                    do {
                        request = try await general(assignment)
                        if case .string(let title)? = arguments["title"] {
                            let titled = request.titled(title)
                            if ChatStore.fitsStore(titled, profile: profile) { request = titled }
                        }
                        if place == inReply { request = request.answeredInReply() }
                        try Task.checkCancellation()
                    } catch let refusal as NotStarted {
                        return .object(["message": .string(refusal.message), "started": .bool(false)])
                    }
                } else {
                    let values: [NativeJSONValue]
                    switch arguments["deliverables"] {
                    case .array(let given)?: values = given
                    case nil: values = []
                    default: throw NativeToolError.invalidArguments("The deliverables must be a list of text.")
                    }
                    var title: String?
                    if let raw = arguments["title"] {
                        guard case .string(let text) = raw else { throw NativeToolError.invalidArguments("The title must be text.") }
                        title = workerType == "document" ? NativeResearchTaskRequest.documentTitle(text, objective: objective) : Optional(text)
                    }
                    var length: String?
                    if let raw = arguments["length"] {
                        guard case .string(let text) = raw else { throw NativeToolError.invalidArguments("The length must be text.") }
                        length = text
                    }
                    let deliverables = try values.map { value -> String in
                        guard case .string(let text) = value else {
                            throw NativeToolError.invalidArguments("Each deliverable must be text.")
                        }
                        return text
                    }
                    guard allowedWorkerTypes().contains(workerType) else {
                        throw NativeToolError.failed("Nothing was started, because this message did not allow it.")
                    }
                    if workerType == "research", !searchAvailable() {
                        throw NativeToolError.failed(searchUnavailable)
                    }
                    request = try NativeResearchTaskRequest(objective: objective, deliverables: deliverables, workerType: workerType, title: title,
                                                            length: length)
                    deciding = onItsOwn.map { decide in Task { await decide(objective) } }
                    if let refusals {
                        let whole = try request.ruling(out: try await refusals())
                        request = ChatStore.fitsStore(whole, profile: profile) ? whole : try request.ruling(out: .unread)
                    }
                }
                try Task.checkCancellation()
                let sized = await NativeModelContext.reported(profile)
                var from = placed(position)
                if let deciding, await deciding.value { from.onItsOwn = true }
                if createsDocument(arguments), general == nil {
                    from.replacingDraft = await correcting?(request.objective)
                }
                if let mayHandOff, !(await mayHandOff()) {
                    return .object(["message": .string(pausedReply), "started": .bool(false)])
                }
                try Task.checkCancellation()
                let reference = try await service.submit(origin: from, request: request, profile: sized)
                ledger.recordIfAbsent(arguments, position: position, activity: NativeToolCallContext.activityID)
                await didSave(reference)
                return answer(reference, for: arguments)
            })
        built.settledAfterTimeout = { supplied, settled in
            let arguments = resolved(supplied, said: said)
            let position = savedPosition(arguments)
            if general != nil, position == nil { throw NativeToolError.failed(notStarted) }
            guard let recorded = await lookup(position) else {
                ledger.record(arguments, position: position, unconfirmed: true, activity: NativeToolCallContext.activityID)
                throw NativeTaskUnconfirmed()
            }
            if let recorded {
                ledger.record(arguments, position: position, unconfirmed: false, activity: NativeToolCallContext.activityID)
                await didSave(recorded)
                return answer(recorded, for: arguments)
            }
            guard let settled else {
                ledger.record(arguments, position: position, unconfirmed: true, activity: NativeToolCallContext.activityID)
                throw NativeTaskUnconfirmed()
            }
            if case .failure(let error) = settled, !(error is CancellationError) { throw error }
            return .object(["message": .string(notStartedInTime), "started": .bool(false)])
        }
        built.summary = summary
        if let documents {
            if general == nil { built.described = { description(asksFirst: documents().outcome.decision == .ask) } }
            built.confirmationFor = { arguments in
                createsDocument(arguments) && documents().outcome.decision == .ask
            }
        }
        built.check = { arguments in
            guard case .string(let kind)? = arguments["worker_type"], case .string(let objective)? = arguments["objective"] else { return nil }
            if kind == generalWorkerType {
                guard !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return NativeCompanionTaskPayload.emptyAssignment }
                return NativeCompanionTaskPayload.assignmentRefusal(objective)
            }
            var items: [String] = []
            if case .array(let values)? = arguments["deliverables"] {
                items = values.compactMap { value -> String? in if case .string(let text) = value { text } else { nil } }
            }
            var title: String?
            if case .string(let text)? = arguments["title"] { title = text }
            var length: String?
            if case .string(let text)? = arguments["length"] { length = text }
            do {
                _ = try NativeResearchTaskRequest(objective: objective, deliverables: items, workerType: kind, title: title, length: length)
                return nil
            } catch let refusal as NativeTaskError {
                return refusal.localizedDescription
            } catch {
                return nil
            }
        }
        return built
    }

    static func summary(_ arguments: [String: NativeJSONValue]) -> String? {
        guard case .string(let kind)? = arguments["worker_type"] else { return nil }
        var named: String?
        if case .string(let title)? = arguments["title"] { named = NativeToolRepair.quoted(title) }
        if named == nil, case .string(let objective)? = arguments["objective"] { named = NativeToolRepair.quoted(objective) }
        let lead: String
        switch kind {
        case "document": lead = "Write the document"
        case "research": lead = "Research"
        case generalWorkerType: lead = "Work on"
        default: return nil
        }
        return named.map { lead + " " + $0 } ?? lead
    }
}

final class NativeTaskCallLedger: @unchecked Sendable {
    struct Request: Sendable {
        let ordinal: Int
        let arguments: [String: NativeJSONValue]
    }

    @TaskLocal static var batch: [Request] = []

    static func requests(_ calls: [NativeChatToolCall], starting: Int, definition: NativeToolDefinition?) -> [Request] {
        guard let definition else { return [] }
        return calls.filter { $0.name == definition.name }.enumerated().compactMap { offset, call in
            guard let arguments = try? definition.validatedArguments(call.arguments), !NativeTaskTools.writtenInReply(arguments) else { return nil }
            return Request(ordinal: starting + offset, arguments: arguments)
        }
    }

    struct Entry: Sendable {
        let position: Int?
        let unconfirmed: Bool
        let activity: String?
    }

    private let lock = NSLock()
    struct Key: Hashable, Sendable {
        let workerType: NativeJSONValue?
        let objective: String?
        let deliverables: [String]
        let length: String?

        static func contents(_ items: [String]) -> [String] {
            items.map(NativeTaskCallLedger.wording).filter { !$0.isEmpty }.sorted()
        }

        static func size(_ text: String) -> String {
            if let pages = NativeDocumentLength.pages(text) { return "\(pages) pages" }
            if let words = NativeDocumentLength.words(text) { return "\(words) words" }
            return NativeTaskCallLedger.wording(text)
        }

        var identity: Key {
            let items = workerType == .string(NativeTaskTools.generalWorkerType) ? [] : Self.contents(deliverables)
            return Key(workerType: workerType, objective: objective.map(NativeTaskCallLedger.wording),
                       deliverables: items, length: length)
        }

        func accepts(_ other: Key, allowingOmissions: Bool = false) -> Bool {
            guard workerType == other.workerType || allowingOmissions else { return false }
            if let length, let earlier = other.length, length != earlier { return false }
            if allowingOmissions && (other.deliverables.isEmpty || deliverables.isEmpty) { return true }
            return deliverables == other.deliverables
        }
    }

    private struct RequestedWork {
        let clauses: [Set<String>]
        let phrases: [[String]]

        static func subjects(_ text: String, skippingModifiersOf labels: Set<String> = []) -> Set<String> {
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = text
            let tags = tagger.tags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                                   options: [.omitPunctuation, .omitWhitespace])
            return Set(tags.indices.compactMap { index in
                let (tag, range) = tags[index]
                switch tag {
                case .verb, .pronoun, .determiner, .conjunction, .preposition, .particle: return nil
                case .adverb, .number:
                    if !labels.isEmpty, index + 1 < tags.count, labels.contains(text[tags[index + 1].1].lowercased()) { return nil }
                default: break
                }
                return text[range].lowercased()
            })
        }

        init(_ said: String) {
            let subjects = Self.subjects(said)
            phrases = said.split { $0.isNewline || ".?!;,&".contains($0) }.flatMap { phrase in
                NativeOnItsOwn.tokens(String(phrase)).split { $0 == "and" || $0 == "then" }.map(Array.init)
            }
            let parts = phrases.map { subjects.intersection($0) }
            var shared = Set<String>()
            var seen = Set<String>()
            for part in parts {
                shared.formUnion(seen.intersection(part))
                seen.formUnion(part)
            }
            clauses = parts.map { part in
                let distinct = part.subtracting(shared)
                return distinct.isEmpty ? part : distinct
            }
        }

        func covered(by objective: String) -> Set<Int> {
            let tokens = NativeOnItsOwn.tokens(objective)
            let explicit = Set(phrases.indices.filter { phrases[$0] == tokens })
            guard explicit.isEmpty else { return explicit }
            let words = Self.subjects(objective)
            let whole = Set(clauses.indices.filter { !clauses[$0].isEmpty && clauses[$0].isSubset(of: words) })
            guard whole.isEmpty else { return whole }
            let overlap = clauses.map { $0.intersection(words).count }
            guard let best = overlap.max(), best > 0 else { return [] }
            return Set(overlap.indices.filter { overlap[$0] == best })
        }
    }

    static func subjectTerms(_ text: String, skippingModifiersOf labels: Set<String> = []) -> [String] {
        let subjects = RequestedWork.subjects(text, skippingModifiersOf: labels)
        let owners = labels.isEmpty ? [] : subjects.subtracting(labels)
        return NativeOnItsOwn.tokens(text).filter {
            subjects.contains($0) || ($0.hasSuffix("'s") && owners.contains(String($0.dropLast(2))))
        }
    }

    private var entries: [Key: Entry] = [:]
    private var positions: [Int: Int] = [:]
    private var identities: [Int: Key] = [:]

    static func wording(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        guard let end = words.last, words.count > 1, ".?!".contains(end) else { return words }
        return String(words.dropLast())
    }

    func position(_ ordinal: Int, arguments: [String: NativeJSONValue], previous: [NativeTaskReference], calls: [NativeToolActivity], said: String) -> Int {
        lock.withLock {
            if let position = positions[ordinal] { return position }
            var batch = Self.batch.map { Request(ordinal: $0.ordinal, arguments: NativeTaskTools.resolved($0.arguments, said: said)) }
            if !batch.contains(where: { $0.ordinal == ordinal }) { batch.append(Request(ordinal: ordinal, arguments: arguments)) }
            assign(batch, previous: previous, calls: calls, said: said)
            return positions[ordinal] ?? ordinal
        }
    }

    private func assign(_ batch: [Request], previous: [NativeTaskReference], calls: [NativeToolActivity], said: String) {
        let occupied = Set(previous.map { $0.origin.index ?? 0 })
        for work in previous {
            identities[work.origin.index ?? 0] = Self.key(work)
        }
        let slots = calls.filter { $0.toolID == NativeTaskTools.toolID }
        let missing = slots.indices.compactMap { index -> (index: Int, key: Key)? in
            let call = slots[index]
            guard call.state == .failed, !occupied.contains(index), let raw = NativeToolActivityText.fields(call.request) else { return nil }
            let fields = NativeTaskTools.resolved(raw, said: said)
            guard Self.match(fields, in: previous) == nil else { return nil }
            return (index, Self.key(fields).identity)
        }
        let corrections = Set(missing.map(\.key))
        func matchingPosition(_ identity: Key) -> Int? {
            if let exact = identities.compactMap({ index, saved in saved == identity ? index : nil }).min() { return exact }
            guard !corrections.contains(identity) else { return nil }
            let matches = identities.filter { _, saved in
                saved.objective == identity.objective && identity.accepts(saved, allowingOmissions: true)
            }
            return matches.count == 1 ? matches.keys.first : nil
        }
        for call in batch {
            let identity = Self.key(call.arguments).identity
            positions[call.ordinal] = matchingPosition(identity)
        }
        let pending = batch.filter { positions[$0.ordinal] == nil }.map { (ordinal: $0.ordinal, identity: Self.key($0.arguments).identity) }
        guard !pending.isEmpty else { return }
        let ordered = pending.filter { corrections.contains($0.identity) } + pending.filter { !corrections.contains($0.identity) }
        let requestedCount = Set(positions.values).count + Set(pending.map(\.identity)).count
        let requested = RequestedWork(said)
        for call in ordered {
            let identity = call.identity
            if let repeated = matchingPosition(identity) {
                positions[call.ordinal] = repeated
                continue
            }
            guard case .string(let kind)? = identity.workerType, let goal = identity.objective else { continue }
            let available = missing.filter { slot in
                guard !positions.values.contains(slot.index) else { return false }
                guard case .string(let type)? = slot.key.workerType, type == NativeTaskTools.generalWorkerType ||
                        NativeResearchTaskRequest.chatWorkerTypes.contains(type) else { return true }
                return type == kind
            }
            let coverage = requested.covered(by: goal)
            let repair = available.first(where: { $0.key == identity }) ?? available.first(where: { $0.key.objective == goal })
            let remaining = identities.keys.filter { !positions.values.contains($0) }.sorted()
            let related = identities.filter { _, prior in
                guard identity.accepts(prior, allowingOmissions: repair == nil), let original = prior.objective else { return false }
                if original == goal { return true }
                let earlier = requested.covered(by: original)
                if coverage.isEmpty || earlier.isEmpty {
                    return available.isEmpty || (repair == nil && prior.workerType == identity.workerType)
                }
                return coverage == earlier
            }.keys.sorted()
            let position: Int
            if let saved = related.first(where: { identities[$0]?.objective == goal }) {
                position = saved
            } else if available.isEmpty, requestedCount <= occupied.count || missing.isEmpty,
               let saved = remaining.first(where: { $0 == call.ordinal }) ?? remaining.first {
                position = saved
            } else if let saved = related.first(where: { $0 == call.ordinal }) ?? related.first(where: { !positions.values.contains($0) }) ?? related.first {
                position = saved
            } else if let fixed = repair ?? available.first(where: { $0.index == call.ordinal }) ?? available.first {
                position = fixed.index
            } else if occupied.contains(call.ordinal) || positions.values.contains(call.ordinal) {
                position = max(slots.count, (occupied.max() ?? -1) + 1, (positions.values.max() ?? -1) + 1)
            } else {
                position = call.ordinal
            }
            positions[call.ordinal] = position
            if identities[position] == nil { identities[position] = identity }
        }
    }

    static func match(_ arguments: [String: NativeJSONValue], in previous: [NativeTaskReference]) -> NativeTaskReference? {
        guard !previous.isEmpty else { return nil }
        let value = key(arguments)
        guard let objective = value.objective else { return nil }
        let identity = value.identity
        let candidates = previous.filter { identity.accepts(key($0)) }
        if let exact = candidates.first(where: { $0.request.objective == objective }) { return exact }
        let normalized = wording(objective)
        return candidates.first { wording($0.request.objective) == normalized }
    }

    static func key(_ reference: NativeTaskReference) -> Key {
        let work = reference.request
        let kind = work.workerType == "companion" ? NativeTaskTools.generalWorkerType : work.workerType
        return Key(workerType: .string(kind), objective: work.objective, deliverables: work.deliverables, length: work.length.map(Key.size)).identity
    }

    static func key(_ arguments: [String: NativeJSONValue]) -> Key {
        func trimmed(_ value: NativeJSONValue?) -> String? {
            guard case .string(let text)? = value else { return nil }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var deliverables: [String] = []
        if case .array(let items)? = arguments["deliverables"] { deliverables = items.compactMap { trimmed($0) } }
        let length = arguments["worker_type"] == .string("document") ? trimmed(arguments["length"]) : nil
        return Key(workerType: arguments["worker_type"], objective: trimmed(arguments["objective"]), deliverables: deliverables,
                   length: length?.isEmpty == false ? length.map(Key.size) : nil)
    }

    func entry(_ arguments: [String: NativeJSONValue]) -> Entry? { lock.withLock { entries[Self.key(arguments)] } }

    func recordIfAbsent(_ arguments: [String: NativeJSONValue], position: Int?, activity: String?) {
        lock.withLock {
            let key = Self.key(arguments)
            if entries[key] == nil { entries[key] = Entry(position: position, unconfirmed: false, activity: activity) }
        }
    }

    func record(_ arguments: [String: NativeJSONValue], position: Int?, unconfirmed: Bool, activity: String?) {
        lock.withLock { entries[Self.key(arguments)] = Entry(position: position, unconfirmed: unconfirmed, activity: activity) }
    }
}

struct NativeTaskUnconfirmed: LocalizedError, Sendable {
    var errorDescription: String? {
        "This may have been saved and may already be running. Don't start it again."
    }
}
