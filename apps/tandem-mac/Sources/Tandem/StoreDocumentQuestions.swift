import Foundation

struct NativeWaitingDocumentQuestion: Sendable {
    enum Source: Sendable {
        case hold(NativeDocumentHold, messageID: UUID)
        case work(id: UUID, decisionID: String)
    }

    let question: NativeSpokenAskQuestion
    let source: Source
}

struct NativeShowingCard: Sendable {
    let reply: UUID
    let request: NativeToolConfirmationRequest
    let token: UUID?
    let question: String
    let answer: NativeDocumentQuestionAnswer
    var canvas: Artifact? = nil
}

struct NativeDocumentQuestionAnswer: Codable, Equatable, Sendable {
    let note: String
    let askedIn: UUID
    let ran: String
    var canvasSaveFailed: Bool? = nil

    static func canvas(_ title: String, messageID: UUID, saved: Bool = true) -> Self {
        let named = NativeDocumentQuestionNote.named(title)
        if !saved {
            return Self(note: NativeDocumentQuestionNote.lead + named + " It could not be saved." + NativeDocumentQuestionNote.only,
                        askedIn: messageID, ran: "The person approved " + named + " It was not saved.", canvasSaveFailed: true)
        }
        return Self(note: NativeDocumentQuestionNote.lead + named + " It is already in the earlier reply." + NativeDocumentQuestionNote.settled,
                    askedIn: messageID, ran: "The person's yes saved " + named)
    }
}

final class NativeDocumentAnswerHeld: @unchecked Sendable {
    private let lock = NSLock()
    private var held: NativeDocumentQuestionAnswer?

    func hold(_ answer: NativeDocumentQuestionAnswer?) { lock.withLock { held = answer } }

    var ran: [String] { lock.withLock { held.map { [$0.ran] } ?? [] } }

    var answered: Bool { lock.withLock { held != nil } }
}

enum NativeDocumentQuestionNote {
    static let lead = "A note from the app, not from the person: this message answered yes to the question that was waiting about "
    static let started = " The app has started it, and the finished document will appear in this conversation when it is ready."
    static let saving = " The work is saving it now, and the document will appear in this conversation when it is ready."
    static let queued = " The app has recorded the yes and will pass it to the work as soon as it can reach it. The document will appear in this conversation once it is saved."
    static let settled = " Nothing else is waiting on the person for it. Do not start it again or ask them to confirm it again." + only
    static let only = " The yes answers only this question. It does not accept anything else offered earlier in this conversation, so nothing else was started and nothing else starts from this message."
    static let workLead = "Save the document"

    static func named(_ title: String) -> String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "a document." : "the document \"" + clean + "\"."
    }

    static func allowed(_ title: String) -> String { lead + named(title) + started + settled }

    static func saved(_ title: String) -> String { lead + named(title) + saving + settled }

    static func waiting(_ title: String) -> String { lead + named(title) + queued + settled }

    static func ranLine(_ title: String) -> String { "Start the document " + named(title) + " The person's yes in this message allowed it: it started" }

    static func savedLine(_ title: String) -> String { "Save the document " + named(title) + " The person's yes in this message allowed it: the work has the yes" }

    static func waitingLine(_ title: String) -> String { "Save the document " + named(title) + " The person's yes in this message allowed it: the yes is recorded and waits to reach the work" }

    static func card(_ question: String) -> String {
        lead.replacingOccurrences(of: "the question that was waiting about ", with: "the card that was showing, which asked: ") + question
            + " The app allowed it once, and the work went ahead in the reply that asked." + settled
    }

    static func cardLine(_ question: String) -> String { question + " The person's yes in this message allowed it once: it went ahead" }

    static func beside(_ answer: NativeDocumentQuestionAnswer?, previousReply: String?, directlyBefore: UUID?) -> String? {
        guard let answer else { return previousReply }
        if let directlyBefore, directlyBefore == answer.askedIn { return answer.note }
        return joined(previousReply, answer.note)
    }

    static func joined(_ first: String?, _ second: String?) -> String? {
        let notes = [first, second].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }
}

extension ChatStore {
    var documentHoldStore: NativeDocumentHoldStore? {
        (repository as? LocalChatRepository).map { NativeDocumentHoldStore(database: $0.database) }
    }

    nonisolated static func documentArguments(_ request: String) -> [String: NativeJSONValue]? {
        guard let data = request.data(using: .utf8) else { return nil }
        return try? NativeJSONValue.readJSON(data).objectValue
    }

    nonisolated static func heldDocumentTitle(_ arguments: [String: NativeJSONValue]) -> String {
        if case .string(let title)? = arguments["title"], !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return title }
        if case .string(let objective)? = arguments["objective"] { return objective }
        return ""
    }

    nonisolated static func heldDocumentRequest(_ arguments: [String: NativeJSONValue]) -> NativeResearchTaskRequest? {
        guard NativeTaskTools.createsDocument(arguments), case .string(let objective)? = arguments["objective"] else { return nil }
        var deliverables: [String] = []
        if case .array(let values)? = arguments["deliverables"] {
            deliverables = values.compactMap { value -> String? in if case .string(let text) = value { text } else { nil } }
        }
        var title: String?
        if case .string(let text)? = arguments["title"] { title = NativeResearchTaskRequest.documentTitle(text, objective: objective) }
        var length: String?
        if case .string(let text)? = arguments["length"] { length = text }
        return try? NativeResearchTaskRequest(objective: objective, deliverables: deliverables, workerType: "document", title: title, length: length)
    }

    nonisolated static func asksAboutDocument(_ request: NativeToolConfirmationRequest) -> Bool {
        request.subject?.action == .documents && request.toolID == NativeTaskTools.toolID && request.name == NativeTaskTools.toolName
            && documentArguments(request.request).map(NativeTaskTools.createsDocument) == true
    }

    func documentStart(_ activity: NativeToolActivity, turn: NativeConversationTurn, said: String,
                       restrictions: NativeRestrictionCheck?) async -> NativeDocumentHoldStart {
        var start = NativeDocumentHoldStart()
        if isCompanionThread(turn.conversationID), let position = NativeToolCallContext.sameToolOrdinal, position > 0 { start.index = position }
        if let refusals = handOffRefusals(said: said, restrictions: restrictions) {
            start.refusals = (try? await refusals()) ?? .unread
        }
        if case .string(let work)? = Self.documentArguments(activity.request)?["objective"] {
            start.onItsOwn = await onItsOwnDecision(turn, said: said, work: work)?()
            start.replacingDraft = await draftToReplace(turn, said: said, work: work)
        }
        return start
    }

    func openDocumentQuestion(_ request: NativeToolConfirmationRequest, turn: NativeConversationTurn, start: NativeDocumentHoldStart? = nil) {
        guard Self.asksAboutDocument(request), let subject = request.subject, let arguments = Self.documentArguments(request.request),
              let holds = documentHoldStore else { return }
        var ruleID: String?
        if subject.spokenAsk {
            let resolver = nativeRuleSource.resolver(for: turn.conversationID, requestText: "")
            ruleID = NativeSpokenAsk.standing(for: .documents, in: resolver.records, context: resolver.context, at: resolver.now)?.id
        }
        _ = try? holds.open(NativeDocumentHold(conversationID: turn.conversationID, messageID: turn.assistantMessageID.uuidString,
                                               title: Self.heldDocumentTitle(arguments), request: arguments, ruleID: ruleID, start: start))
    }

    func waitingDocumentHold(_ messageID: UUID) -> NativeDocumentHold? {
        guard let holds = documentHoldStore, let waiting = try? holds.waiting() else { return nil }
        return waiting.first { $0.taskID == nil && $0.messageID.flatMap(UUID.init(uuidString:)) == messageID }
    }

    func settleDocumentQuestion(_ request: NativeToolConfirmationRequest?, messageID: UUID, decision: NativeCardChoiceKind, owned: Bool,
                                by source: NativeDocumentHold.AnsweredBy = .card) {
        guard let request, Self.asksAboutDocument(request), !(decision.approves && !owned), let hold = waitingDocumentHold(messageID) else { return }
        _ = try? documentHoldStore?.answer(id: hold.id, allow: decision.approves, by: source, owes: decision.approves)
    }

    func owedDocumentHold(_ messageID: UUID) -> NativeDocumentHold? {
        ((try? documentHoldStore?.owed()) ?? []).first { $0.messageID.flatMap(UUID.init(uuidString:)) == messageID }
    }

    func linkDocumentHold(_ reference: NativeTaskReference) {
        guard reference.request.workerType == "document", let hold = owedDocumentHold(reference.origin.assistantMessageID),
              (hold.start?.index ?? 0) == (reference.origin.index ?? 0) else { return }
        _ = try? documentHoldStore?.started(id: hold.id, taskID: reference.id.uuidString)
    }

    func settleLiveDocumentQuestion(_ turn: NativeConversationTurn) {
        guard let hold = owedDocumentHold(turn.assistantMessageID), hold.start?.canvas == nil else { return }
        if let origin = heldDocumentOrigin(hold, messageID: turn.assistantMessageID),
           let found = try? nativeTaskService?.recorded(origin) {
            _ = try? documentHoldStore?.started(id: hold.id, taskID: found.id.uuidString)
        } else {
            _ = try? documentHoldStore?.settle(id: hold.id)
        }
    }

    func forgetDocumentQuestion(_ messageID: UUID) {
        if restoredDocumentQuestions[messageID] != nil { restoredDocumentQuestions[messageID] = nil }
        _ = try? documentHoldStore?.remove(messageID: messageID.uuidString)
    }

    func pruneDocumentQuestions() {
        guard !restoredDocumentQuestions.isEmpty else { return }
        let waiting = Set(((try? documentHoldStore?.waiting()) ?? []).compactMap { $0.messageID.flatMap(UUID.init(uuidString:)) })
        let kept = restoredDocumentQuestions.filter { waiting.contains($0.key) }
        if kept != restoredDocumentQuestions { restoredDocumentQuestions = kept }
    }

    func restoreDocumentQuestions() {
        guard let holds = documentHoldStore, let waiting = try? holds.waiting() else { return }
        var restored: [UUID: NativeToolConfirmationRequest] = [:]
        var stored: [String: [Message]] = [:]
        for hold in waiting where hold.taskID == nil {
            guard let messageID = hold.messageID.flatMap(UUID.init(uuidString:)), turnConfirmations[messageID] == nil,
                  !turnExecutions.values.contains(where: { $0.record.assistantMessageID == messageID }) else { continue }
            if stored[hold.conversationID] == nil {
                stored[hold.conversationID] = (try? repository?.messages(conversationID: hold.conversationID)) ?? []
            }
            guard let message = stored[hold.conversationID]?.first(where: { $0.id == messageID }),
                  let request = restoredDocumentQuestion(hold, message: message) else { continue }
            restored[messageID] = request
        }
        if restoredDocumentQuestions != restored { restoredDocumentQuestions = restored }
        resumeOwedDocuments()
    }

    func restoredDocumentQuestion(_ hold: NativeDocumentHold, message: Message) -> NativeToolConfirmationRequest? {
        guard let arguments = hold.request, NativeTaskTools.createsDocument(arguments) else { return nil }
        let saved = message.toolActivities.last { activity in
            activity.toolID == NativeTaskTools.toolID && activity.name == NativeTaskTools.toolName && Self.documentArguments(activity.request) == arguments
        }
        let activity = saved ?? NativeToolActivity(id: "document-" + hold.id, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName,
                                                   title: NativeTaskTools.title, round: 1,
                                                   request: (try? NativeToolLoop.serializedResult(.object(arguments))) ?? "{}",
                                                   result: nil, state: .pending, confirmationRequired: true)
        var definition = NativeToolDefinition(id: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: NativeTaskTools.title,
                                              description: NativeTaskTools.description, parameters: .object([:]), confirmation: .none,
                                              isAvailable: { true }, execute: { _ in .null })
        definition.summary = { NativeTaskTools.summary($0) }
        var subject = ChatStore.cardSubject(for: activity, definitions: [definition],
                                            spoken: nativeRuleSource.resolver(for: hold.conversationID, requestText: ""))
        if subject?.action != .documents {
            let words = NativeTaskTools.summary(arguments) ?? definition.wantsPhrase
            let document = NativeCardSubject(action: .documents, toolID: NativeTaskTools.toolID, toolTitle: NativeActionClass.documents.title,
                                             phrase: words.prefix(1).lowercased() + words.dropFirst())
            subject = hold.ruleID == nil ? document : NativeSpokenAskCard.subject(document)
        }
        guard let subject else { return nil }
        var request = NativeToolConfirmationRequest(activity: activity)
        request.subject = subject
        request.choices = NativeCardChoices.offered(subject, place: .chat(conversationID: hold.conversationID))
        request.covers = NativeCardChoices.covers(subject)
        return request
    }

    func answerRestoredDocumentQuestion(_ messageID: UUID, decision: NativeCardChoiceKind) {
        guard let request = restoredDocumentQuestions.removeValue(forKey: messageID), let holds = documentHoldStore,
              let hold = waitingDocumentHold(messageID) else { return }
        var chosen = decision
        if !request.choices.contains(where: { $0.kind == chosen }) { chosen = chosen.approves ? .allowOnce : .decline }
        guard (try? holds.answer(id: hold.id, allow: chosen.approves, by: .card, owes: true)) == true else { return }
        if chosen.saves, let subject = request.subject, let turn = conversationTurns.first(where: { $0.assistantMessageID == messageID }) {
            chosen = saveCardChoice(chosen, request: request, subject: subject, messageID: messageID, turn: turn)
        }
        guard chosen.approves else { return }
        Task { [weak self] in await self?.startHeldDocument(hold, messageID: messageID) }
    }

    func heldDocumentOrigin(_ hold: NativeDocumentHold, messageID: UUID) -> NativeTaskOrigin? {
        var origin: NativeTaskOrigin
        if let turn = conversationTurns.first(where: { $0.assistantMessageID == messageID }) {
            origin = NativeTaskOrigin(conversationID: hold.conversationID, userMessageID: turn.userMessageID, assistantMessageID: messageID)
        } else {
            let messages = (try? repository?.messages(conversationID: hold.conversationID)) ?? []
            guard let index = messages.firstIndex(where: { $0.id == messageID }),
                  let user = messages[..<index].last(where: { $0.role == .user }) else { return nil }
            origin = NativeTaskOrigin(conversationID: hold.conversationID, userMessageID: user.id, assistantMessageID: messageID)
        }
        origin.index = hold.start?.index
        origin.replacingDraft = hold.start?.replacingDraft
        if hold.start?.onItsOwn == true { origin.onItsOwn = true }
        return origin
    }

    @discardableResult
    func startHeldDocument(_ hold: NativeDocumentHold, messageID: UUID) async -> Bool {
        if let item = hold.start?.canvas { return releaseHeldCanvas(item, hold: hold, messageID: messageID) }
        await prepareModelContext()
        let asked = askedWorkProfile()
        guard let arguments = hold.request, let built = Self.heldDocumentRequest(arguments),
              let request = Self.carrying(built, start: hold.start, profile: asked.profile),
              let origin = heldDocumentOrigin(hold, messageID: messageID) else {
            _ = try? documentHoldStore?.settle(id: hold.id)
            chatConfigurationError = NativeTaskTools.notStarted
            return false
        }
        guard let service = nativeTaskService, nativeTaskEngine.base != nil, asked.usable else {
            chatConfigurationError = NativeTaskTools.notStarted
            return false
        }
        let sized = await NativeModelContext.reported(asked.profile)
        guard let current = try? documentHoldStore?.hold(id: hold.id), current.state == .allowed, current.owed, current.taskID == nil,
              current.messageID == hold.messageID else { return false }
        let resolver = nativeRuleSource.resolver(for: hold.conversationID, requestText: "")
        if resolver.decideUnderSpokenAsk(NativeCompanionWorker.documentQuery, honoringLimitedUse: false).decision == .handOff {
            _ = try? documentHoldStore?.settle(id: hold.id)
            chatConfigurationError = NativeDocumentWorker.notAllowedMessage
            return false
        }
        var reference: NativeTaskReference?
        do {
            reference = try await service.submit(origin: origin, request: request, profile: sized)
        } catch {
            reference = try? service.recorded(origin)
        }
        guard let reference else {
            chatConfigurationError = NativeTaskTools.notStarted
            return false
        }
        _ = try? documentHoldStore?.started(id: hold.id, taskID: reference.id.uuidString)
        reloadNativeTaskReferences()
        return true
    }

    nonisolated static func carrying(_ request: NativeResearchTaskRequest, start: NativeDocumentHoldStart?,
                                     profile: NativeTaskProfileBinding?) -> NativeResearchTaskRequest? {
        guard let refusals = start?.refusals else { return request }
        guard let whole = try? request.ruling(out: refusals) else { return nil }
        if ChatStore.fitsStore(whole, profile: profile) { return whole }
        return try? request.ruling(out: .unread)
    }

    func resumeOwedDocuments() {
        guard let owed = try? documentHoldStore?.owed(), !owed.isEmpty else { return }
        for hold in owed {
            guard let messageID = hold.messageID.flatMap(UUID.init(uuidString:)) else { continue }
            Task { [weak self] in await self?.startHeldDocument(hold, messageID: messageID) }
        }
    }

    func waitingDocumentQuestions(conversationID: String, besides current: UUID, sentAt: Date) -> [NativeWaitingDocumentQuestion] {
        var found: [NativeWaitingDocumentQuestion] = []
        for hold in (try? documentHoldStore?.waiting(conversationID: conversationID)) ?? [] where hold.taskID == nil {
            guard let raw = hold.messageID, let messageID = UUID(uuidString: raw), messageID != current, turnConfirmations[messageID] == nil,
                  hold.createdAt <= sentAt, let arguments = hold.request else { continue }
            let question = NativeSpokenAskQuestion(id: hold.id, action: .documents, description: NativeTaskTools.summary(arguments) ?? hold.title,
                                                   askedAt: hold.createdAt, messageID: raw)
            found.append(NativeWaitingDocumentQuestion(question: question, source: .hold(hold, messageID: messageID)))
        }
        let projections = nativeTaskRepository as? any NativeTaskProjectionRepository
        let references = nativeTaskRepository.flatMap { try? $0.taskReferences(conversationID: conversationID) } ?? []
        for reference in references where !reference.cancelRequested {
            let projected = (try? projections?.taskProjection(id: reference.id))?.snapshot
            guard let snapshot = projected ?? reference.snapshot, snapshot.state == .needsDecision,
                  let pending = snapshot.checkpoint.pending, pending.kind == NativeCompanionWorker.documentKind,
                  let decision = snapshot.decision, decision.accepts(NativeCardChoiceKind.allowOnce.rawValue),
                  Date(timeIntervalSince1970: snapshot.updatedAt) <= sentAt else { continue }
            let description = NativeDocumentQuestionNote.workLead + (pending.title.map { " " + $0 } ?? "")
            let question = NativeSpokenAskQuestion(id: decision.id, action: .documents, description: description,
                                                   askedAt: Date(timeIntervalSince1970: snapshot.updatedAt),
                                                   messageID: reference.origin.assistantMessageID.uuidString)
            found.append(NativeWaitingDocumentQuestion(question: question, source: .work(id: reference.id, decisionID: decision.id)))
        }
        return found
    }

    func showingCard(conversationID: String, besides current: UUID) -> NativeShowingCard? {
        let showing = conversationTurns.filter { $0.conversationID == conversationID && $0.state == .running && $0.assistantMessageID != current }
            .compactMap { turn -> NativeShowingCard? in
                guard let request = turnConfirmations[turn.assistantMessageID], turnExecutions[turn.id]?.continuation != nil,
                      request.choices.isEmpty || request.choices.contains(where: { $0.kind == .allowOnce }),
                      request.subject.flatMap({ NativeCardChoices.confirmation(.allowOnce, subject: $0) }) == nil else { return nil }
                if Self.asksAboutDocument(request), let arguments = Self.documentArguments(request.request) {
                    let title = Self.heldDocumentTitle(arguments)
                    if let canvas = waitingDocumentHold(turn.assistantMessageID)?.start?.canvas {
                        return NativeShowingCard(reply: turn.assistantMessageID, request: request, token: turnConfirmationTokens[turn.assistantMessageID],
                                                 question: NativeTaskTools.summary(arguments) ?? title,
                                                 answer: .canvas(title, messageID: turn.assistantMessageID), canvas: canvas)
                    }
                    return NativeShowingCard(reply: turn.assistantMessageID, request: request, token: turnConfirmationTokens[turn.assistantMessageID],
                                             question: NativeTaskTools.summary(arguments) ?? title,
                                             answer: NativeDocumentQuestionAnswer(note: NativeDocumentQuestionNote.allowed(title), askedIn: turn.assistantMessageID,
                                                                                  ran: NativeDocumentQuestionNote.ranLine(title)))
                }
                let question = NativeCardChoices.sentence(actor: "The app", subject: request.subject, title: request.title)
                return NativeShowingCard(reply: turn.assistantMessageID, request: request, token: turnConfirmationTokens[turn.assistantMessageID],
                                         question: question,
                                         answer: NativeDocumentQuestionAnswer(note: NativeDocumentQuestionNote.card(question), askedIn: turn.assistantMessageID,
                                                                              ran: NativeDocumentQuestionNote.cardLine(question)))
            }
        return showing.count == 1 ? showing[0] : nil
    }

    func answerShowingCard(_ turn: NativeConversationTurn, said: String, replyingTo: UUID?, authorizer: NativeRequestAuthorizer) {
        guard !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let card = soleShowingCard(turn),
              replyingTo == nil || replyingTo == card.reply else { return }
        showingCardAnswers[turn.id] = Task { [weak self] () -> NativeShowingCard? in
            guard (try? await authorizer.answersYes(said: said, question: card.question)) == true, !Task.isCancelled, let self,
                  self.conversationTurns.first(where: { $0.id == turn.id })?.state == .pending,
                  self.soleShowingCard(turn)?.request.id == card.request.id,
                  self.turnConfirmationTokens[card.reply] == card.token else { return nil }
            self.resolveTurnConfirmation(card.reply, decision: .allowOnce, requestID: card.request.id, token: card.token, typed: true)
            return self.turnConfirmations[card.reply]?.id == card.request.id ? nil : card
        }
    }

    func soleShowingCard(_ turn: NativeConversationTurn) -> NativeShowingCard? {
        guard waitingDocumentQuestions(conversationID: turn.conversationID, besides: turn.assistantMessageID, sentAt: turn.createdAt).isEmpty,
              !restoredDocumentQuestions.keys.contains(where: { messageID in
                  conversations.first { $0.id == turn.conversationID }?.messages.contains { $0.id == messageID } == true
              }) else { return nil }
        return showingCard(conversationID: turn.conversationID, besides: turn.assistantMessageID)
    }

    func forgetShowingCardAnswer(_ turnID: UUID) {
        showingCardAnswers.removeValue(forKey: turnID)?.cancel()
    }

    func showingCardRan(_ card: NativeShowingCard, conversationID: String) -> Bool {
        let reply = conversations.first { $0.id == conversationID }?.messages.first { $0.id == card.reply }
            ?? (try? repository?.messages(conversationID: conversationID))?.first { $0.id == card.reply }
        if let canvas = card.canvas { return reply?.artifacts.contains(canvas) == true }
        guard let activity = reply?.toolActivities.first(where: { $0.id == card.request.id }), activity.state == .succeeded else { return false }
        if let data = activity.result?.data(using: .utf8), let object = try? NativeJSONValue.readJSON(data).objectValue {
            if object["error"] != nil { return false }
            if case .bool(false)? = object["started"] { return false }
        }
        guard Self.asksAboutDocument(card.request) else { return true }
        let references = nativeTaskRepository.flatMap { try? $0.taskReferences(conversationID: conversationID) } ?? []
        return references.contains { $0.origin.assistantMessageID == card.reply && !$0.cancelRequested }
    }

    func showingCardOutcome(_ turn: NativeConversationTurn) async -> NativeDocumentQuestionAnswer? {
        guard let showing = showingCardAnswers.removeValue(forKey: turn.id), let card = await showing.value else { return nil }
        let answer: NativeDocumentQuestionAnswer
        if showingCardRan(card, conversationID: turn.conversationID) {
            answer = card.answer
        } else if let canvas = card.canvas {
            answer = .canvas(canvas.title, messageID: card.reply, saved: false)
        } else {
            return nil
        }
        try? (repository as? LocalChatRepository)?.noteDocumentAnswer(turn.id, answer: answer)
        return answer
    }

    func recalledDocumentAnswer(turn: NativeConversationTurn, typedHere: Bool, said: String,
                                authorizer: NativeRequestAuthorizer) async -> NativeDocumentQuestionAnswer? {
        if let earlier = turn.documentAnswer {
            forgetShowingCardAnswer(turn.id)
            return earlier
        }
        if let answer = await showingCardOutcome(turn) { return answer }
        if let pending = pendingDocumentAnswers[turn.id] {
            documentAnswerWaits += 1
            return await pending.value
        }
        let local = repository as? LocalChatRepository
        if let saved = try? local?.documentAnswer(turn.id) { return saved }
        let answering = Task { [weak self] () -> NativeDocumentQuestionAnswer? in
            guard let self, let answer = await self.answerWaitingDocumentQuestion(turn: turn, typedHere: typedHere, said: said,
                                                                                    authorizer: authorizer) else { return nil }
            try? local?.noteDocumentAnswer(turn.id, answer: answer)
            return answer
        }
        pendingDocumentAnswers[turn.id] = answering
        let answer = await answering.value
        if pendingDocumentAnswers[turn.id] == answering { pendingDocumentAnswers[turn.id] = nil }
        return answer
    }

    func answerWaitingDocumentQuestion(turn: NativeConversationTurn, typedHere: Bool, said: String,
                                       authorizer: NativeRequestAuthorizer) async -> NativeDocumentQuestionAnswer? {
        guard typedHere else { return nil }
        let waiting = waitingDocumentQuestions(conversationID: turn.conversationID, besides: turn.assistantMessageID, sentAt: turn.createdAt)
        guard waiting.count == 1, let only = waiting.first else { return nil }
        guard let agreed = try? await NativeSpokenAskCard.typedYes(said: said, earlier: nil, pending: [only.question], authorizer: authorizer),
              agreed == only.question, turnOwned(turn) else { return nil }
        switch only.source {
        case .hold(let hold, let messageID):
            guard (try? documentHoldStore?.answer(id: hold.id, allow: true, by: .typed, owes: true)) == true else { return nil }
            if restoredDocumentQuestions[messageID] != nil { restoredDocumentQuestions[messageID] = nil }
            let started = await startHeldDocument(hold, messageID: messageID)
            if hold.start?.canvas != nil { return .canvas(hold.title, messageID: messageID, saved: started) }
            guard started else { return nil }
            return NativeDocumentQuestionAnswer(note: NativeDocumentQuestionNote.allowed(hold.title), askedIn: messageID,
                                                ran: NativeDocumentQuestionNote.ranLine(hold.title))
        case .work(let id, let decisionID):
            guard let tracker = nativeTaskTracker,
                  let delivery = await tracker.answer(id, choice: NativeCardChoiceKind.allowOnce.rawValue, expecting: decisionID) else { return nil }
            let title = String(only.question.description.dropFirst(NativeDocumentQuestionNote.workLead.count))
            let askedIn = UUID(uuidString: only.question.messageID ?? "") ?? turn.assistantMessageID
            switch delivery {
            case .sent:
                return NativeDocumentQuestionAnswer(note: NativeDocumentQuestionNote.saved(title), askedIn: askedIn,
                                                    ran: NativeDocumentQuestionNote.savedLine(title))
            case .waiting:
                return NativeDocumentQuestionAnswer(note: NativeDocumentQuestionNote.waiting(title), askedIn: askedIn,
                                                    ran: NativeDocumentQuestionNote.waitingLine(title))
            case .dropped:
                return nil
            }
        }
    }
}
