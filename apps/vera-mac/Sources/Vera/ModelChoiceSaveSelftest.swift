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
        try require(store().activeNativeProfile?.discoveredModels == ["garden-small", "garden-large"],
                    "model choice: the scratch settings hold an endpoint with two models")

        try first.chooseNativeModel("garden-large")
        try require(store().activeNativeProfile?.selectedModel == "garden-large",
                    "model choice: a chosen model is on disk at once, so quitting and reopening keeps it")

        try first.chooseNativeModel("garden-small")
        try require(store().activeNativeProfile?.selectedModel == "garden-small",
                    "model choice: choosing again replaces the saved model")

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
