import Foundation

@MainActor
extension SelfTest {
    static func runSettingsEnvironment() throws {
        let require = NativeTaskFixture.require
        for key in ["TANDEM_MODEL", "TANDEM_CONFIG_DIR", "TANDEM_ASSISTANT_NAME", "TANDEM_TOOL_EVAL_KEY", "TANDEM_MEMORY_LIVE_KEY"] {
            try require(SettingsEnvironment([key: "value"])[key] == SettingsEnvironmentValue(value: "value", name: key),
                        "The selected setting returns its own value")
            try require(SettingsEnvironment(["OTHER_" + key: "value"])[key] == nil, "A different setting cannot supply a value")
            for blank in ["", " ", "\t\n"] {
                try require(SettingsEnvironment([key: blank])[key] == nil, "Blank values are ignored")
            }
        }
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        let url = "https://current.example/v1/chat/completions"
        try require(config.serviceAddress("completions_url", environment: ["TANDEM_COMPLETIONS_URL": url]) == url, "The configured completions URL applies")
        try settingsEnvironmentSites(require)
        try settingsEnvironmentCopy(require)
        for key in ["TANDEM_MEMORY_LIVE_BASE", "TANDEM_IMAGE_LIVE_BASE", "TANDEM_PAGE_FETCH_LIVE_URL"] {
            try require(OutboundGuard.optInHosts([key: "https://current.example/v1"]) == ["current.example"], "Only the configured host is allowed")
            try require(OutboundGuard.optInHosts([key: "invalid"]).isEmpty, "An invalid address cannot authorize a host")
        }
        let environment = ["TANDEM_TOOL_EVAL_BASE": "https://model.example/v1", "TANDEM_TOOL_EVAL_HOME_ADDRESS": "http://house.example/api/mcp",
                           "TANDEM_TOOL_EVAL_COMPANION_HISTORY": "/eval/current.json"]
        try require(OutboundGuard.evaluationHosts(environment) == ["model.example", "house.example"]
                    && NativeToolEvalHome.refusal([], environment: environment) != nil
                    && NativeToolEvalCompanionResearch.historyFile(environment)?.path == "/eval/current.json",
                    "The tool evaluation reads the supplied settings and keeps home runs separate")
        for name in ["TANDEM_COMPLETIONS_URL", "TANDEM_DATA_DIR", "TANDEM_MODEL_BASE", "TANDEM_API_BASE", NativeWebSearch.envName,
                     NativeImageTools.envName, "TANDEM_MEMORY_BASE", "TANDEM_VISION_BRIDGE_BASE"] {
            try require(NativeToolEvalIsolation.liveRefusal([name: "http://endpoint.example/v1"]) == name
                        && NativeToolEvalIsolation.liveRefusal([name: "  "]) == nil, "Live checks detect a configured endpoint")
        }
    }

    private static func settingsEnvironmentSites(_ require: (Bool, String) throws -> Void) throws {
        try require(TandemAPIClient.environmentRemote(["TANDEM_API_BASE": ""]) == ""
                    && TandemAPIClient.environmentRemote([:]) == nil
                    && TandemAPIClient.environmentRemote(["TANDEM_API_BASE": " \t"]) == nil,
                    "An empty server address disables the saved address")
        try require(TandemAPIClient.effectiveBase(mode: nil, remote: TandemAPIClient.environmentRemote(["TANDEM_API_BASE": ""]) ?? "http://saved.example", port: 8089) == nil,
                    "An empty address keeps the saved server off")
        let chat = NativeChatTransportLimits(environment: [NativeChatTransportLimits.connectSetting: "4", NativeChatTransportLimits.quietSetting: "75"])
        try require(chat.connect == 4 && chat.quiet == 75 && chat.firstLine == NativeChatTransportLimits.defaultFirstLineSeconds, "Chat request limits")
        let timing = NativeTaskTransportLimits(environment: [NativeTaskTransportLimits.connectAndSendSetting: "4", NativeTaskTransportLimits.requestSetting: "900"])
        try require(timing.connectAndSend == 4 && timing.request == 900, "Request timing")
        let claim = NativeClaimContextLimits(environment: [NativeClaimContextLimits.actionsSetting: "12", NativeClaimContextLimits.messagesSetting: "3"])
        try require(claim.actions == 12 && claim.messages == 3, "Claim limits")
        try require(NativeChatBudget.configured(NativeChatBudget.compactRoomDivisorSetting, 2, [NativeChatBudget.compactRoomDivisorSetting: "3"]) == 3,
                    "Compaction limits")
        try require(NativeMemoryRetrievalLimits.configured(NativeMemoryRetrievalLimits.similarityFloorSetting, 0.45,
                                                           [NativeMemoryRetrievalLimits.similarityFloorSetting: "0.5"]) == 0.5,
                    "Memory similarity floor")
        let discovery = NativeChatConfigurationResolver.discovery(profile: nil, apiKey: "saved-key", environment: [
            "TANDEM_MODEL_BASE": "https://model.example/v1", "TANDEM_MODEL_API_KEY": "new-key",
        ])
        try require(discovery == NativeDiscoveryConfiguration(baseURL: "https://model.example/v1", apiKey: "new-key"), "Model discovery")
        let bridge = VisionBridgeConfig.resolve(settings: nil, apiKey: nil, environment: [
            "TANDEM_VISION_BRIDGE_BASE": "https://vision.example/v1", "TANDEM_VISION_BRIDGE_MODEL": "new-model", "TANDEM_VISION_BRIDGE_API_KEY": "key",
        ])
        try require(bridge?.baseURL.host == "vision.example" && bridge?.model == "new-model" && bridge?.apiKey == "key", "Vision bridge configuration")
        let memory = NativeMemoryEndpointConfig.resolve(endpoint: .fresh, memory: .fresh, apiKey: "", environment: [
            "TANDEM_MEMORY_BASE": "https://memory.example/v1", "TANDEM_MEMORY_RERANK_MODEL": "new-rerank", "TANDEM_MEMORY_API_KEY": "key",
        ])
        try require(memory?.baseURL.host == "memory.example" && memory?.rerankModel == "new-rerank" && memory?.apiKey == "key", "Memory configuration")
    }

    private static func settingsEnvironmentCopy(_ require: (Bool, String) throws -> Void) throws {
        func read(_ values: [String: String], _ current: String) throws -> SettingsEnvironmentValue {
            guard let value = SettingsEnvironment(values)[current] else {
                throw NativeTaskFixture.Failure.assertion("settings environment: \(current) was not read")
            }
            return value
        }
        let newBase = try read(["TANDEM_MODEL_BASE": "http://new.example/v1"], "TANDEM_MODEL_BASE")
        try require(SettingsEnvironmentCopy.setBy(newBase)
                        == "Set by TANDEM_MODEL_BASE in the environment. Change it there to use a different value.",
                    "settings environment: the info tip names the variable that set the value")
        try require(SettingsEnvironmentCopy.overridesEndpoint(newBase) == "TANDEM_MODEL_BASE currently overrides this saved endpoint URL.",
                    "settings environment: the endpoint note names the variable that set the address")
        let newModel = try read(["TANDEM_MODEL": "new-model"], "TANDEM_MODEL")
        try require(SettingsEnvironmentCopy.selectsModel(newModel)
                        == "TANDEM_MODEL selects the active model. Change that environment value to use the saved choice.",
                    "settings environment: the model note names the variable that set the model")
        let newKwargs = try read(["TANDEM_CHAT_TEMPLATE_KWARGS": "{}"], "TANDEM_CHAT_TEMPLATE_KWARGS")
        try require(SettingsEnvironmentCopy.replacesTemplateEntries(newKwargs)
                        == "TANDEM_CHAT_TEMPLATE_KWARGS is set and replaces these entries for every request.",
                    "settings environment: the custom parameters note names the variable that replaces them")
    }
}
