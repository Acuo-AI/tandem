import Foundation

@MainActor
enum BrandHeaderSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Sidebar logo: " + message) }
    }

    static func attempt(_ id: UUID, _ kind: BrandAttempt.Kind = .reply, chat: String = "open", running: Bool,
                        outcome: TandemLogoCue? = nil, handoff: Bool = false) -> BrandAttempt {
        BrandAttempt(id: id, kind: kind, conversationID: chat, running: running, outcome: outcome, handoff: handoff)
    }

    static func run() throws {
        for cue in [TandemLogoCue.gather, .pause, .recover] {
            try require(TandemMotionLibrary.sequence(named: cue.rawValue) != nil, "the \(cue.rawValue) move exists in the logo's library")
        }

        var tracker = BrandOutcomeTracker()
        let reply = UUID()
        try require(tracker.observe([attempt(reply, running: true)], selected: "open", companionSelected: false, visible: true) == nil,
                    "a reply that is still writing plays nothing")
        try require(tracker.observe([attempt(reply, running: false, outcome: .gather)], selected: "open", companionSelected: false, visible: true) == .gather,
                    "a reply seen writing that finishes in the open chat gathers")
        try require(tracker.observe([attempt(reply, running: false, outcome: .gather)], selected: "open", companionSelected: false, visible: true) == nil,
                    "the same finished reply never plays twice")

        var fresh = BrandOutcomeTracker()
        try require(fresh.observe([attempt(UUID(), running: false, outcome: .gather)], selected: "open", companionSelected: false, visible: true) == nil,
                    "work that had already ended before it was ever seen running plays nothing, so opening the app is quiet")

        func ended(_ outcome: TandemLogoCue, _ kind: BrandAttempt.Kind = .reply, chat: String = "open", companion: Bool = false,
                   chatShown: Bool = true, visible: Bool = true, handoff: Bool = false, alongside: [BrandAttempt] = []) -> TandemLogoCue? {
            var tracker = BrandOutcomeTracker()
            let id = UUID()
            _ = tracker.observe([attempt(id, kind, chat: chat, running: true, handoff: handoff)] + alongside,
                                selected: "open", companionSelected: companion, visible: visible)
            return tracker.observe([attempt(id, kind, chat: chat, running: false, outcome: outcome, handoff: handoff)] + alongside,
                                   selected: "open", companionSelected: companion, chatShown: chatShown, visible: visible)
        }
        try require(ended(.pause) == .pause && ended(.recover) == .recover, "a stopped reply pauses and a failed one recovers")
        try require(ended(.gather, chat: "elsewhere") == nil, "work ending in a chat that isn't open plays nothing")
        try require(ended(.gather, visible: false) == nil, "nothing plays while the sidebar can't be seen")
        try require(ended(.gather, companion: true) == nil, "nothing plays while the companion's conversation is open")
        try require(ended(.gather, handoff: true) == nil, "a reply that handed work off doesn't gather, the work hasn't finished")
        try require(ended(.recover, handoff: true) == .recover, "a reply that handed work off and then failed still recovers")
        try require(ended(.gather, .work) == .gather && ended(.pause, .work) == .pause && ended(.recover, .work) == .recover,
                    "work that finishes, is stopped or fails gathers, pauses or recovers")
        let writing = attempt(UUID(), running: true)
        try require(ended(.gather, .work, alongside: [writing]) == nil,
                    "work ending while a reply is being written in the open chat leaves the reply its own moment")
        try require(ended(.gather, .work, alongside: [attempt(UUID(), chat: "elsewhere", running: true)]) == .gather,
                    "a reply writing in another chat doesn't hold back the open chat's work")

        var hiddenTracker = BrandOutcomeTracker()
        let hidden = UUID()
        _ = hiddenTracker.observe([attempt(hidden, running: true)], selected: "open", companionSelected: false, visible: false)
        _ = hiddenTracker.observe([attempt(hidden, running: false, outcome: .gather)], selected: "open", companionSelected: false, visible: false)
        try require(hiddenTracker.observe([attempt(hidden, running: false, outcome: .gather)], selected: "open", companionSelected: false, visible: true) == nil,
                    "an ending missed while hidden isn't played later when the sidebar shows again")

        var late = BrandOutcomeTracker()
        let work = UUID()
        _ = late.observe([attempt(work, .work, running: true)], selected: "open", companionSelected: false, visible: true)
        try require(late.observe([attempt(work, .work, running: false)], selected: "open", companionSelected: false, visible: true) == nil
                    && late.running.contains(work),
                    "work that has finished but whose result hasn't arrived plays nothing yet and is kept waiting")
        try require(late.observe([attempt(work, .work, running: false, outcome: .gather)], selected: "open", companionSelected: false, visible: true) == .gather,
                    "when that result arrives, it gathers")

        var refused = BrandOutcomeTracker()
        let request = UUID()
        _ = refused.observe([attempt(request, .work, running: true)], selected: "open", companionSelected: false, visible: true)
        try require(refused.observe([attempt(request, .work, running: false, outcome: BrandAttempts.workOutcome(nil, delivered: false, rejected: true))],
                                    selected: "open", companionSelected: false, visible: true) == .recover,
                    "a work request that was waiting to be sent and was then refused for good recovers")

        try require(ended(.gather, chatShown: false) == nil, "nothing plays while Memory, Projects or another page is open instead of the chat")

        var retried = BrandOutcomeTracker()
        let turn = UUID()
        _ = retried.observe([attempt(turn, running: true)], selected: "open", companionSelected: false, visible: true)
        _ = retried.observe([attempt(turn, running: false, outcome: .recover)], selected: "open", companionSelected: false, visible: true)
        _ = retried.observe([attempt(turn, running: true)], selected: "open", companionSelected: false, visible: true)
        try require(retried.observe([attempt(turn, running: false, outcome: .gather)], selected: "open", companionSelected: false, visible: true) == .gather,
                    "a reply that failed and was retried gathers when the retry finishes")

        var pruned = BrandOutcomeTracker()
        let gone = UUID()
        let done = UUID()
        _ = pruned.observe([attempt(gone, running: true), attempt(done, running: true)], selected: "open", companionSelected: false, visible: true)
        _ = pruned.observe([attempt(done, running: false, outcome: .gather)], selected: "open", companionSelected: false, visible: true)
        _ = pruned.observe([], selected: "open", companionSelected: false, visible: true)
        try require(pruned.running.isEmpty && pruned.spent.isEmpty, "nothing is remembered for attempts that are no longer there")

        let controller = TandemMotionController(reduceMotion: false, manualClock: true)
        controller.isVisible = true
        let model = BrandOutcomeModel(controller: controller)
        let shown = BrandContext(selected: "open", companionSelected: false, chatShown: true, visible: true)
        let finishing = UUID()
        model.observe([attempt(finishing, running: true)], context: shown)
        model.observe([attempt(finishing, running: false, outcome: .gather)], context: shown)
        try require(controller.activeSequence == TandemLogoCue.gather.rawValue, "the header plays Gather on the logo")
        model.observe([attempt(finishing, running: false, outcome: .gather)],
                      context: BrandContext(selected: "companion", companionSelected: true, chatShown: true, visible: true))
        try require(controller.activeSequence == nil, "opening another chat or the companion ends a move that belonged to the last chat")

        try require(BrandAttempts.workOutcome(.completed, delivered: true) == .gather
                    && BrandAttempts.workOutcome(.completed, delivered: false) == nil
                    && BrandAttempts.workOutcome(.failed, delivered: false) == .recover
                    && BrandAttempts.workOutcome(.canceled, delivered: false) == .pause
                    && BrandAttempts.workOutcome(.running, delivered: false) == nil
                    && BrandAttempts.workOutcome(nil, delivered: false, rejected: true) == .recover
                    && BrandAttempts.workOutcome(nil, delivered: false) == nil,
                    "work only gathers once its result has arrived")
        try require([NativeTaskState.queued, .running, .blocked, .needsDecision, .paused].allSatisfy(BrandAttempts.workRunning)
                    && ![NativeTaskState.completed, .failed, .canceled, .unknown].contains(where: BrandAttempts.workRunning),
                    "waiting, blocked and paused work still counts as running")
    }
}
