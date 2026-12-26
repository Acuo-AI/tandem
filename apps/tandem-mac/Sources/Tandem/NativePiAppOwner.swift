import Foundation
import TandemAssistantUI

actor NativePiAppOwner {
    let session: NativePiRuntimeSession
    let channel: PiPrivatePipe
    let runner: Task<Void, Never>
    let httpTransport: @Sendable (URLRequest) async throws -> (Data, Int)
    let eventTransport: PiOwnedTaskEventTransport
    private var eventStreams: [UUID: (Task<Void, Never>, PiOwnedTaskEventConnection, AsyncThrowingStream<AssistantTaskEvent, Error>.Continuation)] = [:]
    let memoryBridge: NativeRuntimeMemoryBridge?
    private var reader: Task<Void, Never>?
    private var pending: [String: CheckedContinuation<NativeJSONValue, Error>] = [:]
    private var ready: NativeJSONValue?
    private var startWaiter: CheckedContinuation<NativeJSONValue, Error>?
    private var closed = false
    private var assistant: String?
    private var bindings: [String: NativeJSONValue] = [:]
    private var activeForeground: Set<String> = []
    private var granting: [String: Task<Void, Error>] = [:]
    private var commandTimers: [String: Task<Void, Never>] = [:]
    init(arguments: [String], executor: any PiMockModelExecutor, ownerBinding: String, transport: PiTransportKind = .mock, memoryBridge: NativeRuntimeMemoryBridge? = nil, tools: (any NativeRuntimeToolServing)? = nil, httpTransport: @escaping @Sendable (URLRequest) async throws -> (Data, Int) = PiOwnedHTTP.send, eventTransport: PiOwnedTaskEventTransport = .live, persistent: Bool = false) throws {
        self.httpTransport = httpTransport
        self.eventTransport = eventTransport
        self.memoryBridge = memoryBridge
        let input = Pipe(), output = Pipe()
        channel = PiPrivatePipe(read: output.fileHandleForReading, write: input.fileHandleForWriting)
        let control = PiPrivatePipe(read: input.fileHandleForReading, write: output.fileHandleForWriting)
        let session = try NativePiRuntimeSession(arguments: arguments, controller: control, executor: executor, ownerBinding: ownerBinding, requestTimeout: 33, transport: transport, tools: tools, persistent: persistent)
        self.session = session
        runner = Task.detached { await session.run() }
    }
    func start() async throws -> NativeJSONValue {
        let channel = self.channel
        reader = Task.detached {
            do { while let frame = try channel.next() { await self.receive(frame) } }
            catch {}
            await self.disconnected()
        }
        if let ready { return ready }
        return try await NativeInferenceDeadline.run(seconds: 12) {
            try await self.waitForReady()
        }
    }
    private func waitForReady() async throws -> NativeJSONValue {
        try nativeCheck(!closed, .unavailable)
        if let ready { return ready }
        return try await withCheckedThrowingContinuation { startWaiter = $0 }
    }
    private func receive(_ frame: NativeJSONValue) {
        if frame.field("op").stringValue == "ready", ready == nil {
            ready = frame
            startWaiter?.resume(returning: frame)
            startWaiter = nil
        } else if frame.field("op").stringValue == "document_handoff" {
            Task { await documentHandoff(frame) }
        } else if let id = frame.field("id").stringValue, let waiter = pending.removeValue(forKey: id) {
            commandTimers.removeValue(forKey: id)?.cancel()
            if frame.field("op").stringValue == "refused" { waiter.resume(throwing: NativeBrokerError.unauthorized) }
            else { waiter.resume(returning: frame) }
        } else if frame.field("op").stringValue == "disconnected" { disconnected() }
        else { disconnected() }
    }
    private func documentHandoff(_ frame: NativeJSONValue) async {
        let requestID = frame.field("id")
        do {
            let taskID = try await authorizeDocumentHandoff(frame)
            try channel.send(.object(["op": .string("document_handoff_reply"), "id": requestID, "ok": .bool(true), "result": .object(["task_id": .string(taskID)])]))
        } catch {
            try? channel.send(.object(["op": .string("document_handoff_reply"), "id": requestID, "ok": .bool(false), "error": .string("unavailable")]))
        }
    }
    func authorizeDocumentHandoff(_ frame: NativeJSONValue) async throws -> String {
        let subject = try checkedUUID(frame.field("subject"))
        let taskID = try checkedUUID(frame.field("task_id"))
        guard let binding = bindings[subject], let assistant else { throw NativeBrokerError.unauthorized }
        try nativeCheck(activeForeground.contains(subject) && binding.field("role") == .string("foreground")
            && binding.field("mode") == .string("assistant") && binding.field("assistant").stringValue == assistant
            && binding.field("conversation") == frame.field("conversation"), .unauthorized)
        let inspect = URLRequest(url: try endpoint().appendingPathComponent("tasks/" + taskID))
        let (data, status) = try await authenticated(inspect)
        let task = try NativeJSONValue.readJSON(data, maximumBytes: 1048576), payload = task.field("payload")
        try nativeCheck(status == 200 && task.field("id").stringValue == taskID && task.field("worker_type") == .string("document")
            && payload.field("assistant_id").stringValue == assistant && payload.field("conversation_id") == binding.field("conversation")
            && payload.field("originating_message_id").stringValue == subject && activeForeground.contains(subject), .unauthorized)
        if task.field("cancel_requested") == .bool(false), ["queued", "running"].contains(task.field("state").stringValue ?? "") {
            try await grant(.object(["subject": .string(taskID), "assistant": .string(assistant),
                "conversation": binding.field("conversation"), "role": .string("document"), "mode": .string("assistant")]))
        }
        return taskID
    }
    private func disconnected() {
        closed = true
        cancelEventStreams()
        channel.closeWrite()
        startWaiter?.resume(throwing: NativeBrokerError.unavailable)
        startWaiter = nil
        for waiter in pending.values { waiter.resume(throwing: NativeBrokerError.unavailable) }
        pending.removeAll()
        for timer in commandTimers.values { timer.cancel() }
        commandTimers.removeAll()
    }
    func endpoint() throws -> URL {
        guard !closed, case .number(let port) = ready?.field("port") else { throw NativeBrokerError.unavailable }
        return URL(string: "http://127.0.0.1:\(Int(port))")!
    }
    func bindAssistant(_ id: UUID) async throws {
        let value = id.uuidString.lowercased()
        try nativeCheck(assistant == nil || assistant == value, .unauthorized)
        try await memoryBridge?.bindAssistant(value)
        assistant = value
    }
    private func command(_ op: String, binding: NativeJSONValue) async throws -> NativeJSONValue {
        try nativeCheck(!closed, .unavailable)
        let id = UUID().uuidString.lowercased()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !closed, !Task.isCancelled else { continuation.resume(throwing: NativeBrokerError.unavailable); return }
                pending[id] = continuation
                commandTimers[id] = Task {
                    do { try await Task.sleep(for: .seconds(3)); self.disconnected() } catch {}
                }
                do { try channel.send(.object(["op": .string(op), "id": .string(id), "binding": binding])) }
                catch { disconnected() }
            }
        } onCancel: { Task { await self.disconnected() } }
    }

    private func grant(_ binding: NativeJSONValue) async throws {
        let subject = try checkedUUID(binding.field("subject"))
        if let existing = bindings[subject] { try nativeCheck(existing == binding, .unauthorized); return }
        if let task = granting[subject] { try await task.value; try nativeCheck(bindings[subject] == binding, .unauthorized); return }
        let task = Task {
            _ = try await command("authorize", binding: binding)
            bindings[subject] = binding
        }
        granting[subject] = task
        defer { granting.removeValue(forKey: subject) }
        try await task.value
    }
    private func identifier(_ value: NativeJSONValue) throws -> String {
        guard let raw = value.stringValue, let id = UUID(uuidString: raw) else { throw NativeBrokerError.invalid }
        return id.uuidString.lowercased()
    }
    func http(_ request: URLRequest) async throws -> (Data, Int) {
        try nativeCheck(!closed, .unavailable)
        guard let ready, let assistant, let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              case .number(let port) = ready.field("port") else { throw NativeBrokerError.unavailable }
        try nativeCheck(parts.scheme == "http" && parts.host == "127.0.0.1" && parts.port == Int(port) && parts.user == nil && parts.password == nil && parts.fragment == nil, .unauthorized)
        let path = parts.path
        let components = path.split(separator: "/").map(String.init)
        let method = request.httpMethod ?? "GET"
        let allowedGet = ["/assistant/messages", "/assistant/capabilities", "/tasks"].contains(path)
        let taskOperation = components.count == 3 && components[0] == "tasks" && ["decision", "cancel"].contains(components[2]) && UUID(uuidString: components[1]) != nil
        try nativeCheck(method == "GET" && allowedGet || method == "POST" && (path == "/assistant/messages" || taskOperation), .unauthorized)
        if method == "POST", path == "/assistant/messages" {
            guard let data = request.httpBody else { throw NativeBrokerError.invalid }
            let body = try NativeJSONValue.readJSON(data)
            try body.requireKeys(["assistant_id", "conversation_id", "message_id", "text", "mode", "document"], required: ["assistant_id", "conversation_id", "message_id", "text", "mode"])
            try nativeCheck(try identifier(body.field("assistant_id")) == assistant, .unauthorized)
            let binding: NativeJSONValue = .object(["subject": .string(try identifier(body.field("message_id"))), "assistant": .string(assistant), "conversation": .string(try identifier(body.field("conversation_id"))), "role": .string("foreground"), "mode": body.field("mode")])
            guard let query = body.field("text").stringValue else { throw NativeBrokerError.invalid }
            if body.field("document") == .null { try await memoryBridge?.authorize(binding, query: query) }
            try await grant(binding)
            let subject = try identifier(body.field("message_id"))
            try nativeCheck(activeForeground.insert(subject).inserted, .duplicate)
            defer { activeForeground.remove(subject) }
            let response = try await authenticated(request)
            if response.1 == 200, let reply = try NativeJSONValue.readJSON(response.0).field("reply_id").stringValue {
                if body.field("document") == .null {
                    try await memoryBridge?.recordDelivery(subject: identifier(body.field("message_id")), messageID: reply)
                    if let answer = try NativeJSONValue.readJSON(response.0).field("text").stringValue {
                        await memoryBridge?.learn(conversation: try identifier(body.field("conversation_id")),
                            message: try identifier(body.field("message_id")), user: query, reply: answer)
                    }
                } else {
                    try nativeCheck(body.field("mode") == .string("assistant"), .unauthorized)
                    let answer = try NativeJSONValue.readJSON(response.0)
                    guard let ids = answer.field("task_ids").arrayValue, ids.count == 1 else { throw NativeBrokerError.invalid }
                    let taskID = try checkedUUID(ids[0])
                    let inspect = URLRequest(url: try endpoint().appendingPathComponent("tasks/" + taskID))
                    let (data, status) = try await authenticated(inspect)
                    let task = try NativeJSONValue.readJSON(data, maximumBytes: 1048576), payload = task.field("payload")
                    try nativeCheck(status == 200 && task.field("id").stringValue == taskID && task.field("worker_type") == .string("document")
                        && payload.field("assistant_id").stringValue == assistant
                        && payload.field("conversation_id").stringValue == (try identifier(body.field("conversation_id")))
                        && payload.field("originating_message_id").stringValue == (try identifier(body.field("message_id"))), .unauthorized)
                    if task.field("cancel_requested") == .bool(false), ["queued", "running"].contains(task.field("state").stringValue ?? "") {
                        try await grant(.object(["subject": .string(taskID), "assistant": .string(assistant),
                            "conversation": payload.field("conversation_id"), "role": .string("document"), "mode": .string("assistant")]))
                    }
                }
            }
            return response
        } else if method == "POST", taskOperation {
            let taskID = UUID(uuidString: components[1])!.uuidString.lowercased()
            let inspect = URLRequest(url: URL(string: "http://127.0.0.1:\(Int(port))/tasks/\(taskID)")!)
            let (bytes, status) = try await authenticated(inspect)
            try nativeCheck(status == 200, .unavailable)
            let task = try NativeJSONValue.readJSON(bytes, maximumBytes: 1048576), payload = task.field("payload")
            try nativeCheck(task.field("id").stringValue == taskID && ["pi_worker", "document"].contains(task.field("worker_type").stringValue ?? "") && payload.field("assistant_id").stringValue == assistant, .unauthorized)
            if components[2] == "cancel" {
                await session.broker.revoke(subject: taskID)
                await memoryBridge?.revoke(taskID)
            }
            if components[2] == "decision" {
                guard let data = request.httpBody else { throw NativeBrokerError.invalid }
                let body = try NativeJSONValue.readJSON(data)
                try body.requireKeys(["decision_id", "idempotency_key", "reply"])
                if body.field("reply") == .object(["approved": .bool(true)]), bindings[taskID] == nil || task.field("state").stringValue == "needs_decision" {
                    try nativeCheck(task.field("state").stringValue == "needs_decision" && task.field("decision").field("id") == body.field("decision_id"), .unauthorized)
                    if task.field("worker_type") == .string("document") {
                        try await session.broker.retryDocument(taskID)
                        try await grant(.object(["subject": .string(taskID), "assistant": .string(assistant),
                            "conversation": payload.field("conversation_id"), "role": .string("document"), "mode": .string("assistant")]))
                        return try await authenticated(request)
                    }
                    await memoryBridge?.pause(taskID)
                    let response = try await authenticated(request)
                    if response.1 == 200 {
                        let confirmed = try NativeJSONValue.readJSON(response.0)
                        try nativeCheck(confirmed.field("id").stringValue == taskID && confirmed.field("payload") == payload && confirmed.field("cancel_requested") == .bool(false) && confirmed.field("decision_reply") == body.field("reply"), .unauthorized)
                        let binding: NativeJSONValue = .object(["subject": .string(taskID), "assistant": .string(assistant), "conversation": payload.field("conversation_id"), "role": .string("worker"), "mode": .string("assistant")])
                        guard let query = payload.field("objective").stringValue else { throw NativeBrokerError.invalid }
                        try await memoryBridge?.authorize(binding, query: query, generation: identifier(body.field("decision_id")))
                        try await grant(binding)
                        await memoryBridge?.resume(taskID)
                    }
                    return response
                }
            }
        }
        return try await authenticated(request)
    }
    private func authenticated(_ request: URLRequest) async throws -> (Data, Int) {
        guard let capability = ready?.field("ui_capability").stringValue else { throw NativeBrokerError.unavailable }
        var request = request
        request.setValue("Bearer " + capability, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await httpTransport(request)
    }
    func events(after: Int64) throws -> AsyncThrowingStream<AssistantTaskEvent, Error> {
        guard !closed, let assistant, let capability = ready?.field("ui_capability").stringValue else { throw NativeBrokerError.unavailable }
        try nativeCheck(eventStreams.count < 2, .unavailable)
        let request = try PiOwnedTaskEventTransport.request(endpoint: endpoint(), capability: capability, after: after)
        let connection = eventTransport.open(request)
        let id = UUID()
        let (events, continuation) = AsyncThrowingStream<AssistantTaskEvent, Error>.makeStream(bufferingPolicy: .bufferingOldest(PiOwnedTaskEventTransport.maximumBufferedEvents))
        let operation = Task {
            defer { connection.cancel(); eventStreams.removeValue(forKey: id) }
            do {
                for try await event in connection.events {
                    try Task.checkCancellation()
                    try nativeCheck(!closed && self.assistant == assistant, .unavailable)
                    switch continuation.yield(event) {
                    case .enqueued: break
                    case .dropped: throw NativeBrokerError.unavailable
                    case .terminated: return
                    @unknown default: throw NativeBrokerError.unavailable
                    }
                }
                continuation.finish()
            } catch { continuation.finish(throwing: error) }
        }
        eventStreams[id] = (operation, connection, continuation)
        continuation.onTermination = { _ in operation.cancel(); connection.cancel() }
        return events
    }
    private func cancelEventStreams() {
        let active = eventStreams.values
        eventStreams.removeAll()
        for (operation, connection, continuation) in active {
            operation.cancel()
            connection.cancel()
            continuation.finish(throwing: CancellationError())
        }
    }
    func stop() async {
        closed = true
        cancelEventStreams()
        await memoryBridge?.close()
        channel.closeWrite()
        await runner.value
        await reader?.value
        disconnected()
    }
}

final class PiOwnedRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

enum PiOwnedHTTP {
    static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 125
        let session = OutboundGuard.session(configuration: configuration, delegate: PiOwnedRedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else { throw NativeBrokerError.unavailable }
        var data = Data()
        for try await byte in bytes {
            try nativeCheck(data.count < 4 * 1024 * 1024, .invalid)
            data.append(byte)
        }
        return (data, response.statusCode)
    }
}
