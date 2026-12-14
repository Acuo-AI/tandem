import Foundation

@MainActor
enum NativeShowingCardYesSelftest {
    typealias Require = NativeSpokenAskSelftest.Require
    typealias Questions = NativeDocumentQuestionsSelftest
    typealias Rule = NativeDocumentRuleSelftest
    typealias Harness = CompanionAskedWorkFixture.Harness

    static let unrelated = "What should go in the bed by the fence?"

    static func run() async throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try notes(require)
        try await yesWhileShowing(require)
        try await unrelatedWhileShowing(require)
        try await answeredBeforeTheCheck(require)
        try await stoppedYes(require)
        try await anotherQuestionWaits(require)
        try await yesToAnotherMessage(require)
        print("NATIVE SHOWING CARD YES SELFTEST OK (\(counter.value) checks)")
    }

    static func notes(_ require: Require) throws {
        let question = "The app wants to run a command."
        let note = NativeDocumentQuestionNote.card(question)
        try require(note.hasPrefix("A note from the app, not from the person: this message answered yes to the card that was showing, which asked: " + question),
                    "The note names the card's question: \(note)")
        try require(note.hasSuffix(NativeDocumentQuestionNote.settled) && !note.contains("Tell them"),
                    "The note says nothing more waits and gives the reply no words")
        try require(NativeDocumentQuestionNote.cardLine(question).hasPrefix(question), "The claim check line names the question")
    }

    static func yesWhileShowing(_ require: Require) async throws {
        let harness = try Questions.harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(harness)
        let (reply, request) = try await Questions.cardUp(harness, Questions.full, in: harness.threadID)
        guard let hold = try Questions.holds(harness).waiting(conversationID: harness.threadID).first(where: { $0.messageID == reply.uuidString }) else {
            throw Questions.fail("The showing card keeps its question")
        }
        try require(harness.store.sendText(Questions.yes, conversationID: harness.threadID, fromComposer: true), "The yes is accepted")
        try await CompanionTalkControlFixture.eventually("The yes answers the showing card") { harness.store.turnConfirmations[reply] == nil }
        let answered = try Questions.holds(harness).hold(id: hold.id)
        try require(answered?.state == .allowed && answered?.answeredBy == .typed, "The card closes as allowed, answered by the typed yes")
        try await Rule.settled(harness)
        try require(try Rule.references(harness).count == 1, "That one document starts, without pressing Allow")
        try require(Questions.waitingChecks(harness) == 1, "The yes is checked once")
        let told = Questions.heard(harness, said: Questions.yes)
        try require(told.last?.contains(NativeDocumentQuestionNote.allowed(hold.title)) == true,
                    "The reply to the yes is told the document it allowed has started: \(told.last ?? "none")")
        try require(harness.store.turnConfirmations.isEmpty && request.id == answeredRequest(harness, reply: reply),
                    "Nothing is asked again")
        try require(harness.store.showingCardAnswers.isEmpty, "Nothing is left waiting on the check")
        try outcomes(require, harness, reply: reply, request: request)
    }

    static func answeredRequest(_ harness: Harness, reply: UUID) -> String? {
        (try? harness.repository.messages(conversationID: harness.threadID))?.first { $0.id == reply }?
            .toolActivities.first { $0.name == NativeTaskTools.toolName }?.id
    }

    static func unrelatedWhileShowing(_ require: Require) async throws {
        let harness = try Questions.harness(Questions.Verdict(Questions.notAuthorized))
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(harness)
        let (reply, request) = try await Questions.cardUp(harness, Questions.full, in: harness.threadID)
        try require(harness.store.sendText(unrelated, conversationID: harness.threadID, fromComposer: true), "The other message is accepted")
        try await CompanionTalkControlFixture.eventually("The other message is checked") { Questions.waitingChecks(harness) == 1 }
        try await Task.sleep(for: .milliseconds(200))
        try require(harness.store.turnConfirmations[reply]?.id == request.id, "Something that isn't a yes leaves the card showing")
        try require(try Rule.references(harness).isEmpty, "Nothing starts")
        try require(try Questions.holds(harness).waiting(conversationID: harness.threadID).contains { $0.messageID == reply.uuidString },
                    "The question still waits")
        let queued = harness.store.conversationTurns.first { $0.conversationID == harness.threadID && $0.state == .pending }
        try require(queued.map { harness.store.answerStatus($0.assistantMessageID) } == "Waiting to answer", "The other message waits as it does today")
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: request.id)
        try await Rule.settled(harness)
        try require(try Rule.references(harness).isEmpty, "Decline afterward still starts nothing")
    }

    static func answeredBeforeTheCheck(_ require: Require) async throws {
        let harness = try Questions.harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(harness)
        let (reply, request) = try await Questions.cardUp(harness, Questions.full, in: harness.threadID)
        guard let hold = try Questions.holds(harness).waiting(conversationID: harness.threadID).first(where: { $0.messageID == reply.uuidString }) else {
            throw Questions.fail("The card keeps its question")
        }
        try require(harness.store.sendText(Questions.yes, conversationID: harness.threadID, fromComposer: true), "The yes is accepted")
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: request.id)
        try await Rule.settled(harness)
        let answered = try Questions.holds(harness).hold(id: hold.id)
        try require(answered?.state == .declined && answered?.answeredBy == .card, "Decline pressed first stands")
        try require(try Rule.references(harness).isEmpty, "A yes that arrives after Decline starts nothing")
        let told = Questions.heard(harness, said: Questions.yes)
        try require(!told.contains { $0.contains(NativeDocumentQuestionNote.lead) }, "The reply is not told anything was allowed")
    }

    static func stoppedYes(_ require: Require) async throws {
        let harness = try Questions.harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(harness)
        let (reply, request) = try await Questions.cardUp(harness, Questions.full, in: harness.threadID)
        try require(harness.store.sendText(Questions.yes, conversationID: harness.threadID, fromComposer: true), "The yes is accepted")
        guard let queued = harness.store.conversationTurns.first(where: { $0.conversationID == harness.threadID && $0.state == .pending }) else {
            throw Questions.fail("The yes waits")
        }
        harness.store.stopAnswer(queued.assistantMessageID, by: .person)
        try await Task.sleep(for: .milliseconds(300))
        try require(harness.store.turnConfirmations[reply]?.id == request.id, "Canceling the waiting yes leaves the card showing")
        try require(try Rule.references(harness).isEmpty && harness.store.showingCardAnswers.isEmpty, "Nothing starts and nothing is left checking")
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: request.id)
        try await Rule.settled(harness)
    }

    static func anotherQuestionWaits(_ require: Require) async throws {
        let harness = try Questions.harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        let rule = try Rule.plant(harness)
        let earlier = try await CompanionAskedWorkFixture.send(harness, Questions.hello, typed: true)
        let (reply, request) = try await Questions.cardUp(harness, Questions.full, in: harness.threadID)
        _ = try Questions.holds(harness).open(NativeDocumentHold(conversationID: harness.threadID, messageID: earlier.id.uuidString,
                                                                 title: "Drying beans", request: Questions.titled("Drying beans", "A guide to drying beans"),
                                                                 ruleID: rule.id))
        let checks = Questions.waitingChecks(harness)
        try require(harness.store.sendText(Questions.yes, conversationID: harness.threadID, fromComposer: true), "The yes is accepted")
        try await Task.sleep(for: .milliseconds(300))
        try require(harness.store.turnConfirmations[reply]?.id == request.id && Questions.waitingChecks(harness) == checks,
                    "With another question also waiting, a bare yes answers neither card")
        try require(try Rule.references(harness).isEmpty, "Nothing starts")
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: request.id)
        try await Rule.settled(harness)
    }

    static func outcomes(_ require: Require, _ harness: Harness, reply: UUID, request: NativeToolConfirmationRequest) throws {
        let card = NativeShowingCard(reply: reply, request: request, token: nil, question: "",
                                     answer: NativeDocumentQuestionAnswer(note: "", askedIn: reply, ran: ""))
        try require(harness.store.showingCardRan(card, conversationID: harness.threadID), "A document that started counts as started")
        guard let ci = harness.store.conversations.firstIndex(where: { $0.id == harness.threadID }),
              let mi = harness.store.conversations[ci].messages.firstIndex(where: { $0.id == reply }),
              let ai = harness.store.conversations[ci].messages[mi].toolActivities.firstIndex(where: { $0.id == request.id }) else {
            throw Questions.fail("The asking reply keeps its step")
        }
        let kept = harness.store.conversations[ci].messages[mi].toolActivities[ai].result
        harness.store.conversations[ci].messages[mi].toolActivities[ai].result = "{\"message\":\"Nothing was started.\",\"started\":false}"
        try require(!harness.store.showingCardRan(card, conversationID: harness.threadID), "A start that timed out before saving is not counted as started")
        harness.store.conversations[ci].messages[mi].toolActivities[ai].result = kept
        guard let started = try Rule.references(harness).first else { throw Questions.fail("The document is recorded") }
        _ = try harness.repository.requestTaskCancellation(id: started.id)
        try require(!harness.store.showingCardRan(card, conversationID: harness.threadID), "Work stopped after it started is not counted as going ahead")
    }

    static func yesToAnotherMessage(_ require: Require) async throws {
        let harness = try Questions.harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(harness)
        let earlier = try await CompanionAskedWorkFixture.send(harness, Questions.hello, typed: true)
        let (reply, request) = try await Questions.cardUp(harness, Questions.full, in: harness.threadID)
        let checks = Questions.waitingChecks(harness)
        try require(harness.store.sendText(Questions.yes, conversationID: harness.threadID, fromComposer: true,
                                           reply: PendingReply(messageID: earlier.id, quote: Questions.replied)), "The yes to the earlier message is accepted")
        try await Task.sleep(for: .milliseconds(300))
        try require(harness.store.turnConfirmations[reply]?.id == request.id && Questions.waitingChecks(harness) == checks,
                    "A yes sent as a reply to another message leaves the card showing")
        try require(try Rule.references(harness).isEmpty, "Nothing starts")
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: request.id)
        try await Rule.settled(harness)
    }
}
