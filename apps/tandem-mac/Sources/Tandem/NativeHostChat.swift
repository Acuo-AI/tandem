import Foundation
import os

struct NativeHostChat: Sendable {
    private struct Clipped: Error {
        let snapshot: NativeChatStreamSnapshot
    }

    let run: NativeHostRun
    let conversation: String
    let turn: String
    let attempt: String
    let input: String
    let ledger: NativeEffectLedgerStore
    var companionReads: [String: String] = [:]
    var acceptedHandoff: (@MainActor @Sendable () -> NativeCompanionTaskPayload?)?
    var acceptedRevision: (@MainActor @Sendable () -> (draft: NativeTaskReference, previous: String)?)?
    var messageID: String?
    var authorizeProgress: (@Sendable () async -> Bool)?
    let approved = OSAllocatedUnfairLock<[String: (NativeHostSource, NativeChatEffectRevisions)]>(initialState: [:])

    func confirmedRevision(_ activities: [NativeToolActivity], record: NativeToolTurnRecord) async -> (id: String, previous: String)? {
        guard activities.contains(where: { NativeTaskTools.outcome($0) == .started }), let replacement = await acceptedRevision?(),
              let id = NativeCompanionHandoff.revisionStart(activities, record: record, draft: replacement.draft) else { return nil }
        return (id, replacement.previous)
    }

    func source(_ round: Int) -> NativeHostSource {
        NativeHostSource(conversation: conversation, task: NativeEffectProposal.turnTaskID(turn), turn: turn, attempt: attempt, round: round)
    }

    func observations(round: Int, activities: [NativeToolActivity]) async throws -> [NativeHostObservation] {
        let previous = try await run.pending()
        let values = try await run.observed()
        let rejected = await run.repairs
        let completed = activities.filter { $0.round == round - 1 && !(rejected[$0.id] != nil && $0.state == .failed) }
        guard completed.count == previous.count else { throw NativeHostRun.Failure.invalid }
        return try zip(previous, completed).map { action, activity in
            guard action.source == source(round - 1), activity.id == action.call.id, activity.toolID == action.toolID,
                  activity.state == .succeeded || activity.state == .failed, let result = activity.result else { throw NativeHostRun.Failure.invalid }
            let record = try action.record(ledger)
            if action.changes, activity.unconfirmed == true, record?.state != .uncertain { throw NativeHostRun.Failure.invalid }
            let displayed = try NativeJSONValue.readJSON(Data(result.utf8), maximumBytes: NativeHostProcess.limit)
            let saved = values[activity.id]
            guard saved?.result == result || (saved == nil && activity.state == .failed) else { throw NativeHostRun.Failure.invalid }
            return NativeHostObservation(id: activity.id, value: action.changes ? saved?.value ?? displayed : displayed,
                                         failed: activity.state == .failed, refused: activity.why != nil, record: record,
                                         displayed: displayed)
        }
    }

    func attempts(_ activities: [NativeToolActivity], record: NativeToolTurnRecord, failures: Set<String>,
                  missing: Set<String> = [], revision: String? = nil) -> [NativeHostAction.Attempt] {
        let mixed = NativeCompanionHandoff.mixedOutcomes(NativeCompanionHandoff.pending(activities), asked: input)
        return activities.compactMap { activity in
            guard !missing.contains(activity.id) else { return nil }
            let failed = failures.contains(activity.id)
            let entry = record.changed.first { $0.id == activity.id }
            guard failed || entry != nil else { return nil }
            let result = activity.id == revision ? NativeCompanionHandoff.revisionReceipt : mixed[activity.id] ?? NativeTaskTranscript.handoff(activity)
            return NativeHostAction.Attempt(title: entry?.line ?? activity.title, failed: failed, outcome: result)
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
        let uncertain = Set(missing.filter { !$0.refused || record.notRun.isEmpty }.map(\.id))
        let titles = activities.filter { uncertain.contains($0.id) }.map(\.title)
        let actions = attempts(activities, record: record, failures: failures, missing: ids)
        return NativeHostAction.report(actions, skipped: record.notRun, uncertain: record.unconfirmed.count < titles.count ? titles : record.unconfirmed)
    }

    private static func compatible(_ previous: String, _ corrected: String) -> Bool {
        guard let first = try? NativeJSONValue.readJSON(Data(previous.utf8), maximumBytes: NativeHostProcess.limit),
              let final = try? NativeJSONValue.readJSON(Data(corrected.utf8), maximumBytes: NativeHostProcess.limit).objectValue else {
            return false
        }
        guard case .object(let fields) = first else { return first.arrayValue?.isEmpty == true }
        return fields.allSatisfy { key, value in
            guard let updated = final[key], let expected = try? value.sortedJSONData() else { return false }
            return (try? updated.sortedJSONData()) == expected
        }
    }

    static func unresolvedChanges(_ invalid: Set<String>, activities: [NativeToolActivity], record: NativeToolTurnRecord) -> [String] {
        var remaining = Set(record.changed.map(\.id))
        var unresolved: [String] = []
        for item in activities where invalid.contains(item.id) {
            let repair = activities.first { later in
                item.toolID != NativeTaskTools.toolID && later.round > item.round && later.name == item.name && later.toolID == item.toolID &&
                later.state == .succeeded && remaining.contains(later.id) && compatible(item.request, later.request)
            }
            if let repair {
                remaining.remove(repair.id)
            } else {
                unresolved.append(item.title)
            }
        }
        return unresolved
    }

    func stream(round: Int, messages: [NativeChatMessage], budget: NativeChatBudget, window: NativeModelWindow?, offered: [NativeToolDefinition],
                activities: [NativeToolActivity], record: NativeToolTurnRecord, promise: NativeCompanionPromiseCheck?,
                sourceScope: NativeApprovedSourceScope = .init(nil), retired: NativeCompanionHandoff.RetiredDraft? = nil,
                validate: @escaping @Sendable () async throws -> Void,
                validateProgress: (@Sendable () async throws -> Void)? = nil,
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
                        output: budget.replyTokens, validate: validate, validateProgress: validateProgress, canSynthesize: true)
                    let reads = await run.readIDs
                    let canStream = activities.allSatisfy { item in
                        item.state == .succeeded && (item.reads == true || reads.contains(item.id))
                    }
                    let usage = OSAllocatedUnfairLock<NativeChatUsage?>(initialState: nil)
                    let reply = try await run.infer(context, observations: results, model: { progress in
                        var last: NativeChatStreamSnapshot?
                        var shown: String?
                        func show(_ text: String) async throws {
                            let fragment: String
                            if let shown, text.utf8.prefix(shown.utf8.count).elementsEqual(shown.utf8) {
                                fragment = String(decoding: text.utf8.dropFirst(shown.utf8.count), as: UTF8.self)
                            } else {
                                fragment = text
                            }
                            try await progress(fragment)
                            try Task.checkCancellation()
                            continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: nil))
                            shown = text
                        }
                        do {
                            for try await snapshot in model() {
                                try Task.checkCancellation()
                                if let last, last.finishReason != nil {
                                    guard last.usage == nil, snapshot.usage != nil, snapshot.finishReason == last.finishReason,
                                          snapshot.content.utf8.elementsEqual(last.content.utf8), snapshot.toolCalls == last.toolCalls else {
                                        throw NativeHostRun.Failure.invalid
                                    }
                                }
                                if snapshot.finishReason == nil, snapshot.toolCalls.isEmpty, !snapshot.content.isEmpty,
                                   snapshot.content != last?.content, canStream {
                                    try await show(snapshot.content)
                                }
                                last = snapshot
                            }
                        } catch where error is URLError || error is NativeChatClient.ClientError {
                            if canStream, let last, last.finishReason == "stop", last.toolCalls.isEmpty,
                               !last.content.isEmpty, last.content != shown, !NativeTheseusWorker.containsUnexecutedCall(last.content) {
                                try await show(last.content)
                            }
                            throw error
                        }
                        guard let last else { throw NativeHostRun.Failure.invalid }
                        let marked = NativeChatWindowReach.marked(last, window: window)
                        guard marked.finishReason != nil || (marked.toolCalls.isEmpty && !marked.content.isEmpty) else {
                            throw NativeHostRun.Failure.invalid
                        }
                        let finish = marked.finishReason ?? "stop"
                        if finish == NativeChatWindowReach.reachedFinish, canStream, marked.toolCalls.isEmpty,
                           !marked.content.isEmpty, !NativeTheseusWorker.containsUnexecutedCall(marked.content) {
                            if shown != marked.content { try await show(marked.content) }
                            throw Clipped(snapshot: marked)
                        }
                        usage.withLock { $0 = last.usage }
                        let resolved = NativeToolNames.resolved(last, among: context.offered.map(\.name))
                        let content = resolved.toolCalls.isEmpty && NativeTheseusWorker.containsUnexecutedCall(last.content)
                            ? NativeStrayCall.removed(last.content) : last.content
                        let calls = sourceScope.resolved(resolved.toolCalls, among: offered)
                        return NativeTaskGenerationCompletion(content: content, toolCalls: calls, finishReason: finish)
                    })
                    var text = reply.content
                    let failures = await run.failedActions
                    let rejected = await run.repairs
                    let invalid = await run.rejectedChanges
                    let unavailable = activities.filter {
                        invalid.contains($0.id) && $0.state == .failed && $0.why == nil && $0.unconfirmed != true &&
                            rejected[$0.id]?.fault == .unknownTool && companionReads[$0.name] != nil
                    }
                    let direct = unavailable.compactMap { companionReads[$0.name] }
                    let replacement = reply.toolCalls.isEmpty ? await confirmedRevision(activities, record: record) : nil
                    let revision = replacement?.id
                    let corrected = NativeCompanionHandoff.correctedStarts(activities, record: record, revision: revision, asked: input,
                                                                   earlier: promise?.saidEarlier.last)
                    let unresolved = invalid.subtracting(unavailable.map(\.id)).subtracting(corrected.keys)
                    let uncorrected = Self.unresolvedChanges(unresolved, activities: activities, record: record)
                    let skipped = activities.filter {
                        $0.state == .failed && $0.reads != true && !reads.contains($0.id) && !failures.contains($0.id) && rejected[$0.id] == nil
                    }.map(\.title)
                    if !reply.toolCalls.isEmpty, !text.isEmpty {
                        let proposed = reply.toolCalls.compactMap { call -> String? in
                            guard let tool = offered.first(where: { $0.name == call.name }) else { return call.name }
                            guard tool.effect != .read ||
                                NativeResearchHandoff.proposed(toolID: tool.id, name: call.name, request: call.arguments) else { return nil }
                            return NativeReplyMatch.named(tool.title, argumentsJSON: call.arguments)
                        }
                        let unsuccessful = activities.filter { failures.contains($0.id) }.map { $0.title + " failed" }
                        let unverified = record.notDone + proposed + unsuccessful + uncorrected + direct
                        if !unverified.isEmpty || !skipped.isEmpty {
                            text = Artifact.opened(text)
                            if let promise, skipped.count <= record.notDone.count {
                                let check = NativeReplyMatch(asked: promise.assignment, done: record.did, notDone: unverified,
                                                             line: "", ask: { try await promise.asked($0) }, requiresVerifiedOutcome: true)
                                text = try await check.reconciled(text, rejected: nil).trimmingCharacters(in: .whitespacesAndNewlines)
                            } else {
                                text = NativeServiceDisplay.review(text, keepingInlineCode: true).kept
                            }
                        }
                    }
                    let bare = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased() == "done"
                    let writing = activities.compactMap { item -> [String: NativeJSONValue]? in
                        guard item.id == revision || corrected.values.contains(where: { $0.id == item.id }),
                              let fields = NativeToolActivityText.fields(item.request),
                              NativeTaskTools.createsDocument(fields) else { return nil }
                        return fields
                    }
                    let refusedRead = !record.notDone.isEmpty && activities.allSatisfy { $0.reads == true || reads.contains($0.id) }
                    let outstanding = !failures.isEmpty || !uncorrected.isEmpty || !direct.isEmpty || skipped.count > record.notDone.count ||
                        (promise == nil && !record.notDone.isEmpty) || (bare && refusedRead)
                    if reply.toolCalls.isEmpty, outstanding || !writing.isEmpty {
                        let known = skipped.count <= record.notDone.count
                        let starts = NativeCompanionHandoff.pending(activities).filter(\.started)
                        let repaired = unavailable.first.flatMap { proposal in
                            starts.first { item in activities.contains {
                                $0.id == item.id && $0.round > proposal.round &&
                                    NativeToolActivityText.fields($0.request)?[NativeTaskTools.placeKey] == .string(NativeTaskTools.inReply)
                            } }
                        }
                        let replaced = if let repaired, activities.count == 2, let proposal = unavailable.first, let read = direct.first,
                                          let handoff = await acceptedHandoff?() {
                            NativeCompanionHandoff.replacesProposal(proposal, read: read, asked: input, start: repaired, handoff: handoff)
                        } else { false }
                        let actions = attempts(activities, record: record, failures: failures, revision: revision) + (replaced ? [] : direct).map {
                            NativeHostAction.Attempt(title: $0, failed: true, outcome: "It wasn’t possible to " + NativeToolLoop.escapedEvidence($0) + " directly.")
                        }
                        let retryOutcome: String?
                        if promise?.retryWork != nil, actions.isEmpty, record.unconfirmed.isEmpty,
                           activities.allSatisfy({ $0.toolID == NativeTaskTools.toolID }) {
                            retryOutcome = NativeTaskTranscript.requestOutcome(activities.filter {
                                $0.state != .failed || NativeToolActivityText.isDeclined($0)
                            }, retry: true)
                        } else {
                            retryOutcome = nil
                        }
                        let outcome = retryOutcome ?? NativeHostAction.report(actions, skipped: (known ? record.notRun : skipped) + uncorrected,
                                                                             uncertain: record.unconfirmed)
                        let unsuccessful = actions.filter(\.failed).map { $0.title + " failed" }
                        let match = promise.map { judge in
                            NativeReplyMatch(asked: judge.assignment, done: record.did, notDone: record.notDone + unsuccessful + uncorrected,
                                             line: outcome, ask: { try await judge.asked($0) })
                        }
                        if !outstanding {
                            let previous = replacement.map { retired ?? NativeCompanionHandoff.RetiredDraft(title: $0.previous, request: input) }
                            text = NativeCompanionHandoff.documentReply(text, documents: writing, outcome: outcome, retired: previous)
                        } else if !bare, known, let match, repaired != nil || !writing.isEmpty {
                            let objectives = writing.compactMap { NativeActionDescription.string($0, "objective") }
                            text = try await match.reconciled(text, rejected: nil, started: starts.map(\.objective) + objectives)
                        } else if !bare, known, let match {
                            let failedWeather = activities.allSatisfy { $0.name == NativeWeatherTools.toolName && $0.state == .failed }
                            text = try await match.checkedAfterFailure(text, weather: failedWeather ? promise?.weather : nil)
                        } else {
                            text = NativeHostAction.corrected(text, outcome: outcome)
                        }
                    }
                    try await validate()
                    try Task.checkCancellation()
                    continuation.yield(NativeChatStreamSnapshot(content: text, toolCalls: reply.toolCalls, finishReason: reply.finishReason, usage: usage.withLock { $0 }))
                    continuation.finish()
                } catch let partial as Clipped {
                    do {
                        try await validate()
                        try Task.checkCancellation()
                        continuation.yield(partial.snapshot)
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                } catch let error as NativeChatClient.ClientError {
                    continuation.finish(throwing: error)
                } catch let error as URLError {
                    continuation.finish(throwing: error)
                } catch let error as NativeChatLimitError {
                    continuation.finish(throwing: error)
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
            var confirmed = false
            if action.changes {
                if NativeRuleAdmission.expectsHandOff, ticket == nil {
                    try action.check(raw, definition: definition)
                    try current()
                    let values = try definition.validatedArguments(raw.arguments)
                    guard let decision = definition.chatDecision?(values) else { throw CancellationError() }
                    try NativeRuleResolver.gate(live: decision.decision, planned: .handOff, action: decision.action, approved: false, why: decision.why)
                    throw CancellationError()
                }
                guard let ticket, let recording, let saved = try action.record(ledger), action.matches(saved),
                      saved.state == .admitted, saved.digest == ticket.digest else { throw CancellationError() }
                confirmed = saved.decisionID == raw.id && NativeToolCallContext.confirmed == true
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
            if !action.changes, let messageID, NativeToolCallContext.confirmed == true, action.target.asks == true,
               let arguments = action.call.arguments.value.objectValue, NativeTaskTools.startsDocument(definition, arguments) {
                savedAllow = try NativeRuleRecordStore(database: ledger.database).active().contains {
                    $0.action == .documents && $0.origin == .confirmCard && $0.effect == .allow &&
                    $0.originConversationID == conversation && $0.originMessageID == messageID && $0.originToolCallID == raw.id
                }
            }
            try action.check(raw, definition: definition, savedAllow: savedAllow, approved: confirmed)
            try current()
        }
    }
}

extension NativeToolLoop {
    func comparing(_ adapter: NativeHostChat?, timing: NativeChatTiming? = nil) -> Self {
        var loop = self
        loop.host = adapter
        loop.timing = timing
        return loop
    }
}

extension ChatStore {
    func hostChat(_ turn: NativeConversationTurn, input: String) async throws -> NativeHostChat {
        let hostWorker = try await NativeTheseusRuntimePaths.loadWorker { [hostWorker, chatComparison] in
            try hostWorker ?? chatComparison.worker()
        }
        guard let turns = repository as? any NativeConversationTurnRepository, let attempt = turn.attempt else { throw NativeChatComparison.Failure.unavailable }
        var reads = [String: String]()
        if isCompanionThread(turn.conversationID), let reachable = companionWorkerTools() {
            for tool in reachable.tools where tool.effect == .read && NativeCompanionWorker.allowsTool(tool.id, unattended: false, typedRequest: input) {
                reads[tool.name] = tool.serviceName.map { "read from " + $0 } ?? tool.wantsPhrase
            }
        }
        return NativeHostChat(run: NativeHostRun(hostWorker), conversation: turn.conversationID, turn: turn.id.uuidString,
                              attempt: attempt.uuidString, input: input, ledger: turns.turnLedger(now: chatEffectClock), companionReads: reads,
                              acceptedHandoff: { [weak self] in
                                  guard let self else { return nil }
                                  return NativeCompanionHandoff.accepted(in: self.nativeTaskReferences, for: turn)
                              },
                              acceptedRevision: { [weak self] in
                                  guard let self else { return nil }
                                  return NativeCompanionHandoff.replacement(in: self.nativeTaskReferences, for: turn)
                              },
                              messageID: turn.assistantMessageID.uuidString.lowercased(), authorizeProgress: { [weak self] in
                                  guard let self else { return false }
                                  return await self.turnMemoryIsCurrent(turn, streaming: true)
                              })
    }
}
