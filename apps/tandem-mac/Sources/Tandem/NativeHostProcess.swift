import Foundation

struct NativeHostWorker: Sendable {
    let node: URL
    let script: URL
    var modules: URL? = nil
    var observe: @Sendable (Data) -> Void = { _ in }
}

final class NativeHostProcess: @unchecked Sendable {
    static let limit = NativeTaskStore.maximumSnapshotBytes
    private let process = Process()
    private let exit: AsyncStream<Bool>
    private let input = Pipe()
    private let output = Pipe()
    private let queue = DispatchQueue(label: "HostRun")
    private let observe: @Sendable (Data) -> Void
    private var buffered = Data()

    init(_ worker: NativeHostWorker) throws {
        let node = worker.node.resolvingSymlinksInPath().path
        let script = worker.script.resolvingSymlinksInPath()
        let profile = "(version 1)(deny default)(allow process-exec (literal (param \"NODE\")))(allow file-read* sysctl-read)"
        let dependencies = worker.modules.map { ["--allow-fs-read=" + $0.resolvingSymlinksInPath().path] } ?? []
        observe = worker.observe
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "NODE=" + node, "-p", profile, node, "--permission", "--allow-fs-read=" + script.path] + dependencies + [script.path]
        process.currentDirectoryURL = script.deletingLastPathComponent()
        process.environment = ["LANG": "en_US.UTF-8"]
        let (exit, signal) = AsyncStream.makeStream(of: Bool.self)
        self.exit = exit
        process.terminationHandler = { child in
            signal.yield(child.terminationReason == .exit && child.terminationStatus == 0)
            signal.finish()
        }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw NativeHostRun.Failure.invalid }
        try process.run()
    }

    deinit { stop() }

    func stop() {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private func next() throws -> Data {
        while true {
            if let end = buffered.firstIndex(of: 10) {
                let frame = Data(buffered.prefix(upTo: end))
                buffered.removeSubrange(...end)
                observe(frame)
                return frame
            }
            guard buffered.count <= Self.limit else { throw NativeHostRun.Failure.invalid }
            var chunk = [UInt8](repeating: 0, count: 32768)
            let count = Darwin.read(output.fileHandleForReading.fileDescriptor, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw NativeHostRun.Failure.invalid }
            buffered.append(contentsOf: chunk.prefix(count))
        }
    }

    func exchange(_ data: Data, expecting frames: [Data], last: Bool = false) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async { [self] in
                    do {
                        guard data.count <= Self.limit else { throw NativeHostRun.Failure.invalid }
                        observe(data)
                        try input.fileHandleForWriting.write(contentsOf: data + Data([10]))
                        for expected in frames {
                            let frame = try next()
                            try NativeMCPWireJSON.validate(frame, maximumBytes: Self.limit)
                            let value = try JSONDecoder().decode(NativeTaskPlainJSON.self, from: frame)
                            guard try nativeTaskEncoded(value) == expected else { throw NativeHostRun.Failure.invalid }
                        }
                        if last {
                            try input.fileHandleForWriting.close()
                            guard buffered.isEmpty, (try output.fileHandleForReading.read(upToCount: 1))?.isEmpty != false else {
                                throw NativeHostRun.Failure.invalid
                            }
                        }
                        continuation.resume()
                    } catch {
                        stop()
                        continuation.resume(throwing: NativeHostRun.Failure.invalid)
                    }
                }
            }
            if last {
                var iterator = exit.makeAsyncIterator()
                guard await iterator.next() == true else { throw NativeHostRun.Failure.invalid }
            }
            try Task.checkCancellation()
        } onCancel: { self.stop() }
    }
}
