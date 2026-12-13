import Foundation

final class NativeTurnKeepModel: @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    private var peak = 0

    var busy: Bool { lock.withLock { running > 0 } }
    var most: Int { lock.withLock { peak } }

    func enter() {
        lock.withLock {
            running += 1
            peak = max(peak, running)
        }
    }

    func leave() { lock.withLock { running -= 1 } }
}

@MainActor
enum NativeTaskTurnKeepSelftest {
    struct Observed: CustomStringConvertible {
        let turns: [String: Int]
        let lost: [String: Int]
        let resumedAfterLoss: [String: Int]
        let states: [NativeTaskState?]
        let most: Int
        let calls: [Int]
        let order: [String]
        let handoffs: [Double]
        let queued: [String: [Double]]

        var totalLost: Int { lost.values.reduce(0, +) }
        var totalResumed: Int { resumedAfterLoss.values.reduce(0, +) }

        var description: String {
            "turns \(turns.sorted { $0.key < $1.key }.map(\.value)), lost \(lost.sorted { $0.key < $1.key }.map(\.value)), "
                + "resumed after a loss \(totalResumed), final states \(states.map { $0.map { "\($0)" } ?? "none" }), "
                + "most model calls at once \(most), plan/search/synthesize \(calls), claims \(order), "
                + "seconds from a step ending to the next start \(seconds(handoffs)), "
                + "seconds each work waited from its step ending to its next start: first \(seconds(queued["first"] ?? [])), second \(seconds(queued["second"] ?? []))"
        }

        func seconds(_ values: [Double]) -> String {
            "[" + values.map { String(format: "%.2f", $0) }.joined(separator: ", ") + "]"
        }
    }

    static func run() async throws {
        let require = NativeTaskFixture.require
        let before = try await observe(presenceWaitSeconds: 0)
        print("  started work turn, claim without waiting for the broker: \(before)")
        try require(before.totalLost > 0 && before.totalResumed > 0,
                    "Without the wait, work claimed right after another piece of work's model call loses its turn and is resumed at the back: \(before)")
        let after = try await observe(presenceWaitSeconds: NativeTaskGenerationExchange.presenceSeconds)
        print("  started work turn, claim waits for the broker: \(after)")
        try require(after.totalLost == 0 && after.totalResumed == 0,
                    "Work claimed right after another piece of work's model call keeps its turn: \(after)")
        try require(after.turns.count == 2 && after.turns.values.allSatisfy { $0 >= 2 },
                    "Both pieces of work were given turns while they overlapped: \(after)")
        try require(after.states == [.completed, .completed], "Both pieces of work finish: \(after)")
        try require(after.most == 1 && before.most == 1, "Only one model call for started work runs at a time: \(before.most), \(after.most)")
        try require(after.calls == [2, 2, 2], "No step ran twice: \(after.calls)")
        print("  started work turn OK (a claim right after another piece of work's model call waits for the broker instead of losing its turn)")
    }

    static func observe(presenceWaitSeconds: Double) async throws -> Observed {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let model = NativeTurnKeepModel()
        let callSeconds = NativeTaskGenerationExchange.presenceSeconds + 0.5
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter,
            isProfileAvailable: { _ in
                try? await Task.sleep(for: .milliseconds(400))
                return true
            }, presenceWaitSeconds: presenceWaitSeconds) { job in
                model.enter()
                defer { model.leave() }
                try await Task.sleep(for: .seconds(callSeconds))
                return NativeTaskWaitingSelftest.answer(job)
            }
        let store = harness.engine.store
        try await harness.start()
        let first = try await harness.submit("What color is the fictional moon Luma?")
        try require(try await harness.wait(seconds: 30) { model.busy }, "The first work reaches the model")
        let mark = try store.latestEventID()
        let second = try await harness.submit("What color is the fictional moon Nyx?")
        let settled = try await harness.wait(seconds: 120) {
            try [first, second].allSatisfy { try harness.state($0) == .completed }
        }
        let states = try [first, second].map { try harness.state($0) }
        await harness.stop()
        try require(settled, "Both pieces of work settle: \(states)")
        var events: [NativeTaskEventRecord] = []
        var cursor = mark
        while true {
            let page = try store.events(after: cursor, limit: 200)
            guard let last = page.last else { break }
            events += page
            cursor = last.id
        }
        let ids = [first, second].compactMap(\.remoteTaskID)
        try require(ids.count == 2, "Both pieces of work were handed over")
        var turns: [String: Int] = [:]
        var lost: [String: Int] = [:]
        var resumed: [String: Int] = [:]
        var waiting: Set<String> = []
        var order: [String] = []
        var handoffs: [Double] = []
        var queued: [String: [Double]] = [:]
        var lastEnd: Double?
        var readyAt: [String: Double] = [:]
        var startedAt: [String: Double] = [:]
        for event in events where ids.contains(event.taskID) {
            let name = event.taskID == ids[0] ? "first" : "second"
            switch event.kind {
            case "started":
                turns[name, default: 0] += 1
                order.append(name)
                if let lastEnd { handoffs.append(event.createdAt - lastEnd) }
                startedAt[name] = event.createdAt
            case "resumed":
                if waiting.remove(name) != nil { resumed[name, default: 0] += 1 }
            case "created":
                readyAt[name] = event.createdAt
            default:
                lastEnd = event.createdAt
                if event.state == .blocked {
                    lost[name, default: 0] += 1
                    waiting.insert(name)
                    continue
                }
                if let ready = readyAt.removeValue(forKey: name), let started = startedAt[name] {
                    queued[name, default: []].append(started - ready)
                }
                if event.state == .queued { readyAt[name] = event.createdAt }
            }
        }
        let calls = [await counter.count("generate:plan"), await counter.count("search"), await counter.count("generate:synthesize")]
        return Observed(turns: turns, lost: lost, resumedAfterLoss: resumed, states: states, most: model.most, calls: calls, order: order,
                        handoffs: handoffs, queued: queued)
    }
}
