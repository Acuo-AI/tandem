import Foundation

@MainActor
enum ScheduledRunLinesSelftest {
    typealias Send = ScheduledRunSendSelftest

    static let first = "Looking up the moon guide now."
    static let second = "Checking a second source for its color."

    static func run() async throws {
        try plain()
        try await automatic()
        try await manual()
        print("  scheduled run lines OK (a run's lines are folded into its one reply, other work's lines and ordinary chats unchanged, lines show in the working reply, the new reply marker skips them, an automatic run keeps them under Worked for, a Run now result drops them, one reply with one action row after the run)")
    }

    static func line(_ reference: String, _ text: String) -> Message {
        NativeTaskDelivery.lineMessage(referenceID: UUID(uuidString: reference) ?? UUID(), text: text, now: Date())
    }

    static func plain() throws {
        let run = UUID().uuidString
        let other = UUID().uuidString
        let mine = line(run, first)
        let theirs = line(other, second)
        var result = Message(role: .assistant, text: "Luma is blue.", state: .complete)
        result.contentType = .deliveredResult
        result.delivery = NativeDeliveredMessage(referenceID: run, kind: NativeDeliveredMessage.result, title: "", finished: true)
        let runs: Set<String> = [run.lowercased()]
        try Send.check(ScheduledRunLines.folded(mine, runs: runs), "plain: a run's line is folded")
        try Send.check(!ScheduledRunLines.folded(theirs, runs: runs), "plain: a line from other work is not folded")
        try Send.check(!ScheduledRunLines.folded(result, runs: runs), "plain: the run's result is not folded")
        try Send.check(!ScheduledRunLines.folded(mine, runs: []), "plain: nothing is folded without a run")
        try Send.check(ScheduledRunLines.lines([mine, theirs, result, line(run, "  ")], reference: run.uppercased()) == [first],
                       "plain: a run's lines are its own, in order, without blank ones")
    }

    static func reload(_ scene: Send.Scene, _ label: String) throws -> Conversation {
        guard let index = scene.store.conversations.firstIndex(where: { $0.id == scene.conversationID }) else {
            throw NativeTaskFixture.Failure.assertion("\(label): the schedule's chat is loaded")
        }
        scene.store.conversations[index].messages = try scene.repository.messages(conversationID: scene.conversationID)
        return scene.store.conversations[index]
    }

    static func say(_ scene: Send.Scene, _ texts: [String], reference: UUID) throws {
        for text in texts {
            let ordinal = try scene.repository.messages(conversationID: scene.conversationID).count
            try scene.repository.saveMessage(NativeTaskDelivery.lineMessage(referenceID: reference, text: text, now: Date()),
                                             conversationID: scene.conversationID, ordinal: ordinal)
        }
    }

    static func whileWorking(_ scene: Send.Scene, _ label: String) throws {
        try say(scene, [first, second], reference: scene.reference.id)
        try say(scene, ["Another job's note."], reference: UUID())
        let chat = try reload(scene, label)
        let shown = scene.store.transcriptMessages(chat)
        try Send.check(!shown.contains { $0.contentType == .deliveredLine && $0.delivery?.referenceID.lowercased() == scene.reference.id.uuidString.lowercased() },
                       "\(label): the run's lines are not drawn as replies of their own")
        try Send.check(shown.contains { $0.text == "Another job's note." }, "\(label): a line from other work in the chat still shows")
        try Send.check(shown.contains { $0.id == scene.runReply.id }, "\(label): the run's working reply shows")
        try Send.check(scene.store.scheduleRunWorkingLines(scene.runReply) == [first, second], "\(label): the working reply carries the run's lines in order",
                       "\(scene.store.scheduleRunWorkingLines(scene.runReply))")
        let lineIDs = Set(chat.messages.filter { $0.text == first || $0.text == second }.map(\.id))
        try Send.check(lineIDs.count == 2 && scene.store.answeredReplies(chat).allSatisfy { !lineIDs.contains($0) },
                       "\(label): the new reply marker doesn't count the run's lines or point at them")
        try Send.check(scene.store.withoutRunLines(chat).allSatisfy { !lineIDs.contains($0.id) }, "\(label): scrolling targets only drawn rows")
        let latest = scene.store.latestScheduleMessage(scene.schedule.id, in: scene.conversationID)
        try Send.check(latest.map { !lineIDs.contains($0) } ?? true, "\(label): opening the schedule's chat never scrolls to a folded line")
        let ordinary = Conversation(id: UUID().uuidString, title: "Plain", messages: chat.messages, updatedAt: Date())
        try Send.check(scene.store.transcriptMessages(ordinary).filter { $0.contentType == .deliveredLine }.count == 3,
                       "\(label): an ordinary chat draws every line as before")
    }

    static func finished(_ scene: Send.Scene, _ label: String) async throws -> (Conversation, Message) {
        await scene.gate.bump("open")
        try Send.check(try await scene.harness.wait(seconds: 90) { try Send.snapshotState(scene) == .completed }, "\(label): the run's work finishes")
        var result: Message?
        try Send.check(try await scene.harness.wait(seconds: 30) {
            result = try scene.repository.messages(conversationID: scene.conversationID).first { $0.contentType == .deliveredResult }
            return result != nil
        }, "\(label): the run's result arrives")
        var settled = scene.run
        settled.outcome = .completed
        settled.finishedAt = Date()
        try scene.scheduleStore.saveRun(settled)
        scene.store.reloadSchedules()
        let chat = try reload(scene, label)
        guard let result else { throw NativeTaskFixture.Failure.assertion("\(label): the run's result is saved") }
        try Send.check(scene.store.answeredReplies(chat).contains(result.id), "\(label): the new reply marker counts the result")
        let shown = scene.store.transcriptMessages(chat)
        try Send.check(!shown.contains { $0.id == scene.runReply.id }, "\(label): the working reply is gone once the run is done")
        let replies = shown.filter { $0.role == .assistant && $0.text != "Another job's note." }
        try Send.check(replies.map(\.id) == [result.id], "\(label): the run reads as one reply, so one action row", "\(replies.map(\.contentType))")
        try Send.check(AssistantBody.showsActionRow(companionThread: false, state: result.state), "\(label): that reply has its action row")
        return (chat, result)
    }

    static func automatic() async throws {
        let label = "automatic run"
        let scene = try await Send.scene(starts: true, open: false)
        do {
            try Send.check(try await scene.harness.wait(seconds: 60) { try Send.snapshotState(scene) == .running }, "\(label): the run's work begins")
            try whileWorking(scene, label)
            let (_, result) = try await finished(scene, label)
            let said = scene.store.scheduledResultLines(result)
            try Send.check(said == [first, second], "\(label): the run's lines go under its Worked for line", "\(said)")
            let header = ScheduledRunHeader.kind(companionThread: false, ranAt: scene.store.scheduledResultStart(result),
                                                 worked: scene.store.scheduledResultWorked(result))
            guard case .worked = header else { throw NativeTaskFixture.Failure.assertion("\(label): the result is drawn under a Worked for line: \(header)") }
            try Send.check(ScheduledRunWorkedLine.opens(steps: scene.store.scheduledResultSteps(result), said: said),
                           "\(label): Worked for opens to show the lines even with no steps")
            try Send.check(!ScheduledRunWorkedLine.opens(steps: [], said: []), "\(label): Worked for with nothing in it doesn't open")
        } catch {
            await Send.finish(scene)
            throw error
        }
        await Send.finish(scene)
    }

    static func manual() async throws {
        let label = "Run now"
        let scene = try await Send.scene(starts: true, open: false, manual: true)
        do {
            try Send.check(try await scene.harness.wait(seconds: 60) { try Send.snapshotState(scene) == .running }, "\(label): the run's work begins")
            try whileWorking(scene, label)
            let (chat, result) = try await finished(scene, label)
            try Send.check(scene.store.scheduledResultManual(result), "\(label): the result is from Run now")
            try Send.check(scene.store.scheduledResultLines(result).isEmpty, "\(label): the lines go once the result is there")
            let header = ScheduledRunHeader.kind(companionThread: false, ranAt: scene.store.scheduledResultStart(result),
                                                 worked: scene.store.scheduledResultWorked(result))
            if case .worked = header { throw NativeTaskFixture.Failure.assertion("\(label): a Run now result has no Worked for line") }
            try Send.check(!scene.store.transcriptMessages(chat).contains { $0.text == first || $0.text == second }, "\(label): no line is drawn after the run")
        } catch {
            await Send.finish(scene)
            throw error
        }
        await Send.finish(scene)
    }
}
