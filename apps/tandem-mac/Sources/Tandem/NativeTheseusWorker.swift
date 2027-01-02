import Foundation
import CryptoKit
import os

struct NativeTheseusStart: Encodable, Sendable {
    let type = "start"
    let checkpointVersion = NativeTheseusHistory.format
    let snapshot: NativeTaskPlainJSON?
    let toolResults: [NativeTaskGenerationMessage]
    let systemPrompt: String
    let prompt: String
    let tools: [NativeToolSchema]
    let contextTokens: Int
    let outputTokens: Int
}

struct NativeTheseusModelRequest: Decodable, Sendable {
    let id: String
    let messages: [NativeTaskGenerationMessage]
    let tools: [NativeToolSchema]?
    let toolChoice: String?
    let purpose: String?
}

struct NativeTheseusModelResult: Encodable, Sendable {
    let type = "model_result"
    let id: String
    let content: String
    let tool_calls: [NativeTaskGenerationToolCall]
    let finish_reason: String
}

struct NativeTheseusBoundary: Decodable, Sendable {
    let type: String
    let snapshot: NativeTaskPlainJSON
    let toolCalls: [NativeTaskGenerationToolCall]?
    let content: String?
}

final class NativeTheseusOrdinal: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

enum NativeTheseusWorker {
    static let assumedContextTokens = 131_072
    static let unavailableMessage = "Some Tandem files are missing or damaged. Reinstall Tandem, then start this work again."
    static let stoppedMessage = "This work stopped before finishing. Earlier confirmed changes are saved."
    static let cutShortMessage = "The model's answer was cut off before it finished, so this work stopped. Earlier confirmed changes are saved."
    static let emptyMessage = "The model's answer came back empty, so this work stopped. Earlier confirmed changes are saved."
    static let reportLimitMessage = "The finished report was too large to save, so this work stopped. Earlier confirmed changes are saved."
    static let outputLimitMessage = "Max output tokens in Settings is larger than this model can hold, so this work didn't start. Lower it or clear it in the model's profile, then start the work again."
    static let notFinishedReason = "not_finished"
    static let unavailableStepReason = "asked_for_unavailable"
    static let unavailableStepMessage = "The model kept asking for something that isn't available here, so this work stopped. Earlier confirmed changes are saved."
    static let failureReasons = ["unavailable": "execution_unavailable", "response_cut_short": "reply_cut_short",
                                 "response_empty": "reply_empty", "report_limit": "report_too_large", "output_limit": "output_limit_too_large"]
    static let failureMessages = ["execution_unavailable": unavailableMessage, "execution_failed": stoppedMessage, "reply_cut_short": cutShortMessage,
                                  "reply_empty": emptyMessage, "report_too_large": reportLimitMessage, "output_limit_too_large": outputLimitMessage,
                                  unavailableStepReason: unavailableStepMessage]
    typealias Driver = @Sendable (Data, @escaping @Sendable (Data) async throws -> Data) async throws -> Data

    static func generationAttempt(_ attempt: String, nonce: String) -> String {
        SHA256.hash(data: Data((attempt + "|" + nonce).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func containsUnexecutedCall(_ content: String) -> Bool {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.hasPrefix("<tool_call>") || text.hasPrefix("<tool_calls>")
    }

    static func recover(_ previous: NativeCompanionCheckpoint) throws -> NativeTaskStepResult {
        var paused = previous
        if paused.pending == nil { paused.pending = NativeCompanionPending(kind: "retry") }
        return try NativeCompanionWorker.decide(paused, "Saved progress couldn’t be verified. Retry from the last saved step?", ["retry"])
    }

    static func failed(_ checkpoint: inout NativeCompanionCheckpoint, _ failure: NativeTheseusFailure) throws -> NativeTaskStepResult {
        if AppLocations.isHeadless { print("Theseus diagnostic: \(failure.code)") }
        let reason = failureReasons[failure.code] ?? "execution_failed"
        checkpoint.failureReason = reason
        return try NativeCompanionWorker.fail(&checkpoint, code: "worker_error", message: failureMessages[reason] ?? stoppedMessage)
    }

    static func unfinished(_ result: NativeTaskStepResult) throws -> NativeTaskStepResult {
        guard result.state == .completed else { return result }
        var checkpoint = try restored(result.checkpoint)
        let unavailable = checkpoint.repairs?.askedForUnavailable == true
        checkpoint.failureReason = unavailable ? unavailableStepReason : notFinishedReason
        var changed = result
        changed.state = .failed
        changed.event = "failed"
        changed.checkpoint = try checkpoint.encoded()
        changed.data = try NativeTaskStore.canonical(["message": unavailable ? unavailableStepMessage : NativeTaskProjection.couldNotFinish, "reason": "worker_error"])
        return changed
    }

    static func close(_ run: NativeCompanionRun, _ checkpoint: inout NativeCompanionCheckpoint, text: String, correction: String? = nil) async throws -> NativeTaskStepResult {
        do {
            return try unfinished(try await run.conclude(&checkpoint, text: text, correction: correction, notices: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        } catch let failure as NativeTheseusFailure {
            return try failed(&checkpoint, failure)
        }
    }

    static func unapproved(_ pending: NativeCompanionPending, _ environment: NativeCompanionWorkerEnvironment) throws -> Bool {
        guard pending.kind == "approval", let digest = pending.digest, let record = try environment.ledger.record(digest: digest) else { return false }
        return [.proposed, .declined, .expired].contains(record.state)
    }

    static func retainRepair(_ work: NativeCompanionRun, _ checkpoint: inout NativeCompanionCheckpoint,
                      call: NativeChatToolCall, answer: NativeTaskGenerationMessage) throws {
        guard let attempts = checkpoint.repairs,
              let fields = try? NativeJSONValue.readJSON(Data(answer.content.utf8), maximumBytes: NativeTaskStore.maximumCheckpointBytes).objectValue,
              fields["not_run"] == .bool(true), fields["fault"] != nil, fields["outcome"] == nil else { return }
        let definition = work.definition(named: call.name)
        let key = definition == nil ? NativeToolRepairs.unknownKey : call.name
        guard attempts.counts[key] != nil || attempts.isClosed(key) else { return }
        let problem: NativeToolCallProblem
        if let definition {
            do {
                _ = try definition.validatedArguments(call.arguments)
                return
            } catch {
                problem = NativeToolRepair.problem(definition, raw: call.arguments, error: error)
            }
        } else {
            problem = NativeToolRepair.unknown(NativeCompanionWorker.unknownTool, offered: work.offered.map(\.name))
        }
        guard fields["fault"] == problem.fields["fault"] else { return }
        let identity = work.rejectedIdentity(call)
        guard !checkpoint.effects.contains(where: { $0.action == identity && $0.undone }) else { return }
        checkpoint.note(action: identity, kind: work.kind(call), NativeCompanionRun.invalidTitle(definition),
                        NativeToolRepair.neverRanOutcome, reason: "The request was invalid.")
    }

    static func groupRepairs(_ run: NativeCompanionRun, _ calls: [NativeChatToolCall],
                             checkpoint: NativeCompanionCheckpoint, importing: Bool = false) throws -> [String: NativeToolCallProblem] {
        guard calls.count > 1 || importing else { return [:] }
        let offered = run.offered
        var issues: [String: NativeToolCallProblem] = [:]
        for call in calls {
            guard let definition = run.definition(named: call.name), let schema = offered.first(where: { $0.name == call.name }) else {
                issues[call.id] = NativeToolRepair.unknown(NativeCompanionWorker.unknownTool, offered: offered.map(\.name))
                continue
            }
            do { _ = try NativeHostAction.validated(call, definition: definition, schema: schema) }
            catch { issues[call.id] = NativeToolRepair.problem(definition, raw: call.arguments, error: error) }
        }
        if !issues.isEmpty {
            for call in calls where issues[call.id] == nil {
                if importing, let question = checkpoint.pending, question.callID == call.id,
                   question.kind == "approval" || question.kind == "reconcile" { continue }
                let key = NativeCompanionWorker.idempotencyKey(task: run.task.id, attempt: checkpoint.attempt, round: checkpoint.rounds, call: call.id)
                if let saved = try run.environment.ledger.record(taskID: run.task.id, idempotencyKey: key),
                   [.completed, .admitted, .uncertain, .declined].contains(saved.state) { continue }
                issues[call.id] = NativeHostAction.skipped
            }
        }
        return issues
    }

    static func answerOutstanding(_ run: NativeCompanionRun, _ checkpoint: inout NativeCompanionCheckpoint) async throws -> NativeTaskStepResult? {
        let calls = checkpoint.outstandingCalls
        let batch = checkpoint.transcript.last(where: { $0.role == "assistant" })?.toolCalls ?? calls
        let rejected = run.environment.host == nil ? try groupRepairs(run, batch, checkpoint: checkpoint) : [:]
        for call in calls {
            if run.heldProbe() { return try run.progress(checkpoint) }
            let key = NativeCompanionWorker.idempotencyKey(task: run.task.id, attempt: checkpoint.attempt, round: checkpoint.rounds, call: call.id)
            if let record = try run.environment.ledger.record(taskID: run.task.id, idempotencyKey: key), record.state == .uncertain {
                let definition = run.context.tools.first { $0.name == call.name }
                if let stopped = try await run.reconcile(record, call: call, definition: definition, &checkpoint) { return stopped }
                continue
            }
            if checkpoint.finishing == true {
                checkpoint.answer(call, NativeCompanionWorker.message(NativeCompanionWorker.finishingNotRun))
                continue
            }
            if let paused = try await run.execute(call, &checkpoint, rejection: rejected[call.id]) { return paused }
        }
        return nil
    }

    static func current(_ messages: [NativeTaskGenerationMessage], opening: String, fresh: String, previous: String? = nil, passThrough: Bool = false,
                        protected: NativeDelegatedHistory? = nil, serviceReads: Set<String> = [],
                        tools: [NativeToolSchema]?, contextTokens: Int, outputTokens: Int) throws -> [NativeTaskGenerationMessage] {
        guard let index = messages.firstIndex(where: { $0.role == "system" }),
              let range = messages[index].content.range(of: opening) ?? previous.flatMap({ messages[index].content.range(of: $0) }) else {
            if passThrough { return messages }
            throw NativeTheseusFailure(code: "protocol")
        }
        var result = messages
        if messages[index].content[range] != fresh {
            var content = messages[index].content
            content.replaceSubrange(range, with: fresh)
            result[index] = NativeTaskGenerationMessage(role: "system", content: content, toolCalls: messages[index].toolCalls, toolCallID: messages[index].toolCallID)
        }
        if let protected { result = try protected.restoring(result) }
        let ruled = fresh.contains(NativeRulePrompt.header)
        let checked = ruled || protected?.knownWindow == true
        if (checked || !serviceReads.isEmpty) && requestTokens(result, tools: tools) > contextTokens - outputTokens {
            result = NativeServiceResults.compact(result, reads: serviceReads)
            if checked && requestTokens(result, tools: tools) > contextTokens - outputTokens {
                throw NativeTaskGenerationFailure(code: ruled ? NativeRulePrompt.tooLargeCode : "input_limit")
            }
        }
        return result
    }

    static let runtimeCharactersPerToken = 4

    static let runtimeFramingTokens = 4

    static func runtimeTokens(_ characters: Int) -> Int {
        (characters + runtimeCharactersPerToken - 1) / runtimeCharactersPerToken
    }

    static func requestTokens(_ messages: [NativeTaskGenerationMessage], tools: [NativeToolSchema]?) -> Int {
        let framing = runtimeFramingTokens
        let text = messages.reduce(0) { total, message in
            if message.role == "system" {
                return total + (message.content.isEmpty ? 0 : runtimeTokens(message.content.utf16.count) + framing)
            }
            let body = message.content.isEmpty ? 0 : runtimeTokens(message.content.utf16.count) + framing
            let calls = (message.toolCalls ?? []).reduce(0) { $0 + runtimeTokens($1.name.utf16.count) + runtimeTokens($1.arguments.utf16.count) + framing }
            return total + body + calls + framing
        }
        guard let tools, !tools.isEmpty else { return text }
        let schema = (try? nativeTaskEncoded(tools).count) ?? 0
        return text + runtimeTokens(schema) + framing
    }

    static func defaultOutputTokens(contextTokens: Int?) -> Int {
        min(65536, max(1, (contextTokens ?? 131072) / 2))
    }

    typealias Locator = @Sendable () throws -> (executable: URL, script: URL)

    @concurrent
    static func driveIfAvailable(_ request: Data, locate: Locator,
                                 model: @escaping @Sendable (Data) async throws -> Data) async throws -> Data? {
        try Task.checkCancellation()
        let paths: (executable: URL, script: URL)
        do { paths = try locate() }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            return nil
        }
        try Task.checkCancellation()
        return try await NativeTheseusProcess().run(request, executable: paths.executable, script: paths.script, model: model)
    }

    static func drive(_ request: Data, model: @escaping @Sendable (Data) async throws -> Data) async throws -> Data {
        guard let result = try await driveIfAvailable(request, locate: NativeTheseusRuntimePaths.resolve, model: model) else {
            throw NativeTheseusFailure(code: "unavailable")
        }
        return result
    }

    static func restored(_ data: Data) throws -> NativeCompanionCheckpoint {
        try NativeWorkerSnapshot.companion(data)
    }

    static func make(exchange: NativeTaskGenerationExchange, environment: NativeCompanionWorkerEnvironment) -> NativeTaskWorker {
        NativeTaskWorker(timeoutSeconds: NativeCompanionWorker.stepTimeoutSeconds) { task in
            let checkpoint = try restored(task.checkpoint)
            if NativeWorkerSnapshot.reader(for: checkpoint) == .companion {
                var current = environment
                do { current.portableWorker = try NativeTheseusRuntimePaths.worker() }
                catch {
                    return try recover(checkpoint)
                }
                return try await NativeCompanionWorker.make(exchange: exchange, environment: current).step(task)
            }
            return try await step(task, environment: environment) { phase, attempt, ordinal, messages, tools, choice in
                guard let binding = try JSONDecoder().decode(NativeResearchTaskPayload.self, from: task.payload).nativeBinding else {
                    throw NativeTaskExecutorUnavailable()
                }
                environment.comparisonTrace?("model " + phase)
                return try await exchange.completeTurn(task: task, binding: binding, phase: phase, attempt: attempt,
                    ordinal: ordinal, messages: messages, tools: tools, toolChoice: tools == nil ? nil : choice)
            }
        }
    }

    static func step(_ task: NativeTaskRecord, environment: NativeCompanionWorkerEnvironment,
                     driver: @escaping Driver = drive, model: @escaping NativeCompanionWorker.Model) async throws -> NativeTaskStepResult {
        try await NativeToolCallContext.$instructionHolder.withValue(nil) {
            try await unbound(task, environment: environment, driver: driver, model: model)
        }
    }

    private static func unbound(_ task: NativeTaskRecord, environment: NativeCompanionWorkerEnvironment,
                                driver: @escaping Driver, model: @escaping NativeCompanionWorker.Model) async throws -> NativeTaskStepResult {
        let payload = try JSONDecoder().decode(NativeResearchTaskPayload.self, from: task.payload)
        guard let dot = payload.dot else { return .failed(checkpoint: task.checkpoint, reason: "worker_error") }
        var checkpoint = try restored(task.checkpoint)
        checkpoint.usesHistory = true
        checkpoint.workerReader = .delegated
        _ = try environment.ledger.abandonAdmitted(taskID: task.id)
        if let held = try await NativeCompanionWorker.held(dot, environment: environment, &checkpoint) { return held }
        guard let context = await environment.context(dot.mode) else {
            return try NativeCompanionWorker.fail(&checkpoint, code: "companion_missing", message: "The conversation is unavailable, so this work stopped.")
        }
        if let thread = checkpoint.threadID, thread != context.threadID {
            return try NativeCompanionWorker.fail(&checkpoint, code: "companion_reset", message: "The conversation started over, so this work stopped.")
        }
        checkpoint.threadID = context.threadID
        checkpoint.nativeUnavailable = nil
        checkpoint.nativeWait = nil
        let modelAttempt = checkpoint.modelAttempt ?? "initial"
        let wrappedModel: NativeCompanionWorker.Model = { phase, attempt, ordinal, messages, tools, choice in
            let completion = try await model(phase, generationAttempt(attempt, nonce: modelAttempt), ordinal, messages, tools, choice)
            environment.modelObserved?(messages, completion)
            return completion
        }
        var preparing = NativeCompanionRun(task: task, dot: dot, context: context, environment: environment, model: wrappedModel, needsReport: checkpoint.needsReport == true, workPlan: checkpoint.workPlan,
                                     activeBudget: await environment.tasks.currentBudget(for: task))
        let prior = checkpoint
        let states = NativeTheseusStateStore(database: environment.tasks.database)
        let snapshot: NativeTaskPlainJSON?
        do {
            snapshot = try checkpoint.historyRevision.map { try JSONDecoder().decode(NativeTaskPlainJSON.self, from: states.load($0, taskID: task.id)) }
            if let snapshot {
                try NativeTheseusHistory.validateResume(snapshot, transcript: checkpoint.transcript)
            } else if checkpoint.transcript.contains(where: { $0.toolCalls?.isEmpty == false || $0.role == "tool" }) ||
                        checkpoint.pending?.kind == "approval" || checkpoint.pending?.kind == "reconcile" {
                return try recover(prior)
            }
        } catch {
            return try recover(prior)
        }
        do {
            if let step = try await preparing.privateSiteResult(checkpoint) { return step }
            if let step = try await preparing.prepareAssignment(&checkpoint, delegated: true) { return step }
            let run = preparing
            if let calls = checkpoint.transcript.first?.toolCalls {
                let answers = checkpoint.transcript.dropFirst()
                for (call, answer) in zip(calls, answers) where call.id == answer.toolCallID {
                    try retainRepair(run, &checkpoint, call: call, answer: answer)
                }
            }
            if let pending = checkpoint.pending {
                checkpoint.pending = nil
                let skipped = try checkpoint.finishing == true && unapproved(pending, environment)
                if !skipped, let result = try await run.resolve(pending, &checkpoint) {
                    return checkpoint.finishing == true ? try unfinished(result) : result
                }
            }
            await run.readTyped()
            if !checkpoint.outstandingCalls.isEmpty {
                if let result = try await answerOutstanding(run, &checkpoint) { return result }
                return try run.progress(checkpoint)
            }
            if prior.pending?.kind == "reconcile" || prior.pending?.kind == "approval" {
                return try run.progress(checkpoint)
            }
            if checkpoint.finishing == true, prior.finishing != true { return try run.progress(checkpoint) }
            if let planned = try await run.plan(&checkpoint) { return planned }
            let closing = checkpoint.finishing == true
            var knownWindow = run.currentBudget?.contextTokens
            if let binding = payload.nativeBinding, let current = await environment.currentWindow(task.id, binding) {
                knownWindow = current
            }
            let contextTokens = knownWindow ?? assumedContextTokens
            let outputTokens = run.currentBudget?.outputTokens ?? defaultOutputTokens(contextTokens: contextTokens)
            guard outputTokens < contextTokens else { throw NativeTheseusFailure(code: "output_limit") }
            let offered = run.offered
            let serviceReads = run.serviceReads
            let startedAt = environment.now()
            let previous = checkpoint.previousOpening
            let stoppedOnRepairs = checkpoint.stoppedOnRepairs
            let opening = try run.systemPrompt(finishing: closing, stoppedOnRepairs: stoppedOnRepairs, now: startedAt)
            let start = NativeTheseusStart(snapshot: snapshot,
                toolResults: checkpoint.transcript.filter { $0.role == "tool" },
                systemPrompt: opening,
                prompt: run.assignmentText(checkpoint),
                tools: offered, contextTokens: contextTokens, outputTokens: outputTokens)
            let held = NativeDelegatedHistory(assignment: start.prompt, waiting: checkpoint.transcript,
                                               knownWindow: knownWindow != nil)
            let round = checkpoint.rounds
            let attempt = checkpoint.attempt
            let ordinal = NativeTheseusOrdinal()
            let beforeReply = checkpoint
            try run.requireCoverage(checkpoint)
            let delivered = OSAllocatedUnfairLock<NativeServiceDisplay?>(initialState: nil)
            let data = try await driver(nativeTaskEncoded(start)) { raw in
                try run.checkAssignment()
                let request = try JSONDecoder().decode(NativeTheseusModelRequest.self, from: raw)
                guard !request.id.isEmpty else { throw NativeTheseusFailure(code: "protocol") }
                let tools = request.tools.flatMap { $0.isEmpty ? nil : $0 }
                if let tools {
                    guard tools == offered else { throw NativeTheseusFailure(code: "tool_inventory") }
                }
                let issued = NativeAssignmentDispatch(run.liveRevisions())
                let compaction = request.purpose == "compaction"
                let protected = compaction ? nil : held
                let fresh = try run.systemPrompt(finishing: closing, stoppedOnRepairs: stoppedOnRepairs, now: startedAt)
                let base = try current(request.messages, opening: opening, fresh: fresh, previous: previous, passThrough: compaction,
                                       protected: protected, serviceReads: serviceReads, tools: tools, contextTokens: contextTokens, outputTokens: outputTokens)
                @Sendable func annotated(_ prompt: [NativeTaskGenerationMessage]) -> [NativeTaskGenerationMessage] {
                    guard !compaction else { return prompt }
                    return run.addingProgress(run.progressLines(beforeReply), to: prompt, tools: tools, closing: closing, window: contextTokens, output: outputTokens)
                }
                let messages = annotated(base)
                let prepare: @Sendable ([NativeTaskGenerationMessage]) throws -> [NativeTaskGenerationMessage] = { waited in
                    try run.checkAssignment()
                    let before = run.liveRevisions()
                    var plain = waited
                    if let i = messages.firstIndex(where: { $0.role == "system" }), plain.indices.contains(i), plain[i] == messages[i] {
                        plain[i] = base[i]
                    }
                    let updated = try current(plain, opening: fresh, fresh: try run.systemPrompt(finishing: closing, stoppedOnRepairs: stoppedOnRepairs, now: startedAt),
                                              previous: previous, passThrough: compaction, protected: protected, serviceReads: serviceReads,
                                              tools: tools, contextTokens: contextTokens, outputTokens: outputTokens)
                    try issued.prepared(before, run.liveRevisions())
                    return annotated(updated)
                }
                let result = try await NativeTaskRequestPreparation.$prepare.withValue(prepare) {
                    try await wrappedModel("work-\(round)", attempt, ordinal.next(), messages,
                        tools, tools == nil || closing ? "none" : request.toolChoice ?? "auto")
                }
                try run.checkReply(issued, draft: !compaction && result.toolCalls.isEmpty ? beforeReply : nil)
                guard result.finishReason != "length" else { throw NativeTheseusFailure(code: "response_cut_short") }
                guard ["stop", "tool_calls"].contains(result.finishReason) else { throw NativeTheseusFailure(code: "incomplete") }
                if !compaction, !closing, tools != nil, request.toolChoice != "none", !serviceReads.isEmpty,
                   let answer = run.verifiedLighting(result, checkpoint: beforeReply, history: {
                       NativeServiceCounts.history(messages, taskID: task.id, snapshot: snapshot, checkpoint: beforeReply,
                                                   store: states, tools: run.context.tools, requireEvidence: true)
                   }), runtimeTokens(answer.utf8.count) <= outputTokens {
                    try run.checkReply(issued, draft: beforeReply)
                    return try nativeTaskEncoded(NativeTheseusModelResult(id: request.id, content: answer, tool_calls: [], finish_reason: "stop"))
                }
                if !compaction, result.toolCalls.isEmpty {
                    let history = serviceReads.isEmpty ? messages :
                        NativeServiceCounts.history(messages, taskID: task.id, snapshot: snapshot, checkpoint: beforeReply,
                                                    store: states, tools: run.context.tools)
                    let display = NativeServiceDisplay.received(request: run.typedRequest, messages: history, tools: run.context.tools)
                    if !closing, tools != nil, request.toolChoice != "none", result.finishReason == "stop",
                       let call = run.verificationCall(beforeReply, display: display) {
                        return try nativeTaskEncoded(NativeTheseusModelResult(id: request.id, content: "", tool_calls: [call], finish_reason: "tool_calls"))
                    }
                    delivered.withLock { $0 = display }
                }
                return try nativeTaskEncoded(NativeTheseusModelResult(id: request.id, content: result.content,
                    tool_calls: compaction ? result.toolCalls : run.scoped(result).toolCalls, finish_reason: result.finishReason))
            }
            try run.requireCoverage(checkpoint)
            let boundary = try JSONDecoder().decode(NativeTheseusBoundary.self, from: data)
            let calls = boundary.toolCalls ?? []
            guard calls.allSatisfy(NativeTaskGenerationJob.validCall), Set(calls.map(\.id)).count == calls.count,
                  calls.count <= 64 else { throw NativeTheseusFailure(code: "protocol") }
            if boundary.type == "boundary" {
                guard !calls.isEmpty else { throw NativeTheseusFailure(code: "protocol") }
                guard !closing else { throw NativeTheseusFailure(code: "incomplete") }
            } else if boundary.type == "final" {
                guard calls.isEmpty else { throw NativeTheseusFailure(code: "incomplete") }
                guard let content = boundary.content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw NativeTheseusFailure(code: "response_empty")
                }
                guard !containsUnexecutedCall(content) else { throw NativeTheseusFailure(code: "incomplete") }
            } else { throw NativeTheseusFailure(code: "protocol") }
            var next = checkpoint
            next.rounds += 1
            next.automaticRetryRound = nil
            let original = boundary.content ?? ""
            let shown = delivered.withLock { $0 }?.shown(original, activities: []) ?? original
            let reply = calls.isEmpty ? NativeOutputCheck.corrected(shown, rules: environment.outputRules()) : ""
            if boundary.type == "final", let result = try await run.scheduledProgress(&next, text: reply) { return result }
            do {
                next.historyRevision = try states.append(boundary.snapshot, task: task, previous: checkpoint.historyRevision,
                                                           calls: calls, results: start.toolResults)
            } catch is CancellationError { throw CancellationError() }
            catch { return try recover(prior) }
            next.previousOpening = opening
            next.transcript = calls.isEmpty ? [] : [.init(role: "assistant", content: "", toolCalls: calls)]
            if !calls.isEmpty { run.recordProgress(boundary.content ?? "", in: &next) }
            if let content = calls.isEmpty ? shown : boundary.content, !content.isEmpty {
                next.note = NativeTaskNote(text: NativeCompanionWorker.cut(content, scalars: NativeCompanionWorker.noteScalars),
                                           at: environment.now().timeIntervalSince1970, openingLookup: run.openingLookup(next, calls: calls))
            }
            if closing {
                return try await close(run, &next, text: reply, correction: try await run.correction(next, text: reply))
            }
            if boundary.type == "final" { return try await run.settle(&next, text: reply) }
            return try run.progress(next)
        } catch let loss as NativeAssignmentLoss {
            return try loss.pause(task)
        } catch is CancellationError where preparing.heldProbe() {
            var paused = prior
            paused.modelAttempt = NativeCompanionCheckpoint.freshAttempt()
            paused.refusals = checkpoint.refusals
            var result = try preparing.progress(paused)
            result.keepsReply = prior.pending != nil
            return result
        } catch let unavailable as NativeTaskExecutorUnavailable {
            checkpoint.nativeUnavailable = payload.nativeBinding?.id
            checkpoint.nativeWait = unavailable.cause
            return NativeTaskStepResult(state: .blocked, checkpoint: try checkpoint.encoded(), event: "progress",
                data: try NativeTaskStore.canonical(["message": NativeTaskWaiting.parkNote(unavailable, otherwise: "Open Tandem with the saved model profile to continue this work.")]))
        } catch let failure as NativeTaskGenerationFailure {
            let run = preparing
            if failure.code == NativeTaskWorkerFailures.conflictCode {
                checkpoint.modelAttempt = NativeCompanionCheckpoint.freshAttempt()
                return try run.progress(checkpoint)
            }
            if checkpoint.finishing == true, NativeTaskWorkerFailures.terminalCodes.contains(failure.code) {
                return try await close(run, &checkpoint, text: "")
            }
            if checkpoint.finishing == true, NativeTaskWorkerFailures.unusableReplyCodes.contains(failure.code) {
                return try await close(run, &checkpoint, text: "")
            }
            if failure.code == "input_limit" {
                checkpoint.modelAttempt = NativeCompanionCheckpoint.freshAttempt()
                let message = "The request and saved results need more room. Increase the model’s context size, then try again."
                return try NativeCompanionWorker.decide(checkpoint, message, ["retry"])
            }
            if NativeTaskWorkerFailures.terminalCodes.contains(failure.code) {
                return try NativeCompanionWorker.fail(&checkpoint, code: failure.code,
                    message: NativeTaskWorkerFailures.terminalMessage(failure.code, work: "assignment"))
            }
            if NativeTaskWorkerFailures.retriesAutomatically(failure.code), checkpoint.automaticRetryRound != checkpoint.rounds {
                environment.comparisonTrace?("automaticRetry")
                checkpoint.automaticRetryRound = checkpoint.rounds
                checkpoint.modelAttempt = NativeCompanionCheckpoint.freshAttempt()
                return try run.progress(checkpoint)
            }
            checkpoint.modelAttempt = NativeCompanionCheckpoint.freshAttempt()
            checkpoint.pending = NativeCompanionPending(kind: "retry")
            return try NativeCompanionWorker.decide(checkpoint, NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.pauseMessage(failure.code)), ["retry"])
        } catch let failure as NativeTheseusFailure {
            if ["invalid_snapshot", "unsupported_checkpoint", "result_mismatch", "frame_too_large", "frame_limit", "exited"].contains(failure.code) {
                return try recover(prior)
            }
            let run = preparing
            if checkpoint.finishing == true, !["unavailable", "report_limit", "output_limit"].contains(failure.code) {
                return try await close(run, &checkpoint, text: "")
            }
            return try failed(&checkpoint, failure)
        }
    }
}
