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
        print("NATIVE TYPED YES REPLY SELFTEST OK (\(counter.value) checks)")
    }

    static func placing(_ require: Require) throws {
        let asked = UUID()
        let answer = NativeDocumentQuestionAnswer(note: NativeDocumentQuestionNote.allowed("Mint"), askedIn: asked)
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
