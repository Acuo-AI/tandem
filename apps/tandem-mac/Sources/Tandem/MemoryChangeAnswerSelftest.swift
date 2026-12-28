import Foundation

final class MemoryChangeWire: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var said = ""

    nonisolated(unsafe) private static var deadlines: [TimeInterval] = []

    static func takeDeadlines() -> [TimeInterval] {
        lock.withLock {
            defer { deadlines.removeAll() }
            return deadlines
        }
    }

    static var reply: String {
        get { lock.withLock { said } }
        set { lock.withLock { said = newValue } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.deadlines.append(request.timeoutInterval) }
        let body: [String: Any] = ["choices": [["message": ["role": "assistant", "content": Self.reply]]]]
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
enum MemoryChangeAnswerSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Memory change answer: " + message) }
    }

    static let row = """
    {"proposals":[{"kind":"create","title":"My dog","summary":"Has a dog named Biscuit","details":["My dog is named Biscuit"],"group":"People","category":"relationship","bank":"personal","durability":"durable","expiry":null,"target_ids":[]}],"domain_entries":[]}
    """

    static func run() async throws {
        try parser()
        try await firstRequest()
        try await cancellation()
        try await canceledBatch()
        try await service()
        try await store()
    }

    static func parser() throws {
        func parsed(_ raw: String) -> [NativeMemoryProposal] {
            NativeMemoryProposalParser.parse(raw, sourceConversationID: nil, sourceMessageID: nil, existing: [])
        }
        try require(parsed(row).count == 1 && NativeMemoryProposalParser.readable(row), "a bare answer is read as before")
        try require(parsed("```json\n" + row + "\n```").count == 1, "an answer in a code fence is read")
        try require(parsed("<think>The user wants a dog fact saved.</think>\n" + row).count == 1, "an answer after a thinking preamble is read")
        try require(parsed("Here is the suggestion:\n" + row + "\nLet me know.").count == 1, "an answer with a sentence around it is read")
        try require(parsed("<think>Maybe {\"proposals\":[]} would do, but no.</think>\n" + row).count == 1,
                    "braces inside a thinking preamble don't mislead the reader")
        let bracedInside = row.replacingOccurrences(of: "My dog is named Biscuit", with: "Writes ``` fences in notes {like this}")
        let bracedDetails = (NativeMemoryProposalParser.object(bracedInside)?["proposals"] as? [[String: Any]])?.first?["details"] as? [String]
        try require(bracedDetails == ["Writes ``` fences in notes {like this}"], "braces and a fence inside a value don't end the object early")
        let fenceInside = row.replacingOccurrences(of: "My dog is named Biscuit", with: "Writes ``` fences in notes")
        try require(parsed(fenceInside).first?.details == ["Writes ``` fences in notes"], "a fence inside a value stays part of the suggestion")
        let nothing = #"{"proposals":[],"domain_entries":[]}"#
        try require(parsed(nothing).isEmpty && NativeMemoryProposalParser.readable(nothing), "an answer that suggests nothing is readable and empty")
        let broken = #"{"proposals":[{"kind":"create","title":"My dog"}]}"#
        try require(parsed(broken).isEmpty && NativeMemoryProposalParser.readable(broken), "an answer whose only row is unusable is readable and leaves nothing")
        try require(!NativeMemoryProposalParser.readable("Sorry, I can't help with that.") && !NativeMemoryProposalParser.readable(#"{"answer":"ok"}"#),
                    "an answer with no proposals list at all is not readable")
    }

    static func wired() -> NativeMemoryService {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MemoryChangeWire.self]
        return NativeMemoryService(configuration: NativeMemoryServiceConfiguration(
            baseURL: URL(string: "https://memory.example/v1")!, apiKey: nil,
            embeddingsModel: "", extractionModel: "suggest-model", rerankModel: ""), session: OutboundGuard.session(configuration: configuration))
    }

    static func firstRequest() async throws {
        let repository = try LocalChatRepository(inMemory: true)
        var model = wired()
        model.admission = .local(NativeInferenceArbiter(cooldown: 0))
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              nativeMemorySettings: MemoryStatesFixture.settings(), nativeMemoryService: model)
        MemoryChangeWire.reply = row
        _ = MemoryChangeWire.takeDeadlines()
        let request = "Remember that my dog is named Biscuit"
        store.requestMemoryChange(request)
        try await settled(store, "The first requested suggestion finishes")
        let deadlines = MemoryChangeWire.takeDeadlines()
        try require(deadlines == [NativeChatTransportLimits.configured.firstLine], "one foreground request uses the first response budget: \(deadlines)")
        guard let first = store.memoryProposals.first else { throw MemoryStatesFixture.Failure(description: "Missing first suggestion") }
        try require(try repository.approvedMemories().isEmpty && store.memoryProposals.count == 1, "one card awaits explicit approval")
        store.dismissMemoryProposal(first)
        try require(try repository.pendingProposals().isEmpty && repository.approvedMemories().isEmpty, "dismissing saves nothing")
        store.requestMemoryChange(request)
        try await settled(store, "Resubmitting offers a new card")
        guard let second = store.memoryProposals.first else { throw MemoryStatesFixture.Failure(description: "Missing second suggestion") }
        try require(store.acceptMemoryProposal(second), "a submitted suggestion can be approved")
        try require(try repository.approvedMemories().count == 1 && repository.pendingProposals().isEmpty, "only the approved fact is stored")
        _ = MemoryChangeWire.takeDeadlines()
        _ = try await model.proposals(user: request, assistant: "Okay", sourceConversationID: nil, sourceMessageID: nil, existing: { [] })
        try require(MemoryChangeWire.takeDeadlines() == [25], "automatic extraction keeps its 25-second limit")
    }

    static func waitForRequest(_ gate: NativeSessionGate) async throws {
        for _ in 0..<500 {
            if await gate.waiting > 0 { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw MemoryStatesFixture.Failure(description: "The manual request never reached the model")
    }

    static func canceledBatch() async throws {
        var fact = NativeMemoryRecord.shotLibrary[0]
        fact.embedding = [1, 0]
        let repository = try LocalChatRepository(inMemory: true)
        try repository.saveMemory(fact, decision: .accepted, note: "Approved")
        var update = MemoryStatesFixture.pending()
        update.kind = .update
        update.targetIDs = [fact.id]
        let gate = NativeSessionGate()
        let service = MemoryStatesService(address: .answering, suggestions: true, embeddingGate: gate,
                                          requested: [update, MemoryStatesFixture.pending()])
        let store = try MemoryStatesFixture.store(service, repository: repository)
        store.requestMemoryChange("Update my preference and remember my morning tea")
        guard let pending = store.memoryChangeTask else { throw MemoryStatesFixture.Failure(description: "Missing batch") }
        try await waitForRequest(gate)
        store.cancelMemoryChange()
        await gate.release()
        await pending.value
        store.reloadNativeMemory()
        try require(try repository.pendingProposals().isEmpty && store.memoryProposals.isEmpty, "canceling the later check discards every row")
    }

    static func cancellation() async throws {
        enum Action: CaseIterable { case stop, replace, disable, changeService }
        for action in Action.allCases {
            let gate = NativeSessionGate()
            let service = MemoryStatesService(address: .answering, suggestions: true, suggestionGate: gate)
            service.offers = true
            let repository = try LocalChatRepository(inMemory: true)
            let store = try MemoryStatesFixture.store(service, repository: repository)
            store.requestMemoryChange("Remember my evening tea")
            guard let pending = store.memoryChangeTask else { throw MemoryStatesFixture.Failure(description: "Missing active request") }
            try await waitForRequest(gate)
            switch action {
            case .stop:
                store.cancelMemoryChange()
            case .replace:
                store.requestMemoryChange("Remember my evening tea instead")
            case .disable:
                var disabled = MemoryStatesFixture.settings()
                disabled.enabled = false
                store.updateNativeMemory(settings: disabled, service: service)
                store.updateNativeMemory(settings: MemoryStatesFixture.settings(), service: service)
            case .changeService:
                store.updateNativeMemory(settings: MemoryStatesFixture.settings(), service: wired())
            }
            await gate.release()
            await pending.value
            await store.memoryChangeTask?.value
            try require(pending.isCancelled, "the old suggestion is canceled on \(action)")
            try require(try repository.pendingProposals().count == (action == .replace ? 1 : 0), "no late proposal on \(action)")
            try require(try repository.approvedMemories().isEmpty && store.memoryServiceState != .indexing, "review remains explicit on \(action)")
        }
    }

    static func service() async throws {
        let service = wired()
        MemoryChangeWire.reply = "```json\n" + row + "\n```"
        let fenced = try await service.proposal(request: "remember that my dog is named Biscuit", existing: { [] }, now: Date())
        try require(fenced.count == 1 && fenced[0].title == "My dog", "a fenced answer to the change request becomes a suggestion")
        MemoryChangeWire.reply = #"{"proposals":[]}"#
        let empty = try await service.proposal(request: "remember that my dog is named Biscuit", existing: { [] }, now: Date())
        try require(empty.isEmpty, "an answer that suggests nothing returns nothing, without an error")
        MemoryChangeWire.reply = "I would save that your dog is called Biscuit."
        var failure: NativeMemoryServiceError?
        do { _ = try await service.proposal(request: "remember that my dog is named Biscuit", existing: { [] }, now: Date()) }
        catch let error as NativeMemoryServiceError { failure = error }
        try require(failure == .malformed, "an answer with nothing readable in it fails as unreadable instead of returning nothing")
    }

    static func settled(_ store: ChatStore, _ label: String) async throws {
        try await NativeSessionFixture.eventually(label) { store.memoryServiceState != .indexing }
    }

    static func store() async throws {
        let offering = MemoryStatesService(address: .answering, suggestions: true)
        offering.offers = true
        let carded = try MemoryStatesFixture.store(offering)
        carded.requestMemoryChange("remember that I drink tea in the evening")
        try await settled(carded, "The suggestion is saved")
        try require(carded.memoryProposals.count == 1 && carded.memoryServiceState != .notice(MemoryScreenCopy.noChangeSuggested),
                    "a suggestion ends with a card to review")

        let quiet = MemoryStatesService(address: .answering, suggestions: true)
        let empty = try MemoryStatesFixture.store(quiet)
        empty.requestMemoryChange("remember that I drink tea in the evening")
        try await settled(empty, "The empty answer settles")
        try require(empty.memoryProposals.isEmpty && empty.memoryServiceState == .notice(MemoryScreenCopy.noChangeSuggested),
                    "an answer that suggests nothing ends with one plain line, never a silent Ready")

        let failing = MemoryStatesService(address: .answering, suggestions: true)
        let stillFailing = try MemoryStatesFixture.store(failing)
        stillFailing.memoryAddressFailed(.unreachable("memory.example refused the connection"), .embed)
        stillFailing.reloadNativeMemory()
        let before = stillFailing.memoryServiceState
        stillFailing.requestMemoryChange("remember that I drink tea in the evening")
        try await settled(stillFailing, "The empty answer settles beside a failure")
        try require(!ChatStore.settledQuietly(before) && stillFailing.memoryServiceState == before,
                    "an empty answer doesn't hide a real failure that's still showing: \(before) then \(stillFailing.memoryServiceState)")
        try require(ChatStore.settledQuietly(.ready) && ChatStore.settledQuietly(.pendingReview(2)) && !ChatStore.settledQuietly(.failed("x"))
                    && !ChatStore.settledQuietly(.unreachable(0)) && !ChatStore.settledQuietly(.retrievalUnavailable("x")),
                    "the plain line only replaces an ordinary settled state")

        let unreadable = try ChatStore(nativeConfig: nil, nativeTransport: nil, repository: LocalChatRepository(inMemory: true),
                                       nativeMemorySettings: MemoryStatesFixture.settings(), nativeMemoryService: wired())
        MemoryChangeWire.reply = "I would save that your dog is called Biscuit."
        unreadable.requestMemoryChange("remember that my dog is named Biscuit")
        try await settled(unreadable, "The unreadable answer settles")
        try require(unreadable.memoryProposals.isEmpty && unreadable.memoryServiceState == .retrievalUnavailable(MemoryScreenCopy.unreadableReply),
                    "an answer Tandem can't read ends with the plain line that says so: \(unreadable.memoryServiceState)")

        MemoryChangeWire.reply = "<think>Save the dog's name.</think>" + row
        unreadable.requestMemoryChange("remember that my dog is named Biscuit")
        try await settled(unreadable, "The thinking answer settles")
        try require(unreadable.memoryProposals.count == 1, "an answer after a thinking preamble ends with a card to review")
    }
}
