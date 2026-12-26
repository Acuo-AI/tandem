import Foundation
import os

struct NativeChatComparison: Sendable {
    enum Route { case standard, measured, portable }

    static let compareFlag = "--compare-chat"
    static let measureFlag = "--measure-chat"

    let route: Route
    init(arguments: [String] = ProcessInfo.processInfo.arguments, environment: [String: String] = ProcessInfo.processInfo.environment) {
        route = arguments.contains(Self.compareFlag) ? .portable : arguments.contains(Self.measureFlag) ? .measured : .standard
    }

    func worker() throws -> NativeHostWorker {
        try NativeTheseusRuntimePaths.worker()
    }

    enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { "The conversation couldn’t be opened. Reopen Tandem and try again." }
    }
}

final class NativeChatTiming: Sendable {
    enum Event: String {
        case answer, permission, grounding, recovery, correction, tool, firstText, stable
    }

    let start = ContinuousClock.now
    private let first = OSAllocatedUnfairLock(initialState: false)
    private let emit: @Sendable (Event, Duration) -> Void

    init(throughWorker: Bool) {
        let route = throughWorker ? "portable" : "standard"
        let id = UUID().uuidString
        emit = { event, elapsed in
            let line = "chat \(route) \(id) \(event.rawValue) \(elapsed)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
    }

    init(emit: @escaping @Sendable (Event, Duration) -> Void) {
        self.emit = emit
    }

    func mark(_ event: Event) {
        if event == .firstText, first.withLock({ seen in
            defer { seen = true }
            return seen
        }) { return }
        emit(event, start.duration(to: .now))
    }

    static func recording(_ timing: NativeChatTiming?, _ event: Event,
                          _ ask: @escaping NativeRequestAuthorizer.Transport) -> NativeRequestAuthorizer.Transport {
        guard let timing else { return ask }
        return { messages in
            timing.mark(event)
            return try await ask(messages)
        }
    }
}
