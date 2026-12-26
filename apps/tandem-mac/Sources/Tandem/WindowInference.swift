import Foundation
import os

enum WindowInference: Sendable {
    case standard(NativeDSHWorker.Locator)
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
        if ProcessInfo.processInfo.environment["TANDEM_COMPARE_WINDOWS"] == "1" {
            return .portable { try NativeChatComparison().worker() }
        }
        return .standard(NativeDSHRuntimePaths.resolve)
    }

    private struct Start: Encodable {
        let type: Purpose
        let observation: UUID
    }

    private struct Request: Decodable {
        let id: String
        let purpose: String
        let observation: UUID
        let tools: [NativeToolSchema]
        let toolChoice: String
    }

    private struct Reply: Codable {
        let type: String
        var id: String?
        let observation: UUID
        var text: String?
        var target: WindowGuideTarget?
        var step: WindowStep?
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
            do { worker = try load() }
            catch is CancellationError { throw CancellationError() }
            catch { return try await propose() }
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
        case .standard(let locate):
            let packet = try nativeTaskEncoded(Start(type: purpose, observation: observation))
            let data = try await NativeDSHWorker.driveIfAvailable(packet, locate: locate) { frame in
                let request = try JSONDecoder().decode(Request.self, from: frame)
                guard request.observation == observation, request.purpose == purpose.rawValue,
                      request.tools.isEmpty, request.toolChoice == "none" else { throw WindowGuidance.changed }
                var reply = Reply(type: "model_result", id: request.id, observation: observation)
                switch try await propose() {
                case .guidance(let guide):
                    reply.text = guide.text
                    reply.target = guide.target
                case .control(let step):
                    reply.step = step
                }
                return try nativeTaskEncoded(reply)
            }
            guard let data else { return try await propose() }
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.observation == observation else { throw WindowGuidance.changed }
            switch result.withLock({ $0 }) {
            case .guidance(let guide):
                guard reply.type == "guidance", reply.text == guide.text, reply.target == guide.target else { throw WindowGuidance.changed }
            case .control(let step):
                guard reply.type == "window_step", reply.step == step else { throw WindowGuidance.changed }
            case nil: throw WindowGuidance.changed
            }
        }
        try await current()
        guard let answer = result.withLock({ $0 }) else { throw WindowGuidance.changed }
        return answer
    }
}
