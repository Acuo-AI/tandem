import Foundation
import os

struct NativeChatComparison: Sendable {
    enum Route { case standard, measured, portable }

    static let compareFlag = "--compare-chat"
    static let measureFlag = "--measure-chat"

    let route: Route
    let script: String?

    init(arguments: [String] = ProcessInfo.processInfo.arguments, environment: [String: String] = ProcessInfo.processInfo.environment) {
        route = arguments.contains(Self.compareFlag) ? .portable : arguments.contains(Self.measureFlag) ? .measured : .standard
        script = environment["TANDEM_COMPARISON_SCRIPT"]
    }

    func worker() throws -> NativeHostWorker {
        guard let script, script.hasPrefix("/"), FileManager.default.isReadableFile(atPath: script) else {
            throw Failure.unavailable
        }
        let url = URL(fileURLWithPath: script).resolvingSymlinksInPath()
        return NativeHostWorker(node: try NativeRuntimePaths.resolve().node, script: url,
                                modules: url.deletingLastPathComponent().appendingPathComponent("node_modules"))
    }

    enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { "Chat comparison isn’t available. Check your comparison setup and try again." }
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
