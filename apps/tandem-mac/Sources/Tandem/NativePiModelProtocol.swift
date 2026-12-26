import Foundation

struct PiModelRequest: Sendable {
    let id: String
    let scope: NativeModelScope
    let digest: String
    let messages: [NativeJSONValue]
    let toolCount: Int
    let toolIDs: Set<String>
    let hostTools: [NativeToolSchema]
    let hostToolRevision: String?
    let hostToolAuthority: (any NativeRuntimeToolServing)?
    var spendingChecked = false
    var memoryContext: NativeRuntimeMemoryContext? = nil
    var memoryAuthority: NativeRuntimeMemoryBridge? = nil
    init(_ value: NativeJSONValue, scope: NativeModelScope, channel: String, hostTools: [NativeToolSchema] = [], hostToolRevision: String? = nil, hostToolAuthority: (any NativeRuntimeToolServing)? = nil) throws {
        try NativeRuntimeTools.validate(hostTools)
        self.hostTools = hostTools
        self.hostToolRevision = hostToolRevision
        self.hostToolAuthority = hostToolAuthority
        try value.requireKeys(["op", "id", "channel", "profile", "scope", "subject", "role", "mode", "assistant", "conversation", "messages"])
        id = try checkedUUID(value.field("id"))
        try nativeCheck(value.field("op").stringValue == "complete" && value.field("channel").stringValue == channel && value.field("scope").stringValue == scope.id && value.field("profile").stringValue == scope.profile && value.field("subject").stringValue == scope.subject && value.field("role").stringValue == scope.role && value.field("mode").stringValue == scope.mode && value.field("assistant").stringValue == scope.assistant && value.field("conversation").stringValue == scope.conversation, .unauthorized)
        guard let messages = value.field("messages").arrayValue else { throw NativeBrokerError.invalid }
        try nativeCheck(!messages.isEmpty && messages.count <= 32 && (try value.field("messages").sortedJSONData()).count <= (scope.role == "document" ? 32768 : 8192))
        self.scope = scope; self.messages = messages
        var pending: [String: String] = [:], seen = Set<String>(), count = 0
        for (index, message) in messages.enumerated() {
            let role = message.field("role").stringValue
            if role == "system" || role == "user" {
                try message.requireKeys(["role", "content"])
                try nativeCheck(pending.isEmpty && (role != "system" || index == 0) && message.field("content").stringValue != nil)
            } else if role == "assistant" {
                try message.requireKeys(["role", "content"])
                try nativeCheck(pending.isEmpty)
                guard let content = message.field("content").arrayValue else { throw NativeBrokerError.invalid }
                for block in content {
                    if block.field("type").stringValue == "text" { try Self.text(block) }
                    else {
                        try block.requireKeys(["type", "id", "name", "arguments"])
                        try nativeCheck(block.field("type").stringValue == "toolCall")
                        let callID = try checkedToolID(block.field("id"))
                        guard let name = block.field("name").stringValue else { throw NativeBrokerError.invalid }
                        try Self.arguments(block.field("arguments"), name: name, scope: scope, hostTools: hostTools)
                        try nativeCheck(seen.insert(callID).inserted)
                        pending[callID] = name; count += 1
                    }
                }
            } else if role == "toolResult" {
                try message.requireKeys(["role", "content", "toolCallId", "toolName", "isError"], required: ["role", "content", "toolCallId", "toolName"])
                let callID = try checkedToolID(message.field("toolCallId"))
                guard let name = message.field("toolName").stringValue, let expected = pending.removeValue(forKey: callID) else { throw NativeBrokerError.invalid }
                try nativeCheck(expected == name && seen.contains(callID))
                guard let blocks = message.field("content").arrayValue else { throw NativeBrokerError.invalid }
                for block in blocks { try Self.text(block) }
                if message.objectValue?["isError"] != nil { try nativeCheck(message.field("isError") == .bool(true) || message.field("isError") == .bool(false)) }
            } else { throw NativeBrokerError.invalid }
        }
        try nativeCheck(pending.isEmpty && count <= 8)
        toolCount = count
        toolIDs = seen
        digest = nativeSHA256(try NativeJSONValue.object(["binding": .string(scope.binding), "messages": .array(messages), "host_tools": NativeRuntimeTools.wire(hostTools), "host_tool_revision": hostToolRevision.map(NativeJSONValue.string) ?? .null]).sortedJSONData())
    }
    private init(original: PiModelRequest, context: NativeRuntimeMemoryContext, authority: NativeRuntimeMemoryBridge) throws {
        id = original.id; scope = original.scope; toolCount = original.toolCount; toolIDs = original.toolIDs
        hostTools = original.hostTools
        hostToolRevision = original.hostToolRevision
        hostToolAuthority = original.hostToolAuthority
        memoryContext = context
        memoryAuthority = authority
        var messages = original.messages
        let prior = messages.first?.field("role").stringValue == "system" ? messages.removeFirst().field("content").stringValue ?? "" : ""
        messages.insert(.object(["role": .string("system"), "content": .string(context.prompt + "\n\n" + prior)]), at: 0)
        try nativeCheck((try NativeJSONValue.array(messages).sortedJSONData()).count <= 14336)
        self.messages = messages
        digest = nativeSHA256(Data((original.digest + ":" + context.digest).utf8))
    }
    func withMemoryContext(_ context: NativeRuntimeMemoryContext, authority: NativeRuntimeMemoryBridge) throws -> PiModelRequest {
        try PiModelRequest(original: self, context: context, authority: authority)
    }
    func validateHostTools() async throws {
        try Task.checkCancellation()
        guard hostToolAuthority != nil || hostToolRevision != nil else { return }
        let current = try await NativeRuntimeToolSnapshot.capture(scope: scope, authority: hostToolAuthority)
        try nativeCheck(current == NativeRuntimeToolSnapshot(revision: hostToolRevision, schemas: hostTools), .unauthorized)
    }
    static func text(_ block: NativeJSONValue) throws {
        try block.requireKeys(["type", "text"])
        try nativeCheck(block.field("type").stringValue == "text" && block.field("text").stringValue != nil)
    }
    static func arguments(_ args: NativeJSONValue, name: String, scope: NativeModelScope, hostTools: [NativeToolSchema] = []) throws {
        try nativeCheck(scope.role != "document", .unauthorized)
        if let schema = hostTools.first(where: { $0.name == name }) {
            try NativeMCPJSONSchema(schema.parameters).validate(args)
            return
        }
        if scope.role == "foreground" {
            try nativeCheck(scope.mode == "assistant" && ["delegate", "create_document"].contains(name), .unauthorized)
            let key = name == "create_document" ? "title" : "objective"
            try args.requireKeys([key])
            guard let text = args.field(key).stringValue else { throw NativeBrokerError.invalid }
            try nativeCheck(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.unicodeScalars.count <= (name == "create_document" ? 200 : 8000))
            if name == "create_document" { try nativeCheck(!text.contains("\r") && !text.contains("\n")) }
        } else {
            try nativeCheck(["read_file", "write_file", "check_python"].contains(name), .unauthorized)
            try args.requireKeys(name == "write_file" ? ["path", "content"] : ["path"])
            try nativeCheck(args.field("path").stringValue == "sum.py", .unauthorized)
            if name == "write_file" { try nativeCheck(args.field("content").stringValue != nil && (args.field("content").stringValue?.utf8.count ?? 65537) <= 8192) }
        }
    }
}

protocol PiMockModelExecutor: Sendable {
    func validateOwner() async throws
    func retryDocument(_ subject: String) async throws
    func prepareRequest(_ request: PiModelRequest) async throws -> PiModelRequest
    func validateRequest(_ request: PiModelRequest) async throws
    func complete(_ request: PiModelRequest) async throws -> NativeJSONValue
}

extension PiMockModelExecutor {
    func validateOwner() async throws {}
    func retryDocument(_ subject: String) async throws {}
    func prepareRequest(_ request: PiModelRequest) async throws -> PiModelRequest { request }
    func validateRequest(_ request: PiModelRequest) async throws { try await request.validateHostTools() }
}

struct PiFixtureModel: PiMockModelExecutor {
    func complete(_ request: PiModelRequest) async throws -> NativeJSONValue {
        try await Task.sleep(for: .milliseconds(request.scope.role == "foreground" ? 30 : 600))
        var content: [NativeJSONValue] = [], name: String?, args: NativeJSONValue = .object([:])
        if request.scope.role == "document" {
            let prompt = request.messages.first?.field("content").stringValue ?? ""
            let text: NativeJSONValue = prompt.contains("Plan at most")
                ? .object(["sections": .array(["Purpose", "Preparation", "Discussion", "Next steps"].map {
                    .object(["heading": .string($0), "instructions": .string("Use the supplied notes.")])
                })])
                : .object(["text": .string("Keep literal [1] and [2, 3].\n\n```text\nvalues[1] = retained\n```\n\n## Sources\n\nSupplied workshop notes.\n\n[Unsafe link](file:///private/example) and [safe link](https://reference.example/notes).\n\n![Omitted image](https://image.example/notes.png)")])
            content = [.object(["type": .string("text"), "text": .string(String(decoding: try text.sortedJSONData(), as: UTF8.self))])]
        } else if request.messages.last?.field("isError") == .bool(true) {
            content = [.object(["type": .string("text"), "text": .string("App-owned mock stopped after a tool failure.")])]
        } else if request.scope.role == "foreground", request.scope.mode == "assistant", request.messages.last?.field("role").stringValue == "user", let text = request.messages.last?.field("content").stringValue, text.hasPrefix("Write a workshop plan") {
            name = "create_document"; args = .object(["title": .string("Workshop plan")])
        } else if request.scope.role == "worker", request.toolCount < 3 {
            name = ["read_file", "write_file", "check_python"][request.toolCount]
            args = .object(name == "write_file" ? ["path": .string("sum.py"), "content": .string("def add(a, b):\n    return a + b\n")] : ["path": .string("sum.py")])
        } else if request.scope.role == "foreground", request.scope.mode == "assistant", request.messages.last?.field("role").stringValue == "user", let text = request.messages.last?.field("content").stringValue, text.hasPrefix("/task ") {
            name = "delegate"; args = .object(["objective": .string(String(text.dropFirst(6)))])
        }
        if let name { content = [.object(["type": .string("toolCall"), "id": .string(UUID().uuidString.lowercased()), "name": .string(name), "arguments": args])] }
        if content.isEmpty { content = [.object(["type": .string("text"), "text": .string(request.scope.role == "worker" ? "App-owned mock updated sum.py." : "App-owned mock reply.")])] }
        return .object(["content": .array(content), "usage": .object(["input": .number(20), "output": .number(4), "cost_usd": .number(0.000028)])])
    }
}
