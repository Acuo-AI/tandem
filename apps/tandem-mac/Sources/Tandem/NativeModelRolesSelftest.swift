import Foundation

@MainActor
enum NativeModelRolesSelftest {
    @MainActor
    final class Fixture {
        var settings = NativeChatSettings.fresh
        let chat = profile("chat")
        let planner = profile("planner")
        let execution = profile("execution")
        let image = profile("image")

        init() {
            settings.profiles = [chat, planner, execution, image]
            settings.activeProfileID = chat.id
        }

        static func profile(_ name: String) -> NativeEndpointProfile {
            NativeEndpointProfile(id: name, name: name, baseURL: "https://\(name).example/v1", discoveredModels: [name], selectedModel: name)
        }

        var chatConfig: NativeChatConfig {
            NativeChatConfig(baseURL: URL(string: chat.baseURL)!, apiKey: "fixture-chat", model: chat.selectedModel, chatTemplateKwargs: nil)
        }
    }

    static func run() async throws {
        let require = NativeTaskFixture.require
        let fixture = Fixture()
        let configuration = NativeTaskConfiguration(settings: { fixture.settings }, credential: { "fixture-" + $0 })
        let original = try configuration.enroll(config: fixture.chatConfig)
        try require(original.executionModel == fixture.chat.selectedModel, "One profile still handles all the work")
        var raw = fixture.settings.merging(into: [:])
        var native = raw["native_chat"] as! [String: Any]
        func selection(_ name: String) -> [String: String] {
            ["profileID": name, "model": name, "provider": "https://\(name).example/v1"]
        }
        native["modelRoles"] = ["planner": selection("planner"), "execution": selection("execution"), "images": selection("image")]
        raw["native_chat"] = native
        fixture.settings = NativeChatSettings.load(from: raw)
        let work = try configuration.enroll(config: fixture.chatConfig)
        try require(work.profileID == fixture.execution.id && work.executionModel == fixture.execution.selectedModel,
                    "The execution selection survives a settings reload and takes the handoff")
        try require(try JSONDecoder().decode(NativeTaskProfileBinding.self, from: nativeTaskEncoded(work)) == work,
                    "The saved assignment keeps both destinations")
        try require(work.routed(phase: "plan").profileID == fixture.planner.id
                    && work.routed(phase: "outline").profileID == fixture.planner.id
                    && work.routed(phase: "work-0").profileID == fixture.execution.id
                    && work.routed(phase: "synthesize").profileID == fixture.execution.id
                    && work.routed(phase: "draft-0").profileID == fixture.execution.id, "Only plans and outlines use the planner")
        fixture.settings.profiles[1].baseURL = "https://different.example/v1"
        try require(!configuration.matches(work), "Changing the destination invalidates a pending handoff")
        fixture.settings.profiles[1] = fixture.planner
        fixture.settings.modelRoles.planner = fixture.settings.modelRoles.execution
        let one = try configuration.enroll(config: fixture.chatConfig)
        try require(one.planner == nil && !configuration.matches(work), "Choosing the same model adds no planning pass")
        try images()
        try await wire()
        try await handoff()
        try await missingCredential()
        try await smallPlanner()
        try await planning(theseus: false)
        try await planning(theseus: true)
        try await reloadedPlanner(theseus: false)
        try await reloadedPlanner(theseus: true)
        try await reloadedPlanner(theseus: true, cold: true)
        try await toolSupport(theseus: false)
        try await toolSupport(theseus: true)
        try savedChoice()
    }

    static func toolSupport(theseus: Bool) async throws {
        let fixture = Fixture()
        fixture.settings.modelRoles.execution = NativeModelChoice(fixture.execution, model: "execution")
        var text = ModelCapabilityProfile.textOnly
        text.supportsTools = false
        fixture.settings.capabilityOverrides["execution"] = text
        let routes = NativeTaskConfiguration(settings: { fixture.settings })
        let profile = try routes.enroll(config: fixture.chatConfig)
        try routes.check(profile, job: job("draft-0", profile))
        let work = try NativeCompanionHarness(rules: [:]) { _ in .text("Unused") }
        let counter = NativeTaskEngineCounter()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: work.repository, counter: counter, workers: { exchange in
            ["companion": theseus ? NativeTheseusWorker.make(exchange: exchange, environment: work.environment)
                              : NativeCompanionWorker.make(exchange: exchange, environment: work.environment)]
        }, profileState: { await routes.state($0) }) { job in
            try await routes.check(profile, job: job)
            if job.tools != nil { return NativeCompanionScriptedModel.looked("The garden has three beds.")(job.messages) }
            return .text("answer")
        }
        try await harness.start()
        let origin = try NativeTaskFixture.origin(work.repository)
        let request = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: "Check the garden", mode: "manual"))
        let reference = try await harness.service.submit(origin: origin, request: request, profile: profile)
        let waiting = try await harness.wait(seconds: 10) { try harness.state(reference) == .needsDecision }
        let prompt = try work.repository.taskProjection(id: reference.id)?.snapshot?.decision?.prompt ?? ""
        let attempts = await counter.count(prefix: "generate:work")
        guard waiting, attempts == 1, work.service.count("garden_status") == 0, prompt.contains("Can use tools"),
              prompt.contains("Settings"), prompt.contains("new request") else {
            await harness.stop()
            throw NativeTaskFixture.Failure.assertion("Work stops once and explains how to enable tools or change models: \(prompt)")
        }
        fixture.settings.capabilityOverrides["execution"]?.supportsTools = true
        await harness.tracker.retry(reference.id)
        let done = try await harness.wait(seconds: 10) { try harness.state(reference) == .completed }
        await harness.stop()
        try NativeTaskFixture.require(done && work.service.count("garden_status") == 1,
                                      "After tools are enabled, retry finishes the same work with a single lookup")
    }

    static func savedChoice() throws {
        let fixture = Fixture()
        fixture.settings.profiles[0].discoveredModels.append("other")
        fixture.settings.modelRoles.planner = NativeModelChoice(fixture.planner, model: "planner")
        let disk = ModelChoiceSaveSelftest.Disk()
        disk.saved = fixture.settings.merging(into: [:])
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { disk.saved }, writeConfiguration: {
            if disk.refuses { throw ModelChoiceSaveSelftest.Refused() }
            disk.saved = $0
        })
        let previous = NativeSavedProfiles.current
        defer { NativeSavedProfiles.follow(previous) }
        config.followSavedProfiles()
        let routes = NativeTaskConfiguration(settings: { config.savedModelSettings })
        let profile = try routes.enroll(config: fixture.chatConfig)
        let parked = try NativeTaskWaitingSelftest.parked(["native_unavailable": profile.id], profile: profile)
        func card() throws -> NativeTaskCardPresentation {
            try NativeTaskProjection.display(reference: parked, snapshot: parked.snapshot).card
        }
        try NativeTaskFixture.require(try card().waitsForModel == true, "The original saved model can resume the work")
        config.nativeSettings.modelRoles.planner = nil
        try config.chooseNativeModel("other")
        try NativeTaskFixture.require(try !routes.matches(profile) && card().milestone.contains("Restore the original"),
                                      "Choosing a different model updates the waiting card without a second Save")
        disk.refuses = true
        do {
            try config.chooseNativeModel("chat")
            throw NativeTaskFixture.Failure.assertion("The model change should fail to save")
        } catch is ModelChoiceSaveSelftest.Refused {}
        try NativeTaskFixture.require(try !routes.matches(profile) && card().milestone.contains("Restore the original"),
                                      "A failed write cannot promise to resume the work")
        disk.refuses = false
        try config.chooseNativeModel("chat")
        try NativeTaskFixture.require(try routes.matches(profile) && card().waitsForModel == true && config.nativeSettings.modelRoles.planner == nil,
                                      "Reselecting the original model restores the work without applying an unsaved role edit")
    }

    static func liveSelection(attachments: NativeAttachmentStore, record: MessageAttachment) async throws {
        let require = NativeTaskFixture.require
        let fixture = Fixture()
        fixture.settings.profiles[0].nearby = true
        fixture.settings.profiles[0].discoveredModels = ["chat", "other"]
        fixture.settings.capabilityOverrides = ["chat": .vision, "other": .vision]
        fixture.settings.modelRoles.planner = NativeModelChoice(fixture.planner, model: "planner")
        fixture.settings.modelRoles.images = NativeModelChoice(fixture.chat, model: "chat")
        let disk = ModelChoiceSaveSelftest.Disk()
        disk.saved = fixture.settings.merging(into: [:])
        let keys = NativeCredentialFixtureStore()
        keys.values = ["chat": "fixture-chat"]
        let config = ConfigStore(credentialStore: keys, readConfiguration: { disk.saved }, writeConfiguration: {
            if disk.refuses { throw ModelChoiceSaveSelftest.Refused() }
            disk.saved = $0
        })
        let original = SelfTestNativeTransport()
        let next = SelfTestNativeTransport()
        let routes = NativeTaskConfiguration(settings: { config.savedModelSettings }, savedBridge: { config.savedImageConfiguration })
        let store = ChatStore(nativeConfig: config.nativeResolved, nativeTransport: original,
                              repository: try LocalChatRepository(inMemory: true),
                              nativeTransportFactory: { $0.model == "chat" ? original : next },
                              nativeCapabilityOverrides: fixture.settings.capabilityOverrides, attachmentStore: attachments,
                              nativeTaskConfiguration: routes, artifactPersistenceEnabled: false)
        let previous = NativeSavedProfiles.current
        defer { NativeSavedProfiles.follow(previous) }
        config.followSavedProfiles(in: store)
        await store.connect()
        guard let name = record.fileName, let url = attachments.url(for: name) else {
            throw NativeTaskFixture.Failure.assertion("Missing the saved image")
        }
        func attach() {
            let item = Attachment(url: url)
            item.nativeRecord = record
            store.attachments = [item]
        }
        attach()
        store.draft = "Describe this square."
        store.send()
        await SelfTest.waitForGeneration(store)
        let id = store.selectedID
        let images = original.histories.last?.flatMap(\.images)
        try require(images?.count == 1 && store.selected?.messages.first?.routeNote?.route == .direct, "The first model gets a direct image")
        config.nativeSettings.modelRoles.planner = nil
        config.apiKeyBinding().wrappedValue = "pending"
        config.updateCapability(model: "other") { $0.acceptsImages = false }
        disk.refuses = true
        do {
            try config.chooseNativeModel("other")
            throw NativeTaskFixture.Failure.assertion("A failed selection should report a write error")
        } catch is ModelChoiceSaveSelftest.Refused {}
        try require(store.currentNativeConfig?.model == "chat", "A failed write keeps the running chat on its saved model")
        disk.refuses = false
        store.draft = "Which color is it?"
        try config.chooseNativeModel("other")
        store.send()
        await SelfTest.waitForGeneration(store)
        try require(store.selectedID == id && next.histories.last?.flatMap(\.images) == images &&
                    next.histories.last?.contains(where: { $0.content.contains("Describe this square.") }) == true &&
                    original.histories.count == 1 && store.currentNativeConfig?.apiKey == "fixture-chat" &&
                    store.askedWorkProfile().profile?.executionModel == "other" && store.askedWorkProfile().profile?.planner != nil,
                    "The next chat model sees the earlier image and text immediately, with the saved key and planner")
        try require(store.attachmentRoute(imageCount: 1) == .bridged, "The earlier model remains selected for new images")
        config.apiKeyBinding().wrappedValue = "fixture-chat"
        try config.chooseNativeModel("chat")
        attach()
        store.draft = "Compare this second square."
        store.send()
        await SelfTest.waitForGeneration(store)
        try require(original.histories.last?.flatMap(\.images).count == 2, "Switching back keeps both directly sent images")
        func refresh() throws {
            config.cacheDiscoveredModels(["chat", "other"])
            try config.save()
        }
        config.updateCapability(model: "chat") { $0.maxImagesPerRequest = 1 }
        try refresh()
        store.sendText("Which came last?")
        await SelfTest.waitForGeneration(store)
        try require(store.attachmentRoute(imageCount: 2) == .needsDecision && original.histories.last?.flatMap(\.images).count == 1,
                    "A refresh applies the saved image limit to attachments and chat history")
        config.updateCapability(model: "chat") { $0.acceptsImages = false }
        try refresh()
        store.sendText("Summarize our answers.")
        await SelfTest.waitForGeneration(store)
        try require(original.histories.last?.flatMap(\.images).isEmpty == true, "A text-only chat keeps the conversation without image data")
        let calls = original.histories.count
        attach()
        store.draft = "What else do you see?"
        store.send()
        try require(store.pendingSendDecision?.unavailable == true && store.attachments.count == 1 && original.histories.count == calls,
                    "An image stays in the draft when its saved destination has image input turned off")
    }

    static func images() throws {
        let fixture = Fixture()
        fixture.settings.capabilityOverrides["chat"] = .vision
        fixture.settings.capabilityOverrides["image"] = .vision
        fixture.settings.capabilityOverrides["image"]?.supportsStreaming = false
        fixture.settings.modelRoles.images = NativeModelChoice(fixture.image, model: "image")
        let credentials = NativeCredentialFixtureStore()
        credentials.values = ["chat": "fixture-chat", "image": "fixture-image"]
        let saved = fixture.settings.merging(into: [:])
        let config = ConfigStore(credentialStore: credentials, readConfiguration: { saved }, writeConfiguration: { _ in })
        let roles = NativeTaskConfiguration(settings: { config.savedModelSettings }, savedBridge: { config.savedImageConfiguration })
        let store = ChatStore(nativeConfig: fixture.chatConfig, nativeTransport: ScriptedNativeToolTransport(rounds: []), repository: nil,
                              nativeCapabilityOverrides: fixture.settings.capabilityOverrides, visionBridgeConfig: config.visionBridgeResolved,
                              nativeTaskConfiguration: roles, artifactPersistenceEnabled: false)
        let note = MessageRouteNote(route: .bridged, bridgeModel: "image")
        let before = store.turnProfile(for: note)
        let require = NativeTaskFixture.require
        try require(store.attachmentRoute(imageCount: 1) == .bridged && store.effectiveBridgeConfig?.model == "image"
                    && store.effectiveBridgeConfig?.apiKey == "fixture-image" && store.effectiveBridgeConfig?.streaming == false, "An explicit image selection takes priority even when chat accepts images")
        try require(!before.contains(ChatStore.turnProcessIdentity), "A saved image profile can retry across launches")
        config.nativeSettings.modelRoles.images = nil
        try config.save()
        try require(store.effectiveBridgeConfig == nil && store.attachmentRoute(imageCount: 1) == .direct,
                    "Saving the default from another settings panel stops using the old image model")
        config.nativeSettings.modelRoles.images = NativeModelChoice(fixture.image, model: "image")
        try config.save()
        try require(store.turnProfile(for: note) == before, "Restoring the saved image profile restores the retry destination")
        let changed = NativeModelChoice(fixture.chat, model: "chat")
        config.nativeSettings.modelRoles.images = changed
        try require(store.turnProfile(for: note) == before, "Editing an unsaved selection does not redirect a pending image")
        try config.save()
        try require(store.turnProfile(for: note) != before && store.effectiveBridgeConfig == nil && store.attachmentRoute(imageCount: 1) == .direct,
                    "Saving a different image destination invalidates the earlier choice")
        config.nativeSettings.modelRoles.images = NativeModelChoice(fixture.image, model: "image")
        config.nativeSettings.profiles.removeAll { $0.id == fixture.image.id }
        try config.save()
        try require(store.attachmentRoute(imageCount: 1) == .needsDecision && config.visionBridgeResolved == nil,
                    "A missing image destination never sends an image to another profile")
    }

    static func job(_ phase: String, _ binding: NativeTaskProfileBinding) -> NativeTaskGenerationJob {
        let messages = [NativeTaskGenerationMessage(role: "user", content: "Compare the two branch opening times")]
        return NativeTaskGenerationJob(id: UUID().uuidString, taskID: UUID().uuidString, bindingID: binding.id,
            enrollmentDigest: String(repeating: "a", count: 64), admissionBase: binding.provider.base,
            phase: phase, attempt: "initial-0", messages: messages,
            messagesDigest: NativeTaskGenerationJob.digest(messages, tools: nil, toolChoice: nil),
            deadlineSeconds: 20, generation: 1)
    }

    static func wire() async throws {
        let require = NativeTaskFixture.require
        let planning = try await TaskLimitsWire(pieces: TaskLimitsWire.streamed(["Check each date"], every: 0, from: 0))
        defer { planning.stop() }
        let execution = try await TaskLimitsWire(pieces: TaskLimitsWire.streamed(["Both open at nine"], every: 0, from: 0))
        defer { execution.stop() }
        let fixture = Fixture()
        fixture.settings.profiles[1].baseURL = planning.base.absoluteString
        fixture.settings.profiles[2].baseURL = execution.base.absoluteString
        fixture.settings.modelRoles = NativeModelRoles(planner: NativeModelChoice(fixture.settings.profiles[1], model: "planner"),
                                                       execution: NativeModelChoice(fixture.settings.profiles[2], model: "execution"))
        let routes = NativeTaskConfiguration(settings: { fixture.settings }, needsKey: { _ in true }, credential: { "fixture-" + $0 })
        fixture.settings.capabilityOverrides["planner"] = ModelCapabilityProfile(acceptsImages: false, supportsTools: false, supportsStreaming: false, maxImagesPerRequest: 0)
        let bound = try routes.enroll(config: fixture.chatConfig)
        let start = ContinuousClock.now
        let planned = try await routes.complete(bound, job: job("plan", bound))
        let result = try await routes.complete(bound, job: job("work-0", bound))
        let elapsed = start.duration(to: .now)
        try require(planned.content == "Check each date" && result.content == "Both open at nine"
                    && planning.authorization == ["authorization: bearer fixture-planner"]
                    && execution.authorization == ["authorization: bearer fixture-execution"], "The two destinations receive only their own credentials")
        try require(planning.contextKeys == planning.authorization && execution.contextKeys == execution.authorization
                    && NativeModelContext.window(base: planning.base, model: "planner", ceiling: nil, profile: fixture.planner.id)?.tokens == 32768
                    && NativeModelContext.window(base: execution.base, model: "execution", ceiling: nil, profile: fixture.execution.id)?.tokens == 65536,
                    "Each destination reports its own window using its own credential")
        for (wire, name) in [(planning, "planner"), (execution, "execution")] {
            let received = try JSONSerialization.jsonObject(with: wire.bodies[0]) as? [String: Any]
            try require(received?["model"] as? String == name && received?["tools"] == nil && received?["stream"] as? Bool == (name == "execution")
                        && !String(decoding: wire.bodies[0], as: UTF8.self).contains("fixture-"), "The choices reach the correct endpoint without keys in the body")
        }
        let cancel: @Sendable () async throws -> Void = { throw CancellationError() }
        do {
            _ = try await NativeTaskSendGate.$admit.withValue(cancel) { try await routes.complete(bound, job: job("plan", bound)) }
            throw NativeTaskFixture.Failure.assertion("A canceled plan reached the network")
        } catch is CancellationError {}
        try require(planning.bodies.count == 1 && execution.bodies.count == 1, "Cancellation stops both routes before the send")
        let change: @Sendable () async throws -> Void = {
            await MainActor.run { fixture.settings.modelRoles.planner = nil }
        }
        do {
            _ = try await NativeTaskSendGate.$admit.withValue(change) { try await routes.complete(bound, job: job("plan", bound)) }
            throw NativeTaskFixture.Failure.assertion("The waiting request used a revoked profile")
        } catch let error as NativeTaskGenerationFailure where error.code == "profile_changed" {}
        try require(planning.bodies.count == 1 && execution.bodies.count == 1, "No silent retry to another address")
        let single = try routes.enroll(config: fixture.chatConfig)
        let before = ContinuousClock.now
        let direct = try await routes.complete(single, job: job("work-0", single))
        try require(direct.content == result.content && execution.bodies.count == 2 && planning.bodies.count == 1,
                    "Without a planner one request returns the same result")
        let directTime = before.duration(to: .now)
        fixture.settings.profiles[1].baseURL = "https://unauthorized.\(TaskReplyCauseWire.domain)/v1"
        fixture.settings.modelRoles.planner = NativeModelChoice(fixture.settings.profiles[1], model: "planner")
        let refused = try routes.enroll(config: fixture.chatConfig)
        do {
            _ = try await routes.complete(refused, job: job("plan", refused), protocolClasses: [TaskReplyCauseWire.self])
            throw NativeTaskFixture.Failure.assertion("The planner rejected the request")
        } catch let error as NativeTaskGenerationFailure where error.code == "provider_auth" {}
        try require(execution.bodies.count == 2 && planning.bodies.count == 1, "A rejected request never falls back to another model")
        print("  loopback model routes OK, one request in \(directTime), two requests in \(elapsed)")
    }

    static func handoff() async throws {
        let planning = try await TaskLimitsWire(pieces: TaskLimitsWire.streamed([#"{"subquestions":["What is Luma?","Why is Luma blue?"]}"#], every: 0, from: 0))
        defer { planning.stop() }
        let answer = "Luma is a blue moon [1].\n\nFindings: it stays blue [2].\n\nSources\n[1] Fictional moon guide\n[2] Fictional moon guide"
        let execution = try await TaskLimitsWire(pieces: TaskLimitsWire.streamed([answer], every: 0, from: 0))
        defer { execution.stop() }
        let fixture = Fixture()
        fixture.settings.profiles[1].baseURL = planning.base.absoluteString
        fixture.settings.profiles[2].baseURL = execution.base.absoluteString
        fixture.settings.modelRoles = NativeModelRoles(planner: NativeModelChoice(fixture.settings.profiles[1], model: "planner"),
                                                       execution: NativeModelChoice(fixture.settings.profiles[2], model: "execution"))
        let routes = NativeTaskConfiguration(settings: { fixture.settings }, needsKey: { _ in true }, credential: { "fixture-" + $0 })
        let profile = try routes.enroll(config: fixture.chatConfig)
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter,
            profileState: { await routes.state($0) }) { job in
                try await routes.complete(profile, job: job)
            }
        try await harness.start()
        let origin = try NativeTaskFixture.origin(repository)
        let request = try NativeResearchTaskRequest(objective: "What color is the fictional moon Luma?", deliverables: ["A cited answer"])
        let reference = try await harness.service.submit(origin: origin, request: request, profile: profile)
        let finished = try await harness.wait(seconds: 10) { try harness.state(reference) == .completed }
        await harness.stop()
        let result = try repository.taskProjection(id: reference.id)?.snapshot?.result
        let lookups = await counter.count("search")
        try NativeTaskFixture.require(finished && result?.report.contains("[1]") == true && result?.sources.count == 2 && lookups == 2,
                                      "The saved plan leads to two searches and a report citing both sources")
        try NativeTaskFixture.require(planning.authorization == ["authorization: bearer fixture-planner"]
                                      && !execution.bodies.isEmpty && execution.authorization.allSatisfy { $0 == "authorization: bearer fixture-execution" }
                                      && !String(decoding: planning.bodies[0], as: UTF8.self).contains("The fictional moon Luma is blue.")
                                      && execution.bodies.contains { String(decoding: $0, as: UTF8.self).contains("The fictional moon Luma is blue.") },
                                      "Only the executor receives the gathered evidence")
    }

    static func missingCredential() async throws {
        let fixture = Fixture()
        fixture.settings.modelRoles.planner = NativeModelChoice(fixture.planner, model: "planner")
        let routes = NativeTaskConfiguration(settings: { fixture.settings }, needsKey: { _ in true },
                                             credential: { $0 == "planner" ? nil : "fixture-" + $0 })
        let profile = try routes.enroll(config: fixture.chatConfig)
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter,
            profileState: { await routes.state($0) }) { _ in
                throw NativeTaskFixture.Failure.assertion("A different model received the request")
            }
        try await harness.start()
        let origin = try NativeTaskFixture.origin(repository)
        let request = try NativeResearchTaskRequest(objective: "Check today's opening hours", deliverables: ["A cited answer"])
        let reference = try await harness.service.submit(origin: origin, request: request, profile: profile)
        let prompted = try await harness.wait(seconds: 5) { try harness.state(reference) == .needsDecision }
        await harness.stop()
        let decision = try repository.taskProjection(id: reference.id)?.snapshot?.decision
        let calls = await counter.count(prefix: "generate:")
        try NativeTaskFixture.require(prompted && decision?.choices.contains("retry") == true && calls == 0,
                                      "A missing planner credential offers retry without switching models")
    }

    static func smallPlanner() async throws {
        let fixture = Fixture()
        let planner = Fixture.profile("small-planner")
        let writer = Fixture.profile("writer")
        fixture.settings.profiles += [planner, writer]
        fixture.settings.modelRoles = NativeModelRoles(planner: NativeModelChoice(planner, model: planner.selectedModel),
                                                       execution: NativeModelChoice(writer, model: writer.selectedModel))
        NativeModelContext.shared.record(base: URL(string: planner.baseURL)!, contexts: [planner.selectedModel: 4096])
        NativeModelContext.shared.record(base: URL(string: writer.baseURL)!, contexts: [writer.selectedModel: 32768])
        let routes = NativeTaskConfiguration(settings: { fixture.settings })
        let profile = try routes.enroll(config: fixture.chatConfig)
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter,
            profileState: { await routes.state($0) }) { job in
                try await routes.check(profile, job: job)
                throw NativeTaskFixture.Failure.assertion("The outline should not reach the smaller planner")
            }
        try await harness.start()
        let origin = try NativeTaskFixture.origin(repository)
        let request = try NativeResearchTaskRequest(objective: "Write a planting guide", deliverables: [String(repeating: "North bed. ", count: 1000)],
                                                    workerType: "document", title: "Garden")
        let reference = try await harness.service.submit(origin: origin, request: request, profile: profile)
        let paused = try await harness.wait(seconds: 5) { try harness.state(reference) == .needsDecision }
        await harness.stop()
        let attempts = await counter.count("generate:outline")
        let checkpoint = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: try harness.engine.store.get(reference.remoteTaskID!).checkpoint)
        try NativeTaskFixture.require(paused && attempts == 1 && checkpoint.retry == true && checkpoint.pauseCause == "input_limit",
                                      "A planner size failure offers retry without waiting for the reservation to expire")
    }

    static func reloadedPlanner(theseus: Bool, cold: Bool = false) async throws {
        let require = NativeTaskFixture.require
        let fixture = Fixture()
        fixture.settings.profiles[0].id = "retry-execution"
        fixture.settings.activeProfileID = fixture.settings.profiles[0].id
        fixture.settings.profiles[1].id = "retry-planning"
        fixture.settings.modelRoles.planner = NativeModelChoice(fixture.settings.profiles[1], model: "planner")
        let routes = NativeTaskConfiguration(settings: { fixture.settings }, credential: { "fixture-" + $0 })
        var profile = try routes.enroll(config: fixture.chatConfig)
        profile.contextTokens = cold ? nil : 2048
        profile.outputLimit = 1024
        profile.planner = NativePlannerBinding(base: profile.routed(phase: "plan").provider.base, contextTokens: 2048, outputTokens: 1024, requiresCredential: false)
        let assignment = "Check the north bed. " + String(repeating: "Keep the water level. ", count: cold ? 88 : 140) + "Measure depth."
        let typed = "Report the noon reading separately."
        let request = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: assignment, mode: "manual", said: typed, readsMessage: true))
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Unused") }
        let origin = try NativeAskedRequestSelftest.origin(harness.repository, typed)
        let reference = try harness.repository.prepareTaskReference(origin: origin, engine: NativeTaskLocalEngine.identity, request: request, profile: profile)
        let id = try harness.store.create(workerType: "companion", payload: nativeTaskEncoded(reference.createRequest.payload), idempotencyKey: reference.id.uuidString).id
        let context = NativeModelContext.shared
        let planner = try await routes.load(profile, phase: "plan")
        let executor = try await routes.load(profile)
        await context.refresh(planner) { NativeWindowEvidence(tokens: 2048, instance: "small") }
        await context.refresh(executor) { NativeWindowEvidence(tokens: cold ? nil : 2048, instance: cold ? nil : "original") }
        let reloaded = cold ? 4096 : 24576
        harness.rules.setRecords([NativeRulePromptSelftest.record("Use metric units.", scope: .task(id))])
        let carried = CompanionTalkBox<[Bool]>([])
        let replies = CompanionTalkBox<[Int]>([])
        let phases = CompanionTalkBox<[String]>([])
        let sizes = CompanionTalkBox<[Int]>([])
        let model: NativeCompanionWorker.Model = { phase, _, _, messages, tools, _ in
            phases.value.append(phase)
            if phase == "plan" || tools != nil {
                carried.value.append(messages.contains { $0.content.contains(typed) })
            }
            if phase == "plan" {
                try require(messages.first?.content.contains("Use metric units.") == true && messages.last?.content.contains(assignment) == true &&
                            tools == nil, "The complete request and rule reach the selected planner")
                return .text("Read the level.")
            }
            if phase.hasPrefix("work-"), tools != nil, NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call("garden_status", "{}")
            }
            return .text("The level is unchanged.")
        }
        let driver: NativeTheseusWorker.Driver = { input, call in
            if let tokens = try NativeTaskStore.object(input)["contextTokens"] as? Int { sizes.value.append(tokens) }
            if let tokens = try NativeTaskStore.object(input)["outputTokens"] as? Int { replies.value.append(tokens) }
            return try await NativeTheseusWorker.drive(input, model: call)
        }
        func step() async throws -> NativeTaskRecord {
            guard let claimed = try harness.store.claim(workerTypes: ["companion"]) else {
                throw NativeTaskFixture.Failure.assertion("Missing the queued planning step")
            }
            let next = try await theseus ? NativeTheseusWorker.step(claimed, environment: harness.environment, driver: driver, model: model)
                                     : NativeCompanionWorker.step(claimed, environment: harness.environment, model: model)
            return try harness.store.commitStep(id, generation: claimed.generation, step: next)
        }
        let paused = try await step()
        try require(paused.state == .needsDecision && phases.value.isEmpty, "Wait for a larger planner before sending the saved rule")
        await context.refresh(planner) { NativeWindowEvidence(tokens: 8192, instance: "large") }
        await context.refresh(executor) { NativeWindowEvidence(tokens: reloaded, instance: "new") }
        try harness.reply(paused, "retry")
        let planned = try await step()
        try require(planned.state == .queued && phases.value == ["plan"], "Retry uses the new planner size once")
        var completed = try await step()
        for _ in 0..<8 where completed.state == .queued { completed = try await step() }
        try require(!theseus || !replies.value.isEmpty && replies.value.allSatisfy { $0 == 1024 }, "The configured reply limit survives a reload \(replies.value)")
        try require(carried.value.count >= 2 && !carried.value.contains(false), "Both models see the original typed instruction \(phases.value) \(carried.value)")
        try require(completed.state == .completed && harness.service.count("garden_status") == 1 && phases.value.filter { $0 == "plan" }.count == 1 &&
                    (!theseus || !sizes.value.isEmpty && sizes.value.allSatisfy { $0 == reloaded }), "Execution uses its own current size \(theseus) \(completed.state) \(phases.value) \(sizes.value)")
    }

    static func planning(theseus: Bool) async throws {
        let fixture = Fixture()
        fixture.settings.modelRoles.planner = NativeModelChoice(fixture.planner, model: "planner")
        let routes = NativeTaskConfiguration(settings: { fixture.settings })
        let profile = try routes.enroll(config: fixture.chatConfig)
        let request = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(assignment: "Check the north bed", mode: "manual"))
        let admission = try LocalChatRepository.admissionBinding(request, profile: profile, engine: NativeTaskLocalEngine.identity)
        let payload = NativeResearchTaskPayload(request: request, nativeBinding: admission)
        var harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Unused") }
        harness.environment.preferences = { ["Use metric units."] }
        let id = try harness.store.create(workerType: "companion", payload: nativeTaskEncoded(payload), idempotencyKey: UUID().uuidString).id
        let rules = harness.rules
        rules.setRecords([NativeRulePromptSelftest.record("Never water the beds.", scope: .task(id)),
                          NativeRulePromptSelftest.record("Leave the south gate shut.", scope: .task("other"))])
        let phases = CompanionTalkBox<[String]>([])
        let model: NativeCompanionWorker.Model = { phase, _, _, messages, tools, choice in
            phases.value.append(phase)
            if phase == "plan" {
                try NativeTaskFixture.require(tools == nil && choice == "none" && messages.last?.content.contains("north bed") == true,
                                              "The planner sees the assignment with no tools")
                let before = messages.first?.content ?? ""
                try NativeTaskFixture.require(before.contains("Never water the beds.") && before.contains("Use metric units.")
                                              && !before.contains("south gate"), "The planner sees the applicable rules and preferences")
                rules.setRecords([NativeRulePromptSelftest.record("Check the tank first.", scope: .task(id))])
                let current = try NativeTaskRequestPreparation.prepare?(messages).first?.content ?? ""
                try NativeTaskFixture.require(current.contains("Check the tank first.") && !current.contains("Never water the beds."),
                                              "A rule changed while the planner was waiting reaches the same request")
                return .text("Use the garden reading.")
            }
            if phase.hasPrefix("work-") && tools != nil {
                try NativeTaskFixture.require(messages.first?.content.contains("Use the garden reading.") == true, "The acting model sees the advice")
                try NativeTaskFixture.require(messages.first?.content.contains("Check the tank first.") == true,
                                              "The acting model follows the same current rules")
                if NativeCompanionScriptedModel.toolResults(messages).isEmpty { return NativeCompanionScriptedModel.call("garden_status", "{}") }
                return .text("The garden has three beds.")
            }
            return .text("answer")
        }
        for _ in 0..<10 {
            guard let claimed = try harness.store.claim(workerTypes: ["companion"]) else { break }
            let next = try await theseus ? NativeTheseusWorker.step(claimed, environment: harness.environment, model: model)
                                     : NativeCompanionWorker.step(claimed, environment: harness.environment, model: model)
            let saved = try harness.store.commitStep(id, generation: claimed.generation, step: next)
            if saved.state != .queued { break }
        }
        try NativeTaskFixture.require(try harness.store.get(id).state == .completed && phases.value.first == "plan"
                                      && phases.value.filter { $0 == "plan" }.count == 1 && harness.service.count("garden_status") == 1,
                                      "The plan is reused on resume and only the acting model performs the check")
    }
}
