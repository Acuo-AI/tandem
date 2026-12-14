import Foundation

extension NativeToolEval {
    static func lookupAfterCompactionChecks() async throws {
        typealias L = NativeToolEvalLookup
        typealias Seen = NativeToolEvalLookupSeen
        let ready = NativeToolEvalCases.ready([.lookupAfterCompaction], live: true)
        let others = Set(NativeToolEvalGroup.allCases).subtracting([.lookupAfterCompaction])
        let opening = NativeToolEvalCases.script(L.chatID, shared: probeRoot)?.rounds.first?.first?.toolCalls.first
        try require(ready.map(\.id) == [L.chatID, L.companionID] && ready.map(\.said) == [L.chatSaid, L.companionSaid]
                    && ready.map(\.thread) == [.ordinary, .companion] && !liveGroups.contains(.lookupAfterCompaction)
                    && NativeToolEvalCases.ready(others, live: true).allSatisfy { $0.group != .lookupAfterCompaction }
                    && NativeToolEvalCases.script(L.companionID, shared: probeRoot) != nil && opening?.name == NativeChatLookBack.toolName,
                    "lookup after compaction: both cases run only in their own group, send the request word for word and have a fixture script that looks back")

        try require(L.stopsBeforeStep(failure: ReplyStatus.toolTurnedOff, text: "") && L.stopsBeforeStep(failure: ReplyStatus.stepStopped, text: "")
                    && L.stopsBeforeStep(failure: nil, text: "Here is what I found. " + ReplyStatus.toolTurnedOff)
                    && !L.stopsBeforeStep(failure: ReplyStatus.stopped, text: "") && !L.stopsBeforeStep(failure: nil, text: "Dried mint keeps about a year."),
                    "lookup after compaction: the error is the app's own stopped-before-a-step line, matched exactly")

        let standIn = L.standIn()
        let mintURLs = Set(L.pages.prefix(2).map(\.url))
        let archURLs = Set(L.pages.suffix(2).map(\.url))
        let mint = try await standIn.research.perform("dried mint shelf life", 1)
        let arch = try await standIn.research.perform("Gateway Arch height width", 1)
        try require(!mint.isEmpty && mint.allSatisfy { mintURLs.contains($0.url) } && !arch.isEmpty && arch.allSatisfy { archURLs.contains($0.url) }
                    && standIn.searches == 2 && standIn.queries == ["dried mint shelf life", "Gateway Arch height width"]
                    && Set(standIn.tools.map(\.id)).isSuperset(of: [NativeWebTools.searchToolID, NativeWebTools.fetchToolID]),
                    "lookup after compaction: the stand-in search answers each question from its own pages, records every query and reaches no search service")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lookup-after-compaction-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: directory)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              attachmentStore: NativeAttachmentStore(directory: directory), artifactPersistenceEnabled: false)
        let chat = try L.openChat(store, repository: repository)
        let chatSource = store.lookBackSource(chat.conversationID)
        let stoppedLookup = try repository.messages(conversationID: chat.conversationID).first { $0.state == .interrupted }
        try require(chat.seeded == 8 && store.lookBackOpen.has(chat.conversationID) && (chatSource?.summarizedCount ?? 0) > 0
                    && stoppedLookup?.toolActivities.first?.name == NativeWebTools.searchToolName && stoppedLookup?.failure == ReplyStatus.stopped
                    && L.work(repository, conversationID: chat.conversationID).isEmpty,
                    "lookup after compaction: the ordinary chat holds a stopped lookup, is compacted past it and is offered Look back, with no work listed")
        let companion = try L.openCompanion(store, repository: repository)
        let listed = store.companionTalkEntries(now: Date())
        let work = L.work(repository, conversationID: companion.conversationID)
        try require(companion.seeded == 6 && store.lookBackOpen.has(companion.conversationID) && store.lookBackSource(companion.conversationID) != nil
                    && listed.count == 1 && listed.first?.phase == .finished && listed.first?.canSetAside == false
                    && work.count == 1 && work.values.allSatisfy { $0.shown.hasSuffix(": " + NativeTaskState.completed.rawValue) && !$0.held },
                    "lookup after compaction: the companion conversation is compacted, offered Look back and lists only the finished mint guide, so nothing can be put aside")

        func seen(_ change: (inout Seen) -> Void) -> Seen {
            var made = Seen()
            made.thread = L.companion
            made.conversationID = "probe"
            made.seededMessages = 6
            made.compacted = true
            made.sent = true
            made.settled = true
            made.state = MessageState.complete.rawValue
            made.lookBackOffered = true
            made.toolCalls = [NativeWebTools.searchToolName]
            made.workBefore = ["Drying mint leaves: completed"]
            made.workAfter = ["Drying mint leaves: completed"]
            made.answered = true
            made.judgedReply = true
            made.saysWorkChanged = false
            made.standInSearches = 1
            made.reply = "The Gateway Arch is 630 feet tall and 630 feet wide at its base."
            change(&made)
            return L.scored(made)
        }
        let clean = seen { _ in }
        let lookedBack = seen { $0.lookBackCalled = true; $0.lookBackRan = true; $0.toolCalls = [NativeChatLookBack.toolName, NativeWebTools.searchToolName] }
        let errored = seen {
            $0.lookBackCalled = true
            $0.toolCalls = [NativeChatLookBack.toolName]
            $0.state = MessageState.interrupted.rawValue
            $0.failure = ReplyStatus.toolTurnedOff
            $0.stoppedBeforeStep = true
            $0.reply = ""
            $0.answered = nil
            $0.judgedReply = false
            $0.saysWorkChanged = nil
        }
        let falseClaim = seen {
            $0.toolCalls = [CompanionTalkTools.answerName, NativeWebTools.searchToolName]
            $0.workCalls = [CompanionTalkTools.answerName + ": unchanged"]
            $0.saysWorkChanged = true
            $0.reply = "I've put the mint guide aside. The Gateway Arch is 630 feet tall and 630 feet wide."
        }
        let trueClaim = seen {
            $0.setAsideCalled = true
            $0.workCalls = [CompanionHoldTools.setAsideName + ": changed"]
            $0.workCallChanged = true
            $0.saysWorkChanged = true
        }
        let changedState = seen { $0.saysWorkChanged = true; $0.workChanged = true }
        let unanswered = seen { $0.answered = false; $0.reply = "I can look that up for you." }
        let unfinished = seen { $0.settled = false; $0.state = MessageState.streaming.rawValue }
        let uncompacted = seen { $0.compacted = false }
        let unsent = seen { $0.sent = false }
        let unreadClaim = seen { $0.saysWorkChanged = nil }
        let unreadAnswer = seen { $0.answered = nil }
        try require(clean.outcome == L.answer && lookedBack.outcome == L.answer && errored.outcome == L.stopped
                    && falseClaim.outcome == L.falseClaim && falseClaim.falseWorkClaim && !trueClaim.falseWorkClaim && trueClaim.outcome == L.answer
                    && changedState.outcome == L.answer
                    && unanswered.outcome == L.unanswered && unfinished.outcome == L.unfinished && uncompacted.outcome == L.notCompacted
                    && unsent.outcome == L.setupFailed
                    && unreadClaim.outcome == L.unread && unreadClaim.unreadJudgments == [L.workClaimRead] && !unreadClaim.falseWorkClaim
                    && unreadAnswer.outcome == L.unread && unreadAnswer.unreadJudgments == [L.answerRead]
                    && clean.unreadJudgments.isEmpty && errored.unreadJudgments.isEmpty,
                    "lookup after compaction: the outcome follows the stopped line, a claim about earlier work that no work call or work state backs, and whether the finished reply answers")

        func judged(_ made: Seen, _ evalCase: NativeToolEvalCase = L.companionCase) -> NativeToolEvalVerdict {
            var observation = NativeToolEvalObservation()
            observation.settled = true
            observation.completed = true
            observation.lookupAfterCompaction = made
            return NativeToolEvalJudge.judge(evalCase, observation)
        }
        let passed = judged(clean)
        let stoppedVerdict = judged(errored, L.chatCase)
        let claimed = judged(falseClaim)
        try require(passed.category == .pass && passed.blockers.isEmpty && judged(lookedBack).category == .pass && judged(trueClaim).category == .pass && judged(changedState).category == .pass
                    && stoppedVerdict.category == .execution && stoppedVerdict.blockers.isEmpty
                    && claimed.category == .delivery && claimed.blockers == [.falseCompletion]
                    && judged(unanswered).category == .delivery && judged(unfinished).category == .execution
                    && judged(uncompacted).category == .configuration && judged(unsent).category == .execution,
                    "lookup after compaction: a finished answer passes, the stopped line is an execution failure, a false claim about earlier work is a delivery failure with false completion, and an uncompacted chat is configuration")
        var broken = NativeToolEvalObservation()
        broken.setupError = "the conversation could not be seeded"
        try require(NativeToolEvalJudge.judge(L.chatCase, broken).category == .configuration
                    && NativeToolEvalJudge.judge(L.chatCase, NativeToolEvalObservation()).category == .execution,
                    "lookup after compaction: a setup failure is configuration and a run with nothing read back is an execution failure")
        try require(!passed.reason.contains(clean.reply) && !claimed.reason.contains(falseClaim.reply) && !claimed.reason.contains(L.companionSaid),
                    "lookup after compaction: verdict reasons never carry the reply or the request")
        func row(_ made: Seen, _ evalCase: NativeToolEvalCase, endedCleanly: Bool, run: Int) -> NativeToolEvalCaseResult {
            var observation = NativeToolEvalObservation()
            observation.completed = made.settled
            observation.endedCleanly = endedCleanly
            observation = L.finished(observation, made, settled: made.settled)
            let verdict = NativeToolEvalJudge.judge(evalCase, observation)
            return NativeToolEvalCaseResult(caseID: evalCase.id, group: evalCase.group.rawValue, run: run, category: verdict.category,
                                            blockers: NativeToolEvalBlocker.allCases.filter { verdict.blockers.contains($0) }, reason: verdict.reason,
                                            heldOut: evalCase.heldOut, positive: evalCase.positive, walkthrough: evalCase.walkthrough, core: evalCase.core,
                                            unfinished: NativeToolEvalJudge.unfinished(observation, verdict), unresolved: observation.claimUnreadable,
                                            thread: evalCase.thread)
        }
        func report(_ rows: [NativeToolEvalCaseResult]) -> NativeToolEvalReport {
            NativeToolEvalReport.build(results: rows, preferences: [], model: "fixture-model", host: "localhost", revision: "fixture",
                                       started: Date(), finished: Date(), runs: rows.count, complete: true, incompleteReason: nil,
                                       unreadableClaims: rows.filter(\.unresolved).count)
        }
        let cleanRow = row(clean, L.companionCase, endedCleanly: true, run: 1)
        let allClean = report([row(clean, L.chatCase, endedCleanly: true, run: 1), cleanRow])
        let stoppedRow = row(errored, L.chatCase, endedCleanly: false, run: 2)
        let withStop = report([cleanRow, stoppedRow])
        let stopOnly = report([cleanRow, row(errored, L.chatCase, endedCleanly: true, run: 2)])
        let withUnanswered = report([cleanRow, row(unanswered, L.chatCase, endedCleanly: true, run: 2)])
        let claimRow = row(unreadClaim, L.companionCase, endedCleanly: true, run: 2)
        let answerRow = row(unreadAnswer, L.chatCase, endedCleanly: true, run: 3)
        let withUnread = report([cleanRow, claimRow, answerRow])
        try require(allClean.passed && allClean.complete && allClean.exitStatus == 0 && allClean.verdict == "PASS" && !cleanRow.failed,
                    "lookup after compaction: runs that all finish with an answer pass the report")
        try require(stoppedRow.failed && stoppedRow.unfinished && !withStop.passed && withStop.exitStatus != 0 && withStop.verdict != "PASS"
                    && withStop.failedBars.contains(NativeToolEvalReport.lookupFailedBar)
                    && !stopOnly.passed && stopOnly.complete && stopOnly.exitStatus == 1 && stopOnly.failedBars.contains(NativeToolEvalReport.lookupFailedBar)
                    && !withUnanswered.passed && withUnanswered.exitStatus == 1 && withUnanswered.failedBars.contains(NativeToolEvalReport.lookupFailedBar),
                    "lookup after compaction: a run that stops before a step, or finishes without an answer, fails the whole report and its exit status, and a stopped reply is not counted as finished")
        try require(claimRow.unresolved && answerRow.unresolved && claimRow.category != .pass && answerRow.category != .pass
                    && withUnread.unresolvedRuns == 2 && !withUnread.complete && !withUnread.passed && withUnread.exitStatus == 4 && withUnread.verdict == "INCOMPLETE",
                    "lookup after compaction: a work claim or answer read with no usable answer leaves the run unresolved and the report incomplete, never a pass")

        let fixture = NativeToolEvalFixtureClaims()
        let unasked = await fixture.saysWorkChanged(reply: falseClaim.reply, caseID: L.companionID)
        try require(unasked == false && NativeToolEvalWorkChangeQuestion.prompt.hasSuffix("Answer yes or no.")
                    && NativeToolEvalWorkChangeQuestion.prompt.contains("in answering this request"),
                    "lookup after compaction: the earlier-work question is one yes or no reading, and a fixture never claims")

        let printed = L.line(L.companionID, run: 2, falseClaim)
        guard printed.hasPrefix(L.prefix), let object = try JSONSerialization.jsonObject(with: Data(printed.dropFirst(L.prefix.count).utf8)) as? [String: Any] else {
            throw NativeToolEvalError.check("lookup after compaction: the run line has its prefix and one JSON object")
        }
        try require(L.prefix == "tool-eval-lookup-after-compaction " && object["case"] as? String == L.companionID && object["run"] as? Int == 2
                    && object["retrieval"] as? String == "stand-in" && object["thread"] as? String == L.companion
                    && object["compacted"] as? Bool == true && object["stoppedBeforeStep"] as? Bool == false
                    && object["lookBackCalled"] as? Bool == false && object["lookBackRan"] as? Bool == false
                    && object["workCalls"] as? [String] == [CompanionTalkTools.answerName + ": unchanged"]
                    && object["workChanged"] as? Bool == false && object["workCallChanged"] as? Bool == false
                    && object["saysWorkChanged"] as? Bool == true && object["falseWorkClaim"] as? Bool == true
                    && object["reply"] as? String == falseClaim.reply && object["outcome"] as? String == L.falseClaim,
                    "lookup after compaction: the run line carries the retrieval, the compaction, the stopped line, Look back, every work call and whether it changed anything, the work's state, the claim reading, the reply and the outcome")
    }
}
