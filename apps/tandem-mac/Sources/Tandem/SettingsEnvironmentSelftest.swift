import Foundation

@MainActor
extension SelfTest {
    static func runSettingsEnvironment() throws {
        let require = NativeTaskFixture.require
        try settingsEnvironmentTable(require)
        try settingsEnvironmentReads(require)
        try settingsEnvironmentSites(require)
        try settingsEnvironmentCopy(require)
        try settingsEnvironmentRefusal(require)
    }

    private static func settingsEnvironmentTable(_ require: (Bool, String) throws -> Void) throws {
        let names = SettingsEnvironment.names
        try require(names.count == 42, "settings environment: the table holds 42 pairs, found \(names.count)")
        try require(names.allSatisfy { $0.older.hasPrefix("VERA_") && $0.current == "TANDEM_" + String($0.older.dropFirst("VERA_".count)) },
                    "settings environment: every older name starts VERA_ and its new name swaps in TANDEM_")
        try require(Set(names.map(\.current)).count == names.count && Set(names.map(\.older)).count == names.count
                        && Set(names.map(\.current)).isDisjoint(with: names.map(\.older)),
                    "settings environment: no name appears twice")
        try require(SettingsEnvironment.olderNames.count == names.count, "settings environment: every pair is looked up by its new name")
    }

    private static func settingsEnvironmentReads(_ require: (Bool, String) throws -> Void) throws {
        for pair in SettingsEnvironment.names {
            let current = pair.current
            let older = pair.older
            try require(SettingsEnvironment([current: "new value"])[current] == SettingsEnvironmentValue(value: "new value", name: current, current: current),
                        "settings environment: \(current) alone is read from \(current)")
            let fromOlder = SettingsEnvironment([older: "old value"])[current]
            try require(fromOlder == SettingsEnvironmentValue(value: "old value", name: older, current: current) && fromOlder?.isOlderName == true,
                        "settings environment: \(older) alone is read from \(older)")
            try require(SettingsEnvironment([current: "new value", older: "old value"])[current]
                            == SettingsEnvironmentValue(value: "new value", name: current, current: current),
                        "settings environment: \(current) wins over \(older)")
            for blank in ["", " ", "   ", " \t\n"] {
                try require(SettingsEnvironment([current: blank, older: "old value"])[current]
                                == SettingsEnvironmentValue(value: "old value", name: older, current: current),
                            "settings environment: a blank \(current) falls back to \(older)")
                try require(SettingsEnvironment([current: blank, older: blank])[current] == nil,
                            "settings environment: \(current) and \(older) both blank is unset")
                try require(SettingsEnvironment([older: blank])[current] == nil,
                            "settings environment: a blank \(older) alone is unset")
            }
            try require(SettingsEnvironment([:])[current] == nil, "settings environment: \(current) unset is unset")
            try require(SettingsEnvironment([current: " padded "])[current]?.value == " padded ",
                        "settings environment: \(current) keeps its value as written")
        }
        let completions = "VERA_COMPLETIONS_URL"
        try require(!SettingsEnvironment.names.contains { $0.current == completions || $0.older == completions || $0.current == "TANDEM_COMPLETIONS_URL" }
                        && ConfigStore.envNames["completions_url"] == completions,
                    "settings environment: \(completions) keeps its one name")
        try require(SettingsEnvironment(["TANDEM_COMPLETIONS_URL": "http://new.example/v1/chat/completions"])[completions] == nil
                        && SettingsEnvironment([completions: "http://old.example/v1/chat/completions"])[completions]?.name == completions,
                    "settings environment: \(completions) is read only under that name")
    }

    private static func settingsEnvironmentSites(_ require: (Bool, String) throws -> Void) throws {
        func older(_ current: String) -> String { SettingsEnvironment.olderNames[current] ?? current }
        try require(TandemAPIClient.environmentRemote(["VERA_API_BASE": ""]) == ""
                        && TandemAPIClient.environmentRemote(["TANDEM_API_BASE": ""]) == ""
                        && TandemAPIClient.environmentRemote(["TANDEM_API_BASE": " ", "VERA_API_BASE": ""]) == ""
                        && TandemAPIClient.environmentRemote(["TANDEM_API_BASE": "", "VERA_API_BASE": "http://old.example"]) == "http://old.example"
                        && TandemAPIClient.environmentRemote([:]) == nil
                        && TandemAPIClient.environmentRemote(["VERA_API_BASE": "   "]) == nil
                        && TandemAPIClient.environmentRemote(["TANDEM_API_BASE": " \t"]) == nil,
                    "settings environment: an empty server address in the environment still turns off the saved one, under either name")
        try require(TandemAPIClient.effectiveBase(mode: nil, remote: TandemAPIClient.environmentRemote(["VERA_API_BASE": ""]) ?? "http://saved.example", port: 8089) == nil,
                    "settings environment: an empty VERA_API_BASE keeps the saved server address off")
        let chat = NativeChatTransportLimits(environment: [
            older(NativeChatTransportLimits.connectSetting): "4",
            NativeChatTransportLimits.quietSetting: "75", older(NativeChatTransportLimits.quietSetting): "9",
        ])
        try require(chat.connect == 4 && chat.quiet == 75 && chat.firstLine == NativeChatTransportLimits.defaultFirstLineSeconds,
                    "settings environment: chat request limits read both names")
        let timing = NativeTaskTransportLimits(environment: [
            older(NativeTaskTransportLimits.connectAndSendSetting): "4",
            NativeTaskTransportLimits.requestSetting: "900", older(NativeTaskTransportLimits.requestSetting): "5",
        ])
        try require(timing.connectAndSend == 4 && timing.request == 900, "settings environment: request timing reads both names")
        let claim = NativeClaimContextLimits(environment: [
            older(NativeClaimContextLimits.actionsSetting): "12", NativeClaimContextLimits.messagesSetting: "3",
            older(NativeClaimContextLimits.messagesSetting): "7",
        ])
        try require(claim.actions == 12 && claim.messages == 3, "settings environment: claim limits read both names")
        try require(NativeChatBudget.configured(NativeChatBudget.compactRoomDivisorSetting, 2, [older(NativeChatBudget.compactRoomDivisorSetting): "3"]) == 3
                        && NativeChatBudget.configured(NativeChatBudget.compactRoomDivisorSetting, 2,
                                                       [NativeChatBudget.compactRoomDivisorSetting: "4", older(NativeChatBudget.compactRoomDivisorSetting): "3"]) == 4,
                    "settings environment: compaction numbers read both names")
        try require(NativeMemoryRetrievalLimits.configured(NativeMemoryRetrievalLimits.similarityFloorSetting, 0.45,
                                                           [older(NativeMemoryRetrievalLimits.similarityFloorSetting): "0.5"]) == 0.5,
                    "settings environment: the memory similarity floor reads the older name")
        let discovery = NativeChatConfigurationResolver.discovery(profile: nil, apiKey: "saved-key", environment: [
            "VERA_MODEL_BASE": "https://old.example/v1", "TANDEM_MODEL_API_KEY": "new-key", "VERA_MODEL_API_KEY": "old-key",
        ])
        try require(discovery == NativeDiscoveryConfiguration(baseURL: "https://old.example/v1", apiKey: "new-key"),
                    "settings environment: model discovery reads both names: \(discovery)")
        let bridge = VisionBridgeConfig.resolve(settings: nil, apiKey: nil, environment: [
            "VERA_VISION_BRIDGE_BASE": "https://old.example/v1", "TANDEM_VISION_BRIDGE_MODEL": "new-model",
            "VERA_VISION_BRIDGE_MODEL": "old-model", "TANDEM_VISION_BRIDGE_API_KEY": " ", "VERA_VISION_BRIDGE_API_KEY": "old-key",
        ])
        try require(bridge?.baseURL.host == "old.example" && bridge?.model == "new-model" && bridge?.apiKey == "old-key",
                    "settings environment: the vision bridge reads both names")
        let memory = NativeMemoryEndpointConfig.resolve(endpoint: .fresh, memory: .fresh, apiKey: "", environment: [
            "VERA_MEMORY_BASE": "https://old.example/v1", "TANDEM_MEMORY_RERANK_MODEL": "new-rerank",
            "VERA_MEMORY_RERANK_MODEL": "old-rerank", "TANDEM_MEMORY_API_KEY": "  ", "VERA_MEMORY_API_KEY": "old-key",
        ])
        try require(memory?.baseURL.host == "old.example" && memory?.rerankModel == "new-rerank" && memory?.apiKey == "old-key",
                    "settings environment: the memory endpoint reads both names")
    }

    private static func settingsEnvironmentCopy(_ require: (Bool, String) throws -> Void) throws {
        func read(_ values: [String: String], _ current: String) throws -> SettingsEnvironmentValue {
            guard let value = SettingsEnvironment(values)[current] else {
                throw NativeTaskFixture.Failure.assertion("settings environment: \(current) was not read")
            }
            return value
        }
        let newBase = try read(["TANDEM_MODEL_BASE": "http://new.example/v1"], "TANDEM_MODEL_BASE")
        let oldBase = try read(["VERA_MODEL_BASE": "http://old.example/v1"], "TANDEM_MODEL_BASE")
        try require(SettingsEnvironmentCopy.setBy(newBase)
                        == "Set by TANDEM_MODEL_BASE in the environment. The environment value wins; change it there."
                        && SettingsEnvironmentCopy.setBy(oldBase)
                        == "Set by VERA_MODEL_BASE in the environment, the older name for TANDEM_MODEL_BASE. The environment value wins; change it there.",
                    "settings environment: the info tip names the variable that set the value")
        try require(SettingsEnvironmentCopy.overridesEndpoint(newBase) == "TANDEM_MODEL_BASE currently overrides this saved endpoint URL."
                        && SettingsEnvironmentCopy.overridesEndpoint(oldBase)
                        == "VERA_MODEL_BASE, the older name for TANDEM_MODEL_BASE, currently overrides this saved endpoint URL.",
                    "settings environment: the endpoint note names the variable that set the address")
        let newModel = try read(["TANDEM_MODEL": "new-model"], "TANDEM_MODEL")
        let oldModel = try read(["VERA_MODEL": "old-model"], "TANDEM_MODEL")
        try require(SettingsEnvironmentCopy.selectsModel(newModel)
                        == "TANDEM_MODEL selects the active model. Change that environment value to use the saved choice."
                        && SettingsEnvironmentCopy.selectsModel(oldModel)
                        == "VERA_MODEL, the older name for TANDEM_MODEL, selects the active model. Change that environment value to use the saved choice.",
                    "settings environment: the model note names the variable that set the model")
        let newKwargs = try read(["TANDEM_CHAT_TEMPLATE_KWARGS": "{}"], "TANDEM_CHAT_TEMPLATE_KWARGS")
        let oldKwargs = try read(["VERA_CHAT_TEMPLATE_KWARGS": "{}"], "TANDEM_CHAT_TEMPLATE_KWARGS")
        try require(SettingsEnvironmentCopy.replacesTemplateEntries(newKwargs)
                        == "TANDEM_CHAT_TEMPLATE_KWARGS is set and replaces these entries for every request."
                        && SettingsEnvironmentCopy.replacesTemplateEntries(oldKwargs)
                        == "VERA_CHAT_TEMPLATE_KWARGS, the older name for TANDEM_CHAT_TEMPLATE_KWARGS, is set and replaces these entries for every request.",
                    "settings environment: the custom parameters note names the variable that replaces them")
    }

    private static func settingsEnvironmentRefusal(_ require: (Bool, String) throws -> Void) throws {
        let endpoints = ["TANDEM_MODEL_BASE", "TANDEM_API_BASE", NativeWebSearch.envName, NativeImageTools.envName,
                         "TANDEM_MEMORY_BASE", "TANDEM_VISION_BRIDGE_BASE"]
        for current in endpoints {
            guard let older = SettingsEnvironment.olderNames[current] else {
                throw NativeTaskFixture.Failure.assertion("settings environment: \(current) has no older name")
            }
            for name in [current, older] {
                try require(NativeToolEvalIsolation.liveRefusal([name: "http://endpoint.example/v1"]) == name,
                            "settings environment: the live evaluation refuses when \(name) is set")
                try require(NativeToolEvalIsolation.liveRefusal([name: "  "]) == nil,
                            "settings environment: a blank \(name) does not stop the live evaluation")
            }
        }
        for name in ["VERA_COMPLETIONS_URL", "VERA_DATA_DIR"] {
            try require(NativeToolEvalIsolation.liveRefusal([name: "x"]) == name,
                        "settings environment: the live evaluation still refuses when \(name) is set")
        }
    }
}
