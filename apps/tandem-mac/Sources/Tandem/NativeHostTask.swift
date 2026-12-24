import Foundation
import os

struct NativeHostTask: Sendable {
    let id: String
    let run: NativeHostRun
    private let admittedRules = OSAllocatedUnfairLock<[String: Set<String>]>(initialState: [:])

    init(id: String, run: NativeHostRun) {
        self.id = id
        self.run = run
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
            guard checkpoint.pending == nil || checkpoint.pending?.kind == "retry", try await run.acceptsStart(after: source(work, checkpoint, round: checkpoint.rounds),
                                                                       transcript: checkpoint.transcript) else { throw NativeHostRun.Failure.invalid }
            return []
        }
        guard let last = checkpoint.transcript.lastIndex(where: { $0.role == "assistant" }),
              checkpoint.transcript[last].toolCallID == nil else { throw NativeHostRun.Failure.invalid }
        let answers = checkpoint.transcript.suffix(from: last + 1)
        guard let calls = checkpoint.transcript[last].toolCalls, !pending.isEmpty,
              calls.count == pending.count, answers.count <= calls.count else { throw NativeHostRun.Failure.invalid }
        for (action, raw) in zip(pending, calls) {
            guard action.source == source(work, checkpoint, round: checkpoint.rounds),
                  let definition = work.definition(named: raw.name) else { throw NativeHostRun.Failure.invalid }
            let record = try action.record(work.environment.ledger)
            if let record, !action.matches(record) { throw NativeHostRun.Failure.invalid }
            let savedAllow = record.map { row in admittedRules.withLock { $0[row.digest] != nil } } ?? false
            try action.check(raw, definition: definition, savedAllow: savedAllow)
        }
        if let question = checkpoint.pending, question.kind == "approval" || question.kind == "reconcile" {
            guard answers.count < pending.count, let record = try pending[answers.count].record(work.environment.ledger),
                  question.digest == record.digest, question.callID == pending[answers.count].call.id else {
                throw NativeHostRun.Failure.invalid
            }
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
            }, held: work.heldProbe)
        return try await run.infer(context, observations: results, model: model)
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
        let checkpoint = try NativeDSHWorker.restored(result.checkpoint)
        if result.state == .queued, checkpoint.pending == nil, checkpoint.outstandingCalls.isEmpty {
            try await run.continueIfNeeded(after: source(work, checkpoint, round: checkpoint.rounds), transcript: checkpoint.transcript)
        }
        try await run.bind(checkpoint.transcript, recording: true)
        guard result.state == .needsDecision, let data = result.decision else { return result }
        guard let question = checkpoint.pending, question.kind == "reconcile" || question.kind == "approval" else { return result }
        let prefix = try await observations(work, checkpoint, prepared: true)
        let pending = try await run.pending()
        guard pending.indices.contains(prefix.count) else { throw NativeHostRun.Failure.invalid }
        var step = result
        var decision = try NativeTaskStore.object(data)
        if question.kind == "reconcile", decision["details"] == nil,
           let arguments = pending[prefix.count].call.arguments.value.piObject {
            let fields = arguments.filter { key, value in
                guard ["name", "device", "room", "bed", "target", "location", "recipient", "list", "channel"].contains(key),
                      let text = value.piString, !text.isEmpty, !text.contains("://"),
                      text.rangeOfCharacter(from: .controlCharacters) == nil, !NativeMemorySafety.containsSensitiveData(text),
                      NativeDiagnosticRedaction.text(text) == text else { return false }
                return true
            }
            if !fields.isEmpty {
                decision["details"] = CompanionSavedText.sanitized(NativeCompanionWorker.shownDetails("", argumentsJSON: NativeEffectProposal.canonicalArguments(.object(fields))))
                step.decision = try NativeTaskStore.canonical(decision)
            }
        }
        try await run.control(.suspend)
        return step
    }
}
