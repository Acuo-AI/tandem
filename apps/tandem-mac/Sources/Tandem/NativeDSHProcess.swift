import Foundation

struct NativeDSHFailure: Error, Sendable {
    let code: String
}

final class NativeDSHProcess: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var stopped = false
    static let maximumFrameBytes = 16 * 1024 * 1024

    func run(_ request: Data, executable: URL, script: URL,
             model: @escaping @Sendable (Data) async throws -> Data) async throws -> Data {
        process.executableURL = executable
        process.arguments = [script.path]
        process.currentDirectoryURL = script.deletingLastPathComponent()
        process.environment = ["PATH": executable.deletingLastPathComponent().path, "LANG": "en_US.UTF-8", "DSH_TELEMETRY_DISABLED": "1"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                throw NativeDSHFailure(code: "exited")
            }
            try process.run()
            if lock.withLock({ stopped }) { stop(); throw CancellationError() }
            defer { stop() }
            let start = try JSONSerialization.jsonObject(with: request) as? [String: Any]
            let expected = start?["checkpointVersion"] as? Int
            var negotiated = expected == nil
            let frames = try Self.frames(request, start: start)
            try write(frames.start)
            var buffer = Data()
            var bytes = output.fileHandleForReading.bytes.makeAsyncIterator()
            while true {
                let byte: UInt8
                do {
                    guard let next = try await bytes.next() else { break }
                    byte = next
                } catch {
                    try Task.checkCancellation()
                    throw NativeDSHFailure(code: "exited")
                }
                try Task.checkCancellation()
                if byte != 10 {
                    buffer.append(byte)
                    guard buffer.count <= Self.maximumFrameBytes else { throw NativeDSHFailure(code: "frame_limit") }
                    continue
                }
                let frame = buffer
                buffer.removeAll(keepingCapacity: true)
                guard let object = try JSONSerialization.jsonObject(with: frame) as? [String: Any],
                      let kind = object["type"] as? String else { throw NativeDSHFailure(code: "protocol") }
                switch kind {
                case "checkpoint":
                    guard !negotiated, object["version"] as? Int == NativeDSHHistory.format,
                          (object["snapshotFrame"] as? Bool ?? false) == (frames.snapshot != nil) else {
                        throw NativeDSHFailure(code: "unsupported_checkpoint")
                    }
                    if let snapshot = frames.snapshot { try write(snapshot) }
                    negotiated = true
                case "model":
                    guard negotiated else { throw NativeDSHFailure(code: "unsupported_checkpoint") }
                    try write(try await model(frame))
                case "boundary", "final":
                    guard negotiated, let snapshot = object["snapshot"] as? [String: Any],
                          snapshot["version"] as? Int == (expected ?? 1) else {
                        throw NativeDSHFailure(code: "unsupported_checkpoint")
                    }
                    return frame
                case "error":
                    throw NativeDSHFailure(code: object["code"] as? String ?? "runtime")
                case "guidance", "window_step":
                    guard let sent = try JSONSerialization.jsonObject(with: request) as? [String: Any],
                          sent["type"] as? String == (kind == "guidance" ? "window_guidance" : "window_control"),
                          let reference = sent["observation"] as? String,
                          object["observation"] as? String == reference else { throw NativeDSHFailure(code: "protocol") }
                    return frame
                default:
                    throw NativeDSHFailure(code: "protocol")
                }
            }
            try Task.checkCancellation()
            throw NativeDSHFailure(code: "exited")
        } onCancel: {
            self.stop()
        }
    }

    static func frames(_ request: Data, start: [String: Any]?) throws -> (start: Data, snapshot: Data?) {
        guard request.count > maximumFrameBytes else { return (request, nil) }
        guard var header = start, header["checkpointVersion"] as? Int == NativeDSHHistory.format,
              let saved = header.removeValue(forKey: "snapshot") as? [String: Any] else { throw NativeDSHFailure(code: "frame_limit") }
        let bytes = try JSONSerialization.data(withJSONObject: saved, options: [.withoutEscapingSlashes, .sortedKeys])
        guard bytes.count <= maximumFrameBytes else { throw NativeDSHFailure(code: "frame_limit") }
        header["snapshotDigest"] = nativeTaskDigest(bytes)
        let first = try JSONSerialization.data(withJSONObject: header, options: [.withoutEscapingSlashes, .sortedKeys])
        guard first.count <= maximumFrameBytes else { throw NativeDSHFailure(code: "frame_limit") }
        return (first, bytes)
    }

    private func write(_ data: Data) throws {
        guard !lock.withLock({ stopped }) else { throw CancellationError() }
        guard data.count <= Self.maximumFrameBytes else { throw NativeDSHFailure(code: "frame_limit") }
        do {
            try input.fileHandleForWriting.write(contentsOf: data + Data([10]))
        } catch {
            try Task.checkCancellation()
            if lock.withLock({ stopped }) { throw CancellationError() }
            throw NativeDSHFailure(code: "exited")
        }
    }

    func stop() {
        lock.withLock { stopped = true }
        try? input.fileHandleForWriting.close()
        guard process.isRunning else { return }
        process.terminate()
        let process = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
