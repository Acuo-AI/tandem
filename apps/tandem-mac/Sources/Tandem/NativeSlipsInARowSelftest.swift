import Foundation

@MainActor
enum NativeSlipsInARowSelftest {
    static func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw NativeTaskFixture.Failure.assertion(message) }
    }

    nonisolated static func slip() -> NativeToolCallProblem {
        NativeToolRepair.unknown(NativeCompanionWorker.unknownTool, offered: ["garden_status"])
    }

    static func counting() throws {
        let unknown = NativeToolRepairs.unknownKey
        var scattered = NativeToolRepairs()
        for _ in 0..<4 {
            _ = scattered.answer(slip(), key: unknown)
            _ = scattered.answer(slip(), key: unknown)
            scattered.ran()
        }
        try require(!scattered.isClosed(unknown) && !scattered.askedForUnavailable,
                    "Names that aren't offered, with a step that ran between them, never use up the tries")

        var row = NativeToolRepairs()
        for _ in 0..<NativeToolRepairs.maximumRepairs { _ = row.answer(slip(), key: unknown) }
        try require(!row.isClosed(unknown), "Two names that aren't offered in a row are still answered with a correction")
        let last = row.answer(slip(), key: unknown)
        try require(row.isClosed(unknown) && row.askedForUnavailable && last.fields["closed"] == .bool(true),
                    "A third name that isn't offered in a row still closes it")
        row.ran()
        try require(row.isClosed(unknown), "Once closed, a later step that runs doesn't open it again")

        var named = NativeToolRepairs()
        _ = named.answer(slip(), key: "water_bed")
        _ = named.answer(slip(), key: "water_bed")
        named.ran()
        _ = named.answer(slip(), key: "water_bed")
        try require(named.isClosed("water_bed") && !named.askedForUnavailable,
                    "A named step's count is still cleared only when that step runs")
    }

    static func run() async throws {
        try counting()

        let unknown = NativeToolRepairs.unknownKey
        let scattered = try NativeCompanionHarness(rules: [:]) { messages in
            let answered = NativeCompanionScriptedModel.toolResults(messages).count
            if answered >= 8 { return .text("The garden has three beds.") }
            return answered % 2 == 0
                ? NativeCompanionScriptedModel.call("garden_overview_\(answered)", "{}", id: "slip-\(answered)")
                : NativeCompanionScriptedModel.call("garden_status", "{}", id: "read-\(answered)")
        }
        _ = try scattered.create("Check the garden", mode: "scheduled", scheduleID: UUID().uuidString.lowercased())
        let finished = try await NativeTheseusSelftest.settle(scattered)
        try require(finished.state == .completed && scattered.service.count("garden_status") == 4
                    && (try scattered.result(finished)["report"] as? String ?? "").contains("three beds"),
                    "Four names that aren't offered, spread through a run with steps that ran between them, don't end it: \(finished.state)")

        let failing = try NativeCompanionHarness(rules: [:]) { messages in
            switch NativeCompanionScriptedModel.toolResults(messages).count {
            case 0, 1, 3: return NativeCompanionScriptedModel.call("garden_overview", "{}", id: "slip-\(messages.count)")
            case 2: return NativeCompanionScriptedModel.call("garden_status", "{}", id: "read")
            default: return .text("The garden couldn't be read just now.")
            }
        }
        failing.service.readFailures = 50
        _ = try failing.create("Check the garden", mode: "scheduled", scheduleID: UUID().uuidString.lowercased())
        let survived = try await NativeTheseusSelftest.settle(failing)
        try require(survived.state == .completed && failing.service.count("garden_status") > 0,
                    "A step that was run and failed still breaks the row: \(survived.state)")

        let changing = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
            switch NativeCompanionScriptedModel.toolResults(messages).count {
            case 0, 1, 3: return NativeCompanionScriptedModel.call("garden_overview", "{}", id: "slip-\(messages.count)")
            case 2: return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "water")
            default: return .text("The north bed is watered.")
            }
        }
        _ = try changing.create()
        let watered = try await NativeTheseusSelftest.settle(changing)
        try require(watered.state == .completed && changing.service.count("water_bed") == 1,
                    "A change that was run breaks the row too: \(watered.state)")

        let stuck = try NativeCompanionHarness(rules: [:]) { messages in
            let answered = NativeCompanionScriptedModel.toolResults(messages).count
            if answered <= NativeToolRepairs.maximumRepairs {
                return NativeCompanionScriptedModel.call("garden_overview", "{}", id: "slip-\(answered)")
            }
            return .text("I couldn't check the garden.")
        }
        let stuckID = try stuck.create("Check the garden", mode: "scheduled", scheduleID: UUID().uuidString.lowercased())
        let ended = try await NativeTheseusSelftest.settle(stuck)
        let shown = try NativeTheseusSelftest.shown(stuck, ended, assignment: "Check the garden")
        let last = try stuck.store.events(taskID: stuckID).last { $0.kind == "failed" }
        let said = try last.map { try NativeTaskStore.object($0.data)["message"] as? String } ?? nil
        try require(ended.state == .failed && stuck.service.count("garden_status") == 0
                    && (shown.snapshot.result?.report ?? "").hasPrefix("I couldn't check the garden."),
                    "Three names that aren't offered in a row still end the run, with what it wrote kept: \(ended.state)")
        try require(shown.card.milestone == NativeTheseusWorker.unavailableStepMessage && said == NativeTheseusWorker.unavailableStepMessage
                    && shown.snapshot.checkpoint.failureReason == NativeTheseusWorker.unavailableStepReason
                    && NativeTheseusWorker.unavailableStepMessage != NativeTaskProjection.couldNotFinish,
                    "The ending says the model kept asking for something that isn't available: \(shown.card.milestone) / \(said ?? "")")
        let delivered = NativeTaskDelivery.resultMessage(reference: shown.reference, snapshot: shown.snapshot, scheduled: true, scheduleChat: true)
        try require(delivered?.text.contains("I couldn't check the garden.") == true && delivered?.text.contains(NativeTheseusWorker.unavailableStepMessage) == true,
                    "The schedule's own chat shows what the run wrote and says why it ended: \(delivered?.text ?? "")")
        let written = try NativeCompanionHarness(rules: [.documents: .handOff]) { messages in
            let answered = NativeCompanionScriptedModel.toolResults(messages).count
            if answered <= NativeToolRepairs.maximumRepairs {
                return NativeCompanionScriptedModel.call("garden_overview", "{}", id: "slip-\(answered)")
            }
            return .text(NativeDocumentSaveSelftest.essay)
        }
        written.model.classifier { .text("{\"keep\": true}") }
        _ = try written.create(NativeDocumentSaveSelftest.assignment, mode: "scheduled", scheduleID: UUID().uuidString.lowercased())
        let unsaved = try await NativeTheseusSelftest.settle(written)
        let kept = try NativeTheseusSelftest.shown(written, unsaved, assignment: NativeDocumentSaveSelftest.assignment)
        let told = NativeTaskDelivery.resultMessage(reference: kept.reference, snapshot: kept.snapshot, scheduled: true, scheduleChat: true)
        try require(unsaved.state == .failed && told?.text.contains(NativeDocumentSaveSelftest.line) == true
                    && told?.text.contains(NativeTheseusWorker.unavailableStepMessage) == true,
                    "A long write-up that can't be saved as a document still says why the run ended: \(unsaved.state) / \(told?.text ?? "")")
        var reused = NativeToolRepairs()
        _ = reused.answer(slip(), key: unknown)
        _ = reused.answer(slip(), key: unknown)
        reused.settled("garden_status")
        _ = reused.answer(slip(), key: unknown)
        try require(reused.isClosed(unknown), "Clearing a named step's own count doesn't clear the count for names that aren't offered")
        try require(CompanionTalkCopy.reasons[NativeTheseusWorker.unavailableStepReason] != nil,
                    "The companion is told why that work ended")
    }
}
