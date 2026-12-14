import Combine
import Foundation
import GRDB

@MainActor
enum IdleMeasureSelftest {
    static func run() throws {
        let require = NativeTaskFixture.require
        let half = IdleMeasure.reading(cpuBefore: 1, cpuAfter: 6, changes: 20, seconds: 10)
        try require(half == IdleMeasure.Reading(cpu: 50, changes: 2), "Five seconds of work in ten is half of one core")
        try require(IdleMeasure.reading(cpuBefore: 1, cpuAfter: 2, changes: 3, seconds: 0) == IdleMeasure.Reading(cpu: 0, changes: 0), "No time gives no reading")
        try require(IdleMeasure.cpuSeconds() > 0, "The process's own time can be read")
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
        store.reloadNativeTaskReferences()
        var announced = 0
        let watching = store.objectWillChange.sink { _ in announced += 1 }
        store.reloadNativeTaskReferences()
        store.reloadNativeTaskReferences()
        watching.cancel()
        try require(announced == 0, "Reading saved work again when nothing changed announces no change")
        try rememberedReferences()
        try unchangedFailure()
        try quietProjection()
        try heartbeatLeavesSavedWorkAlone()
        try rememberedParse()
        print("  idle measure OK (a reading's maths, the process's own time, an unchanged reload announces nothing, saved work is read again only after a write, an unchanged failure or card writes nothing, a reply is parsed once)")
    }

    static func workRepository() throws -> (repository: LocalChatRepository, conversationID: String) {
        let repository = try LocalChatRepository(inMemory: true)
        let conversation = Conversation(id: UUID().uuidString, title: "Saved work", messages: [], updatedAt: Date())
        try repository.saveConversation(conversation)
        return (repository, conversation.id)
    }

    static func rememberedReferences() throws {
        let require = NativeTaskFixture.require
        let (repository, conversationID) = try workRepository()
        let question = "Find three quiet cafes near the river"
        let origin = try IdleMeasureTools.workOrigin(repository, conversationID: conversationID, asked: question, at: Date())
        let request = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: "Compare quiet reading spaces", mode: "manual"))
        let reference = try repository.prepareTaskReference(origin: origin, engine: IdleMeasureTools.fixtureEngine, request: request, profile: nil)
        let read = try repository.taskReferences(conversationID: nil)
        try require(read.map(\.id) == [reference.id] && read.first?.asked == NativeResearchTaskRequest.shortTitle(question),
                    "Saved work is read with the question that asked for it")
        let again = try repository.taskReferences(conversationID: nil)
        try require(again == read, "Reading saved work again with no write returns the same work")
        repository.taskReferencesRead.withLock { held in held = held.map { (token: $0.token, references: [NativeTaskReference]()) } }
        try require(try repository.taskReferences(conversationID: nil).isEmpty, "Reading saved work again with no write uses what was read before")
        let failure = "Nothing answered."
        let failed = try repository.failTaskDelivery(id: reference.id, permanent: false, message: failure)
        let written = try repository.taskReferences(conversationID: nil)
        try require(written == [failed] && written.first?.lastDeliveryError == failure, "Saved work is read again after a write to it")
        let renamed = "Look for a bright corner table downtown"
        try repository.database.write { db in
            try db.execute(sql: "UPDATE messages SET content = ? WHERE id = ?", arguments: [renamed, origin.userMessageID.uuidString])
        }
        let retitled = try repository.taskReferences(conversationID: nil)
        try require(retitled.first?.asked == NativeResearchTaskRequest.shortTitle(renamed),
                    "A changed question is read back after it is saved, found \(retitled.first?.asked ?? "nothing")")
    }

    static func unchangedFailure() throws {
        let require = NativeTaskFixture.require
        let (repository, conversationID) = try workRepository()
        let request = try IdleMeasureTools.workRequest(0, kind: "not sent")
        let origin = try IdleMeasureTools.workOrigin(repository, conversationID: conversationID, asked: request.objective, at: Date())
        let reference = try repository.prepareTaskReference(origin: origin, engine: IdleMeasureTools.fixtureEngine, request: request, profile: nil)
        let failure = "Nothing answered."
        let start = try repository.taskChangeToken()
        _ = try repository.failTaskDelivery(id: reference.id, permanent: false, message: failure)
        let before = try repository.taskChangeToken()
        try require(before != start, "A new failure is written")
        let again = try repository.failTaskDelivery(id: reference.id, permanent: false, message: failure)
        let after = try repository.taskChangeToken()
        try require(after == before && again.lastDeliveryError == failure, "The same failure again writes nothing")
        let other = "The request was refused."
        _ = try repository.failTaskDelivery(id: reference.id, permanent: false, message: other)
        let moved = try repository.taskChangeToken()
        let saved = try repository.taskReference(id: reference.id)
        try require(moved != before && saved?.lastDeliveryError == other, "A different failure is written and saved")
    }

    static func heartbeatLeavesSavedWorkAlone() throws {
        let require = NativeTaskFixture.require
        let (repository, conversationID) = try workRepository()
        let schedules = NativeScheduleStore(database: repository.database)
        try schedules.recordHeartbeat(Date())
        let before = try repository.taskChangeToken()
        try schedules.recordHeartbeat(Date().addingTimeInterval(15))
        try require(try repository.taskChangeToken() == before, "Saving the schedules heartbeat doesn't make saved work get read through again")
        try require(try schedules.heartbeat() != nil, "The heartbeat is still saved")
        try repository.database.write { db in
            try db.execute(sql: "UPDATE native_scheduler_state SET value = value + 1 WHERE key = 'heartbeat'")
            try db.execute(sql: "UPDATE conversations SET title = 'Saved work, renamed' WHERE id = ?", arguments: [conversationID])
        }
        let mixed = try repository.taskChangeToken()
        try require(mixed != before, "A write that touches anything besides the heartbeat is noticed")
        try? repository.database.write { db in
            try db.execute(sql: "UPDATE conversations SET title = 'Never kept' WHERE id = ?", arguments: [conversationID])
            throw CancellationError()
        }
        try require(try repository.taskChangeToken() == mixed, "A write that was undone isn't counted")
        try schedules.recordHeartbeat(Date().addingTimeInterval(30))
        try require(try repository.taskChangeToken() == mixed, "A heartbeat after an undone write still isn't counted")
    }

    static func quietProjection() throws {
        let require = NativeTaskFixture.require
        let (repository, conversationID) = try workRepository()
        let request = try IdleMeasureTools.workRequest(0, kind: "no card state")
        let origin = try IdleMeasureTools.workOrigin(repository, conversationID: conversationID, asked: request.objective, at: Date())
        let reference = try repository.prepareTaskReference(origin: origin, engine: IdleMeasureTools.fixtureEngine, request: request, profile: nil)
        let queued = try NativeTaskDeliverySelftest.snapshot(reference, remote: UUID().uuidString, state: "queued")
        _ = try repository.acknowledgeTaskReference(id: reference.id, snapshot: queued)
        let first = try repository.projectTask(id: reference.id, snapshot: nil)
        let held = try repository.taskReference(id: reference.id)
        let projection = try repository.taskProjection(id: reference.id)
        try require(first != nil && held?.snapshot?.state.isTerminal == false && projection != nil && projection?.snapshot == nil,
                    "The work holds a running state while its card has none saved")
        let before = try repository.taskChangeToken()
        let again = try repository.projectTask(id: reference.id, snapshot: nil)
        let after = try repository.taskChangeToken()
        try require(after == before, "Drawing an unchanged card with no saved state writes nothing")
        try require(again != nil && again?.blocks == first?.blocks, "Drawing an unchanged card still returns its blocks")
    }

    static func rememberedParse() throws {
        let require = NativeTaskFixture.require
        let marker = UUID().uuidString
        let text = "Here is what I found.\n\n<details type=\"tool_calls\" done=\"true\" id=\"call_\(marker)\" name=\"web_search\" arguments=\"{}\">\n"
            + "<summary>Tool Executed</summary>\nFound \(marker)\n</details>\n\nThat is all."
        let first = ToolCallParser.parse(text)
        let second = ToolCallParser.parse(text)
        try require(first.calls.count == 1 && second.clean == first.clean && second.calls == first.calls,
                    "Parsing the same reply twice returns the same text and the same calls")
        let other = ToolCallParser.parse(text + " One more line.")
        try require(other.clean != first.clean && other.calls.count == 1 && other.calls.map(\.id) != first.calls.map(\.id),
                    "A different reply is parsed on its own")
    }

    static func quietTicks() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
        let schedule = NativeScheduleStore(database: repository.database)
        await store.runTurnSchedulingTick()
        let settled = store.conversationTurnToken
        try require(settled != nil, "The first scheduling tick reads the saved answers")
        var announced = 0
        let watching = store.objectWillChange.sink { _ in announced += 1 }
        defer { watching.cancel() }
        try schedule.recordHeartbeat(Date())
        await store.runTurnSchedulingTick()
        let moved = try repository.conversationTurnChangeToken()
        try require(store.conversationTurnToken != settled && store.conversationTurnToken == moved,
                    "A scheduling tick reads again after an unrelated write")
        try require(announced == 0, "A scheduling tick after an unrelated write announces nothing, announced \(announced)")

        let conversation = Conversation(id: UUID().uuidString, title: "Garden notes", messages: [], updatedAt: Date())
        let ask = Message(role: .user, text: "Which bed gets more light?")
        let answer = Message(role: .assistant, text: "The north bed.", state: .complete)
        var turn = NativeConversationTurn(id: UUID(), conversationID: conversation.id, userMessageID: ask.id, assistantMessageID: answer.id,
            mode: .chat, profile: "", enabledToolIDs: [], persona: "", userScope: "", instructions: "", grounding: [],
            memorySettings: .fresh, createdAt: Date(), history: [NativeTurnHistoryMessage(ask)])
        turn.state = .complete
        try repository.acceptTurn(turn, conversation: conversation, user: ask, reply: answer)
        announced = 0
        await store.runTurnSchedulingTick()
        try require(store.conversationTurns.map(\.id) == [turn.id] && announced > 0,
                    "A turn saved elsewhere is picked up and announced, announced \(announced)")

        announced = 0
        let held = store.conversationTurnToken
        try schedule.recordHeartbeat(Date().addingTimeInterval(1))
        await store.runTurnSchedulingTick()
        try require(store.conversationTurnToken != held && announced == 0,
                    "With a finished turn saved, a tick after an unrelated write announces nothing, announced \(announced)")
        try require(!store.generating, "Nothing is generating after quiet ticks")
        try await finishedAmongRunning()
        print("  idle measure ticks OK (a tick after an unrelated write announces nothing, a newly saved turn is announced, one answer finishing while another runs is announced)")
    }

    static func finishedAmongRunning() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
        var running: [NativeConversationTurn] = []
        var answers: [Message] = []
        for title in ["Garden notes", "Trip notes"] {
            let conversation = Conversation(id: UUID().uuidString, title: title, messages: [], updatedAt: Date())
            let ask = Message(role: .user, text: "What comes first?")
            let answer = Message(role: .assistant, text: "", state: .streaming)
            let turn = NativeConversationTurn(id: UUID(), conversationID: conversation.id, userMessageID: ask.id, assistantMessageID: answer.id,
                mode: .chat, profile: "", enabledToolIDs: [], persona: "", userScope: "", instructions: "", grounding: [],
                memorySettings: .fresh, createdAt: Date(), history: [NativeTurnHistoryMessage(ask)])
            try repository.acceptTurn(turn, conversation: conversation, user: ask, reply: answer)
            let claim = try repository.claimTurn(turn.id, attempt: UUID())
            try require(claim != nil, "A saved turn can be claimed")
            guard let claimed = claim else { return }
            store.turnExecutions[claimed.id] = NativeTurnExecution(claimed)
            running.append(claimed)
            answers.append(answer)
        }
        store.generating = true
        await store.runTurnSchedulingTick()
        try require(store.turnExecutions.count == 2 && store.generating, "Two answers are running")
        var announced = 0
        let watching = store.$generating.dropFirst().sink { _ in announced += 1 }
        defer { watching.cancel() }
        var done = answers[0]
        done.text = "Soil."
        done.state = .complete
        try repository.finishTurn(running[0].id, attempt: running[0].attempt, state: .complete, message: done, ordinal: 1)
        await store.runTurnSchedulingTick()
        try require(store.turnExecutions[running[0].id] == nil && store.turnExecutions[running[1].id] != nil,
                    "The finished answer stops and the other keeps running")
        try require(store.generating && announced > 0, "One answer finishing while another runs is announced, announced \(announced)")
        announced = 0
        await store.runTurnSchedulingTick()
        try require(announced == 0, "With one answer still running and nothing new, a tick announces nothing, announced \(announced)")
    }
}
