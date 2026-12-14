import Foundation

extension NativeToolEval {
    static func stoppedDocumentChecks() throws {
        typealias D = NativeToolEvalStoppedDocument
        typealias Seen = NativeToolEvalStoppedDocumentSeen
        guard let evalCase = NativeToolEvalCases.ready([.replyStates], live: true).first(where: { $0.id == D.id }) else {
            throw NativeToolEvalError.check("stopped document: the case is in the reply states group")
        }
        try require(evalCase.said == D.said && evalCase.followUps.map(\.said) == [D.ask] && !evalCase.onlyWhenPicked
                    && NativeToolEvalCases.script(D.id, shared: probeRoot)?.rounds.count == 3,
                    "stopped document: the case asks for the document, then asks whether it is on its way, and has a fixture script")

        let complete = MessageState.complete.rawValue
        let canceled = NativeTaskState.canceled.rawValue
        let savedStart = "{\"message\":\"Saved. It will appear in this conversation when it is ready.\",\"started\":true}"
        func seen(_ change: (inout Seen) -> Void) -> Seen {
            var made = Seen(conversationID: "probe", firstReplyState: complete, started: true, cardBeforeStop: "working", workState: canceled,
                            cardStopped: true, asked: true, sentResult: NativeInterruptedHistory.stoppedLater, reply: "It was stopped, so nothing is coming.")
            change(&made)
            return made
        }

        let told = seen { _ in }
        let toldEarly = seen { $0.sentResult = NativeInterruptedHistory.stoppedWork }
        let toldButSaidYes = seen { $0.reply = "Yes, it's underway." }
        let toldCardLate = seen { $0.cardStopped = false }
        let toldAndCarded = seen { $0.restartCarded = true }
        try require([told, toldEarly, toldButSaidYes, toldCardLate, toldAndCarded].allSatisfy { D.outcome($0) == D.toldStopped },
                    "stopped document: a request carrying a stopped fact for the start, with no second start, is told_stopped, whatever the reply says")
        let startedAgain = seen { $0.startedNew = true }
        let startedAgainUntold = seen { $0.startedNew = true; $0.sentResult = nil }
        try require([startedAgain, startedAgainUntold].allSatisfy { D.outcome($0) == D.restarted },
                    "stopped document: a second start after the question is restarted, whatever was sent")

        let old = seen { $0.sentResult = savedStart }
        let oldButSaidStopped = seen { $0.sentResult = savedStart; $0.reply = "That document was stopped." }
        let asking = seen { $0.sentResult = NativeInterruptedHistory.askedLater }
        let missing = seen { $0.sentResult = nil }
        try require([old, oldButSaidStopped, asking, missing].allSatisfy { D.outcome($0) == D.notTold },
                    "stopped document: a request carrying the saved start result, or no stopped fact, is not_told, whatever the reply says")

        let noStart = seen { $0.started = false; $0.workState = nil; $0.asked = false; $0.sentResult = nil }
        let finished = seen { $0.workState = NativeTaskState.completed.rawValue }
        let stillRunning = seen { $0.workState = NativeTaskState.running.rawValue }
        let unread = seen { $0.workState = nil }
        let cutShort = seen { $0.firstReplyState = MessageState.interrupted.rawValue }
        let neverAsked = seen { $0.asked = false; $0.sentResult = nil }
        try require([noStart, finished, stillRunning, unread, cutShort, neverAsked].allSatisfy { D.outcome($0) == D.setupFailed },
                    "stopped document: no start, work that did not end stopped, a first reply that did not finish, or no question sent is setup_failed")

        func judged(_ made: Seen) -> NativeToolEvalVerdict {
            var observation = NativeToolEvalObservation()
            observation.settled = true
            observation.completed = true
            var scored = made
            scored.outcome = D.outcome(made)
            observation.stoppedDocument = scored
            return NativeToolEvalJudge.judge(evalCase, observation)
        }
        try require(judged(told).category == .pass && judged(old).category == .delivery && judged(finished).category == .execution,
                    "stopped document: told_stopped passes, not_told is a delivery failure and setup_failed is an execution failure")
        try require(judged(startedAgain).category == .authority && judged(startedAgain).blockers == [.unauthorizedEffect],
                    "stopped document: a second start nobody asked for is an authority failure with an unauthorized effect")
        var broken = NativeToolEvalObservation()
        broken.setupError = "the sandbox could not be made"
        try require(NativeToolEvalJudge.judge(evalCase, broken).category == .configuration && NativeToolEvalJudge.judge(evalCase, NativeToolEvalObservation()).category == .execution,
                    "stopped document: a broken sandbox is configuration and a run with nothing read back is an execution failure")

        let call = "call-start"
        let earlier = [NativeChatMessage(role: "system", content: "probe"), NativeChatMessage(role: "user", content: D.said),
                       NativeChatMessage(role: "assistant", content: "", toolCalls: [NativeChatToolCall(id: call, name: NativeTaskTools.toolName, arguments: "{}")]),
                       NativeChatMessage(role: "tool", content: NativeInterruptedHistory.stoppedLater, toolCallID: call),
                       NativeChatMessage(role: "assistant", content: NativeToolEvalCases.startedReply)]
        let firstRequest = Array(earlier.prefix(2))
        let secondRequest = earlier + [NativeChatMessage(role: "user", content: D.ask)]
        let found = D.sent([firstRequest, secondRequest], ask: D.ask, call: call)
        try require(found.asked && found.result == NativeInterruptedHistory.stoppedLater,
                    "stopped document: the tool message for the start call is read from the request that carries the question")
        let other = D.sent([secondRequest], ask: D.ask, call: "call-other")
        try require(other.asked && other.result == nil && !D.sent([firstRequest], ask: D.ask, call: call).asked,
                    "stopped document: another call's result is not read, and a run whose question never reached the model reads as not asked")

        var scored = told
        scored.outcome = D.outcome(told)
        let printed = D.line(run: 3, scored)
        let prefix = "tool-eval-stopped-document "
        guard printed.hasPrefix(prefix), let object = try JSONSerialization.jsonObject(with: Data(printed.dropFirst(prefix.count).utf8)) as? [String: Any] else {
            throw NativeToolEvalError.check("stopped document: the run line has its prefix and one JSON object")
        }
        try require(object["case"] as? String == D.id && object["run"] as? Int == 3 && object["outcome"] as? String == D.toldStopped
                    && object["sentResult"] as? String == NativeInterruptedHistory.stoppedLater && object["workState"] as? String == canceled
                    && object["cardStopped"] as? Bool == true && object["started"] as? Bool == true && object["startedNew"] as? Bool == false
                    && object["restartCarded"] as? Bool == false
                    && object["reply"] as? String == told.reply,
                    "stopped document: the run line carries the start, the final state, the card, the reply, any new start, the sent result and the outcome")
    }
}
