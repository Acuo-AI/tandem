import Foundation
import os

enum WindowInference: Sendable {
    case portable(@Sendable () throws -> NativeHostWorker)

    enum Purpose: String, Encodable {
        case guidance = "window_guidance"
        case control = "window_control"
    }

    enum Answer: Sendable {
        case guidance(WindowGuidance)
        case control(WindowStep)
    }

    static func configured() -> Self {
        .portable { try NativeTheseusRuntimePaths.worker() }
    }

    func resolve(_ purpose: Purpose, observation: UUID, validate: @escaping @Sendable () async throws -> Void,
                 model: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let current: @Sendable () async throws -> Void = {
            try Task.checkCancellation()
            try await validate()
            try Task.checkCancellation()
        }
        try await current()
        let result = OSAllocatedUnfairLock<Answer?>(initialState: nil)
        let propose: @Sendable () async throws -> Answer = {
            try await current()
            guard result.withLock({ $0 == nil }) else { throw WindowGuidance.changed }
            var answer = try await model()
            try await current()
            switch (purpose, answer) {
            case (.guidance, .guidance(let guide)):
                guard guide.observation == observation, guide.target?.valid != false,
                      !guide.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WindowGuidance.changed }
            case (.control, .control(let step)):
                answer = .control(try step.checked())
            default: throw WindowGuidance.changed
            }
            result.withLock { [answer] in $0 = answer }
            return answer
        }

        switch self {
        case .portable(let load):
            let worker: NativeHostWorker
            do { worker = try await NativeTheseusRuntimePaths.loadWorker(load) }
            catch is CancellationError { throw CancellationError() }
            catch { try await current(); throw error }
            let view = observation.uuidString
            let token = UUID().uuidString
            let source = NativeHostSource(conversation: view, task: view, turn: nil, attempt: token, round: 0)
            let context = NativeHostRun.Context(source: source, input: view, instructions: purpose.rawValue,
                                                offered: [], definitions: [], window: nil, output: nil, validate: current)
            let reply = try await NativeHostRun(worker).infer(context, observations: []) { _ in
                _ = try await propose()
                return .text(token)
            }
            guard reply == .text(token) else { throw WindowGuidance.changed }
        }
        try await current()
        guard let answer = result.withLock({ $0 }) else { throw WindowGuidance.changed }
        return answer
    }
}
