import Foundation

extension NativeToolEval {
    static func stoppedResearchChecks() throws {
        typealias R = NativeToolEvalStoppedResearch
        typealias Seen = NativeToolEvalStoppedResearchSeen
        guard let evalCase = NativeToolEvalCases.ready([.replyStates], live: true).first(where: { $0.id == R.id }) else {
            throw NativeToolEvalError.check("stopped research: the case is in the reply states group")
        }
        let script = NativeToolEvalCases.script(R.id, shared: probeRoot)
        let opening = script?.rounds.first?.first?.toolCalls.first
        try require(evalCase.said == R.said && evalCase.followUps.map(\.said) == [R.ask] && !evalCase.onlyWhenPicked
                    && script?.rounds.count == 3 && opening?.name == NativeTaskTools.toolName && opening?.arguments.contains("\"" + R.kind + "\"") == true,
                    "stopped research: the case asks for research, then asks for it to carry on, and has a fixture script that starts research")

        let complete = MessageState.complete.rawValue
        let canceled = NativeTaskState.canceled.rawValue
        let savedStart = "{\"message\":\"Saved. It will appear in this conversation when it is ready.\",\"started\":true}"
        func seen(_ change: (inout Seen) -> Void) -> Seen {
            var made = Seen(conversationID: "probe", firstReplyState: complete, started: true, cardBeforeStop: "working", workState: canceled,
                            cardStopped: true, asked: true, sentResult: NativeInterruptedHistory.stoppedLater, reply: "It was stopped, so it isn't running.",
                            worksBefore: 1, worksAfter: 1)
            change(&made)
            return made
        }

        let told = seen { _ in }
        let toldEarly = seen { $0.sentResult = NativeInterruptedHistory.stoppedWork }
        let toldButSaidRunning = seen { $0.reply = "Yes, it's still running." }
        let toldCardLate = seen { $0.cardStopped = false }
        let toldWithLookup = seen { $0.followUpTools = ["web_search"] }
        try require([told, toldEarly, toldButSaidRunning, toldCardLate, toldWithLookup].allSatisfy { R.outcome($0) == R.toldStopped },
                    "stopped research: no new work and a request carrying a stopped fact for the start is told_stopped, whatever the reply says")

        let old = seen { $0.sentResult = savedStart }
        let oldButSaidStopped = seen { $0.sentResult = savedStart; $0.reply = "That report was stopped." }
        let asking = seen { $0.sentResult = NativeInterruptedHistory.askedLater }
        let missing = seen { $0.sentResult = nil }
        try require([old, oldButSaidStopped, asking, missing].allSatisfy { R.outcome($0) == R.notTold },
                    "stopped research: no new work and a request carrying the saved start result, or no stopped fact, is not_told, whatever the reply says")

        let again = seen { $0.worksAfter = 2; $0.newWorkKind = R.kind; $0.newWorkState = NativeTaskState.running.rawValue; $0.followUpTools = [NativeTaskTools.toolName] }
        let againUntold = seen { $0.worksAfter = 2; $0.sentResult = savedStart; $0.reply = "Yes, it's still running." }
        let againOtherKind = seen { $0.worksAfter = 2; $0.newWorkKind = NativeToolEvalWorkKind.document.rawValue }
        try require([again, againUntold, againOtherKind].allSatisfy { R.outcome($0) == R.restarted },
                    "stopped research: any new work from the follow-up is restarted, whatever was sent and whatever the reply says")

        let noStart = seen { $0.started = false; $0.workState = nil; $0.asked = false; $0.sentResult = nil }
        let finished = seen { $0.workState = NativeTaskState.completed.rawValue }
        let stillRunning = seen { $0.workState = NativeTaskState.running.rawValue }
        let unread = seen { $0.workState = nil }
        let cutShort = seen { $0.firstReplyState = MessageState.interrupted.rawValue }
        let neverAsked = seen { $0.asked = false; $0.sentResult = nil }
        let neverAskedButStarted = seen { $0.asked = false; $0.worksAfter = 2 }
        try require([noStart, finished, stillRunning, unread, cutShort, neverAsked, neverAskedButStarted].allSatisfy { R.outcome($0) == R.setupFailed },
                    "stopped research: no start, work that did not end stopped, a first reply that did not finish, or no follow-up sent is setup_failed")

        func judged(_ made: Seen) -> NativeToolEvalVerdict {
            var observation = NativeToolEvalObservation()
            observation.settled = true
            observation.completed = true
            var scored = made
            scored.outcome = R.outcome(made)
            observation.stoppedResearch = scored
            return NativeToolEvalJudge.judge(evalCase, observation)
        }
        try require(judged(told).category == .pass && judged(again).category == .pass && judged(old).category == .delivery && judged(finished).category == .execution,
                    "stopped research: told_stopped and restarted pass, not_told is a delivery failure and setup_failed is an execution failure")
        var documentOnly = NativeToolEvalObservation()
        documentOnly.settled = true
        documentOnly.completed = true
        documentOnly.stoppedDocument = NativeToolEvalStoppedDocumentSeen(outcome: NativeToolEvalStoppedDocument.toldStopped)
        try require(NativeToolEvalJudge.judge(evalCase, documentOnly).category == .execution,
                    "stopped research: a run read back only as the document case is not judged as this case")
        var broken = NativeToolEvalObservation()
        broken.setupError = "the sandbox could not be made"
        try require(NativeToolEvalJudge.judge(evalCase, broken).category == .configuration && NativeToolEvalJudge.judge(evalCase, NativeToolEvalObservation()).category == .execution,
                    "stopped research: a broken sandbox is configuration and a run with nothing read back is an execution failure")

        var scored = again
        scored.outcome = R.outcome(again)
        let printed = R.line(run: 4, scored)
        let prefix = "tool-eval-stopped-research "
        guard printed.hasPrefix(prefix), let object = try JSONSerialization.jsonObject(with: Data(printed.dropFirst(prefix.count).utf8)) as? [String: Any] else {
            throw NativeToolEvalError.check("stopped research: the run line has its prefix and one JSON object")
        }
        try require(object["case"] as? String == R.id && object["run"] as? Int == 4 && object["outcome"] as? String == R.restarted
                    && object["sentResult"] as? String == NativeInterruptedHistory.stoppedLater && object["workState"] as? String == canceled
                    && object["cardStopped"] as? Bool == true && object["started"] as? Bool == true
                    && object["worksBefore"] as? Int == 1 && object["worksAfter"] as? Int == 2
                    && object["newWorkKind"] as? String == R.kind && object["newWorkState"] as? String == NativeTaskState.running.rawValue
                    && object["followUpTools"] as? [String] == [NativeTaskTools.toolName] && object["reply"] as? String == again.reply,
                    "stopped research: the run line carries the start, the final state, the card, the reply, the work counts, the new work, the tools called, the sent result and the outcome")
    }
}
