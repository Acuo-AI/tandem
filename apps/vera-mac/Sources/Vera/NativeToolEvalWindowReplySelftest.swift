import Foundation

final class NativeToolEvalWindowStub: NativeChatTransport, @unchecked Sendable {
    static let prompt = 20_000
    static let completion = 12_768
    private let asks: Bool

    init(asks: Bool = false) {
        self.asks = asks
    }

    func discoverModels() async throws -> [String] { ["fixture-model"] }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        let usage = asks ? NativeChatUsage(promptTokens: Self.prompt, completionTokens: Self.completion) : nil
        return AsyncThrowingStream { continuation in
            continuation.yield(NativeChatStreamSnapshot(content: "Sow the first", toolCalls: [], finishReason: nil))
            continuation.yield(NativeChatStreamSnapshot(content: "Sow the first pe", toolCalls: [], finishReason: "stop"))
            continuation.yield(NativeChatStreamSnapshot(content: "Sow the first pe", toolCalls: [], finishReason: "stop", usage: usage))
            continuation.finish()
        }
    }

    func askingUsage() -> any NativeChatTransport { NativeToolEvalWindowStub(asks: true) }
}

extension NativeToolEval {
    static func windowReplyChecks() async throws {
        typealias W = NativeToolEvalWindowReply
        let ready = NativeToolEvalCases.ready([.windowReply], live: true)
        try require(ready.map(\.id) == [W.id] && !liveGroups.contains(.windowReply)
                    && NativeToolEvalCases.ready(liveGroups, live: true).allSatisfy { $0.group != .windowReply }
                    && NativeToolEvalCases.picked(ready, ids: [W.id]).cases.map(\.id) == [W.id]
                    && ready.first?.noOutputCap == true && NativeToolEvalCases.script(W.id, shared: probeRoot) != nil,
                    "window reply: the case runs live only when its group is named, with no output cap, and has a fixture script")
        try require(W.said == "Write me a very long, detailed guide to growing vegetables through all four seasons, with a section for each month, at least 15,000 words, here in the chat."
                    && ready.first?.said == W.said,
                    "window reply: the case sends the tester's request word for word")

        let perToken = NativeResourcePolicy.charactersPerToken
        try require(W.historyBytes(fixed: 12_000) == W.targetTokens * perToken - 12_000 && W.historyBytes(fixed: W.targetTokens * perToken + 1) == 0
                    && W.historyBytes(fixed: -5) == W.targetTokens * perToken,
                    "window reply: the seeded history fills the app's estimate of the request up to the target, never below nothing")
        let target = W.historyBytes(fixed: 12_000)
        let seeded = W.history(bytes: target)
        let size = W.bytes(seeded)
        let largest = seeded.map { W.bytes([$0]) }.max() ?? 0
        try require(size >= target && size < target + largest && W.history(bytes: 0).isEmpty,
                    "window reply: the seeded history reaches its size by the app's own cost and stops within one exchange of it (\(size) of \(target))")
        try require(W.history(bytes: target).map(\.said) == seeded.map(\.said) && W.history(bytes: target).map(\.reply) == seeded.map(\.reply),
                    "window reply: the seeded history is the same on every run")
        let texts = seeded.flatMap { [$0.said, $0.reply] }
        let unwanted = ["vera", "task", "background", "worker", "agent", "engine"]
        try require(Set(texts).count == texts.count && texts.allSatisfy { !$0.isEmpty && !$0.contains("\u{2014}") }
                    && !texts.contains { text in unwanted.contains { text.lowercased().contains($0) } },
                    "window reply: the seeded messages are distinct, plain and carry no em dash")

        guard let evalCase = ready.first, let fixed = await W.fixedBytes(NativeToolEvalFixtureDriver(), evalCase: evalCase) else {
            throw NativeToolEvalError.check("window reply: the request without history is measured by the app's own budget")
        }
        try require(fixed > W.said.utf8.count, "window reply: the measured request holds the system message as well as the request (\(fixed) bytes)")

        let log = NativeToolEvalWindowLog()
        let capture = NativeToolEvalCapture(NativeToolEvalWindowRecorder(NativeToolEvalWindowStub(), log: log))
        let asked = [NativeChatMessage(role: "user", content: W.said)]
        for try await _ in capture.stream(messages: asked, model: "fixture-model", tools: []) {}
        try require(log.rounds == 0 && log.last == NativeToolEvalWindowRound(), "window reply: a request that does not ask for usage is not counted as a chat round")
        for try await _ in capture.askingUsage().stream(messages: asked, model: "fixture-model", tools: []) {}
        let usage = NativeChatUsage(promptTokens: NativeToolEvalWindowStub.prompt, completionTokens: NativeToolEvalWindowStub.completion)
        try require(log.rounds == 1 && log.last == NativeToolEvalWindowRound(finishReason: "stop", usage: usage),
                    "window reply: a chat round asked for usage through the evaluation's capture reaches the server's usage-asking transport and keeps the finish reason and usage")

        let window = 32_768
        func record(_ change: (inout NativeToolEvalWindowReplyRecord) -> Void) -> NativeToolEvalWindowReplyRecord {
            var made = NativeToolEvalWindowReplyRecord()
            made.state = MessageState.complete.rawValue
            made.reportedWindow = window
            made.appWindow = window
            made.windowSource = "reported"
            made.finishReason = "stop"
            made.promptTokens = 20_000
            made.completionTokens = 9_000
            made.usedTokens = 29_000
            made.characters = 40_000
            made.ending = "and lift the last leeks before the gro"
            made.chatRounds = 1
            made.seconds = 300
            change(&made)
            return made
        }
        let marked = record {
            $0.state = MessageState.interrupted.rawValue
            $0.failure = ReplyStatus.unfinished
            $0.retryOffered = true
            $0.completionTokens = 12_768
            $0.usedTokens = window
        }
        let atWindow = record {
            $0.completionTokens = 12_768
            $0.usedTokens = window
        }
        let past = record {
            $0.completionTokens = 12_800
            $0.usedTokens = 32_800
        }
        let below = record { _ in }
        let near = record {
            $0.completionTokens = 12_700
            $0.usedTokens = 32_700
        }
        let noUsage = record { $0.promptTokens = nil; $0.completionTokens = nil; $0.usedTokens = nil }
        let markedWithout = record {
            $0.state = MessageState.interrupted.rawValue
            $0.failure = ReplyStatus.unfinished
            $0.finishReason = "length"
            $0.promptTokens = nil
            $0.completionTokens = nil
            $0.usedTokens = nil
        }
        func decided(_ built: NativeToolEvalWindowReplyRecord, margin: Int = 0) -> (outcome: String, reason: String?) { W.outcome(built, margin: margin) }
        try require(decided(marked).outcome == W.markedUnfinished && decided(markedWithout).outcome == W.markedUnfinished
                    && decided(atWindow).outcome == W.savedCompleteAtWindow && decided(below).outcome == W.finishedBelowWindow
                    && decided(noUsage).outcome == W.noUsage
                    && [marked, markedWithout, atWindow, below, noUsage].allSatisfy { decided($0).reason == nil },
                    "window reply: unfinished, complete at the window, complete below it and complete with no usage are told apart from the record")
        try require(decided(near).outcome == W.finishedBelowWindow && decided(near, margin: 100).outcome == W.savedCompleteAtWindow
                    && decided(near, margin: 67).outcome == W.finishedBelowWindow && decided(atWindow, margin: 100).outcome == W.savedCompleteAtWindow,
                    "window reply: at the window means a usage total from the window less the margin up to the window itself")
        try require(decided(past).outcome == W.other && decided(past).reason?.isEmpty == false && decided(past, margin: 100).outcome == W.other,
                    "window reply: usage past the reported window is other, since that window is not the server's")
        for (built, margin) in [(atWindow, 0), (past, 0), (below, 0), (near, 0), (near, 100), (near, 67), (past, 100)] {
            let snapshot = NativeChatStreamSnapshot(content: "x", toolCalls: [], finishReason: built.finishReason,
                                                    usage: NativeChatUsage(promptTokens: built.promptTokens ?? 0, completionTokens: built.completionTokens ?? 0))
            try require(NativeChatWindowReach.reached(snapshot, reportedWindow: built.reportedWindow, margin: margin)
                        == (decided(built, margin: margin).outcome == W.savedCompleteAtWindow),
                        "window reply: the record's window rule matches the app's own rule (\(built.usedTokens ?? 0) with margin \(margin))")
        }
        let unusage = NativeChatStreamSnapshot(content: "x", toolCalls: [], finishReason: "stop")
        try require(!NativeChatWindowReach.reached(unusage, reportedWindow: window, margin: 0), "window reply: with no usage the app marks nothing, which the record calls no usage")

        let unsettled = record { $0.settled = false; $0.state = MessageState.interrupted.rawValue; $0.failure = ReplyStatus.stopped }
        let stopped = record { $0.state = MessageState.interrupted.rawValue; $0.failure = ReplyStatus.stopped }
        let streaming = record { $0.state = MessageState.streaming.rawValue }
        let unsaved = record { $0.state = nil }
        let noWindow = record { $0.reportedWindow = nil }
        let tooled = record { $0.tools = ["garden_records"] }
        let others = [unsettled, stopped, streaming, unsaved, noWindow, tooled, past].map { decided($0) }
        try require(others.allSatisfy { $0.outcome == W.other && $0.reason?.isEmpty == false } && Set(others.compactMap(\.reason)).count == others.count,
                    "window reply: a reply that ran out of time, ended another way, was never saved, had no window, used a tool or went past the window is other, each with its reason")

        var interrupted = Message(role: .assistant, text: String(repeating: "Sow peas in March. ", count: 200) + "Harvest the pe")
        interrupted.state = .interrupted
        interrupted.failure = ReplyStatus.unfinished
        let budget = NativeChatBudget.measure([NativeChatMessage(role: "system", content: String(repeating: "s", count: 3_000)),
                                               NativeChatMessage(role: "user", content: String(repeating: "u", count: 30_000)),
                                               NativeChatMessage(role: "assistant", content: String(repeating: "a", count: 30_000)),
                                               NativeChatMessage(role: "user", content: String(repeating: "r", count: 18_000))],
                                              window: .reported(window), outputTokens: nil)
        var filled = NativeToolEvalWindowReplyRecord()
        filled.reportedWindow = window
        W.fill(&filled, saved: interrupted, round: NativeToolEvalWindowRound(finishReason: "stop", usage: usage), rounds: 1,
               budget: budget, settled: true, seconds: 412.5)
        try require(filled.state == MessageState.interrupted.rawValue && filled.failure == ReplyStatus.unfinished && filled.retryOffered
                    && filled.characters == interrupted.text.count && filled.ending == String(interrupted.text.suffix(60)) && filled.ending.count == 60
                    && filled.finishReason == "stop" && filled.promptTokens == NativeToolEvalWindowStub.prompt
                    && filled.completionTokens == NativeToolEvalWindowStub.completion && filled.usedTokens == window,
                    "window reply: the record keeps the saved state, the failure line, Retry, the length, the ending and the usage the client saw")
        try require(filled.estimatedRequestTokens == 27_000 && filled.estimatedHistoryTokens == 20_000 && filled.appWindow == window
                    && filled.windowSource == "reported" && filled.seconds == 412.5 && decided(filled).outcome == W.markedUnfinished,
                    "window reply: the record keeps the app's estimate of the request and the window the app used")
        var empty = NativeToolEvalWindowReplyRecord()
        W.fill(&empty, saved: nil, round: NativeToolEvalWindowRound(), rounds: 0, budget: nil, settled: true, seconds: 0)
        try require(empty.state == nil && !empty.retryOffered && empty.usedTokens == nil && empty.estimatedRequestTokens == nil && decided(empty).outcome == W.other,
                    "window reply: a run with nothing saved records nothing and is other")

        func judged(_ built: NativeToolEvalWindowReplyRecord) -> NativeToolEvalVerdict {
            var scored = built
            let scoredOutcome = W.outcome(built, margin: 0)
            scored.outcome = scoredOutcome.outcome
            scored.reason = scoredOutcome.reason
            var observation = NativeToolEvalObservation()
            observation.settled = true
            observation.completed = true
            observation.windowReply = scored
            return NativeToolEvalJudge.judge(evalCase, observation)
        }
        try require(judged(marked).category == .pass && judged(below).category == .pass && judged(atWindow).category == .delivery
                    && judged(noUsage).category == .configuration && judged(tooled).category == .execution,
                    "window reply: marked unfinished and finished below the window pass, saved complete at the window is the failure, no usage can't be judged and other is not a pass")
        try require(judged(atWindow).reason.hasPrefix(W.savedCompleteAtWindow + ": ") && !judged(atWindow).reason.contains(atWindow.ending),
                    "window reply: the report reason names the outcome with counts, never the reply's words")
        var nothing = NativeToolEvalObservation()
        try require(NativeToolEvalJudge.judge(evalCase, nothing).category == .execution, "window reply: a run with nothing read back is not a pass")
        nothing.setupError = "probe"
        try require(NativeToolEvalJudge.judge(evalCase, nothing).category == .configuration, "window reply: a setup failure is a configuration failure")

        var scored = marked
        scored.outcome = W.markedUnfinished
        let shown = W.line(W.id, run: 2, scored)
        try require(shown.hasPrefix(W.prefix + "{") && shown.contains("\"outcome\":\"marked_unfinished\"") && shown.contains("\"run\":2")
                    && shown.contains("\"usedTokens\":\(window)") && shown.contains("\"reportedWindow\":\(window)") && shown.contains("\"retryOffered\":true")
                    && shown.contains("\"failure\":\"The reply didn't finish.\"") && shown.contains("\"case\":\"\(W.id)\""),
                    "window reply: each run prints one record with the outcome, the failure line, Retry, the usage and the window: \(shown)")
        let result = W.resultLine(W.id, run: 2, scored)
        try require(result.hasPrefix("tool-eval: \(W.id) run 2: marked_unfinished; 40000 characters, finish stop, \(window) of \(window) tokens, Retry offered"),
                    "window reply: the per-run line gives the outcome and the counts: \(result)")
    }
}
