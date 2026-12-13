import Foundation
import GRDB

@MainActor
enum NativeTypedYesReplySelftest {
    typealias Require = NativeSpokenAskSelftest.Require
    typealias Questions = NativeDocumentQuestionsSelftest
    typealias Rule = NativeDocumentRuleSelftest
    typealias Harness = CompanionAskedWorkFixture.Harness

    static func run() async throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        try placing(require)
        try await relaunchTypedYes(require)
        try await liveDecline(require)
        try await retriedYes(require)
        try await stoppedWhileStarting(require)
        try await stoppedWhileStarting(require, fast: true)
        try claimCheck(require)
        print("NATIVE TYPED YES REPLY SELFTEST OK (\(counter.value) checks)")
    }

    static func placing(_ require: Require) throws {
        let asked = UUID()
        let answer = NativeDocumentQuestionAnswer(note: NativeDocumentQuestionNote.allowed("Mint"), askedIn: asked, ran: NativeDocumentQuestionNote.ranLine("Mint"))
        let earlier = "earlier reply note"
        try require(NativeDocumentQuestionNote.beside(nil, previousReply: earlier, directlyBefore: asked) == earlier,
                    "With nothing answered the earlier reply's note stays")
        try require(NativeDocumentQuestionNote.beside(answer, previousReply: earlier, directlyBefore: asked) == answer.note,
                    "When the answered question was asked in the reply just before, only the answer is noted")
        try require(NativeDocumentQuestionNote.beside(answer, previousReply: earlier, directlyBefore: UUID()) == earlier + " " + answer.note,
                    "When another reply came between, both notes stay")
        try require(NativeDocumentQuestionNote.allowed("Mint").contains("\"Mint\"") && NativeDocumentQuestionNote.allowed(" ").contains("a document."),
                    "The note names the document when it has a title")
        let note = NativeDocumentQuestionNote.allowed("Mint")
        try require(!note.contains("Tell them") && note.hasPrefix("A note from the app, not from the person:"),
                    "The note is facts from the app, not words for the reply")
    }

    static func closeAsAfterQuit(_ harness: Harness, reply: UUID) throws {
        try harness.repository.database.write { db in
            guard let json = try String.fetchOne(db, sql: "SELECT record_json FROM native_conversation_turns WHERE assistant_message_id = ?",
                                                 arguments: [reply.uuidString]) else { throw NativeTaskFixture.Failure.assertion("The asking reply has a turn") }
            var turn = try JSONDecoder().decode(NativeConversationTurn.self, from: Data(json.utf8))
            turn.ownerPID = nil
            turn.ownerBirth = nil
            try LocalChatRepository.writeTurn(turn, db: db)
            try LocalChatRepository.recoverConversationTurns(db)
        }
    }

    static func relaunchTypedYes(_ require: Require) async throws {
        let first = try Questions.harness()
        defer { first.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(first)
        let (reply, _) = try await Questions.cardUp(first, Questions.full, in: first.threadID)
        guard let hold = try Questions.holds(first).waiting().first else { throw Questions.fail("The question is kept") }
        Questions.drop(first)
        try closeAsAfterQuit(first, reply: reply)
        let again = try Questions.reopen(first)
        defer { again.store.conversationTurnLoop?.cancel() }
        try Questions.loaded(again, first.threadID)
        let asking = try first.repository.messages(conversationID: first.threadID).first { $0.id == reply }
        try require(asking?.state == .interrupted, "Quitting while the question waits leaves the asking reply cut off")
        try require(again.store.restoredDocumentQuestions[reply] != nil, "After reopening, the question is shown again")

        _ = try await CompanionAskedWorkFixture.send(again, Questions.yes, typed: true)
        let answered = try Questions.holds(again).hold(id: hold.id)
        try require(answered?.state == .allowed && answered?.answeredBy == .typed, "The typed yes answers the kept question")
        try await CompanionTalkControlFixture.eventually("The document starts") { ((try? Rule.references(again)) ?? []).count == 1 }
        guard let sent = again.transport.records.last(where: { $0.user.hasPrefix(Questions.yes) && $0.messages.first?.content != NativeRequestAuthorizer.waitingPrompt })
        else { throw Questions.fail("The reply to the yes is asked for") }
        let calls = sent.messages.flatMap(\.toolCalls).filter { $0.name == NativeTaskTools.toolName }
        try require(calls.isEmpty && !sent.messages.contains { $0.content.hasPrefix(Questions.full) },
                    "The cut-off exchange is not in what the reply is sent, so the note is the only place it is named: \(calls.count)")
        try require(sent.user.contains(NativeDocumentQuestionNote.allowed(hold.title)),
                    "Beside the yes, the reply is told the document it allowed has started: \(sent.user)")
        try require(!sent.user.contains(NativeInterruptedHistory.failedNote) && !sent.user.contains(NativeInterruptedHistory.stoppedNote),
                    "The reply is not told the asking reply failed, since its question is now answered")
        try require(sent.messages.filter { $0.role == "system" }.allSatisfy { !$0.content.contains(NativeDocumentQuestionNote.lead) },
                    "The note is only beside the yes")
        try await Task.sleep(for: .milliseconds(200))
        try require(again.store.turnConfirmations.isEmpty && again.store.restoredDocumentQuestions.isEmpty && Rule.references(again).count == 1,
                    "Nothing is asked again and nothing more starts")
        let saved = try again.repository.messages(conversationID: again.threadID)
        try require(!saved.contains { $0.text.contains(NativeDocumentQuestionNote.lead) }, "The note is never saved in the chat")
    }

    static func retriedYes(_ require: Require) async throws {
        let hang = NativeDocumentQuestionsBox(false)
        let harness = try Questions.harness(hang: hang)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let rule = try Rule.plant(harness)
        let earlier = try await CompanionAskedWorkFixture.send(harness, Questions.hello, typed: true)
        let hold = try Questions.holds(harness).open(NativeDocumentHold(conversationID: harness.threadID, messageID: earlier.id.uuidString,
                                                                        title: Questions.fullTitle, request: Questions.fullArguments, ruleID: rule.id))
        hang.value = true
        try require(harness.store.sendText(Questions.yes, conversationID: harness.threadID, fromComposer: true), "The yes is accepted")
        try await CompanionTalkControlFixture.eventually("The yes is answered and its reply is held") {
            harness.transport.holding && harness.store.stoppableAnswer(in: harness.threadID) != nil
        }
        guard let yesReply = harness.store.stoppableAnswer(in: harness.threadID) else { throw Questions.fail("The reply to the yes is running") }
        try require(try Questions.holds(harness).hold(id: hold.id)?.answeredBy == .typed, "The yes answered the question before the reply was held")
        harness.store.stopAnswer(yesReply)
        try await Rule.settled(harness)
        hang.value = false
        harness.store.retryAnswer(yesReply)
        try await CompanionTalkControlFixture.eventually("The retried reply finishes") {
            harness.store.conversationTurns.first { $0.assistantMessageID == yesReply }?.state == .complete
        }
        let told = Questions.heard(harness, said: Questions.yes)
        try require(told.count >= 2 && told.allSatisfy { $0.contains(NativeDocumentQuestionNote.allowed(Questions.fullTitle)) },
                    "The retried reply is told the same fact as the first try: \(told.count)")
        try require(try Rule.references(harness).count == 1 && Questions.waitingChecks(harness) == 1,
                    "Retrying checks nothing again and starts nothing more")
    }

    static func stoppedWhileStarting(_ require: Require, fast: Bool = false) async throws {
        let gate = NativeDocumentQuestionsBox(false)
        let harness = try Questions.harness(client: Questions.client(gate: gate))
        defer { harness.store.conversationTurnLoop?.cancel() }
        let rule = try Rule.plant(harness)
        let earlier = try await CompanionAskedWorkFixture.send(harness, Questions.hello, typed: true)
        let hold = try Questions.holds(harness).open(NativeDocumentHold(conversationID: harness.threadID, messageID: earlier.id.uuidString,
                                                                        title: Questions.fullTitle, request: Questions.fullArguments, ruleID: rule.id))
        gate.value = true
        try require(harness.store.sendText(Questions.yes, conversationID: harness.threadID, fromComposer: true), "The yes is accepted")
        try await CompanionTalkControlFixture.eventually("The yes answers the question and the start waits") {
            ((try? Questions.holds(harness).hold(id: hold.id))?.answeredBy == .typed) && harness.store.stoppableAnswer(in: harness.threadID) != nil
        }
        guard let yesReply = harness.store.stoppableAnswer(in: harness.threadID) else { throw Questions.fail("The reply to the yes is running") }
        harness.store.stopAnswer(yesReply)
        if fast {
            try await CompanionTalkControlFixture.eventually("The stopped reply lets go") {
                harness.store.conversationTurns.first { $0.assistantMessageID == yesReply }?.state == .stopped
            }
            let waits = harness.store.documentAnswerWaits
            harness.store.retryAnswer(yesReply)
            try await CompanionTalkControlFixture.eventually("The retry waits on the answer still being started") {
                harness.store.documentAnswerWaits == waits + 1
            }
            let turnID = harness.store.conversationTurns.first { $0.assistantMessageID == yesReply }?.id ?? UUID()
            try require(harness.store.pendingDocumentAnswers.count == 1 && (try harness.repository.documentAnswer(turnID)) == nil
                        && (try Rule.references(harness)).isEmpty,
                        "The retry is waiting before the answer is saved and before the document starts")
            gate.value = false
        } else {
            gate.value = false
            try await CompanionTalkControlFixture.eventually("The start finishes after the stop") { ((try? Rule.references(harness)) ?? []).count == 1 }
            try await CompanionTalkControlFixture.eventually("The answer is kept on the stopped reply") {
                ((try? harness.repository.conversationTurns()) ?? []).first { $0.assistantMessageID == yesReply }?.documentAnswer != nil
            }
            try await Rule.settled(harness)
            harness.store.retryAnswer(yesReply)
        }
        try await CompanionTalkControlFixture.eventually("The retried reply finishes") {
            harness.store.conversationTurns.first { $0.assistantMessageID == yesReply }?.state == .complete
        }
        let told = Questions.heard(harness, said: Questions.yes)
        try require(told.last?.contains(NativeDocumentQuestionNote.allowed(Questions.fullTitle)) == true,
                    "A reply stopped while the document was starting still knows it on Retry")
        try require(try Rule.references(harness).count == 1, "Retrying starts nothing more")
    }

    static func claimCheck(_ require: Require) throws {
        let transport = CompanionAskedWorkTransport { _, _, _ in nil }
        let held = NativeDocumentAnswerHeld()
        var check = NativeCompanionPromiseCheck(assignment: Questions.yes, judge: NativeRequestAuthorizer.chat(transport: transport, model: "m"))
        check.approved = { held.ran }
        try require(check.ran.isEmpty, "Before a yes answers anything, the check is told nothing more")
        held.hold(NativeDocumentQuestionAnswer(note: NativeDocumentQuestionNote.allowed("Mint"), askedIn: UUID(), ran: NativeDocumentQuestionNote.ranLine("Mint")))
        let asked = NativeCompanionClaim.messages(said: Questions.yes, reply: "Your mint guide has started.", earlier: check.ran).map(\.content).joined()
        try require(asked.contains(NativeDocumentQuestionNote.ranLine("Mint")) && check.workNote.contains("Mint"),
                    "Once the yes is answered, the check that reads the reply is told the document started")
    }

    static func liveDecline(_ require: Require) async throws {
        let harness = try Questions.harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        _ = try Rule.plant(harness)
        let (reply, request) = try await Questions.cardUp(harness, Questions.full, in: harness.threadID)
        harness.store.resolveTurnConfirmation(reply, approved: false, requestID: request.id)
        try await Rule.settled(harness)
        try require(try Rule.references(harness).isEmpty, "Decline starts nothing")
        let results = harness.transport.records.flatMap(\.messages).filter { $0.role == "tool" }.map(\.content)
        try require(results.contains { $0.contains(NativeTaskTools.documentDeclined) },
                    "The reply is told the document was declined and the question is settled: \(results)")
        try require(!results.contains { $0.contains(NativeToolLoop.declinedMessage) },
                    "A declined document does not get the general decline line")
        try require(NativeTaskTools.documentDeclined.hasPrefix(NativeToolActivityText.declineMarkers[0]),
                    "A declined document still reads as declined in the step list")
        try require(harness.store.turnConfirmations.isEmpty, "Nothing is asked again")
    }
}
