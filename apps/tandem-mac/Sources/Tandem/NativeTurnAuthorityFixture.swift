import Foundation
import GRDB

@MainActor
enum NativeTurnAuthorityFixture {
    nonisolated static let researchTitle = "Start background research"
    nonisolated static let first = "Please start background research using public NASA sources about lunar water ice. Return three findings with links."
    nonisolated static let second = "What is 7 plus 5? Answer with just the number. Do not use any tools."

    static func run() async throws {
        let require = NativeTaskFixture.require
        try require(NativeTurnToolAuthority().allowedWorkerTypes == ["research", "document"]
                    && NativeTurnToolAuthority(mentions: [NativeWebTools.researchToolID], companion: true).allowedWorkerTypes
                        == ["research", "document", NativeTaskTools.generalWorkerType],
                    "Which kinds of work are offered depends on the conversation, never on the wording of the message")
        try await concurrent()
        try await dispatchDenial()
        try await lookBackDispatch()
        try durableEnrollment()
        print("CURRENT TURN AUTHORITY OK (concurrent context, denied stale request, one enrollment, identifier-free receipt)")
    }

    static func concurrent() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let gate = NativeSessionGate()
        let transport = NativeTurnAuthorityTransport(gate: gate)
        let requests = NativeTaskFixtureRequests()
        let client = NativeTaskClient { method, url, body, _ in
            guard method == "POST", url.lastPathComponent == "tasks", let body else { throw NativeTaskHTTPError.invalidResponse }
            await requests.append(body)
            let request = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            return (try JSONSerialization.data(withJSONObject: ["id": UUID().uuidString, "worker_type": "research",
                "payload": request["payload"]!, "state": "running", "checkpoint": [:], "cancel_requested": false,
                "generation": 1, "updated_at": 1.0]), 201)
        }
        let store = ChatStore(tandemAPI: TandemAPIClient(base: URL(string: "https://engine.test")!),
            nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
            nativeEnabledToolIDs: [NativeWebTools.researchToolID], nativeToolRegistry: NativeToolRegistry(definitions: []),
            nativeTaskClient: client, nativeSearchAvailable: { true }, artifactPersistenceEnabled: false)
        store.newConversation()
        try require(try NativeSessionFixture.acceptLegacyContinuous(first, store: store), "First request accepted")
        let firstReply = store.selected!.messages.last!.id
        try await NativeSessionFixture.eventually("First handoff must be saved while acknowledgment is still running") {
            (try? repository.taskReferences(conversationID: nil).count) == 1 && transport.firstWaiting
        }
        try require(try NativeSessionFixture.acceptLegacyContinuous(second, store: store), "Second request accepted concurrently")
        let secondReply = store.selected!.messages.last!.id
        try await NativeSessionFixture.eventually("Arithmetic answer must complete while first acknowledgment waits") {
            store.selected?.messages.first(where: { $0.id == secondReply })?.state == .complete
        }
        let secondMessage = store.selected!.messages.first { $0.id == secondReply }!
        try require(secondMessage.text == "12" && secondMessage.toolActivities.first?.state == .failed,
                    "Unauthorized task request cannot replace the arithmetic answer")
        try require(store.selected!.messages.first { $0.id == firstReply }?.state == .streaming,
                    "The earlier request remains independent")
        let bodies = await requests.bodies
        let references = try repository.taskReferences(conversationID: nil)
        try require(bodies.count == 1 && references.count == 1, "A later no-tools turn must never reenroll previous research")
        let secondHistories = transport.records.filter { $0.messages.last(where: { $0.role == "user" })?.content == second }
        let refusal = NativeRefusalList.ruledOutSentence
        try require(!secondHistories.isEmpty && secondHistories.contains { record in record.messages.contains { $0.role == "tool" && $0.content.contains(refusal) } }
                    && transport.restrictionMessages.contains { $0.contains("Do not use any tools.") },
                    "A message that says not to use tools is understood, and the proposed call is answered with the fixed sentence instead of running")
        try require(secondHistories[0].messages.filter { $0.role == "user" }.count == 1
            && secondHistories[0].messages.contains { $0.role == "assistant" && $0.content.contains("Read-only context") && $0.content.contains("NASA") },
                    "Pending research remains visible as quoted context, never another user instruction")
        let toolResults = transport.records.flatMap(\.messages).filter { $0.role == "tool" }.map(\.content)
        try require(toolResults.allSatisfy { !$0.contains("task_reference") && !$0.contains(references[0].id.uuidString) },
                    "Internal identifiers never enter model-facing task receipts")
        try require(try NativeSessionFixture.acceptLegacyContinuous("What did I ask you to research?", store: store), "Context question accepted")
        try await NativeSessionFixture.eventually("Pending context supports recall without reenrollment") {
            store.selected?.messages.last?.text == "You asked for NASA sources about lunar water ice."
        }
        try require(try repository.taskReferences(conversationID: nil).count == 1, "Recall does not authorize new work")
        try require(try NativeSessionFixture.acceptLegacyContinuous("Separately, please research Mars ice using public sources.", store: store), "Independent research request accepted")
        try await NativeSessionFixture.eventually("A newly authorized independent research request remains possible") {
            (try? repository.taskReferences(conversationID: nil).count) == 2
        }
        await gate.release()
        try await NativeSessionFixture.eventually("All fixture turns drain") { store.turnExecutions.isEmpty }
        store.conversationTurnLoop?.cancel()
    }

    static func dispatchDenial() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(tandemAPI: TandemAPIClient(base: URL(string: "https://engine.test")!),
            nativeConfig: NativeSessionFixture.config, nativeTransport: NativeSessionFixtureTransport(), repository: repository,
            nativeEnabledToolIDs: [], nativeToolRegistry: NativeToolRegistry(definitions: []),
            nativeSearchAvailable: { true }, artifactPersistenceEnabled: false)
        store.newConversation()
        store.suspendsTurnScheduling = true
        store.sendText(second)
        let accepted = try repository.conversationTurns()[0]
        try await repository.database.write { db in
            try db.execute(sql: "UPDATE native_conversation_turns SET record_json=json_set(record_json, '$.enabledToolIDs', json(?)) WHERE id=?",
                           arguments: ["[\"deep-research\"]", accepted.id.uuidString])
        }
        let turn = try repository.claimTurn(accepted.id, attempt: UUID())!
        store.turnExecutions[turn.id] = NativeTurnExecution(turn)
        let activity = NativeToolActivity(id: "stale-request", toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName,
            title: researchTitle, round: 1, request: "{}", result: nil, state: .pending, confirmationRequired: false)
        let current = await store.turnCurrency(turn)
        let dispatched = await store.prepareTurnDispatch(activity, turn: turn)
        try NativeTaskFixture.require(current == .current && !dispatched,
                                      "Current consent overrides legacy captured permissions before the dispatch marker")
        let saved = try repository.messages(conversationID: store.selectedID!)
        try NativeTaskFixture.require(saved.last?.toolActivities.isEmpty == true && repository.taskReferences(conversationID: nil).isEmpty,
                                      "Denied tools cannot persist effect markers or enroll tasks")
        store.turnExecutions = [:]
        store.conversationTurnLoop?.cancel()
    }

    static func lookBackDispatch() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = ChatStore(tandemAPI: TandemAPIClient(base: URL(string: "https://look-back.test")!),
            nativeConfig: NativeSessionFixture.config, nativeTransport: NativeSessionFixtureTransport(), repository: repository,
            nativeEnabledToolIDs: [],
            nativeCapabilityOverrides: [NativeSessionFixture.config.model: ModelCapabilityProfile(
                acceptsImages: false, supportsTools: true, supportsStreaming: true, maxImagesPerRequest: 0)],
            nativeToolRegistry: NativeToolRegistry(definitions: []),
            nativeSearchAvailable: { true }, artifactPersistenceEnabled: false)
        store.newConversation()
        store.suspendsTurnScheduling = true
        store.sendText(second)
        let accepted = try repository.conversationTurns()[0]
        let turn = try repository.claimTurn(accepted.id, attempt: UUID())!
        store.turnExecutions[turn.id] = NativeTurnExecution(turn)
        func activity(_ id: String) -> NativeToolActivity {
            NativeToolActivity(id: id, toolID: NativeChatLookBack.toolID, name: NativeChatLookBack.toolName,
                title: NativeChatLookBack.title, round: 1, request: "{\"search\":\"mint\"}", result: nil, state: .pending,
                confirmationRequired: false)
        }
        store.lookBackOpen.set([turn.conversationID])
        let offered = await store.prepareTurnDispatch(activity("look-back-open"), turn: turn)
        try NativeTaskFixture.require(offered && store.turnExecutions[turn.id]?.toolTurnedOff == false,
                                      "Looking back runs whenever it was offered for this chat")
        store.lookBackOpen.set([])
        let closed = await store.prepareTurnDispatch(activity("look-back-closed"), turn: turn)
        try NativeTaskFixture.require(!closed && store.turnExecutions[turn.id]?.toolTurnedOff == false,
                                      "Looking back doesn't run in a chat with nothing to look back at, and that's not a settings problem")
        let search = NativeToolActivity(id: "search-off", toolID: NativeWebTools.searchToolID, name: NativeWebTools.searchToolName,
            title: "Search the web", round: 1, request: "{\"query\":\"mint\"}", result: nil, state: .pending, confirmationRequired: false)
        let turnedOff = await store.prepareTurnDispatch(search, turn: turn)
        try NativeTaskFixture.require(!turnedOff && store.turnExecutions[turn.id]?.toolTurnedOff == true,
                                      "A step whose tool is off for this chat is the one case that points to settings")
        try NativeTaskFixture.require(NativeToolLoop.resultFailed(CompanionTalkTools.refusal("Nothing was changed."), toolName: CompanionHoldTools.setAsideName)
                                      && NativeToolLoop.resultFailed(CompanionTalkTools.refusal("Nothing was changed."), toolName: CompanionTalkTools.stopName)
                                      && !NativeToolLoop.resultFailed(.object(["result": .string("Put aside."), "changed": .bool(true)]),
                                                                      toolName: CompanionHoldTools.setAsideName),
                                      "A change to work that changed nothing is recorded as not done")
        try NativeTaskFixture.require(CompanionTalkTools.already(CompanionTalkTools.settled(CompanionHoldCopy.alreadyAside))
                                      && !CompanionTalkTools.already(CompanionTalkTools.refusal(CompanionTalkCopy.notCurrent))
                                      && CompanionTalkTools.hasEnded(.finished) && CompanionTalkTools.hasEnded(.stopping)
                                      && !CompanionTalkTools.hasEnded(.going) && !CompanionTalkTools.hasEnded(nil)
                                      && CompanionTalkTools.already(CompanionTalkTools.notStoppable(.stopped))
                                      && !CompanionTalkTools.already(CompanionTalkTools.notStoppable(nil)),
                                      "Work already in the state asked for is told apart from a change that was refused")
        try NativeTaskFixture.require(NativeTurnSafety.canReplay(NativeToolActivity(id: "lb", toolID: NativeChatLookBack.toolID,
                                          name: NativeChatLookBack.toolName, title: NativeChatLookBack.title, round: 1, request: "{}",
                                          result: nil, state: .pending, confirmationRequired: false)),
                                      "Looking back changes nothing, so a reply that looked back can still be retried")
        try NativeTaskFixture.require(ReplyStatus.stoppedBeforeStep(toolTurnedOff: true) == ReplyStatus.toolTurnedOff
                                      && ReplyStatus.stoppedBeforeStep(toolTurnedOff: false) == ReplyStatus.stepStopped
                                      && !ReplyStatus.stepStopped.contains("settings"),
                                      "Only a step turned off since the reply began sends the person to settings")
        store.turnExecutions = [:]
        store.conversationTurnLoop?.cancel()
    }

    static func durableEnrollment() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("chat.sqlite")
        let repository = try LocalChatRepository(url: database)
        let origin = try NativeTaskFixture.origin(repository)
        let engine = try NativeTaskEngineIdentity(URL(string: "https://engine.test")!)
        let original = try NativeResearchTaskRequest(objective: "Research lunar ice", deliverables: ["Three linked findings"])
        let first = try repository.prepareTaskReference(origin: origin, engine: engine, request: original, profile: nil)
        let reopened = try LocalChatRepository(url: database)
        let paraphrase = try NativeResearchTaskRequest(objective: "Investigate ice near the lunar south pole", deliverables: ["Three findings with sources"])
        let replay = try reopened.prepareTaskReference(origin: origin, engine: engine, request: paraphrase, profile: nil)
        try NativeTaskFixture.require(first == replay && first.body == replay.body && reopened.taskReferences(conversationID: nil).count == 1,
                                      "Model paraphrases after restart reuse the original immutable enrollment")
        do {
            _ = try reopened.prepareTaskReference(origin: origin,
                engine: NativeTaskEngineIdentity(URL(string: "https://other-engine.test")!), request: paraphrase, profile: nil)
            throw NativeTaskFixture.Failure.assertion("An enrollment cannot retarget another engine")
        } catch NativeTaskError.engineChanged {}
    }
}

final class NativeTurnAuthorityTransport: NativeChatTransport, @unchecked Sendable {
    struct Record: Sendable { let messages: [NativeChatMessage]; let tools: [NativeToolSchema] }
    private let lock = NSLock()
    private var captured: [Record] = []
    private var restrictions: [String] = []
    private var waiting = false
    let gate: NativeSessionGate
    init(gate: NativeSessionGate) { self.gate = gate }
    var firstWaiting: Bool { lock.withLock { waiting } }
    var records: [Record] { lock.withLock { captured } }
    var restrictionMessages: [String] { lock.withLock { restrictions } }
    func discoverModels() async throws -> [String] { ["local-model"] }
    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        if NativeOnItsOwn.asks(messages) { return NativeRequestAuthorizer.answered("{\"on_its_own\": false}") }
        if NativeRequestAuthorizer.asksClaim(messages) { return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.plainClaim(messages)) }
        if NativeRequestAuthorizer.asksRestrictions(messages) {
            let asked = messages.last?.content ?? ""
            lock.withLock { restrictions.append(asked) }
            let refused = asked.contains("Do not use any tools.")
            return NativeRequestAuthorizer.answered(refused ? NativeRequestAuthorizer.refusalsReply(["use any tools"]) : NativeRequestAuthorizer.noRestrictions)
        }
        if NativeRequestAuthorizer.asksRefusalCheck(messages) {
            return NativeRequestAuthorizer.answered(NativeRequestAuthorizer.refusalCheckReply(.ruledOut))
        }
        lock.withLock { captured.append(Record(messages: messages, tools: tools)) }
        let current = messages.last(where: { $0.role == "user" })?.content ?? ""
        return AsyncThrowingStream { continuation in
            let task = Task {
                if messages.first?.content == NativeResearchHandoff.scopePrompt, tools.isEmpty {
                    if NativeToolActivityText.fields(current)?["message"] == .string(NativeTurnAuthorityFixture.first) {
                        lock.withLock { waiting = true }
                        await gate.wait()
                    }
                    continuation.yield(.init(content: #"{"covered":true}"#, toolCalls: [], finishReason: "stop"))
                } else if current.contains("What did I ask") {
                    continuation.yield(.init(content: "You asked for NASA sources about lunar water ice.", toolCalls: [], finishReason: "stop"))
                } else if messages.last?.role == "user" {
                    let objective = current.contains("Mars") ? "Research Mars ice" : "Research lunar ice from NASA sources"
                    let arguments = try! NativeToolLoop.serializedResult(.object(["worker_type": .string("research"),
                        "objective": .string(objective), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument), "deliverables": .array([.string("Three findings with links")])]))
                    continuation.yield(.init(content: "", toolCalls: [.init(id: UUID().uuidString, name: NativeTaskTools.toolName,
                        arguments: arguments)], finishReason: "tool_calls"))
                } else {
                    continuation.yield(.init(content: current == NativeTurnAuthorityFixture.second ? "12" : "Research has started.",
                        toolCalls: [], finishReason: "stop"))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
