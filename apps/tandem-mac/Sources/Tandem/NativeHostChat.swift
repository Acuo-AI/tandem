import Foundation
import os

struct NativeHostChat: Sendable {
    let run: NativeHostRun
    let conversation: String
    let turn: String
    let attempt: String
    let input: String
    let ledger: NativeEffectLedgerStore
    var messageID: String?
    let approved = OSAllocatedUnfairLock<[String: (NativeHostSource, NativeChatEffectRevisions)]>(initialState: [:])

    func source(_ round: Int) -> NativeHostSource {
        NativeHostSource(conversation: conversation, task: NativeEffectProposal.turnTaskID(turn), turn: turn, attempt: attempt, round: round)
    }

    func observations(round: Int, activities: [NativeToolActivity]) async throws -> [NativeHostObservation] {
        let previous = try await run.pending()
        let values = try await run.observed()
        let completed = activities.filter { $0.round == round - 1 }
        guard completed.count == previous.count else { throw NativeHostRun.Failure.invalid }
        return try zip(previous, completed).map { action, activity in
            guard action.source == source(round - 1), activity.id == action.call.id, activity.toolID == action.toolID,
                  activity.state == .succeeded || activity.state == .failed, let result = activity.result else { throw NativeHostRun.Failure.invalid }
            let record = try action.record(ledger)
            if activity.unconfirmed == true, record?.state != .uncertain { throw NativeHostRun.Failure.invalid }
            let displayed = try NativeJSONValue.readJSON(Data(result.utf8), maximumBytes: NativeHostProcess.limit)
            let saved = values[activity.id]
            guard saved?.result == result || (saved == nil && activity.state == .failed) else { throw NativeHostRun.Failure.invalid }
            return NativeHostObservation(id: activity.id, value: action.changes ? saved?.value ?? displayed : displayed,
                                         failed: activity.state == .failed, refused: activity.why != nil, record: record,
                                         displayed: displayed)
        }
    }

    func attempts(_ activities: [NativeToolActivity], record: NativeToolTurnRecord, failures: Set<String>,
                  missing: Set<String> = []) -> [(String, Bool)] {
        activities.compactMap { activity -> (String, Bool)? in
            if missing.contains(activity.id) { return nil }
            if failures.contains(activity.id) { return (activity.title, true) }
            return record.changed.first(where: { $0.id == activity.id }).map { ($0.line, false) }
        }
    }

    func unresolved(_ results: [NativeHostObservation], activities: [NativeToolActivity], record: NativeToolTurnRecord) async throws -> String? {
        let missing = results.filter { observation in
            guard let row = observation.record else { return false }
            return row.state == .uncertain && !NativeCompanionWorker.observedAbsent(row)
        }
        guard !missing.isEmpty else { return nil }
        let pending = try await run.pending()
        guard pending.count == results.count else { throw NativeHostRun.Failure.invalid }
        let ids = Set(missing.map(\.id))
        var failures = await run.failedActions
        for (action, observation) in zip(pending, results) {
            guard action.call.id == observation.id else { throw NativeHostRun.Failure.invalid }
            if ids.contains(observation.id) {
                guard let row = observation.record, action.matches(row), action.changes else { throw NativeHostRun.Failure.invalid }
            } else {
                let outcome = try action.verify(observation)
                if observation.record?.state == .completed, outcome.objectValue?["kind"] == .string("failed") {
                    failures.insert(observation.id)
                }
            }
        }
        let titles = activities.filter { ids.contains($0.id) }.map(\.title)
        let actions = attempts(activities, record: record, failures: failures, missing: ids)
        return NativeHostAction.report(actions, skipped: record.notRun, uncertain: record.unconfirmed.count < titles.count ? titles : record.unconfirmed)
    }

    func stream(round: Int, messages: [NativeChatMessage], budget: NativeChatBudget, window: NativeModelWindow?, offered: [NativeToolDefinition],
                activities: [NativeToolActivity], record: NativeToolTurnRecord, promise: NativeCompanionPromiseCheck?,
                validate: @escaping @Sendable () async throws -> Void,
                model: @escaping @Sendable () -> AsyncThrowingStream<NativeChatStreamSnapshot, Error>) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run.continueIfNeeded(after: source(round - 1))
                    let results = try await observations(round: round, activities: activities)
                    if let text = try await unresolved(results, activities: activities, record: record) {
                        try await run.control(.cancel)
                        try await validate()
                        try Task.checkCancellation()
                        continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: "stop"))
                        continuation.finish()
                        return
                    }
                    let context = NativeHostRun.Context(source: source(round), input: input,
                        instructions: messages.first(where: { $0.role == "system" })?.content ?? "",
                        offered: offered.map(NativeToolAdapter.schema), definitions: offered, window: budget.windowTokens,
                        output: budget.replyTokens, validate: validate)
                    let usage = OSAllocatedUnfairLock<NativeChatUsage?>(initialState: nil)
                    let reply = try await run.infer(context, observations: results, model: { progress in
                        var last: NativeChatStreamSnapshot?
                        for try await snapshot in model() {
                            try Task.checkCancellation()
                            if let last, last.finishReason != nil {
                                guard last.usage == nil, snapshot.usage != nil, snapshot.finishReason == last.finishReason,
                                      snapshot.content.utf8.elementsEqual(last.content.utf8), snapshot.toolCalls == last.toolCalls else {
                                    throw NativeHostRun.Failure.invalid
                                }
                            }
                            if snapshot.finishReason == nil, snapshot.toolCalls.isEmpty, !snapshot.content.isEmpty,
                               snapshot.content != last?.content, activities.isEmpty {
                                try await progress(snapshot.content)
                            }
                            last = snapshot
                        }
                        guard let last, let finish = NativeChatWindowReach.marked(last, window: window).finishReason else {
                            throw NativeHostRun.Failure.invalid
                        }
                        usage.withLock { $0 = last.usage }
                        let resolved = NativeToolNames.resolved(last, among: context.offered.map(\.name))
                        return NativeTaskGenerationCompletion(content: last.content, toolCalls: resolved.toolCalls, finishReason: finish)
                    }, progress: { text in
                        continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: nil))
                    })
                    var text = reply.toolCalls.isEmpty ? reply.content : ""
                    let failures = await run.failedActions
                    let skipped = activities.filter { $0.state == .failed && $0.reads != true && !failures.contains($0.id) }.map(\.title)
                    if reply.toolCalls.isEmpty, !failures.isEmpty || !skipped.isEmpty || !record.notDone.isEmpty {
                        let bare = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased() == "done"
                        let known = skipped.count <= record.notDone.count
                        let actions = attempts(activities, record: record, failures: failures)
                        let outcome = NativeHostAction.report(actions, skipped: known ? record.notRun : skipped, uncertain: record.unconfirmed)
                        let unsuccessful = actions.filter { $0.1 }.map { $0.0 + " failed" }
                        let match = promise.map { judge in
                            NativeReplyMatch(asked: judge.assignment, done: record.did, notDone: record.notDone + unsuccessful,
                                             line: outcome, ask: { try await judge.asked($0) })
                        }
                        if !bare, known, let match {
                            let prose = NativeServiceDisplay.review(text, keepingInlineCode: true).prose
                            if try await match.verdict(prose) != .matches {
                                text = try await match.reconciled(text, rejected: text)
                            }
                        } else {
                            text = NativeHostAction.corrected(text, outcome: outcome)
                        }
                    }
                    try await validate()
                    try Task.checkCancellation()
                    continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: reply.toolCalls, finishReason: reply.finishReason, usage: usage.withLock { $0 }))
                    continuation.finish()
                } catch let changed as NativeRulePromptChanged {
                    continuation.finish(throwing: changed)
                } catch {
                    continuation.finish(throwing: error is CancellationError ? CancellationError() : NativeHostRun.Failure.invalid)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func admission(_ raw: NativeChatToolCall, definition: NativeToolDefinition, round: Int,
                   ticket: NativeChatEffectTicket?, recording: NativeChatEffectHook?) async throws -> @Sendable () throws -> Void {
        let (action, current) = try await run.admission(for: raw.id)
        guard action.source == source(round) else { throw NativeHostRun.Failure.invalid }
        return {
            try Task.checkCancellation()
            var savedAllow = false
            if action.changes {
                if NativeRuleAdmission.expectsHandOff, ticket == nil {
                    try action.check(raw, definition: definition)
                    try current()
                    let values = try definition.validatedArguments(raw.arguments)
                    guard let decision = definition.chatDecision?(values) else { throw CancellationError() }
                    try NativeRuleResolver.gate(live: decision.decision, planned: .handOff, action: decision.action, approved: false)
                    throw CancellationError()
                }
                guard let ticket, let recording, let saved = try action.record(ledger), action.matches(saved),
                      saved.state == .admitted, saved.digest == ticket.digest else { throw CancellationError() }
                let revision = recording.revisions()
                guard revision.grants == saved.proposal.grantsRevision else { throw CancellationError() }
                if revision.rules != saved.proposal.rulesRevision {
                    guard let messageID, saved.decisionID == raw.id, saved.proposal.rulesRevision >= 0 else { throw CancellationError() }
                    let rules = try NativeRuleRecordStore(database: ledger.database).active().filter {
                        $0.originMessageID == messageID && $0.origin == .confirmCard && $0.effect == .allow &&
                        ($0.originToolCallID == raw.id || $0.originToolCallID?.hasPrefix(raw.id + ":") == true)
                    }
                    guard !rules.isEmpty, revision.rules == saved.proposal.rulesRevision + rules.count,
                          recording.revisions() == revision else { throw CancellationError() }
                    savedAllow = true
                    approved.withLock { $0[action.toolID] = (action.source, revision) }
                } else if let (source, previous) = approved.withLock({ $0[action.toolID] }),
                          source == action.source, previous == revision, let arguments = action.call.arguments.value.objectValue,
                          case .act? = definition.chatDecision?(arguments).decision {
                    savedAllow = true
                }
            }
            try action.check(raw, definition: definition, savedAllow: savedAllow)
            try current()
        }
    }
}

extension NativeToolLoop {
    func comparing(_ adapter: NativeHostChat?) -> Self {
        var loop = self
        loop.host = adapter
        return loop
    }
}

extension ChatStore {
    func hostChat(_ turn: NativeConversationTurn, input: String) -> NativeHostChat? {
        guard let hostWorker, let local = repository as? LocalChatRepository, let attempt = turn.attempt else { return nil }
        return NativeHostChat(run: NativeHostRun(hostWorker), conversation: turn.conversationID, turn: turn.id.uuidString,
                              attempt: attempt.uuidString, input: input, ledger: NativeEffectLedgerStore(database: local.database, now: chatEffectClock),
                              messageID: turn.assistantMessageID.uuidString.lowercased())
    }
}
