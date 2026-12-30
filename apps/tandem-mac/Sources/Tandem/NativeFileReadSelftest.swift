import Foundation

@MainActor
enum NativeFileReadSelftest {
    static let require = NativeTaskFixture.require

    static func run(_ worker: NativeHostWorker) async throws {
        let code = "def average(values):\n    return sum(values) // len(values)"
        let question = "Inspect sample.py in the attached folder. What is wrong with its average function? Do not change any files. Give an example that shows the bug."
        let answer = "The valid Python operator `//` floors the average. For [1, 2] this gives 1 instead of 1.5. Empty input raises ZeroDivisionError."
        try await check(worker, name: "sample.py", content: code, prompt: question, answer: answer, literal: "sum(values) // len(values)")
        let path = #"C:\work\src\folder"#
        let mixed = path + "\n" + #"{"quoted":"say \"hi\"","pattern":"\\/","link":"https://example.org/a/b","lines":"\n"}"#
        try await check(worker, name: "paths.txt", content: mixed, prompt: "What is the first line of paths.txt in the attached folder? Copy it exactly.", answer: "`\(path)`", literal: "https://example.org/a/b")
        try shortenedRead()
        print("  File reads OK (direct and Theseus, model request, literal escapes, saved and displayed text)")
    }

    private static func shortenedRead() throws {
        let line = #"quota // groups, \/ and C:\data\daily"#
        let value = NativeJSONValue.object(["content": .string(String(repeating: line + "\n", count: 2_000))])
        let call = NativeChatToolCall(id: "long", name: NativeFolderTools.readName, arguments: #"{"path":"budget.txt"}"#)
        let original = try NativeToolLoop.serializedResult(value)
        let history = [NativeChatMessage(role: "assistant", content: "", toolCalls: [call]),
                       NativeChatMessage(role: "tool", content: original, toolCallID: call.id)]
        let budget = NativeChatBudget.measure(history, schemas: [], window: .reported(8_000), outputTokens: nil)
        let sent = NativeToolResultBudget.fitted(history, budget: budget)[1].content
        let fields = try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any]
        try require(sent.utf8.count <= NativeToolResultBudget.defaultBytes && fields?["truncated"] as? Bool == true
                    && sent.contains("quota // groups") && (fields?["content"] as? String)?.hasPrefix(line) == true,
                    "A shortened file keeps literal slashes, exact backslashes and the truncation notice")
    }

    private static func check(_ worker: NativeHostWorker, name: String, content: String, prompt: String, answer: String, literal: String) async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let shared = folder.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = shared.appendingPathComponent(name)
        let original = Data((content + "\n").utf8)
        try original.write(to: file)
        let grant = try FolderGrant.make(url: shared)
        let registry = NativeToolRegistry(definitions: NativeFolderTools.definitions(grants: { [grant] }, ledger: NativeFileChangeLedger()))
        let rounds = [
            NativeWebToolsSelftest.call("inspect", NativeFolderTools.readName, #"{"path":"\#(name)"}"#),
            NativeWebToolsSelftest.reply(answer)
        ]
        let (direct, transport) = try await NativeWebToolsSelftest.loop(registry, rounds: rounds, enabled: [NativeFolderTools.toolID], prompt: prompt)
        let script = ScriptedNativeToolTransport(rounds: rounds)
        let database = folder.appendingPathComponent("chat.sqlite")
        let repository = try LocalChatRepository(url: database)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: script, repository: repository,
                              nativeEnabledToolIDs: [NativeFolderTools.toolID], artifactPersistenceEnabled: false)
        store.hostWorker = worker
        defer { store.conversationTurnLoop?.cancel() }
        await store.connect()
        store.newConversation()
        store.grantFolder(shared)
        guard let id = store.selectedID, store.sendText(prompt, fromComposer: true) else {
            throw NativeTaskFixture.Failure.assertion("The inspection starts in a fresh chat")
        }
        try await NativeSessionFixture.eventually("The file inspection finishes") {
            !store.turnsUnsettled && store.selected?.messages.last?.role == .assistant && store.selected?.messages.last?.state == .complete
        }
        let reopened = try LocalChatRepository(url: database)
        guard let saved = try reopened.messages(conversationID: id).last, let shown = store.selected?.messages.last else {
            throw NativeTaskFixture.Failure.assertion("The answer remains available after reopening")
        }
        try require(saved.id == shown.id && saved.text == answer && AssistantBody.shownText(shown) == answer && AssistantBody.shownText(saved) == answer,
                    "Saved and visible explanations preserve the code in \(name)")
        try require(try Data(contentsOf: file) == original && saved.toolActivities.count == 1 && saved.toolActivities.first?.state == .succeeded,
                    "One successful read leaves the source untouched")
        for (route, recorded, result) in [("direct", transport, direct?.activities.first?.result), ("Theseus", script, saved.toolActivities.first?.result)] {
            guard let history = recorded.histories.last, let result,
                  let body = try NativeChatClient(config: NativeSessionFixture.config).request(messages: history, model: "local-model").httpBody,
                  let payload = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let messages = payload["messages"] as? [[String: Any]],
                  let sent = messages.last(where: { $0["role"] as? String == "tool" })?["content"] as? String,
                  let fields = try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any] else {
                throw NativeTaskFixture.Failure.assertion("Missing \(route) file result in the request")
            }
            try require(sent == result && fields["content"] as? String == content, "\(route) keeps the exact decoded lines and the saved result")
            try require(sent.contains(literal), "\(route) shows the model the literal slashes in \(name)")
        }
    }
}
