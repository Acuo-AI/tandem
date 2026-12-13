import Foundation

@MainActor
enum ModelChoiceSaveSelftest {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    final class Disk: @unchecked Sendable {
        var saved: [String: Any] = [:]
        var refuses = false
    }

    struct Refused: Error {}

    static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(description: message) }
    }

    static func run() throws {
        let disk = Disk()
        func store() -> ConfigStore {
            ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { disk.saved },
                        writeConfiguration: { value in
                            if disk.refuses { throw Refused() }
                            disk.saved = value
                        })
        }

        let first = store()
        first.addNativeProfile()
        first.cacheDiscoveredModels(["garden-small", "garden-large"])
        try first.save()
        try require(store().activeNativeProfile?.discoveredModels == ["garden-large", "garden-small"]
                    && store().activeNativeProfile?.selectedModel == "garden-large",
                    "model choice: the scratch settings hold an endpoint with two models and the first one chosen")
        disk.saved["unrelated_saved"] = "kept"

        try first.chooseNativeModel("garden-small")
        try require(store().activeNativeProfile?.selectedModel == "garden-small" && disk.saved["model"] as? String == "garden-small",
                    "model choice: a chosen model is on disk at once, so quitting and reopening keeps it")
        try require(disk.saved["unrelated_saved"] as? String == "kept",
                    "model choice: everything else already on disk is left as it was")
        let held = (first.raw["native_chat"] as? [String: Any])?["profiles"] as? [[String: Any]]
        try require(first.raw["model"] as? String == "garden-small" && held?.first?["selectedModel"] as? String == "garden-small",
                    "model choice: the settings the app writes back later hold the chosen model, so a later change can't restore the old one")

        try first.chooseNativeModel("garden-large")
        try require(store().activeNativeProfile?.selectedModel == "garden-large",
                    "model choice: choosing again replaces the saved model")
        try first.chooseNativeModel("garden-small")

        let savedPrompt = store().nativeSettings.systemPrompt
        first.systemPromptBinding().wrappedValue = "An unsaved draft prompt."
        first.updateCapability(model: "garden-small") { $0.supportsTools = !$0.supportsTools }
        let savedOverrides = store().nativeSettings.capabilityOverrides
        first["appearance"] = "light"
        try first.chooseNativeModel("garden-large")
        let reopened = store()
        try require(reopened.activeNativeProfile?.selectedModel == "garden-large"
                    && reopened.nativeSettings.systemPrompt == savedPrompt
                    && reopened.nativeSettings.capabilityOverrides == savedOverrides
                    && disk.saved["appearance"] == nil,
                    "model choice: choosing a model writes only the model, never an unsaved edit on this tab or another")
        try require(first.nativeSettings.systemPrompt == "An unsaved draft prompt." && first.nativeSettings.capabilityOverrides != savedOverrides
                    && first["appearance"] == "light",
                    "model choice: the unsaved edits stay pending until Save")
        try first.chooseNativeModel("garden-small")

        disk.refuses = true
        var reported = false
        do { try first.chooseNativeModel("garden-large") } catch { reported = true }
        try require(reported && first.activeNativeProfile?.selectedModel == "garden-large",
                    "model choice: a choice that can't be written is reported and stays chosen for now")
        disk.refuses = false
        try require(store().activeNativeProfile?.selectedModel == "garden-small",
                    "model choice: a refused write leaves the last saved model on disk")
    }
}
