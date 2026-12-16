import Foundation

@MainActor
extension SelfTest {
    static func checkSetupDiscovery() throws {
        let require = NativeTaskFixture.require
        let sample = NearbyModelServer(name: "Office", type: "_estia._tcp.", host: "desk.local.", port: 8080, txt: [:])
        guard let server = sample else { throw NativeTaskFixture.Failure.assertion("Missing local server") }
        try require(server.address == "http://desk.local:8080/v1", "The server address comes from its local service record")
        func offered(_ host: String = "desk.local.", _ port: Int = 8080, _ txt: [String: String] = [:],
                     type: String = "_openai._tcp.") -> NearbyModelServer? {
            NearbyModelServer(name: "Local", type: type, host: host, port: port, txt: txt)
        }
        try require(offered("desk.local.example.") == nil && offered("user@desk.local.") == nil &&
                    offered("desk.local.", 0) == nil && offered(type: "_http._tcp.") == nil,
                    "Unrelated services and invalid service records are ignored")
        let api = ["api": "openai", "base": "/api/v1", "txtvers": "1", "scheme": "https"]
        try require(offered("desk.local.", 8443, api, type: "_llm-api._tcp.")?.address == "https://desk.local:8443/api/v1",
                    "An advertised compatible secure service keeps its path and port")
        for (key, value) in [("scheme", "file"), ("base", "//other.local/v1"), ("base", "/../v1"),
                             ("base", "/v1?key=bad"), ("api", "openresponses"), ("txtvers", "2")] {
            var fields = api
            fields[key] = value
            try require(offered("desk.local.", 8443, fields, type: "_llm-api._tcp.") == nil,
                        "An incompatible or invalid profile cannot supply an address")
        }
        func generator(_ txt: [String: String], type: String = "_comfyui._tcp.") -> NearbyModelServer? {
            NearbyModelServer(name: "Studio", type: type, host: "studio.local.", port: 8188, txt: txt, kind: .image)
        }
        try require(generator([:])?.address == "http://studio.local:8188" &&
                    generator(["scheme": "https", "path": "/draw/"])?.address == "https://studio.local:8188/draw" &&
                    generator([:], type: "_openai._tcp.") == nil && offered(type: "_comfyui._tcp.") == nil,
                    "Image and chat announcements stay separate and the renderer has its own root")
        for path in ["//other.local", "/./", "/draw/../admin", "/a//", "/x%2Fy", "/?token=bad", "relative"] {
            try require(generator(["path": path]) == nil, "An image announcement cannot change the destination")
        }
        let serviceID = UUID()
        let shared = offered("desk.local.", 8443, ["id": serviceID.uuidString, "scheme": "http", "base": "/other/v1"],
                             type: "_tandem-chat._tcp.")
        try require(shared?.address == "https://desk.local:8443/tandem-share/" + serviceID.uuidString + "/v1" &&
                    offered(type: "_tandem-chat._tcp.") == nil &&
                    offered("desk.local.", 8443, ["base": "/tandem-share/" + serviceID.uuidString + "/v1"]) == nil,
                    "A share has its own authenticated connection and cannot redirect a chat or supply credentials")
        let env = ["TANDEM_MODEL_BASE": "https://from-environment.example/v1", "TANDEM_MODEL": "text"]
        try require(!NativeChatSettings.fresh.shouldOfferSetup(environment: env) &&
                    NativeChatSettings.fresh.shouldOfferSetup(environment: [:]),
                    "A complete environment connection starts without requiring another server")
        let disk = EndpointEditorFixtureDisk()
        let keys = NativeCredentialFixtureStore()
        func setup() -> ConfigStore {
            ConfigStore(credentialStore: keys, readConfiguration: { disk.contents },
                        nativeMCP: NativeMCPManager(servers: []), writeConfiguration: { disk.contents = $0; disk.writes.append($0) })
        }
        let environmentSetup = setup()
        environmentSetup.addNativeProfileOnEntry()
        let addressOnly = ["TANDEM_MODEL_BASE": "https://from-environment.example/v1"]
        environmentSetup.prepareModelSelection(environment: addressOnly)
        environmentSetup.updateOnboarding(step: 1)
        let again = setup()
        try require(again.activeNativeProfile?.baseURL == "" && again.nativeSettings.resumeStep(environment: addressOnly) == 1,
                    "Continue keeps an editable profile without writing the environment address")
        again.cacheDiscoveredModels(["chat"])
        again.updateOnboarding(step: 2)
        let ready = setup()
        try require(ready.nativeSettings.resumeStep(environment: addressOnly) == 2 &&
                    ready.nativeSettings.resumeStep(environment: [:]) == 0 &&
                    (disk.contents["model_base"] as? String)?.isEmpty != false,
                    "The effective address controls resumption even when it comes from the environment")
        disk.contents = [:]
        let original = setup()
        for (key, variable) in [(NativeImageTools.configKey, NativeImageTools.envName), (NativeWebSearch.configKey, NativeWebSearch.envName)] {
            original[key] = "https://draft.example"
            try require(original.serviceAddress(key, environment: [:]) == "https://draft.example" &&
                        original.serviceAddress(key, environment: [variable: "https://override.example"]) == "https://override.example",
                        "Settings checks the same service address as chat")
        }
        typealias Check = SetupReadiness.Chat
        try require(Check.outcome(streamed: true, text: "answer", partial: false) == .replied &&
                    Check.outcome(streamed: true, text: "", partial: false) == .failed &&
                    Check.outcome(streamed: true, text: "part", partial: true) == .failed &&
                    Check.outcome(streamed: false, text: "local", partial: false) == .failed,
                    "Only a complete reply confirms the selected model")
        try require(Check.failure(NativeChatLimitError(.firstLine)) == .failed &&
                    Check.failure(URLError(.cannotConnectToHost)) == .failed &&
                    Check.failure(NativeChatClient.ClientError.http(401, "")) == .failed &&
                    Check.failure(CancellationError()) == nil && Check.failure(URLError(.cancelled)) == nil &&
                    Check.failure(NativeChatClient.ClientError.server(NativeRulePrompt.unavailableMessage)) == nil,
                    "A timeout or failed request supersedes success while a cancellation or local failure does not")

        original.addNativeProfileOnEntry()
        original.activeProfileBinding(\.baseURL).wrappedValue = "https://models.example/v1"
        original.apiKeyBinding().wrappedValue = "fixture-credential"
        original.cacheDiscoveredModels(["previous"])
        original.completeOnboarding()
        let old = original.activeNativeProfile
        let config = setup()
        try require(!config.showOnboarding, "Completed profiles open normally")
        let count = disk.writes.count
        let prior = config.serverRevision
        config.useNearbyServer(server)
        try require(config.serverRevision != prior && config.nativeSettings.profiles.count == 2 &&
                    config.nativeSettings.profiles.first == old && config.activeNativeAPIKey.isEmpty &&
                    config.activeNativeProfile?.selectedModel == "" && config.activeNativeProfile?.discoveredModels.isEmpty == true &&
                    disk.writes.count == count && keys.values[old?.id ?? ""] == "fixture-credential",
                    "Choosing a nearby address preserves the saved server, key and model and writes nothing")
        let proposed = NativeChatConfigurationResolver.discovery(
            profile: config.activeNativeProfile, apiKey: "", environment: ["TANDEM_MODEL_API_KEY": "other", "TANDEM_MODEL_BASE": "https://other.example/v1"])
        try require(proposed.baseURL == server.address && proposed.apiKey.isEmpty,
                    "Environment credentials and addresses do not follow an advertised server")
        config.updateOnboarding(step: 1)
        let modelStep = setup()
        try require(modelStep.showOnboarding && modelStep.nativeSettings.resumeStep(environment: [:]) == 1,
                    "Relaunch resumes model selection with a saved address")
        modelStep.cacheDiscoveredModels(["chat"])
        modelStep.updateOnboarding(step: 2)
        let memoryStep = setup()
        try require(memoryStep.showOnboarding && memoryStep.nativeSettings.resumeStep(environment: [:]) == 2 &&
                    memoryStep.nativeSettings.hasValidConfiguration && memoryStep.activeNativeAPIKey.isEmpty,
                    "Saving the model does not dismiss the unfinished optional step")
        let rev = memoryStep.serverRevision
        memoryStep.activeProfileBinding(\.baseURL).wrappedValue = ""
        try require(memoryStep.serverRevision != rev && memoryStep.nativeSettings.resumeStep(environment: [:]) == 0,
                    "Removing the address invalidates a previous check and returns to Connection")
        memoryStep.activeProfileBinding(\.baseURL).wrappedValue = server.address
        let beforeKey = memoryStep.serverRevision
        memoryStep.apiKeyBinding().wrappedValue = "new-fixture"
        try require(memoryStep.serverRevision != beforeKey, "A changed key invalidates the model check")
        memoryStep.activeProfileBinding(\.selectedModel).wrappedValue = ""
        try require(memoryStep.nativeSettings.resumeStep(environment: [:]) == 1, "A missing model reopens model selection")
        memoryStep.skipOnboarding()
        try require(!setup().showOnboarding, "Skipping keeps an unfinished guide closed until requested")
        let blank = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] },
                                nativeMCP: NativeMCPManager(servers: []), writeConfiguration: { _ in })
        let memoryRevision = blank.memoryServerRevision
        blank.memoryEndpointBinding(\.baseURL).wrappedValue = "https://memory.example/v1"
        try require(memoryRevision != blank.memoryServerRevision, "A new memory address invalidates outstanding results")
        let changed = blank.memoryServerRevision
        blank.memoryEndpointAPIKey = "synthetic"
        try require(changed != blank.memoryServerRevision, "A changed memory key invalidates outstanding results")
        blank.cacheMemoryModels(["sample"])
        blank.memoryEndpointBinding(\.baseURL).wrappedValue = ""
        try require(blank.nativeSettings.memoryEndpoint.discoveredModels.isEmpty &&
                    blank.nativeSettings.memoryEndpoint.lastDiscoveryAt == nil, "Removing a server clears its previous list")
        blank.addNativeProfileOnEntry()
        blank.useNearbyServer(server)
        try require(blank.nativeSettings.profiles.count == 1 && blank.activeNativeProfile?.baseURL == server.address,
                    "An untouched fresh draft is replaced without leaving a blank server")
        try require(!SetupReadiness.isImageServer(Data("{}".utf8)) &&
                    SetupReadiness.isImageServer(Data(#"{"system":{"os":"local"},"devices":[]}"#.utf8)),
                    "Only a server status document confirms an image server answered")
    }
}
