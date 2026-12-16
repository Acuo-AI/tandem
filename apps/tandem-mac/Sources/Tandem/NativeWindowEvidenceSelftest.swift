import Foundation

private actor NativeRecordedMetadata {
    private var responses: [String: [String]]
    private(set) var urls: [URL] = []

    init(_ responses: [String: [String]]) {
        self.responses = responses
    }

    func read(_ url: URL) -> Data? {
        urls.append(url)
        guard let value = responses[url.path]?.first else { return nil }
        if (responses[url.path]?.count ?? 0) > 1 { responses[url.path]?.removeFirst() }
        return Data(value.utf8)
    }
}

@MainActor
enum NativeWindowEvidenceSelftest {
    static func run() async throws {
        let require = NativeTaskFixture.require
        let testPolicy = NativeResourcePolicy(contextTokens: 4096, outputTokens: nil, reasoning: false)
        let source = try NativeResearchTaskRequest(objective: "Compare the six pages.", deliverables: [], workerType: "research")
        let payload = NativeResearchTaskPayload(request: source)
        var checkpoint = NativeResearchCheckpoint()
        checkpoint.sources = (1...6).map { NativeResearchSource(n: $0, title: "Page", url: "https://example.test/\($0)", content: String(repeating: "p", count: 2000)) }
        let identity = NativeWorkerIdentity()
        let pages = NativeResearchWorker.noteBatches(payload, checkpoint: checkpoint, policy: testPolicy, identity: identity)
        try require(pages.count > 1 && pages.allSatisfy { $0.utf8.count < NativeChatBudget.room(4096, nil) },
                    "Research splits plain pages before the request exceeds the actual input allowance")
        let first = URL(string: "https://first.test/v1")!
        let second = URL(string: "https://second.test/v1")!
        func config(_ base: URL = first, model: String = "sample", profile: String = "one",
                    options: NativeChatRequestOptions = .none, configured: Int? = nil) -> NativeChatConfig {
            NativeChatConfig(baseURL: base, apiKey: nil, model: model, chatTemplateKwargs: nil,
                             options: options, contextProfileID: profile, configuredWindow: configured)
        }
        func inspect(_ fixture: NativeRecordedMetadata, _ active: NativeChatConfig) async -> NativeWindowEvidence {
            await NativeWindowProbe(config: active, read: { await fixture.read($0) }).inspect()
        }
        let studio = NativeRecordedMetadata([
            "/v1/models": [#"{"data":[{"id":"sample","owned_by":"lmstudio","context_length":65536}]}"#],
            "/api/v1/models": [
                #"{"models":[{"key":"sample","max_context_length":131072,"loaded_instances":[]}]}"#,
                #"{"models":[{"key":"sample","loaded_instances":[{"id":"a","config":{"context_length":4096}}]}]}"#,
                #"{"models":[{"key":"sample","loaded_instances":[{"id":"b","config":{"context_length":8192}}]}]}"#
            ]
        ])
        let active = config()
        let unloaded = await inspect(studio, active)
        let loaded = await inspect(studio, active)
        let reloaded = await inspect(studio, active)
        try require(unloaded.needsLoadedSize && unloaded.tokens == nil && loaded.tokens == 4096 &&
                    reloaded.tokens == 8192 && reloaded.instance == "b", "Only a loaded instance reports a served window")
        let paths = await studio.urls
        try require(paths.allSatisfy { $0.host == first.host && ["/v1/models", "/api/v1/models", "/api/ps"].contains($0.path) },
                    "A lookup only reads metadata from the selected endpoint")
        let running = NativeRecordedMetadata([
            "/v1/models": [#"{"data":[{"id":"sample","owned_by":"library"}]}"#],
            "/api/ps": [#"{"models":[{"name":"other","context_length":1024},{"name":"sample:latest","context_length":16384}]}"#]
        ])
        let other = config(second)
        let served = await inspect(running, other)
        try require(served.tokens == 16384 && served.needsLoadedSize, "The running model supplies its own context size")
        let direct = NativeRecordedMetadata([
            "/v1/models": [#"{"data":[{"id":"sample","owned_by":"llamacpp","meta":{"n_ctx_train":65536}}]}"#],
            "/props": [#"{"default_generation_settings":{"n_ctx":3072}}"#]
        ])
        let measured = await inspect(direct, active)
        try require(measured.tokens == 3072, "The serving slot wins over the training maximum")
        let swapped = NativeRecordedMetadata([
            "/v1/models": [#"{"data":[{"id":"sample","owned_by":"llamacpp","status":"unloaded","meta":{"n_ctx_train":65536}}]}"#]
        ])
        let absent = await inspect(swapped, active)
        let reads = await swapped.urls
        try require(absent.tokens == nil && !reads.contains(where: { $0.path == "/props" || $0.query != nil }),
                    "An unloaded model never gets a load or per-model properties request")
        let conflicting = NativeRecordedMetadata([
            "/v1/models": [#"{"data":[{"id":"sample","context_length":8192,"max_model_len":4096}]}"#,
                           #"{"data":[{"id":"sample","max_model_len":4096}]}"#]
        ])
        let confirmed = await inspect(conflicting, active)
        try require(confirmed.tokens == 4096 && !confirmed.conflicting, "Conflicting sizes are checked again")
        var routed = NativeChatRequestOptions.none
        routed.topLevel = [.init(key: "provider", value: .object(["only": .array([.string("second")])]), source: .custom)]
        let providers = NativeRecordedMetadata([
            "/v1/models": [#"{"data":[{"id":"group/sample","context_length":131072,"top_provider":{"context_length":65536}}]}"#],
            "/v1/models/group/sample/endpoints": [
                #"{"data":{"id":"group/sample","endpoints":[{"provider_name":"first","context_length":4096},{"tag":"second","context_length":8192}]}}"#
            ]
        ])
        let target = await inspect(providers, config(model: "group/sample", options: routed))
        let undecided = await inspect(providers, config(model: "group/sample"))
        try require(target.tokens == 8192 && undecided.tokens == nil && undecided.conflicting, "The chosen provider determines the window")
        let context = NativeModelContext.shared
        await context.refresh(active) { loaded }
        await context.refresh(other) { served }
        try require(context.reading(active).effective?.tokens == 4096 && context.reading(other).effective?.tokens == 16384 &&
                    context.reading(config(profile: "two")).effective == nil && context.reading(config(model: "another")).effective == nil,
                    "Endpoints, profiles and models do not share readings")
        await context.refresh(active) { NativeWindowEvidence() }
        let failed = context.reading(active)
        try require(failed.effective == nil && failed.previous == 4096, "A failed lookup cannot reuse a stale loaded size")
        await context.refresh(active) { reloaded }
        try require(context.reading(active).effective?.tokens == 8192 && context.reading(active).previous == nil,
                    "The next request can recover a new reading")
        let delayed = config(profile: "overlap")
        let replacement = NativeChatConfig(baseURL: first, apiKey: nil, model: delayed.model, chatTemplateKwargs: nil,
                                            streaming: false, contextProfileID: "overlap")
        await context.refresh(delayed) { served }
        let started = CompanionTalkBox(false)
        let pending = Task { @MainActor in
            await context.refresh(delayed) {
                started.value = true
                try? await Task.sleep(for: .seconds(5))
                return served
            }
            return context.reading(delayed).effective?.tokens
        }
        while !started.value { await Task.yield() }
        await context.refresh(replacement) {
            try? await Task.sleep(for: .milliseconds(35))
            return loaded
        }
        let observed = await pending.value
        try require(observed == loaded.tokens, "A second lookup cannot send work using a stale size")
        let disk = EndpointEditorFixtureDisk()
        func settings() -> ConfigStore {
            ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { disk.contents },
                        nativeMCP: NativeMCPManager(servers: []), writeConfiguration: { disk.contents = $0 })
        }
        let fromEnvironment = settings()
        let variables = ["TANDEM_MODEL_BASE": first.absoluteString, "TANDEM_MODEL": active.model]
        fromEnvironment.setWindowSize(6144, for: active, environment: variables)
        try fromEnvironment.save()
        try require(settings().activeNativeProfile?.window(for: first, model: active.model) == 6144,
                    "A manual window for an environment connection survives reopening")
        let unknown = config(profile: "unlisted")
        await context.refresh(unknown) { absent }
        try require(context.reading(unknown).offered?.source == .assumed && context.reading(unknown).offered?.tokens == 128_000,
                    "An unknown window stays visibly estimated")
        let error = NativeChatClient.ClientError.http(400, "Maximum context length is 8,192 tokens. You requested 19200.")
        context.rejected(error, config: unknown)
        try require(context.reading(unknown).offered?.source == .inferred && context.reading(unknown).offered?.tokens == 8192,
                    "A rejection gives the actual limit, not the input size")
        let vague = NativeChatClient.ClientError.http(400, "Prompt is too long. You requested 19200 tokens.")
        try require(NativeWindowEvidence.rejection(vague) == nil, "A request length cannot be used as a context window")
        await context.refresh(unknown) { measured }
        try require(context.reading(unknown).offered?.source == .reported && context.reading(unknown).effective?.tokens == 3072,
                    "A new report supersedes an inferred bound")
        var profile = NativeEndpointProfile(id: "one", name: "Test", baseURL: first.absoluteString,
                                           discoveredModels: [active.model], selectedModel: active.model)
        profile.setWindow(6144, for: first, model: active.model)
        let decoded = try JSONDecoder().decode(NativeEndpointProfile.self, from: JSONEncoder().encode(profile))
        try require(decoded.window(for: first, model: active.model) == 6144 && decoded.window(for: second, model: active.model) == nil,
                    "A configured size survives restart and stays with the same endpoint and model")
        var limited = NativeChatRequestOptions.none
        limited.contextCeiling = 4096
        let saved = config(options: limited, configured: 6144)
        await context.refresh(saved) { reloaded }
        let reading = context.reading(saved)
        try require(reading.offered?.source == .configured && reading.offered?.tokens == 6144 &&
                    reading.effective?.tokens == 4096 && reading.effective?.reportedTokens == 8192, "A ceiling only reduces the working budget")
        var settings = NativeChatSettings.fresh
        settings.profiles = [decoded]
        settings.activeProfileID = decoded.id
        let adapter = NativeTaskConfiguration(settings: { settings }, generationOptions: limited)
        let enrolled = try adapter.enroll(config: saved)
        let delegated = await NativeModelContext.reported(enrolled)
        try require(enrolled.contextTokens == 4096 && delegated?.contextTokens == 4096,
                    "Handing off work keeps the smaller working window")
        let tools = [NativeToolSchema(name: "example", description: "Read a sample", parameters: .object([:]))]
        let work = [NativeTaskGenerationMessage(role: "user", content: String(repeating: "x", count: 6_000))]
        try context.checkTask(saved, binding: enrolled, messages: work, tools: tools, phase: "work-0")
        let smaller = config(options: limited)
        await context.refresh(smaller) { NativeWindowEvidence(tokens: 2048, instance: "smaller") }
        do {
            try context.checkTask(smaller, binding: enrolled, messages: work, tools: tools, phase: "work-1")
            throw NativeTaskFixture.Failure.assertion("A smaller model reload reduces the allowance before the next request")
        } catch let failure as NativeTaskGenerationFailure {
            try require(failure.code == "input_limit", "The request remains recoverable after a reload")
        }
        await context.refresh(saved) { reloaded }
        let budget = NativeChatBudget.measure([NativeChatMessage(role: "user", content: "Keep every word.")],
                                              schemas: tools, window: reading.effective, outputTokens: 1024)
        try require(budget.tools > 0 && budget.latest > 0 && (budget.room ?? 0) <= (4096 - 1024) * NativeResourcePolicy.charactersPerToken,
                    "The input budget counts tools and leaves room for the reply")
        let latest = NativeChatMessage(role: "user", content: String(repeating: "x", count: NativeChatBudget.room(4096, nil)))
        try context.checkRequest(saved, model: active.model, messages: [latest], tools: [])
        do {
            try context.checkRequest(saved, model: active.model, messages: [latest], tools: tools)
            throw NativeTaskFixture.Failure.assertion("Tool definitions must fit beside the complete user message")
        } catch NativeChatClient.ClientError.server { }
        try require(latest.content.count == NativeChatBudget.room(4096, nil), "The protected request stays intact")
        try await switchingModel()
        try await delegatedReloads()
        for streaming in [true, false] {
            try await send(streaming: streaming, tools: tools)
            try await firstReply(streaming: streaming, tools: tools, binding: enrolled)
        }
    }

    static func switchingModel() async throws {
        let base = URL(string: "https://" + NativeToolEvalWire.host + "/switched/v1")!
        func model(_ name: String) -> NativeChatConfig {
            NativeChatConfig(baseURL: base, apiKey: nil, model: name, chatTemplateKwargs: nil, contextProfileID: "editor")
        }
        let first = model("first"), selected = model(NativeToolEvalWire.model)
        let store = ChatStore(nativeConfig: first, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true),
                              nativeTransportFactory: { NativeChatClient(config: $0, session: NativeToolEvalWire.session, admission: nil) })
        let log = NativeToolEvalWire.log
        let sent = log.sent.count, lookups = log.contextLookups
        let pending = store.windowLookup(for: selected)
        try NativeTaskFixture.require(pending == nil, "An unsaved model does not use the active endpoint")
        store.adoptNative(selected)
        guard let saved = store.windowLookup(for: selected), pending != saved else {
            throw NativeTaskFixture.Failure.assertion("Saving a switch refreshes the open context field")
        }
        await store.refreshSavedWindow(saved)
        try NativeTaskFixture.require(log.sent.count == sent && log.contextLookups == lookups + 1 &&
                                      NativeModelContext.shared.reading(selected).evidence.tokens == NativeToolEvalWire.contextTokens,
                                      "The open field receives the new report without sending a chat")
    }

    static let reloadProfile = "window-reload"

    static func delegatedReloads() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let search = NativeResearchSearch { _, _ in
            (1...6).map { NativeResearchSource(n: 0, title: "Page \($0)", url: "https://rooms.test/\($0)", content: String(repeating: "p", count: 2000)) }
        }
        let config = NativeChatConfig(baseURL: URL(string: "https://provider.test/v1")!, apiKey: nil, model: "fixture-model",
                                      chatTemplateKwargs: nil, contextProfileID: reloadProfile)
        let context = NativeModelContext.shared
        await context.refresh(config) { NativeWindowEvidence(needsLoadedSize: true) }
        let research = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter, search: search, profileID: reloadProfile) { job in
            if job.phase == "plan" {
                await context.refresh(config) { NativeWindowEvidence(tokens: 4096, instance: "ready") }
                return .text("{\"subquestions\":[\"Which rooms\",\"Which opening hours\",\"Which house rules apply\"]}")
            }
            if job.phase == "review" { return .text("{}") }
            let text = job.messages.map(\.content).joined(separator: "\n")
            guard text.utf8.count <= 9216 else { throw NativeTaskGenerationFailure(code: "input_limit") }
            let numbers = Set(ResourcePolicyFixture.found("\\[[0-9]+\\]", in: text)).sorted()
            if job.phase.hasPrefix("notes") { return .text("Notes " + numbers.joined(separator: " ")) }
            return .text("The rooms are quiet. " + numbers.joined(separator: " ") + "\n\nSources: listed.")
        }
        try await research.start()
        let reference = try await research.submit("Compare the six rooms.")
        let finished = try await research.wait(seconds: 40) { try [.completed, .needsDecision, .failed].contains(research.state(reference)) }
        await research.stop()
        try require(finished && (try research.state(reference)) == .completed, "Research uses the loaded size after planning")
        try require(await counter.count(prefix: "generate:notes") > 1, "Pages are batched after the first reply")

        try await revise(config, rule: nil)
        try await revise(config, rule: "Use metric units.")
    }

    static func revise(_ config: NativeChatConfig, rule: String?) async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let context = NativeModelContext.shared
        await context.refresh(config) { NativeWindowEvidence(tokens: 4096, instance: "smaller") }
        let words = "Keep the watering times and include every bed."
        let seen = CompanionTalkBox<[String]>([])
        let draft = String(repeating: "This bed needs water. ", count: 270)
        var reply = NativeChatRequestOptions.none
        reply.topLevel = [.init(key: "max_tokens", value: .number(2048), source: .saved)]
        let writer = NativeChatConfig(baseURL: config.baseURL, apiKey: nil, model: config.model, chatTemplateKwargs: nil,
                                      options: reply, contextProfileID: config.contextProfileID)
        let enrolled = NativeTaskProfileBinding(id: UUID().uuidString, profileID: reloadProfile,
            provider: try NativeTaskEngineIdentity(config.baseURL), savedModel: config.model, executionModel: config.model,
            limits: try NativeTaskGenerationLimits(), outputLimit: 2048, contextTokens: 4096)
        let writing = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter, profileID: reloadProfile,
            refreshWindow: { profile in
                guard profile.profileID == writer.contextProfileID, profile.executionModel == writer.model,
                      profile.provider == enrolled.provider else { return }
                await counter.bump("reload size")
                await context.refresh(writer) { NativeWindowEvidence(tokens: 8192, instance: "larger") }
            }, identity: { _ in NativeWorkerIdentity(typed: words, readRules: { rule }) }, profileOutputLimit: 2048, profileContextTokens: 4096) { job in
            if job.phase == "draft-0" { return ResourcePolicyFixture.text(draft) }
            if job.phase == "revise-0" {
                seen.value.append(job.messages.map(\.content).joined(separator: "\n"))
                try await context.checkTask(writer, binding: enrolled, messages: job.messages, tools: nil, phase: job.phase)
                await counter.bump("revision sent")
            }
            return ResourcePolicyFixture.document(job)
        }
        try await writing.start()
        let request = try NativeResearchTaskRequest(objective: "Write a garden guide.", deliverables: [], workerType: "document", title: "Beds").ruling(out: .unread)
        let document = try await writing.service.submit(origin: NativeTaskFixture.origin(repository), request: request, profile: writing.profile)
        let paused = try await writing.wait(seconds: 40) { try [.needsDecision, .completed, .failed].contains(writing.state(document)) }
        guard paused, try writing.state(document) == .needsDecision else {
            await writing.stop()
            throw NativeTaskFixture.Failure.assertion("A smaller model pauses revision with the draft intact")
        }
        let pausedRecord = try writing.engine.store.get(document.remoteTaskID!)
        let saved = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: pausedRecord.checkpoint)
        try require(saved.messageLeftOut != true && saved.drafts.count == saved.outline.count && saved.drafts.first == draft.trimmingCharacters(in: .whitespacesAndNewlines) && seen.value.count == (rule == nil ? 1 : 0),
                    "The paused document retains the original request and the completed draft, rule \(rule != nil), omitted \(saved.messageLeftOut == true), drafts \(saved.drafts.count), sent \(seen.value.count), reason \(saved.pauseCause ?? "unknown"), phase \(saved.phase)")
        await writing.tracker.retry(document.id)
        try require(await counter.count("reload size") == 1, "Retry reads the current size without opening Settings")
        let resumed = try await writing.wait(seconds: 40) { try writing.state(document) == .completed || seen.value.count > 1 && writing.state(document) == .needsDecision }
        await writing.stop()
        try require(await counter.count("revision sent") == 1, "Only the revision fitting the larger window is sent")
        try require(resumed && (try writing.state(document)) == .completed && seen.value.count == (rule == nil ? 2 : 1)
                    && seen.value.first == seen.value.last && seen.value.last?.contains(words) == true
                    && seen.value.last?.contains(draft.trimmingCharacters(in: .whitespaces)) == true
                    && (rule.map { seen.value.last?.contains($0) == true } ?? true),
                    "Retry sends the same draft and complete request after the size is restored")
        try require(await counter.count(prefix: "generate:draft-0") == 1, "Retry resumes revision without rewriting the section")
    }

    static func firstReply(streaming: Bool, tools: [NativeToolSchema], binding: NativeTaskProfileBinding) async throws {
        let require = NativeTaskFixture.require
        let base = URL(string: "https://" + NativeToolEvalWire.host + "/loading/v1")!
        let active = NativeChatConfig(baseURL: base, apiKey: nil, model: NativeToolEvalWire.model, chatTemplateKwargs: nil,
                                      streaming: streaming, contextProfileID: "loading")
        let client = NativeChatClient(config: active, session: NativeToolEvalWire.session, admission: nil)
        let context = NativeModelContext.shared
        await context.refresh(active) { NativeWindowEvidence(needsLoadedSize: true) }
        let log = NativeToolEvalWire.log
        let count = log.sent.count
        let baseline = log.contextLookups
        let rule = NativeChatMessage(role: "system", content: "Keep the café open.")
        let limit = NativeResourcePolicy.legacyPromptBytes - NativeChatBudget.cost(tools) - NativeChatBudget.cost(rule)
        let question = String(repeating: "x", count: limit)
        let over = [rule, NativeChatMessage(role: "user", content: question + "!")]
        do {
            for try await _ in client.stream(messages: over, model: active.model, tools: tools) {}
            throw NativeTaskFixture.Failure.assertion("A long first request must wait for a loaded size")
        } catch NativeChatClient.ClientError.server(let message) {
            try require(message.contains("Settings"), "A missing size explains how to keep the whole request")
        }
        try require(log.sent.count == count && log.contextLookups == baseline, "No model call is used to look up a size")
        var unlocked = binding
        unlocked.contextTokens = nil
        let work = over.map { NativeTaskGenerationMessage(role: $0.role, content: $0.content) }
        do {
            try context.checkTask(active, binding: unlocked, messages: work, tools: tools, phase: "work-0")
            throw NativeTaskFixture.Failure.assertion("Handed off requests must wait for a loaded size too")
        } catch let failure as NativeTaskGenerationFailure {
            try require(!NativeTaskWorkerFailures.retriesAutomatically(failure.code) &&
                        NativeTaskWorkerFailures.pauseMessage(failure.code).contains("Settings") &&
                        NativeTaskGenerationExchange.failures.contains(failure.code), "Keep the step until its size is available")
        }
        let configured = NativeChatConfig(baseURL: base, apiKey: nil, model: active.model, chatTemplateKwargs: nil,
                                          contextProfileID: active.contextProfileID, configuredWindow: 65536)
        try context.checkRequest(configured, model: active.model, messages: over, tools: tools)
        let exact = [rule, NativeChatMessage(role: "user", content: question)]
        try context.checkTask(active, binding: unlocked, messages: work.dropLast() + [NativeTaskGenerationMessage(role: "user", content: question)],
                              tools: tools, phase: "work-0")
        for try await _ in client.stream(messages: exact, model: active.model, tools: tools) {}
        let body = NativeWindowEvidence.object(log.sent.last)
        let messages = body?["messages"] as? [[String: Any]]
        try require(log.sent.count == count + 1 && messages?.last?["content"] as? String == question &&
                    messages?.first?["content"] as? String == rule.content && (body?["tools"] as? [[String: Any]])?.count == tools.count,
                    "The entire first question, instructions and tools fit at the boundary")
        try require(log.contextLookups == baseline + 1 && context.reading(active).evidence.tokens == NativeToolEvalWire.contextTokens,
                    "A first reply refreshes the loaded size")
        for try await _ in client.stream(messages: over, model: active.model, tools: tools) {}
        try require(log.sent.count == count + 2 && log.contextLookups == baseline + 1,
                    "A measured window permits the original full question without another lookup")
    }

    static func send(streaming: Bool, tools: [NativeToolSchema]) async throws {
        let require = NativeTaskFixture.require
        let base = URL(string: "https://" + NativeToolEvalWire.host + "/served/v1")!
        var options = NativeChatRequestOptions.none
        options.contextCeiling = 4096
        options.topLevel = [.init(key: "max_tokens", value: .number(1024), source: .saved)]
        let active = NativeChatConfig(baseURL: base, apiKey: nil, model: NativeToolEvalWire.model, chatTemplateKwargs: nil,
                                      streaming: streaming, options: options, contextProfileID: "measurement")
        let client = NativeChatClient(config: active, session: NativeToolEvalWire.session, admission: nil)
        let context = NativeModelContext.shared
        let log = NativeToolEvalWire.log
        let baseline = log.contextLookups
        await context.prepare(active, transport: client)
        let window = context.reading(active)
        try require(log.contextLookups == baseline + 1 && window.evidence.tokens == NativeToolEvalWire.contextTokens &&
                    window.effective?.tokens == 4096, "The selected server supplies a current size on every visit")
        let limit = NativeChatBudget.room(4096, 1024) - NativeChatBudget.cost(tools)
        let question = String(repeating: "z", count: limit)
        let count = log.sent.count
        for try await _ in client.stream(messages: [NativeChatMessage(role: "user", content: question)], model: active.model, tools: tools) {}
        let body = NativeWindowEvidence.object(log.sent.last)
        let first = (body?["messages"] as? [[String: Any]])?.first
        try require(log.sent.count == count + 1 && first?["content"] as? String == question && body?["max_tokens"] as? Int == 1024 &&
                    (body?["tools"] as? [[String: Any]])?.count == 1, "The sent request keeps the full question, output limit and tools")
        do {
            for try await _ in client.stream(messages: [NativeChatMessage(role: "user", content: question + "!")], model: active.model, tools: tools) {}
            throw NativeTaskFixture.Failure.assertion("An oversized request reached the endpoint")
        } catch NativeChatClient.ClientError.server { }
        try require(log.sent.count == count + 1, "The endpoint never receives a partial question")
    }
}
