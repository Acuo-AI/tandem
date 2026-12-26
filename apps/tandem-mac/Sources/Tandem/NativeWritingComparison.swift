import Foundation

enum NativeWritingComparison: Sendable {
    typealias Resolve = @Sendable () throws -> NativeHostWorker

    case standard
    case portable(Resolve)

    static let flag = "--compare-writing"
    struct Interrupted: Error {}
    static let interruption = "I couldn’t finish this step. Your previous progress is saved."

    static func configured(arguments: [String] = ProcessInfo.processInfo.arguments,
                           environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        let comparison = NativeChatComparison(arguments: arguments, environment: environment)
        return .portable { try comparison.worker() }
    }

    static func infer(_ task: NativeTaskRecord, phase: String, attempt: String, ordinal: Int,
                      messages: [NativeTaskGenerationMessage], store: NativeTaskStore, resolve: Resolve,
                      validate: @escaping @Sendable () async throws -> Void,
                      generate: @escaping @Sendable () async throws -> NativeTaskGenerationCompletion) async throws -> NativeTaskGenerationCompletion {
        try Task.checkCancellation()
        let origin = try await store.database.read { NativeWorkerOrigin.facts(task: task, db: $0) }
        let source = NativeHostSource(conversation: origin.conversationID ?? task.id, task: task.id, turn: nil,
                                      attempt: attempt + ":" + phase, round: ordinal)
        let context = NativeHostRun.Context(source: source,
            input: messages.filter { $0.role != "system" }.map(\.content).joined(separator: "\n\n"),
            instructions: messages.filter { $0.role == "system" }.map(\.content).joined(separator: "\n\n"),
            offered: [], definitions: [], window: nil, output: nil, validate: {
                try Task.checkCancellation()
                let live = try store.get(task.id)
                guard live.state == .running, live.generation == task.generation, !live.cancelRequested, !live.pauseRequested,
                      live.payload == task.payload else { throw CancellationError() }
                try await validate()
            }, canSynthesize: true)
        do {
            let run = try NativeHostRun(resolve())
            let reply = try await run.infer(context, observations: []) { _ in try await generate() }
            guard ProcessInfo.processInfo.arguments.contains(flag) else { return reply }
            let event = "writing portable \(task.workerType) \(phase) candidate \(Date().timeIntervalSince1970 - task.createdAt)s\n"
            FileHandle.standardError.write(Data(event.utf8))
            return reply
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as NativeTaskGenerationFailure {
            throw failure
        } catch let unavailable as NativeTaskExecutorUnavailable {
            throw unavailable
        } catch {
            try Task.checkCancellation()
            throw Interrupted()
        }
    }
}
