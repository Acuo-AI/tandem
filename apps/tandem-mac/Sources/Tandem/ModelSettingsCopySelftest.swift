import Foundation

@MainActor
extension SelfTest {
    static func runModelSettingsCopy() async throws {
        let require = NativeTaskFixture.require
        let banned = ["identifier", "probed", "runtime", "routed", "/v1 model endpoint", "model id", "discover", "capability profile", "tool calls", "\u{2014}"]
        let states: [ModelDiscoveryState] = [.idle, .loading, .models(["a"]), .models(["a", "b", "c"]), .empty,
                                             .noUsableModels, .authenticationFailed, .networkFailed, .malformed]
        let messages = states.compactMap { ModelSettingsCopy.discoveryMessage($0) }
        for failure in [ModelDiscoveryState.authenticationFailed, .networkFailed, .failed("internal detail")] {
            let recovery = ModelSettingsCopy.discoveryMessage(failure, inSetup: true) ?? ""
            try require(recovery.lowercased().contains("go back") && !recovery.contains("internal detail"),
                        "Failed setup checks explain how to correct the connection")
        }
        try require(messages.count == states.count - 1, "Every state but idle shows a line")
        for text in ModelSettingsCopy.fixedStrings + messages {
            let lowered = text.lowercased()
            for word in banned {
                try require(!lowered.contains(word), "Endpoints and model copy never says '\(word)': \(text)")
            }
        }
        try require(ModelSettingsCopy.savedWithoutModel == "Saved. Add a model server and choose a model to start chatting.",
                    "The save line reads plainly: \(ModelSettingsCopy.savedWithoutModel)")
        try require(ModelSettingsCopy.discoveryMessage(.models(["a"])) == "Loaded 1 model", "One model reads singular")
        try require(ModelSettingsCopy.discoveryMessage(.models(["a", "b", "c"])) == "Loaded 3 models", "Three models read plural")
        try require(ModelSettingsCopy.discoveryMessage(.loading) == "Loading models…", "Loading reads plainly")
        try require(ModelSettingsCopy.noEndpoint == "Add a model server to begin." && ModelSettingsCopy.endpointFirst == "Add a model server first."
                        && ModelSettingsCopy.chooseModel == "Choose a model to see what it can do." && ModelSettingsCopy.looking == "Looking for models…"
                        && ModelSettingsCopy.usesTools == "Can use tools",
                    "The empty states, the refresh button and the switch read plainly")
        let exact: [(ModelDiscoveryState, String)] = [
            (.empty, "This server has no models yet. Load a chat model on the server, then refresh the list."),
            (.noUsableModels, "Tandem couldn’t find model names in the list. Check the server or try another address."),
            (.authenticationFailed, "The server didn’t accept the API key. Check the key and try again."),
            (.networkFailed, "Can’t reach the server. Check the address and your network, then try again."),
            (.malformed, "Tandem couldn’t read the model list. Check that the server supports the OpenAI API and try again."),
            (.failed("The server said no."), "The server said no."),
        ]
        for (state, text) in exact {
            try require(ModelSettingsCopy.discoveryMessage(state) == text, "Each model list state shows its own line: \(text)")
        }
        let search = NativeChatToolCatalog.tools(tandemAPIConfigured: false).first { $0.id == NativeWebTools.searchToolID }
        try require(search?.summary == "Searches the web and answers with sources.", "Web search says what it does: \(search?.summary ?? "missing")")
        try require(ModelSettingsCopy.setupGuideTip == "You can return to setup at any time. Your saved servers, prompt, tools and chat history stay in place."
                        && ModelSettingsCopy.setupNote == "Only enter an API key if your server needs one. Tandem saves it in your Mac’s keychain.",
                    "The setup guide note on the tab and the note kept in the setup guide read as written")
        try require(ModelSettingsCopy.discoveryMessage(.idle) == nil, "Idle shows nothing on the face of the tab")
        print("  model settings copy OK (plain placeholders, tips, save line and loading lines)")
    }
}
