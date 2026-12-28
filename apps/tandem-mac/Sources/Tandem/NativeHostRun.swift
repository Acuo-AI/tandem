import Foundation
import os

actor NativeHostRun {
    enum Failure: Error, LocalizedError {
        case invalid
        var errorDescription: String? { NativeTheseusWorker.stoppedMessage }
    }

    struct Tool: Codable, Sendable {
        let name: String
        let description: String
        let schema: NativeTaskPlainJSON

        init(_ tool: NativeToolSchema) {
            name = tool.name
            description = tool.description
            schema = .init(value: tool.parameters)
        }
    }

    struct Call: Codable, Sendable {
        let id: String
        let name: String
        let arguments: NativeTaskPlainJSON

        init(_ call: NativeChatToolCall, definition: NativeToolDefinition) throws {
            let raw = Data(call.arguments.utf8)
            let image = definition.id == NativeImageTools.toolID && definition.name == NativeImageTools.toolName
            try NativeMCPWireJSON.validate(raw, maximumBytes: NativeHostProcess.limit, using: image ? .host : .service)
            let value = try NativeJSONValue.readJSON(raw, maximumBytes: NativeHostProcess.limit)
            guard case .object(let fields) = value, NativeTaskGenerationJob.validCall(call),
                  !call.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalid }
            id = call.id
            name = call.name
            arguments = .init(value: .object(definition.withoutSpareNulls(fields)))
        }
    }

    struct Result: Codable, Sendable {
        let runId: String
        let call: Call
        let outcome: NativeTaskPlainJSON
    }

    struct Frame: Encodable, Sendable {
        enum Kind: String, Encodable {
            case start, started, model, progress, calls, candidate, results, accepted, suspend, suspended, resume, resumed, cancel, cancelled
        }

        let version = 1
        let runId: String
        let kind: Kind
        var revision: Int?
        var input: String?
        var instructions: String?
        var tools: [Tool]?
        var pending: [Call]?
        var results: [Result]?
        var calls: [Call]?
        var text: String?
    }

    struct State: Codable, Sendable {
        enum Status: String, Codable { case running, waiting, suspended, cancelled, answered }

        var version = 1
        let runId: String
        let input: String
        let instructions: String
        let tools: [Tool]
        var revision = 1
        var status = Status.running
        var pending: [Call] = []
        var results: [Result] = []
        var continuation: NativeTaskPlainJSON?
    }

    struct Checkpoint: Decodable {
        let version: Int
        let runId: String
        let revision: Int
        let continuation: NativeTaskPlainJSON
    }

    struct Budget: Encodable {
        var contextTokens: Int
        var outputTokens: Int
    }

    struct Request: Encodable {
        let command: Frame
        let saved: State?
        var budget: Budget?
    }

    struct Context: Sendable {
        let source: NativeHostSource
        let input: String
        let instructions: String
        let offered: [NativeToolSchema]
        let definitions: [NativeToolDefinition]
        let window: Int?
        let output: Int?
        let validate: @Sendable () async throws -> Void
        var held: @Sendable () -> Bool = { false }
        var validateProgress: (@Sendable () async throws -> Void)?
        var canSynthesize = false
        var repairBatch = false
    }

    typealias Progress = @Sendable (String) async throws -> Void
    typealias Model = @Sendable (@escaping Progress) async throws -> NativeTaskGenerationCompletion

    private let worker: NativeHostWorker
    private var id = UUID().uuidString
    private var candidate: NativeHostSource?
    private var nextSource: NativeHostSource?
    private var continuedHistory: Data?
    private var state: State?
    private var active: Task<NativeTaskGenerationCompletion, Error>?
    var cancelled: Bool { state?.status == .cancelled }
    private var stopped = false
    private var controlling = false
    private var batch: [NativeHostAction] = []
    private(set) var rejectedChanges = Set<String>()
    private(set) var repairs: [String: NativeToolCallProblem] = [:]
    private(set) var failedActions = Set<String>()
    private(set) var readIDs = Set<String>()
    private var savedHistory = Data("[]".utf8)
    private var proposedHistory: Data?
    private var values: [String: (result: String, value: NativeJSONValue)] = [:]
    private let permission = OSAllocatedUnfairLock<Int?>(initialState: nil)

    func admission(for id: String) throws -> (NativeHostAction, @Sendable () throws -> Void) {
        guard let action = try pending().first(where: { $0.call.id == id }), let revision = state?.revision else { throw Failure.invalid }
        return (action, { [permission] in
            try Task.checkCancellation()
            guard permission.withLock({ $0 == revision }) else { throw CancellationError() }
        })
    }

    func bind(_ messages: [NativeTaskGenerationMessage], recording: Bool) throws {
        let bytes = try nativeTaskEncoded(messages)
        if recording {
            proposedHistory = bytes
        } else if bytes == proposedHistory {
            savedHistory = bytes
            proposedHistory = nil
        } else if bytes != savedHistory {
            throw Failure.invalid
        }
    }

    func confirmRepeatedStart(_ earlier: String, by id: String) throws {
        let actions = try pending()
        guard let prior = actions.first(where: { $0.call.id == earlier }),
              let repeated = actions.first(where: { $0.call.id == id }),
              !prior.changes, !repeated.changes, prior.toolID == repeated.toolID,
              prior.call.name == repeated.call.name, prior.source == repeated.source, prior.target == repeated.target,
              try nativeTaskEncoded(prior.call.arguments) == nativeTaskEncoded(repeated.call.arguments),
              let saved = values[id], values[earlier] == nil else { throw Failure.invalid }
        values[earlier] = saved
    }

    func observe(_ id: String, result: String, value: NativeJSONValue) throws {
        guard try pending().contains(where: { $0.call.id == id }), values[id] == nil else { throw Failure.invalid }
        values[id] = (result, value)
    }

    func observed() throws -> [String: (result: String, value: NativeJSONValue)] {
        _ = try pending()
        return values
    }

    init(_ worker: NativeHostWorker) {
        self.worker = worker
    }

    func acceptsStart(after previous: NativeHostSource, transcript: [NativeTaskGenerationMessage]) throws -> Bool {
        guard state == nil else { return false }
        if let nextSource {
            guard nextSource == previous, try continuedHistory == nativeTaskEncoded(transcript) else { throw Failure.invalid }
            return true
        }
        return previous.round == 0 && transcript.isEmpty
    }

    func continueIfNeeded(after previous: NativeHostSource, transcript: [NativeTaskGenerationMessage] = []) throws {
        guard state?.status == .answered else { return }
        guard !stopped, active == nil, !controlling, candidate == previous else { throw Failure.invalid }
        continuedHistory = try nativeTaskEncoded(transcript)
        nextSource = previous
        state = nil
        candidate = nil
        id = UUID().uuidString
    }

    func startTask(_ call: NativeChatToolCall, source: NativeHostSource, offered: [NativeToolDefinition],
                   validate: @escaping @Sendable () async throws -> Void) async throws {
        guard let previous = state, previous.status == .answered, !stopped, active == nil, !controlling,
              candidate == source, call.name == NativeTaskTools.toolName,
              offered.contains(where: { $0.name == call.name && $0.id == NativeTaskTools.toolID }),
              try nativeTaskEncoded(previous.tools) == nativeTaskEncoded(offered.map { Tool(NativeToolAdapter.schema($0)) }) else {
            throw Failure.invalid
        }
        id = UUID().uuidString
        candidate = nil
        state = nil
        let context = Context(source: source, input: previous.input, instructions: previous.instructions,
                              offered: offered.map(NativeToolAdapter.schema), definitions: offered, window: nil, output: nil, validate: validate)
        _ = try await infer(context, observations: []) { _ in
            NativeTaskGenerationCompletion(content: "", toolCalls: [call], finishReason: "tool_calls")
        }
    }

    func followingRound() throws -> Int {
        guard !stopped, !controlling, active == nil, let previous = candidate ?? batch.first?.source else { throw Failure.invalid }
        return previous.round + 1
    }

    func pending() throws -> [NativeHostAction] {
        guard !stopped, !controlling, active == nil, state == nil || state?.status == .waiting else { throw Failure.invalid }
        return batch
    }

    func resumeIfSuspended() async throws {
        if state?.status == .suspended { try await control(.resume) }
    }

    func control(_ kind: Frame.Kind) async throws {
        if kind == .cancel {
            stopped = true
            permission.withLock { $0 = nil }
            active?.cancel()
        }
        guard !controlling, var saved = state else {
            if kind == .cancel { return }
            throw Failure.invalid
        }
        let next = saved.revision + 1
        let event: Frame
        switch (kind, saved.status) {
        case (.suspend, .waiting) where !stopped && active == nil:
            saved.status = .suspended
            event = Frame(runId: id, kind: .suspended, revision: next)
        case (.resume, .suspended) where !stopped && active == nil:
            saved.status = .waiting
            event = Frame(runId: id, kind: .resumed, revision: next, pending: saved.pending)
        case (.cancel, .waiting), (.cancel, .running), (.cancel, .suspended):
            saved.status = .cancelled
            event = Frame(runId: id, kind: .cancelled, revision: next)
        default: throw Failure.invalid
        }
        permission.withLock { $0 = nil }
        controlling = true
        defer { controlling = false }
        let command = Frame(runId: id, kind: kind, revision: saved.revision)
        let process = try NativeHostProcess(worker)
        try await process.exchange(nativeTaskEncoded(Request(command: command, saved: state)), expecting: [nativeTaskEncoded(event)], last: true)
        guard !stopped || kind == .cancel else { throw CancellationError() }
        saved.revision = next
        state = saved
        if kind == .resume { permission.withLock { $0 = next } }
    }

    func infer(_ context: Context, observations: [NativeHostObservation], model: @escaping Model,
               progress: @escaping Progress = { _ in }) async throws -> NativeTaskGenerationCompletion {
        let pending = try pending()
        if let previous = nextSource {
            let supplied = context.source
            guard previous == NativeHostSource(conversation: supplied.conversation, task: supplied.task, turn: supplied.turn,
                                               attempt: supplied.attempt, round: supplied.round - 1) else { throw Failure.invalid }
        }
        guard pending.count == observations.count, Set(context.offered.map(\.name)).count == context.offered.count,
              (context.window ?? Int.max) > (context.output ?? 0) else { throw Failure.invalid }
        permission.withLock { $0 = nil }
        let before = state
        let turn = Task {
            try await self.perform(context, observations: observations, model: model, progress: progress)
        }
        active = turn
        defer { active = nil }
        return try await withTaskCancellationHandler {
            do {
                let reply = try await turn.value
                try Task.checkCancellation()
                guard !stopped else { throw CancellationError() }
                nextSource = nil
                continuedHistory = nil
                values.removeAll()
                if let state, state.status == .waiting { permission.withLock { $0 = state.revision } }
                return reply
            } catch {
                let paused = error is CancellationError && context.held()
                let retryable = before == nil && NativeTransientFailure.isTransient(error)
                if !stopped, !Task.isCancelled, paused || retryable || error is NativeTaskGenerationFailure || error is NativeTaskExecutorUnavailable || error is NativeRulePromptChanged {
                    state = before
                    if before == nil { id = UUID().uuidString }
                    throw error
                }
                stopped = true
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                throw error
            }
        } onCancel: { turn.cancel() }
    }

    private func perform(_ context: Context, observations: [NativeHostObservation], model: Model,
                         progress: @escaping Progress) async throws -> NativeTaskGenerationCompletion {
        try Task.checkCancellation()
        try await context.validate()
        var current: State
        let command: Frame
        let accepted: Frame
        if var saved = state {
            guard saved.status == .waiting, let last = batch.first?.source,
                  last.task == context.source.task, last.conversation == context.source.conversation, last.turn == context.source.turn,
                  last.attempt == context.source.attempt, last.round + 1 == context.source.round else { throw Failure.invalid }
            let results = try zip(batch, observations).map { action, observation in
                let outcome = try action.verify(observation)
                if action.changes, outcome.objectValue?["kind"] == .string("failed"), observation.record?.state == .completed {
                    failedActions.insert(action.call.id)
                }
                return Result(runId: id, call: action.call, outcome: .init(value: outcome))
            }
            command = Frame(runId: id, kind: .results, revision: saved.revision, results: results)
            saved.revision += 1
            saved.status = .running
            saved.results += results
            saved.pending = []
            current = saved
            accepted = Frame(runId: id, kind: .accepted, revision: current.revision, results: results)
        } else {
            current = State(runId: id, input: context.input, instructions: context.instructions, tools: context.offered.map(Tool.init))
            command = Frame(runId: id, kind: .start, input: current.input, instructions: current.instructions, tools: current.tools)
            accepted = Frame(runId: id, kind: .started, revision: 1)
        }
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        let process = try NativeHostProcess(worker)
        defer { process.stop() }
        let revision = current.revision
        let request = Frame(runId: id, kind: .model, revision: revision)
        let window = context.window ?? NativeTheseusWorker.assumedContextTokens
        let budget = Budget(contextTokens: window, outputTokens: context.output ?? NativeTheseusWorker.defaultOutputTokens(contextTokens: window))
        try await process.exchange(nativeTaskEncoded(Request(command: command, saved: state, budget: budget)),
                                   expecting: [nativeTaskEncoded(accepted), nativeTaskEncoded(request)])
        try await context.validate()
        try Task.checkCancellation()
        guard !stopped else { throw CancellationError() }
        state = current
        let reply = try await model { [id] text in
            try Task.checkCancellation()
            let validate = context.validateProgress ?? context.validate
            try await validate()
            let frame = try nativeTaskEncoded(Frame(runId: id, kind: .progress, revision: revision, text: text))
            try await process.exchange(frame, expecting: [frame])
            try await validate()
            try Task.checkCancellation()
            try await progress(text)
        }
        try Task.checkCancellation()
        try await context.validate()
        var rejected = context.source.turn == nil ? [:] : repairs
        var actions = try NativeHostAction.batch(reply, context: context, previous: current, rejected: &rejected)
        if reply.toolCalls.contains(where: { rejected[$0.id] != nil }) {
            let blocked = Set(actions.filter { action in
                context.repairBatch || action.changes || (action.toolID != NativeTaskTools.toolID && action.target.effect == .write)
            }.map { $0.call.id })
            for id in blocked { rejected[id] = NativeHostAction.skipped }
            actions.removeAll { blocked.contains($0.call.id) }
        }
        var result = Frame(runId: id, kind: actions.isEmpty ? .candidate : .calls, revision: revision)
        if actions.isEmpty {
            current.status = .answered
            result.text = reply.content
        } else {
            current.status = .waiting
            current.pending = actions.map(\.call)
            result.calls = current.pending
        }
        let response = try nativeTaskEncoded(result)
        current.revision += 1
        result.revision = current.revision
        let saved = try await process.exchange(response, expecting: [nativeTaskEncoded(result)], last: true, saving: !actions.isEmpty)
        current.continuation = nil
        if let saved {
            let checkpoint = try JSONDecoder().decode(Checkpoint.self, from: saved)
            guard checkpoint.version == current.version, checkpoint.runId == current.runId, checkpoint.revision == current.revision,
                  case .object(let fields) = checkpoint.continuation.value, fields["checkpoint"] != nil else { throw Failure.invalid }
            current.continuation = checkpoint.continuation
        }
        try await context.validate()
        try Task.checkCancellation()
        guard !stopped, state?.revision == revision else { throw CancellationError() }
        state = current
        for call in reply.toolCalls where rejected[call.id] != nil {
            if !context.definitions.contains(where: { $0.name == call.name && !NativeToolTurnRecord.makesChange($0) }) {
                rejectedChanges.insert(call.id)
            }
        }
        if context.source.turn != nil {
            let reads = Set(context.definitions.filter { !NativeToolTurnRecord.makesChange($0) }.map(\.id))
            readIDs.formUnion(actions.filter { reads.contains($0.toolID) }.map(\.call.id))
        }
        repairs = rejected
        batch = actions
        candidate = actions.isEmpty ? context.source : nil
        return reply
    }
}

extension NativeHostRun {
    struct SavedTask: Codable, Sendable {
        let source: NativeHostSource
        let history: String
        let state: State?
        let batch: [NativeHostAction]
        let admitted: [String: Set<String>]
        let repairs: [String: NativeToolCallProblem]
    }

    func saveTask(_ source: NativeHostSource, transcript: [NativeTaskGenerationMessage], admitted: [String: Set<String>]) throws -> Data {
        let bytes = try nativeTaskEncoded(transcript)
        guard !stopped, active == nil, !controlling,
              state == nil || state?.status == .waiting || state?.status == .suspended,
              batch.allSatisfy({ $0.source == source }),
              proposedHistory == bytes || savedHistory == bytes else { throw Failure.invalid }
        return try nativeTaskEncoded(SavedTask(source: source, history: nativeTaskDigest(bytes), state: state,
                                               batch: batch, admitted: admitted, repairs: repairs))
    }

    func rememberRepairs(_ issues: [String: NativeToolCallProblem]) throws {
        guard !stopped, active == nil, repairs.isEmpty, batch.allSatisfy({ issues[$0.call.id] == nil }) else { throw Failure.invalid }
        repairs = issues
    }

    func restoreTask(_ saved: SavedTask, source: NativeHostSource, transcript: [NativeTaskGenerationMessage]) throws {
        let bytes = try nativeTaskEncoded(transcript)
        guard state == nil, !stopped, active == nil, saved.source == source,
              saved.history == nativeTaskDigest(bytes) else { throw Failure.invalid }
        repairs = saved.repairs
        if let previous = saved.state {
            guard previous.version == 1, previous.status == .waiting || previous.status == .suspended,
                  !saved.batch.isEmpty, saved.batch.allSatisfy({ $0.source == source }),
                  try nativeTaskEncoded(previous.pending) == nativeTaskEncoded(saved.batch.map(\.call)) else {
                throw Failure.invalid
            }
            id = previous.runId
            state = previous
            batch = saved.batch
            if previous.status == .waiting { permission.withLock { $0 = previous.revision } }
        } else {
            guard saved.batch.isEmpty else { throw Failure.invalid }
            nextSource = source
            continuedHistory = bytes
        }
        savedHistory = bytes
    }
}
