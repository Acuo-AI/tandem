import Foundation

struct SettingsEnvironmentValue: Equatable, Sendable {
    let value: String
    let name: String
}

struct SettingsEnvironment: Sendable {
    let values: [String: String]

    init(_ values: [String: String] = ProcessInfo.processInfo.environment) {
        self.values = values
    }

    subscript(name: String) -> SettingsEnvironmentValue? {
        guard let value = values[name], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return SettingsEnvironmentValue(value: value, name: name)
    }
}

enum SettingsEnvironmentCopy {
    static func setBy(_ read: SettingsEnvironmentValue) -> String {
        "Set by \(read.name) in the environment. Change it there to use a different value."
    }

    static func overridesEndpoint(_ read: SettingsEnvironmentValue) -> String {
        "\(read.name) currently overrides this saved endpoint URL."
    }

    static func selectsModel(_ read: SettingsEnvironmentValue) -> String {
        "\(read.name) selects the active model. Change that environment value to use the saved choice."
    }

    static func replacesTemplateEntries(_ read: SettingsEnvironmentValue) -> String {
        "\(read.name) is set and replaces these entries for every request."
    }
}
