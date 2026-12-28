import Foundation

extension NativeHostSelftest {
    static func imageToolRounds(_ worker: NativeHostWorker) async throws {
        for number in ["9007199254740992", "21.299999999999997"] {
            let data = Data("{\"value\":\(number)}".utf8)
            try NativeMCPWireJSON.validate(data, using: .host)
            try require((try? NativeMCPWireJSON.validate(data)) == nil, "Connected services keep their number limits")
        }
        for text in [#"{"x":9007199254740993}"#, #"{"x":0.10000000000000001}"#, #"{"x":1e-400}"#, #"{"x":0,"x":1}"#] {
            try require((try? NativeMCPWireJSON.validate(Data(text.utf8), using: .host)) == nil, "Rounded values and repeated keys stay invalid")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let attachments = NativeAttachmentStore(directory: directory)
        let service = SelfTestComfyTransport()
        let images = NativeImageTools.definitions(base: { URL(string: "https://images.example") }, attachments: attachments,
                                                   transport: service.transport, pollInterval: .milliseconds(10))
        let line = "The record for shelf three is in drawer 12."
        let original = Message(role: .user, text: line)
        let source = NativeChatLookBack.Source(messages: [original], summarizedThrough: original.id)
        let lookup = NativeChatLookBack.definition { source }
        for offered in [[lookup], [lookup] + images] {
            let result = try await toolRound(worker, offered, lookup.name, #"{"search":"shelf"}"#, line)
            try require(result.result?.contains(line) == true, "The history record survives an unused image tool")
        }

        let repository = try LocalChatRepository(inMemory: true)
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: NativeTaskEngineCounter()) { _ in "unused" }
        let start = NativeTaskTools.definition(service: harness.service, origin: try NativeTaskFixture.origin(repository), profile: harness.profile,
                                               searchAvailable: { true }, didSave: { _ in })
        let task = try await toolRound(worker, images + [start], start.name,
                                       #"{"worker_type":"research","objective":"Compare telescope mirrors","asked_for_in":"reply"}"#,
                                       "I'll compare the mirrors.")
        let jobs = try repository.taskReferences(conversationID: nil)
        try require(NativeTaskTools.outcome(task) == .started && jobs.count == 1, "Research starts exactly once with images enabled")
        try require(service.requests.isEmpty, "Other tools never submit an image")

        var files: [String: Data] = [:]
        for (index, arguments) in [#"{"prompt":"Two yellow cups"}"#,
                                   #"{"prompt":"One red cup","seed":\#(NativeImageTools.maximumSeed)}"#].enumerated() {
            guard let data = LibraryTitleSelftest.png(width: 16 + index, height: 16) else {
                throw NativeTaskFixture.Failure.assertion("Could not create test image")
            }
            service.reset()
            service.echoPromptID = true
            service.respondHistory(status: 200, json: #"{"{{id}}":{"status":{"status_str":"success","completed":true},"outputs":{"save":{"images":[{"filename":"cups.png","subfolder":"","type":"output"}]}}}}"#)
            service.respond("GET", "view", status: 200, data: data)
            let offered = index == 0 ? images : images + [lookup]
            let activity = try await toolRound(worker, offered, NativeImageTools.toolName, arguments, "Here is the picture.")
            guard let name = NativeImageTools.attachment(from: activity)?.fileName else {
                throw NativeTaskFixture.Failure.assertion("The host lost the image attachment")
            }
            try require(service.requests.filter { $0.path == "prompt" }.count == 1, "An image request runs only once")
            files[name] = data
            if index == 1 {
                try require(activity.result?.contains(#""seed":\#(NativeImageTools.maximumSeed)"#) == true, "The largest seed survives unchanged")
            }
        }
        let reopened = NativeAttachmentStore(directory: directory)
        try require(files.count == 2 && files.allSatisfy { reopened.data(for: $0.key) == $0.value && reopened.image(for: $0.key) != nil },
                    "Each generated image is saved and can be reopened separately")

        let reading = SelfTest.chatLedgerFixture(id: "meter", name: "read_meter", action: nil, effect: .read, log: NativeChatLedgerLog()) {
            .object(["value": .number(21.299999999999997)])
        }
        let measure = try await toolRound(worker, [reading], reading.name, "{}", "About 21.3 degrees.")
        let value = try NativeJSONValue.readJSON(Data((measure.result ?? "").utf8))
        try require(value.objectValue?["value"] == .number(21.299999999999997), "A measurement keeps all significant digits after the receipt")
        print("  host tool numbers OK (history, research, images, maximum seed and measurement)")
    }

    private static func toolRound(_ worker: NativeHostWorker, _ offered: [NativeToolDefinition], _ name: String,
                                  _ arguments: String, _ answer: String) async throws -> NativeToolActivity {
        let repository = try LocalChatRepository(inMemory: true)
        let (store, turn) = try SelfTest.chatLedgerTurn(repository)
        defer { store.conversationTurnLoop?.cancel() }
        let ledger = NativeEffectLedgerStore(database: repository.database)
        let hook = SelfTest.chatLedgerHook(ledger, turn: turn, rules: SelfTest.chatLedgerRules([.fileEdits: .ask]),
                                           grants: NativeFolderGrantSource(), log: NativeChatLedgerLog()) { _ in
            NativeCardAnswer(kind: .allowOnce, byPerson: true)
        }
        let input = "Look after the garden"
        let host = NativeHostChat(run: NativeHostRun(worker), conversation: turn.conversationID, turn: turn.id.uuidString,
                                  attempt: turn.attempt?.uuidString ?? "", input: input, ledger: ledger)
        let call = NativeChatToolCall(id: "request", name: name, arguments: arguments)
        let transport = ScriptedNativeToolTransport(rounds: [
            [.init(content: "", toolCalls: [call], finishReason: "tool_calls")],
            [.init(content: answer, toolCalls: [], finishReason: "stop")],
        ])
        let loop = NativeToolLoop(transport: transport, registry: .init(definitions: offered),
                                  request: .typed(NativeTypedWords(typed: input), messageID: UUID(), conversationID: turn.conversationID),
                                  effects: hook).comparing(host)
        var final: NativeToolTurnSnapshot?
        for try await snapshot in loop.stream(messages: [.init(role: "user", content: input)], model: "local-model",
                                              enabledToolIDs: Set(offered.map(\.id))) {
            final = snapshot
        }
        try require(Set(transport.schemas.first?.map(\.name) ?? []) == Set(offered.map(\.name)), "All tools reach the model")
        guard let final, final.activities.count == 1, let activity = final.activities.first,
              activity.name == name, activity.state == .succeeded,
              final.content == answer || (name == NativeTaskTools.toolName && final.content == NativeResearchHandoff.acknowledgement) else {
            throw NativeTaskFixture.Failure.assertion("The host must return one successful \(name) activity and an answer")
        }
        return activity
    }
}
