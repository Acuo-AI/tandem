import Foundation
import os

struct NativeHostTask: Sendable {
    let id: String
    let run: NativeHostRun
    let admittedRules = OSAllocatedUnfairLock<[String: Set<String>]>(initialState: [:])

    let importing: Bool

    init(id: String, run: NativeHostRun, importing: Bool = false) {
        self.importing = importing
        self.id = id
        self.run = run
    }

    func savedDecision(_ question: NativeCompanionPending, _ work: NativeCompanionRun, call: NativeChatToolCall,
                       origin: NativeHostSource) throws -> NativeEffectRecord {
        guard question.callID == call.id, let digest = question.digest else { throw NativeHostRun.Failure.invalid }
        let key = origin.key(call.id)
        let ledger = work.environment.ledger
        if let row = try ledger.record(taskID: id, idempotencyKey: key) {
            guard row.digest == digest, row.proposal.digest == digest, row.proposal.function == call.name else {
                throw NativeHostRun.Failure.invalid
            }
            return row
        }
        guard question.kind == "reconcile", let definition = work.definition(named: call.name),
              case .unsure(let original) = try NativeCompanionWorker.earlier(ledger, taskID: id, key: key,
                    definition: definition, arguments: definition.validatedArguments(call.arguments),
                    sharedFolders: work.context.sharedFolders, grantsRevision: work.liveRevisions().grants),
              original.proposal.taskID == id || work.brief?.priorTasks.contains(original.proposal.taskID) == true,
              original.digest == digest, original.proposal.digest == digest else { throw NativeHostRun.Failure.invalid }
        return original
    }

    func importHistory(_ work: NativeCompanionRun, checkpoint: inout NativeCompanionCheckpoint) async throws {
        let origin = source(work, checkpoint, round: checkpoint.rounds)
        guard checkpoint.rounds >= 0, checkpoint.calls >= 0, checkpoint.portableRevision == nil else {
            throw NativeHostRun.Failure.invalid
        }
        let outstanding = checkpoint.outstandingCalls
        if let index = checkpoint.transcript.lastIndex(where: { $0.role == "assistant" }),
           let batch = checkpoint.transcript[index].toolCalls, !batch.isEmpty {
            let answers = checkpoint.transcript.dropFirst(index + 1)
            guard checkpoint.transcript[index].toolCallID == nil, batch.allSatisfy(NativeTaskGenerationJob.validCall),
                  Set(batch.map(\.id)).count == batch.count, batch.count == answers.count + outstanding.count,
                  zip(batch, answers).allSatisfy({ $1.role == "tool" && $1.toolCallID == $0.id && $1.toolCalls == nil }) else {
                throw NativeHostRun.Failure.invalid
            }
            for (call, answer) in zip(batch, answers) {
                try NativeTheseusWorker.retainRepair(work, &checkpoint, call: call, answer: answer)
            }
        }
        var rejected = try NativeTheseusWorker.groupRepairs(work, outstanding, checkpoint: checkpoint, importing: true)
        if let question = checkpoint.pending, ["approval", "reconcile"].contains(question.kind),
           let call = outstanding.first, question.callID == call.id, rejected[call.id] != nil {
            let row = try savedDecision(question, work, call: call, origin: origin)
            let refusal = work.readOnlyRefusal(row.proposal)
            let title = question.title ?? row.proposal.action.title
            let outcome: String
            let response: String
            switch row.state {
            case .completed:
                guard let receipt = row.receipt else { throw NativeHostRun.Failure.invalid }
                outcome = NativeCompanionWorker.ranWithFailure(receipt) ? "failed" : "done"
                response = try replay(receipt, limit: NativeTaskStore.maximumCheckpointBytes)
            case .uncertain, .admitted:
                outcome = "unconfirmed"
                response = NativeCompanionWorker.message(NativeReadOnlyRun.unchecked)
            default:
                outcome = refusal == nil ? "not done" : NativeReadOnlyRun.outcome
                response = NativeCompanionWorker.message(refusal ?? "Not run: this action is no longer available as approved.")
            }
            checkpoint.note(action: work.actionIdentity(call, proposal: row.proposal), kind: row.proposal.action, title, outcome)
            checkpoint.answer(call, response)
            checkpoint.pending = nil
            rejected[call.id] = nil
        }
        let calls = checkpoint.outstandingCalls.filter { rejected[$0.id] == nil }
        guard !calls.isEmpty, let index = checkpoint.transcript.lastIndex(where: { $0.role == "assistant" }) else {
            guard checkpoint.pending?.kind != "approval", checkpoint.pending?.kind != "reconcile" else {
                throw NativeHostRun.Failure.invalid
            }
            let digest = try nativeTaskDigest(nativeTaskEncoded(checkpoint.transcript))
            try await run.restoreTask(.init(source: origin, history: digest, state: nil, batch: [], admitted: [:], repairs: rejected),
                                      source: origin, transcript: checkpoint.transcript)
            return
        }
        let context = NativeHostRun.Context(source: origin, input: work.assignmentText(checkpoint),
            instructions: try work.systemPrompt(finishing: checkpoint.finishing == true, stoppedOnRepairs: checkpoint.stoppedOnRepairs, now: work.environment.now()),
            offered: work.offered, definitions: work.advertised, window: nil, output: nil, validate: { try check(work) })
        let proposal = NativeTaskGenerationCompletion(content: checkpoint.transcript[index].content, toolCalls: calls, finishReason: "tool_calls")
        _ = try await run.infer(context, observations: []) { _ in proposal }
        try await run.rememberRepairs(rejected)
        let actions = try await run.pending()
        guard actions.count == calls.count else { throw NativeHostRun.Failure.invalid }
        if let question = checkpoint.pending, let id = question.callID,
           let position = calls.firstIndex(where: { $0.id == id }) {
            for offset in 0..<position {
                let action = actions[offset]
                guard let row = try action.record(work.environment.ledger), row.state == .completed,
                      action.matches(row), let receipt = row.receipt else { throw NativeHostRun.Failure.invalid }
                checkpoint.answer(calls[offset], try replay(receipt, limit: NativeTaskStore.maximumCheckpointBytes))
            }
        }
        try await run.bind(checkpoint.transcript, recording: true)
        _ = try await observations(work, checkpoint)
    }

    func check(_ work: NativeCompanionRun) throws {
        try work.checkAssignment()
        guard id == work.task.id, !work.haltProbe() else { throw CancellationError() }
    }

    func refreshed(_ work: NativeCompanionRun) async throws -> NativeCompanionRun {
        try check(work)
        guard let live = await work.environment.context(work.dot.mode), live.threadID == work.context.threadID,
              live.assistantName == work.context.assistantName, live.searchNote == work.context.searchNote,
              live.localAccessNotes == work.context.localAccessNotes, live.sharedFolders == work.context.sharedFolders else {
            throw NativeHostRun.Failure.invalid
        }
        var current = work
        current.context = live
        guard current.offered == work.offered else { throw NativeHostRun.Failure.invalid }
        try check(current)
        return current
    }

    func source(_ work: NativeCompanionRun, _ checkpoint: NativeCompanionCheckpoint, round: Int) -> NativeHostSource {
        NativeHostSource(conversation: work.context.threadID, task: id, turn: nil, attempt: checkpoint.attempt, round: round)
    }

    func replay(_ saved: NativeJSONValue, limit: Int) throws -> String {
        let receipt = try NativeHostAction.receipt(saved)
        return receipt == NativeHostAction.person ? NativeCompanionWorker.message(NativeHostAction.confirmation)
            : NativeCompanionWorker.bounded(receipt, bytes: limit)
    }

    func observations(_ work: NativeCompanionRun, _ checkpoint: NativeCompanionCheckpoint, prepared: Bool = false) async throws -> [NativeHostObservation] {
        let pending = try await run.pending()
        if !prepared { try await run.bind(checkpoint.transcript, recording: false) }
        try check(work)
        if pending.isEmpty {
            let questions = ["retry", "cap", NativeCompanionWorker.documentKind]
            guard checkpoint.pending == nil || questions.contains(checkpoint.pending?.kind ?? ""),
                  try await run.acceptsStart(after: source(work, checkpoint, round: checkpoint.rounds),
                                             transcript: checkpoint.transcript) else { throw NativeHostRun.Failure.invalid }
            return []
        }
        guard let last = checkpoint.transcript.lastIndex(where: { $0.role == "assistant" }),
              checkpoint.transcript[last].toolCallID == nil else { throw NativeHostRun.Failure.invalid }
        let rejected = await run.repairs
        guard let raw = checkpoint.transcript[last].toolCalls else { throw NativeHostRun.Failure.invalid }
        let batch = raw.filter { rejected[$0.id] == nil }
        guard batch.count >= pending.count else { throw NativeHostRun.Failure.invalid }
        let history = batch.count - pending.count
        let responses = checkpoint.transcript.suffix(from: last + 1).filter { rejected[$0.toolCallID ?? ""] == nil }
        guard responses.count >= history, responses.count <= batch.count,
              zip(batch.prefix(history), responses).allSatisfy({ $1.role == "tool" && $1.toolCallID == $0.id && $1.toolCalls == nil }) else {
            throw NativeHostRun.Failure.invalid
        }
        let calls = batch.dropFirst(history)
        let answers = responses.dropFirst(history)
        for (action, raw) in zip(pending, calls) {
            guard action.source == source(work, checkpoint, round: checkpoint.rounds),
                  let definition = work.definition(named: raw.name) else { throw NativeHostRun.Failure.invalid }
            let record = try action.record(work.environment.ledger)
            if let record, !action.matches(record) { throw NativeHostRun.Failure.invalid }
            let savedAllow = record.map { row in admittedRules.withLock { $0[row.digest] != nil } } ?? false
            try action.check(raw, definition: definition, savedAllow: savedAllow)
        }
        if let question = checkpoint.pending, question.kind == "approval" || question.kind == "reconcile" {
            guard answers.count < pending.count, question.callID == pending[answers.count].call.id else {
                throw NativeHostRun.Failure.invalid
            }
            let action = pending[answers.count]
            _ = try savedDecision(question, work, call: calls[calls.startIndex + answers.count], origin: action.source)
        }
        return try zip(pending, answers).map { action, answer in
            guard answer.role == "tool", answer.toolCallID == action.call.id else { throw NativeHostRun.Failure.invalid }
            let record = try action.record(work.environment.ledger)
            let result = try action.result(answer.content, record: record)
            let observation = NativeHostObservation(id: action.call.id, value: result,
                                                    failed: NativeToolLoop.resultFailed(result, toolName: action.call.name),
                                                    refused: record?.state == .declined, record: record)
            _ = try action.verify(observation)
            return observation
        }
    }

    func infer(_ work: NativeCompanionRun, _ checkpoint: NativeCompanionCheckpoint, prompt: [NativeTaskGenerationMessage],
               now: Date, finishing: Bool = false, model: @escaping NativeHostRun.Model) async throws -> NativeTaskGenerationCompletion {
        let results = try await observations(work, checkpoint)
        let budget = work.currentBudget
        var window = budget?.contextTokens
        if let budget, let live = await work.environment.currentWindow(id, budget) { window = live }
        let offered = work.offered
        let instructions = try work.systemPrompt(finishing: finishing, stoppedOnRepairs: checkpoint.stoppedOnRepairs, now: now)
        let context = NativeHostRun.Context(source: source(work, checkpoint, round: checkpoint.rounds + 1),
            input: work.assignmentText(checkpoint), instructions: instructions, offered: finishing ? [] : offered,
            definitions: work.advertised, window: window, output: budget?.outputTokens, validate: {
                let current = try await refreshed(work)
                guard current.offered == offered, try current.messages(checkpoint, finishing: finishing, now: now) == prompt else {
                    throw NativeHostRun.Failure.invalid
                }
                try check(work)
            }, held: work.heldProbe, repairBatch: NativeCompanionComparison.comparing)
        let first = OSAllocatedUnfairLock(initialState: true)
        return try await run.infer(context, observations: results, model: { progress in
            try await NativeCompanionStream.$receive.withValue(progress) {
                try await model(progress)
            }
        }, progress: { _ in
            if first.withLock({ seen in defer { seen = false }; return seen }) {
                work.environment.comparisonTrace?("firstText")
            }
        })
    }

    static func spent(_ ids: [String], from authority: NativeCompanionWorkerAuthority) -> Set<String> {
        Set(authority.resolver.records.filter { ids.contains($0.id) && $0.remainingUses != nil }.map(\.id))
    }

    func authorize(_ work: NativeCompanionRun, call: NativeChatToolCall, definition: NativeToolDefinition,
                   record: NativeEffectRecord? = nil, changedRules: Set<String> = []) async throws {
        let (action, valid) = try await run.admission(for: call.id)
        let current = try await refreshed(work)
        guard let live = current.definition(named: call.name), current.offered.contains(action.schema),
              current.readOnlyRefusal(live) == nil, live.effect == definition.effect, live.action == definition.action,
              live.confirmation == definition.confirmation else { throw NativeHostRun.Failure.invalid }
        var changes = changedRules
        if let record {
            if record.state == .uncertain { changes = admittedRules.withLock { $0[record.digest] ?? [] } }
            let authority = current.authority()
            let resolver = authority.resolver
            let expected = record.proposal.rulesRevision + (resolver.durable ? changes.count : min(1, changes.count))
            guard action.matches(record), resolver.revision == expected,
                  changes.isSubset(of: Set(resolver.records.map(\.id))),
                  authority.grantsRevision == record.proposal.grantsRevision,
                  try action.record(work.environment.ledger)?.state == record.state else { throw CancellationError() }
        }
        try action.check(call, definition: live, savedAllow: !changes.isEmpty)
        try action.check(call, definition: definition, savedAllow: !changes.isEmpty)
        try check(work)
        try valid()
        if let record, record.state == .admitted, !changes.isEmpty {
            admittedRules.withLock { $0[record.digest] = changedRules }
        }
    }

    func prepared(_ result: NativeTaskStepResult, work: NativeCompanionRun) async throws -> NativeTaskStepResult {
        try check(work)
        guard result.state == .needsDecision || result.state == .queued else { return result }
        let checkpoint = try NativeTheseusWorker.restored(result.checkpoint)
        if result.state == .queued && checkpoint.pending == nil || checkpoint.pending?.kind == NativeCompanionWorker.documentKind {
            try await run.continueIfNeeded(after: source(work, checkpoint, round: checkpoint.rounds), transcript: checkpoint.transcript)
        }
        try await run.bind(checkpoint.transcript, recording: true)
        guard result.state == .needsDecision, result.decision != nil else { return result }
        guard let question = checkpoint.pending, question.kind == "reconcile" || question.kind == "approval" else { return result }
        let prefix = try await observations(work, checkpoint, prepared: true)
        let pending = try await run.pending()
        guard pending.indices.contains(prefix.count) else { throw NativeHostRun.Failure.invalid }
        try await run.control(.suspend)
        return result
    }
}
