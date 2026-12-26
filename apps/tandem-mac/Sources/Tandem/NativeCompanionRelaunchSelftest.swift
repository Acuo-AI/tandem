import Foundation

final class NativeCompanionSavedRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [String: String] = [:]
    private var refused: [String] = []
    private var crash: (@Sendable ([NativeTaskGenerationMessage]) -> Bool)?

    var conflicts: [String] { lock.withLock { refused } }

    func crashWhen(_ matches: @escaping @Sendable ([NativeTaskGenerationMessage]) -> Bool) { lock.withLock { crash = matches } }

    func admit(_ phase: String, _ attempt: String, _ ordinal: Int, _ messages: [NativeTaskGenerationMessage],
               _ tools: [NativeTaskGenerationTool]?, _ toolChoice: String) throws {
        let key = "\(phase):\(attempt)-\(ordinal)"
        let digest = NativeTaskGenerationJob.digest(messages, tools: tools, toolChoice: toolChoice)
        let dies = try lock.withLock { () -> Bool in
            if let earlier = saved[key], earlier != digest {
                refused.append(key)
                throw NativeTaskGenerationFailure(code: NativeTaskWorkerFailures.conflictCode)
            }
            saved[key] = digest
            guard let matches = crash, matches(messages) else { return false }
            crash = nil
            return true
        }
        if dies { throw CancellationError() }
    }
}

@MainActor
enum NativeCompanionRelaunchSelftest {
    static func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw NativeTaskFixture.Failure.assertion(message) }
    }

    static func step(_ harness: NativeCompanionHarness, _ requests: NativeCompanionSavedRequests) async throws -> NativeTaskRecord {
        guard let task = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskFixture.Failure.assertion("A step is queued") }
        let model = harness.model
        let result = try await NativeTheseusWorker.step(task, environment: harness.environment) { phase, attempt, ordinal, messages, tools, choice in
            try requests.admit(phase, attempt, ordinal, messages, tools, choice)
            return try model.complete(phase, attempt + "-\(ordinal)", messages, tools)
        }
        return try harness.store.commitStep(task.id, generation: task.generation, step: result)
    }

    static func settle(_ harness: NativeCompanionHarness, _ requests: NativeCompanionSavedRequests) async throws -> NativeTaskRecord {
        var record: NativeTaskRecord?
        for _ in 0..<40 {
            record = try await step(harness, requests)
            if let record, record.state != .queued { return record }
        }
        guard let record else { throw NativeTaskFixture.Failure.assertion("The work ran") }
        return record
    }

    static func relaunch(_ harness: NativeCompanionHarness, _ requests: NativeCompanionSavedRequests) async throws {
        var died = false
        for _ in 0..<40 where !died {
            do {
                let record = try await step(harness, requests)
                try require(record.state == .queued, "The work is still going when the app goes away: \(record.state)")
            } catch is CancellationError { died = true }
        }
        try require(died, "The app went away while a request was out")
        _ = try harness.store.recover()
        _ = try harness.ledger.recoverAtBringUp()
        harness.clock.advance(5)
    }

    nonisolated static func answered(_ messages: [NativeTaskGenerationMessage]) -> Bool {
        !NativeCompanionScriptedModel.toolResults(messages).isEmpty
    }

    static func run() async throws {
        let schedule = UUID().uuidString.lowercased()
        let script: @Sendable ([NativeTaskGenerationMessage]) -> NativeTaskGenerationCompletion = { messages in
            answered(messages) ? .text("The garden has three beds.") : NativeCompanionScriptedModel.call("garden_status", "{}")
        }

        let reading = try NativeCompanionHarness(rules: [:], script: script)
        let id = try reading.create("Check the garden", mode: "scheduled", scheduleID: schedule)
        let requests = NativeCompanionSavedRequests()
        requests.crashWhen(answered)
        try await relaunch(reading, requests)
        try require(reading.service.count("garden_status") == 1, "The scheduled run had read the garden before the app went away")
        let finished = try await settle(reading, requests)
        let kinds = try reading.store.events(taskID: id).map(\.kind)
        try require(finished.state == .completed && (try reading.result(finished)["report"] as? String ?? "").contains("three beds"),
                    "A scheduled run picked up after a relaunch finishes with its answer: \(finished.state)")
        try require(requests.conflicts.count == 1,
                    "The request repeated after the relaunch no longer matched the saved one: \(requests.conflicts)")
        try require(!kinds.contains("failed") && kinds.filter { $0 == "completed" }.count == 1 && reading.service.count("garden_status") == 1,
                    "The run finishes once and never repeats the step it had already done: \(kinds)")

        let twice = try NativeCompanionHarness(rules: [:], script: script)
        let twiceID = try twice.create("Check the garden", mode: "scheduled", scheduleID: schedule)
        let repeated = NativeCompanionSavedRequests()
        repeated.crashWhen(answered)
        try await relaunch(twice, repeated)
        repeated.crashWhen(answered)
        try await relaunch(twice, repeated)
        let again = try await settle(twice, repeated)
        try require(again.state == .completed && repeated.conflicts.count == 2 && twice.service.count("garden_status") == 1
                    && !(try twice.store.events(taskID: twiceID).map(\.kind)).contains("failed"),
                    "A second relaunch during the same request is survived too: \(again.state) \(repeated.conflicts)")

        let stopsHere = "this work stops here"
        let closing = try NativeCompanionHarness(rules: [:]) { messages in
            messages.first?.content.contains(stopsHere) == true
                ? .text("I couldn't read the garden.")
                : NativeCompanionScriptedModel.call("garden_status", "{broken", id: "broken-\(NativeCompanionScriptedModel.toolResults(messages).count)-\(messages.count)")
        }
        _ = try closing.create("Check the garden", mode: "scheduled", scheduleID: schedule)
        let last = NativeCompanionSavedRequests()
        last.crashWhen { $0.first?.content.contains(stopsHere) == true }
        try await relaunch(closing, last)
        let closed = try await settle(closing, last)
        let shown = try NativeTheseusSelftest.shown(closing, closed, assignment: "Check the garden")
        try require(closed.state == .failed && last.conflicts.count == 1 && shown.card.milestone == NativeTaskProjection.couldNotFinish
                    && (shown.snapshot.result?.report ?? "").hasPrefix("I couldn't read the garden."),
                    "A relaunch during the closing request still ends with what the run wrote: \(closed.state) \(last.conflicts) \(shown.snapshot.result?.report ?? "")")
    }
}
