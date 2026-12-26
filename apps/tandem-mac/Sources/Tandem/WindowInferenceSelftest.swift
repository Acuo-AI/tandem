import Foundation
import os

extension WindowGuidanceSelftest {
    static func compareInference() async throws {
        let id = UUID()
        let box = WindowGuideTarget(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        let guide = WindowGuidance(observation: id, text: "Select the private field.", target: box)
        let step = WindowStep(kind: .type, target: box, value: " Private draft ")
        let frames = OSAllocatedUnfairLock(initialState: [Data]())
        let paths = try NativeRuntimePaths.resolve()
        guard case .portable(let load) = WindowInference.configured() else { throw NativeBrokerError.invalid }
        let worker = try load()
        let route = WindowInference.portable {
            var observed = worker
            observed.observe = { data in frames.withLock { $0.append(data) } }
            return observed
        }
        let direction = try await WindowGuidance.resolve(id, validate: {}, route: route) { guide }
        let proposed = try await WindowStep.resolve(id, validate: {}, route: route) { step }
        try check(direction == guide && proposed == step, "Window proposals remain bound to the current view")
        let messages = try frames.withLock { $0 }.map(NativeTaskStore.object)
        try check(messages.count == 10, "Two window operations each pass through a complete harness exchange")
        for (index, purpose) in ["window_guidance", "window_control"].enumerated() {
            let offset = index * 5
            guard let start = messages[offset]["command"] as? [String: Any],
                  start["input"] as? String == id.uuidString, start["instructions"] as? String == purpose,
                  (start["tools"] as? [Any])?.isEmpty == true, messages[offset + 2]["kind"] as? String == "model",
                  let opaque = messages[offset + 3]["text"] as? String, UUID(uuidString: opaque) != nil,
                  messages[offset + 4]["text"] as? String == opaque else {
                throw NativeTaskFixture.Failure.assertion("The host gets an observation and an opaque result, without window content or tools")
            }
        }
        let trace = frames.withLock { $0.map { String(decoding: $0, as: UTF8.self) }.joined() }
        try check(!trace.contains(guide.text) && !trace.contains("Private draft") && !trace.contains("target"), "Keep content and coordinates in Tandem")
        let question = try await WindowStep.resolve(id, validate: {}) { WindowStep(kind: .ask, value: " Which field? ") }
        try check(question == WindowStep(kind: .ask, value: "Which field?"), "Trim a question without trimming text destined for a field")
        let absent = WindowInference.portable { throw NativeBrokerError.unavailable }
        do {
            _ = try await WindowStep.resolve(id, validate: {}, route: absent) { throw NativeTaskFixture.Failure.assertion("Missing installation invoked control") }
            throw NativeTaskFixture.Failure.assertion("Control bypassed the unavailable installation")
        } catch NativeBrokerError.unavailable {}
        do {
            _ = try await WindowGuidance.resolve(id, validate: {}, route: absent) { throw NativeTaskFixture.Failure.assertion("Missing installation invoked guidance") }
            throw NativeTaskFixture.Failure.assertion("Guidance bypassed the unavailable installation")
        } catch NativeBrokerError.unavailable {}
        for current in [route] {
            let stale = OSAllocatedUnfairLock(initialState: false)
            do {
                _ = try await WindowStep.resolve(id, validate: {
                    if stale.withLock({ $0 }) { throw WindowGuidance.changed }
                }, route: current) {
                    stale.withLock { $0 = true }
                    return step
                }
                throw NativeTaskFixture.Failure.assertion("An old observation cannot propose a step")
            } catch let error as NativeChatClient.ClientError where error == WindowGuidance.changed {}
            let request = Task {
                try await WindowGuidance.resolve(id, validate: {}, route: current) {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return guide
                }
            }
            do {
                _ = try await request.value
                throw NativeTaskFixture.Failure.assertion("A cancelled request cannot return a highlight")
            } catch is CancellationError {}
        }
        let missing = WindowInference.portable {
            withUnsafeCurrentTask { $0?.cancel() }
            throw NativeBrokerError.unavailable
        }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let cancelled = Task {
            try await WindowStep.resolve(id, validate: {}, route: missing) {
                calls.withLock { $0 += 1 }
                return step
            }
        }
        do {
            _ = try await cancelled.value
            throw NativeTaskFixture.Failure.assertion("A cancelled lookup cannot fall back")
        } catch is CancellationError {}
        try check(calls.withLock { $0 == 0 }, "A cancelled lookup never asks for input")
        let authorized = OSAllocatedUnfairLock(initialState: true)
        let revoked = WindowInference.portable {
            authorized.withLock { $0 = false }
            throw NativeBrokerError.unavailable
        }
        do {
            _ = try await WindowStep.resolve(id, validate: {
                guard authorized.withLock({ $0 }) else { throw WindowGuidance.changed }
            }, route: revoked) {
                calls.withLock { $0 += 1 }
                return step
            }
            throw NativeTaskFixture.Failure.assertion("A missing process cannot bypass revoked access")
        } catch let error as NativeChatClient.ClientError where error == WindowGuidance.changed {}
        try check(calls.withLock { $0 == 0 }, "Recheck permission when the installation is missing")
        let script = paths.repository.appendingPathComponent("services/theseus-runtime/tests/invalid-host-run.mjs")
        let stopped = WindowInference.portable { NativeHostWorker(node: worker.node, script: script) }
        do {
            _ = try await WindowStep.resolve(id, validate: {}, route: stopped) {
                calls.withLock { $0 += 1 }
                return step
            }
            throw NativeTaskFixture.Failure.assertion("A process exit must discard the proposal")
        } catch is NativeHostRun.Failure {}
        do {
            _ = try await WindowGuidance.resolve(id, validate: {}, route: stopped) {
                calls.withLock { $0 += 1 }
                return guide
            }
            throw NativeTaskFixture.Failure.assertion("An interrupted process cannot release guidance")
        } catch is NativeHostRun.Failure {}
        try check(calls.withLock { $0 == 2 }, "A process exit never repeats inference")
        print("  window host OK (guidance, control, content isolation, current target, cancellation, missing files and interruption)")
    }
}
