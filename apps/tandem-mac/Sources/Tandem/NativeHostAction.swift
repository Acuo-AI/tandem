import Foundation

struct NativeHostSource: Codable, Sendable, Equatable {
    let conversation: String
    let task: String
    let turn: String?
    let attempt: String
    let round: Int

    func key(_ id: String) -> String {
        if let turn {
            return NativeChatEffects.idempotencyKey(turnID: turn, attempt: attempt, round: round, call: id)
        }
        return NativeCompanionWorker.idempotencyKey(task: task, attempt: attempt, round: round, call: id)
    }
}

struct NativeHostObservation: Sendable {
    let id: String
    let value: NativeJSONValue
    let failed: Bool
    let refused: Bool
    let record: NativeEffectRecord?
    var displayed: NativeJSONValue?
}

struct NativeHostAction: Codable, Sendable {
    let source: NativeHostSource
    let call: NativeHostRun.Call
    let schema: NativeToolSchema
    let toolID: String
    let changes: Bool
    struct Target: Codable, Equatable, Sendable {
        let service: String?
        let connection: String?
        let action: NativeActionClass?
        let subjects: [[NativeRuleTarget]]?
        let description: String?
        let confirmation: NativeToolConfirmation
        var asks: Bool?
        let effect: NativeToolEffect

        init(_ definition: NativeToolDefinition, _ arguments: [String: NativeJSONValue]) {
            service = definition.serviceID
            connection = definition.receiptScope
            action = definition.actionClass(for: arguments)
            subjects = definition.ruleSubjects?(arguments)
            description = NativeActionDescription.checked(definition, arguments: arguments)
            confirmation = definition.confirmation
            asks = definition.confirmationFor?(arguments)
            effect = definition.effect
        }
    }

    let target: Target

    static let skipped = NativeToolCallProblem(message: "Another request in this group was invalid. Correct it and retry the skipped request.",
                                               fields: ["not_run": .bool(true)])

    static func validated(_ raw: NativeChatToolCall, definition: NativeToolDefinition, schema: NativeToolSchema) throws
    -> (NativeHostRun.Call, [String: NativeJSONValue]) {
        let call = try NativeHostRun.Call(raw, definition: definition)
        let values = try definition.validatedArguments(raw.arguments)
        try NativeMCPJSONSchema(schema.parameters).validate(.object(values))
        return (call, values)
    }

    static func batch(_ reply: NativeTaskGenerationCompletion, context: NativeHostRun.Context,
                      previous: NativeHostRun.State, rejected: inout [String: NativeToolCallProblem]) throws -> [Self] {
        if reply.toolCalls.isEmpty {
            guard reply.finishReason == "stop", context.canSynthesize || !reply.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !NativeTheseusWorker.containsUnexecutedCall(reply.content) else { throw NativeHostRun.Failure.invalid }
            return []
        }
        guard reply.finishReason == "tool_calls",
              context.source.turn == nil || reply.toolCalls.count <= NativeToolLoop.maximumCalls else {
            throw NativeHostRun.Failure.invalid
        }
        if context.source.turn != nil {
            let ids = reply.toolCalls.map(\.id)
            if ids.contains("") || Set(ids).count != ids.count { return [] }
        }
        var seen = Set(previous.results.map(\.call.id))
        seen.formUnion(rejected.keys)
        return try reply.toolCalls.compactMap { raw in
            guard NativeTaskGenerationJob.validCall(raw), seen.insert(raw.id).inserted else { throw NativeHostRun.Failure.invalid }
            guard let schema = context.offered.first(where: { $0.name == raw.name }) else {
                guard context.source.turn != nil || context.repairBatch else { throw NativeHostRun.Failure.invalid }
                rejected[raw.id] = NativeToolRepair.unknown(NativeToolError.unavailable.localizedDescription, offered: context.offered.map(\.name))
                return nil
            }
            guard let original = previous.tools.first(where: { $0.name == raw.name }),
                  try nativeTaskEncoded(original) == nativeTaskEncoded(NativeHostRun.Tool(schema)),
                  let definition = context.definitions.first(where: { $0.name == raw.name }), definition.isAvailable() else {
                throw NativeHostRun.Failure.invalid
            }
            let call: NativeHostRun.Call
            let values: [String: NativeJSONValue]
            do {
                (call, values) = try validated(raw, definition: definition, schema: schema)
            } catch {
                guard context.source.turn != nil || context.repairBatch, !(error is CancellationError) else { throw error }
                rejected[raw.id] = NativeToolRepair.problem(definition, raw: raw.arguments, error: error)
                return nil
            }
            guard try nativeTaskEncoded(call.arguments) == nativeTaskEncoded(NativeTaskPlainJSON(value: .object(values))) else {
                throw NativeHostRun.Failure.invalid
            }
            return Self(source: context.source, call: call, schema: schema, toolID: definition.id,
                        changes: NativeChatEffects.records(definition, values),
                        target: Target(definition, values))
        }
    }

    func check(_ raw: NativeChatToolCall, definition: NativeToolDefinition, savedAllow: Bool = false, approved: Bool = false) throws {
        let values = try definition.validatedArguments(raw.arguments)
        var current = Target(definition, values)
        if savedAllow, target.asks == true, current.asks == false { current.asks = true }
        if approved, target.asks == false, current.asks == true { current.asks = false }
        var live = NativeToolAdapter.schema(definition)
        if savedAllow, NativeTaskTools.startsDocument(definition, values),
           schema.description == NativeTaskTools.description(asksFirst: true), live.description == NativeTaskTools.description(asksFirst: false) {
            live = NativeToolSchema(name: live.name, description: schema.description, parameters: live.parameters)
        }
        guard definition.isAvailable(), definition.id == toolID, definition.name == call.name,
              try nativeTaskEncoded(call) == nativeTaskEncoded(NativeHostRun.Call(raw, definition: definition)),
              try nativeTaskEncoded(schema) == nativeTaskEncoded(live),
              NativeChatEffects.records(definition, values) == changes,
              current == target else { throw NativeHostRun.Failure.invalid }
    }

    func record(_ ledger: NativeEffectLedgerStore) throws -> NativeEffectRecord? {
        try ledger.record(taskID: source.task, idempotencyKey: source.key(call.id))
    }

    func matches(_ record: NativeEffectRecord) -> Bool {
        let proposal = record.proposal
        return record.digest == proposal.digest && proposal.taskID == source.task && proposal.conversationID == source.conversation
            && proposal.turnID == source.turn && proposal.turnAttempt == (source.turn == nil ? nil : source.attempt)
            && proposal.idempotencyKey == source.key(call.id) && proposal.toolID == toolID && proposal.function == call.name
            && proposal.argumentsJSON.utf8.elementsEqual(NativeEffectProposal.canonicalArguments(call.arguments.value).utf8)
    }

    static func receipt(_ value: NativeJSONValue) throws -> NativeJSONValue {
        guard value.objectValue?["observed"] == .string("applied") else { return value }
        guard let receipt = value.objectValue?["receipt"] else { throw NativeHostRun.Failure.invalid }
        return receipt
    }

    static let person = NativeJSONValue.object(["confirmed_by": .string("person")])
    static let confirmation = "The person checked and confirmed this happened. Do not repeat it."

    func result(_ text: String, record: NativeEffectRecord?) throws -> NativeJSONValue {
        let marker = " [result truncated]"
        guard text.hasSuffix(marker) else {
            return try NativeJSONValue.readJSON(Data(text.utf8), maximumBytes: NativeTaskStore.maximumCheckpointBytes)
        }
        if !changes { return .string(text) }
        guard let record, matches(record), record.state == .completed, let saved = record.receipt else { throw NativeHostRun.Failure.invalid }
        let value = try Self.receipt(saved)
        let prefix = text.dropLast(marker.count)
        guard !prefix.isEmpty, NativeEffectProposal.canonicalArguments(value).utf8.starts(with: prefix.utf8) else { throw NativeHostRun.Failure.invalid }
        return value
    }

    struct Attempt {
        let title: String
        let failed: Bool
        let outcome: String?
    }

    static func report(_ attempts: [Attempt], skipped: [String], uncertain: [String] = []) -> String {
        let lines = attempts.map {
            $0.outcome ?? (NativeToolLoop.escapedEvidence($0.title) + ($0.failed ? " failed." : " succeeded."))
        } + [NativeReplyMatch.line(skipped)] + uncertain.map { "Not confirmed: " + NativeToolLoop.escapedEvidence($0) + "." }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func corrected(_ text: String, outcome: String) -> String {
        let kept = NativeServiceDisplay.review(Artifact.opened(text), keepingInlineCode: true).kept
        return kept.isEmpty ? outcome : outcome + "\n\n" + kept
    }

    func verify(_ observation: NativeHostObservation) throws -> NativeJSONValue {
        guard observation.id == call.id else { throw NativeHostRun.Failure.invalid }
        let denied: NativeJSONValue = .object(["kind": .string("denied"), "reason": .string("Not approved")])
        let failed: NativeJSONValue = .object(["kind": .string("failed"), "reason": .string("Did not complete")])
        if let record = observation.record {
            guard changes, matches(record) else { throw NativeHostRun.Failure.invalid }
            if observation.failed && [.declined, .proposed, .expired].contains(record.state) { return denied }
            if record.state == .uncertain && record.receipt?.objectValue?["observed"] == .string("absent") && observation.failed { return failed }
            guard record.state == .completed, let stored = record.receipt else { throw NativeHostRun.Failure.invalid }
            let receipt = try Self.receipt(stored)
            if receipt == Self.person {
                guard observation.value.objectValue?["error"] == .string(Self.confirmation) else {
                    throw NativeHostRun.Failure.invalid
                }
                return .object(["kind": .string("value"), "value": receipt])
            }
            guard !observation.failed || NativeCompanionWorker.ranWithFailure(receipt),
                  try nativeTaskEncoded(NativeTaskPlainJSON(value: receipt)) ==
                    nativeTaskEncoded(NativeTaskPlainJSON(value: observation.value)) else { throw NativeHostRun.Failure.invalid }
            if NativeCompanionWorker.ranWithFailure(receipt) { return failed }
            return .object(["kind": .string("effect"), "receipt": .object(["result": observation.displayed ?? observation.value])])
        }
        if observation.refused { return denied }
        if observation.failed { return failed }
        guard !changes else { throw NativeHostRun.Failure.invalid }
        return .object(["kind": .string("value"), "value": observation.value])
    }
}
