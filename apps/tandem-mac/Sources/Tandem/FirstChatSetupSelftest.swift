import Foundation

@MainActor
enum FirstChatSetupSelftest {
    static func run() async throws {
        let require = NativeTaskFixture.require
        let disk = EndpointEditorFixtureDisk()
        let keys = NativeCredentialFixtureStore()
        func make() -> ConfigStore {
            ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                        nativeMCP: NativeMCPManager(servers: []), writeConfiguration: { disk.contents = $0 })
        }
        let config = make()
        let setup = FirstChatSetup()
        var step = 0
        let progress: @MainActor (Int) -> Void = { step = $0 }
        try require(!config.nativeSettings.memory.enabled, "New users choose whether to use memory")
        let server = NearbyModelServer(name: "Desk", type: "_openai._tcp.", host: "desk.local.", port: 9000, txt: [:])!
        config.useNearbyServer(server)
        let original = config.activeNativeProfile?.id
        setup.connect(config, lookup: { _, _, _ in throw URLError(.cannotConnectToHost) }, advance: progress)
        await setup.job?.value
        try require(step == 0 && setup.problem == ModelSettingsCopy.networkFailed &&
                    config.activeNativeProfile?.baseURL == server.address, "Retry in place without losing the address")
        setup.connect(config, lookup: { _, _, _ in throw NativeChatClient.ClientError.http(401, "denied") }, advance: progress)
        await setup.job?.value
        try require(step == 0 && setup.problem == ModelSettingsCopy.authenticationFailed, "Offer the key correction on Connection")
        setup.connect(config, lookup: { _, _, _ in [] }, advance: progress)
        await setup.job?.value
        try require(step == 0 && setup.problem == ModelSettingsCopy.empty, "No choices means no model selected")
        let held = AsyncStream<Void>.makeStream()
        setup.connect(config, lookup: { _, _, _ in
            for await _ in held.stream {}
            return ["late"]
        }, advance: progress)
        let pending = setup.job
        setup.cancel()
        held.continuation.finish()
        await pending?.value
        try require(step == 0 && setup.problem == nil && config.nativeResolved == nil, "Cancellation prevents a delayed choice")
        setup.connect(config, lookup: { address, key, nearby in
            guard address == server.address, key.isEmpty, nearby else { throw URLError(.badURL) }
            return ["only"]
        }, advance: progress)
        await setup.job?.value
        try require(step == 2 && config.nativeResolved?.model == "only" && config.activeNativeProfile?.id == original &&
                    FirstChatSetup.back(from: step, profile: config.activeNativeProfile) == 0, "One choice skips the model picker in both directions")
        config.updateOnboarding(step: step)
        let resumed = make()
        try require(resumed.nativeSettings.resumeStep() == 2 && resumed.nativeResolved?.model == "only", "Resume with the saved choice")
        setup.connect(resumed, lookup: { _, _, _ in ["only", "other"] }, advance: progress)
        await setup.job?.value
        try require(step == 1 && resumed.activeNativeProfile?.discoveredModels == ["only", "other"] &&
                    FirstChatSetup.back(from: 2, profile: resumed.activeNativeProfile) == 1, "Ordinary servers still offer a choice")
        resumed.memoryBoolBinding(\.enabled).wrappedValue = true
        resumed.updateOnboarding(step: 2)
        try require(make().nativeSettings.memory.enabled, "Resume keeps an intentional memory choice")

        let manual = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] },
                                 nativeMCP: NativeMCPManager(servers: []), writeConfiguration: { _ in })
        manual.addNativeProfileOnEntry()
        manual.setupAddress.wrappedValue = "https://old.example/v1"
        manual.apiKeyBinding().wrappedValue = "fixture-original"
        manual.cacheDiscoveredModels(["old"])
        manual.prepareModelSelection()
        try manual.save()
        let originalID = manual.activeNativeProfile!.id
        manual.setupAddress.wrappedValue = "https://new.example/v"
        manual.setupAddress.wrappedValue = "https://new.example/v1"
        try require(manual.nativeSettings.profiles.count == 2 && manual.activeNativeAPIKey.isEmpty &&
                    manual.activeNativeProfile?.selectedModel == "", "Editing a saved address starts a clean connection")
        step = 0
        setup.connect(manual, lookup: { address, key, _ in
            guard address == "https://new.example/v1", key.isEmpty else { throw URLError(.userAuthenticationRequired) }
            return ["new"]
        }, advance: progress)
        await setup.job?.value
        try require(step == 2 && manual.nativeResolved?.model == "new", "Only the new destination is checked with its own credentials")
        try manual.save()
        manual.selectProfile(originalID)
        try require(manual.activeNativeAPIKey == "fixture-original" && manual.activeNativeProfile?.baseURL == "https://old.example/v1" &&
                    manual.activeNativeProfile?.selectedModel == "old", "The original model, key and address remain available")

        let draft = ImageServerDraft(value: "https://draw.example")
        let check = ImageServerCheck()
        check.start("https://draw.example") { _ in throw URLError(.cannotConnectToHost) }
        await check.job?.value
        try require(!FirstChatSetup.shouldSaveImage(draft, check: check, config: resumed) && resumed.nativeResolved?.model == "only",
                    "An image failure cannot change chat or select a server")
        check.start("https://draw.example") { _ in "Ready" }
        await check.job?.value
        check.cancelPending()
        if resumed.envOverride(NativeImageTools.configKey) == nil {
            try require(FirstChatSetup.shouldSaveImage(draft, check: check, config: resumed), "A checked image server can be saved on finish")
            try require(!FirstChatSetup.shouldSaveImage(.init(value: "https://other.example"), check: check, config: resumed),
                        "Edits invalidate the previous image check")
            _ = try draft.save(in: resumed)
            let clear = ImageServerDraft(value: "")
            try require(!FirstChatSetup.shouldSaveImage(.init(), check: check, config: resumed) &&
                        FirstChatSetup.shouldSaveImage(clear, check: check, config: resumed),
                        "Only an explicit edit can remove the image server")
            _ = try clear.save(in: resumed)
            try require(make()[NativeImageTools.configKey].isEmpty, "An explicitly cleared image server stays off after restart")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil,
                              attachmentStore: NativeAttachmentStore(directory: directory))
        store.newConversation()
        let previousID = store.selectedID
        store.section = .artifacts
        store.draft = "My unfinished question"
        FirstChatSetup.offerQuestion(in: store)
        try require(!store.showFirstQuestion && store.draft == "My unfinished question", "A returning draft stays intact")
        try require(store.section == .chat && store.selectedID == previousID, "Finishing setup in Library returns to the chat")
        store.section = .memory
        store.draft = ""
        FirstChatSetup.offerQuestion(in: store)
        try require(store.section == .chat, "Finishing setup in Memory opens chat")
        try require(store.showFirstQuestion && store.draft.isEmpty && !store.generating, "A first question is offered without a send")
        store.draft = FirstChatSetup.question
        try require(!store.showFirstQuestion && !store.generating, "The first question stays editable")
        print("FIRST CHAT SETUP OK")
    }
}
