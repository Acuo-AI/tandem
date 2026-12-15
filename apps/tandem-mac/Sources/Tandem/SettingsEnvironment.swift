import Foundation

struct SettingsEnvironmentName: Hashable, Sendable {
    let current: String
    let older: String

    init(_ current: String, _ older: String) {
        self.current = current
        self.older = older
    }
}

struct SettingsEnvironmentValue: Equatable, Sendable {
    let value: String
    let name: String
    let current: String

    var isOlderName: Bool { name != current }

    var olderNameNote: String { isOlderName ? ", the older name for \(current)" : "" }

    var subject: String { isOlderName ? name + olderNameNote + "," : name }
}

struct SettingsEnvironment: Sendable {
    static let olderPrefix = "VERA_"
    static let configDirectory = SettingsEnvironmentName("TANDEM_CONFIG_DIR", "VERA_CONFIG_DIR")
    static let names: [SettingsEnvironmentName] = [
        SettingsEnvironmentName("TANDEM_MODEL_BASE", "VERA_MODEL_BASE"),
        SettingsEnvironmentName("TANDEM_MODEL_API_KEY", "VERA_MODEL_API_KEY"),
        SettingsEnvironmentName("TANDEM_MODEL", "VERA_MODEL"),
        SettingsEnvironmentName("TANDEM_CHAT_TEMPLATE_KWARGS", "VERA_CHAT_TEMPLATE_KWARGS"),
        SettingsEnvironmentName("TANDEM_OWNER_NAME", "VERA_OWNER_NAME"),
        SettingsEnvironmentName("TANDEM_ASSISTANT_NAME", "VERA_ASSISTANT_NAME"),
        SettingsEnvironmentName("TANDEM_API_BASE", "VERA_API_BASE"),
        SettingsEnvironmentName("TANDEM_SEARXNG_BASE", "VERA_SEARXNG_BASE"),
        SettingsEnvironmentName("TANDEM_COMFYUI_BASE", "VERA_COMFYUI_BASE"),
        SettingsEnvironmentName("TANDEM_MEMORY_BASE", "VERA_MEMORY_BASE"),
        SettingsEnvironmentName("TANDEM_MEMORY_API_KEY", "VERA_MEMORY_API_KEY"),
        SettingsEnvironmentName("TANDEM_MEMORY_EMBEDDINGS_MODEL", "VERA_MEMORY_EMBEDDINGS_MODEL"),
        SettingsEnvironmentName("TANDEM_MEMORY_EXTRACTION_MODEL", "VERA_MEMORY_EXTRACTION_MODEL"),
        SettingsEnvironmentName("TANDEM_MEMORY_RERANK_MODEL", "VERA_MEMORY_RERANK_MODEL"),
        SettingsEnvironmentName("TANDEM_MEMORY_SIMILARITY_FLOOR", "VERA_MEMORY_SIMILARITY_FLOOR"),
        SettingsEnvironmentName("TANDEM_MEMORY_SIMILARITY_MARGIN", "VERA_MEMORY_SIMILARITY_MARGIN"),
        SettingsEnvironmentName("TANDEM_MEMORY_WORD_LETTERS", "VERA_MEMORY_WORD_LETTERS"),
        SettingsEnvironmentName("TANDEM_VISION_BRIDGE_BASE", "VERA_VISION_BRIDGE_BASE"),
        SettingsEnvironmentName("TANDEM_VISION_BRIDGE_MODEL", "VERA_VISION_BRIDGE_MODEL"),
        SettingsEnvironmentName("TANDEM_VISION_BRIDGE_API_KEY", "VERA_VISION_BRIDGE_API_KEY"),
        SettingsEnvironmentName("TANDEM_CHAT_CONNECT_SECONDS", "VERA_CHAT_CONNECT_SECONDS"),
        SettingsEnvironmentName("TANDEM_CHAT_FIRST_LINE_SECONDS", "VERA_CHAT_FIRST_LINE_SECONDS"),
        SettingsEnvironmentName("TANDEM_CHAT_QUIET_SECONDS", "VERA_CHAT_QUIET_SECONDS"),
        SettingsEnvironmentName("TANDEM_CHAT_WINDOW_MARGIN_TOKENS", "VERA_CHAT_WINDOW_MARGIN_TOKENS"),
        SettingsEnvironmentName("TANDEM_BACKGROUND_CONNECT_SECONDS", "VERA_BACKGROUND_CONNECT_SECONDS"),
        SettingsEnvironmentName("TANDEM_BACKGROUND_FIRST_REPLY_SECONDS", "VERA_BACKGROUND_FIRST_REPLY_SECONDS"),
        SettingsEnvironmentName("TANDEM_BACKGROUND_REPLY_IDLE_SECONDS", "VERA_BACKGROUND_REPLY_IDLE_SECONDS"),
        SettingsEnvironmentName("TANDEM_BACKGROUND_REQUEST_SECONDS", "VERA_BACKGROUND_REQUEST_SECONDS"),
        SettingsEnvironmentName("TANDEM_FOREGROUND_COOLDOWN_SECONDS", "VERA_FOREGROUND_COOLDOWN_SECONDS"),
        SettingsEnvironmentName("TANDEM_COMPACT_ROOM_DIVISOR", "VERA_COMPACT_ROOM_DIVISOR"),
        SettingsEnvironmentName("TANDEM_COMPACT_MOST_TOKENS", "VERA_COMPACT_MOST_TOKENS"),
        SettingsEnvironmentName("TANDEM_COMPACT_IDLE_SECONDS", "VERA_COMPACT_IDLE_SECONDS"),
        SettingsEnvironmentName("TANDEM_COMPACT_KEPT_TOOL_RESULTS", "VERA_COMPACT_KEPT_TOOL_RESULTS"),
        SettingsEnvironmentName("TANDEM_COMPACT_COMPANION_DIVISOR", "VERA_COMPACT_COMPANION_DIVISOR"),
        SettingsEnvironmentName("TANDEM_CLAIM_EARLIER_ACTIONS", "VERA_CLAIM_EARLIER_ACTIONS"),
        SettingsEnvironmentName("TANDEM_CLAIM_ACTION_CHARACTERS", "VERA_CLAIM_ACTION_CHARACTERS"),
        SettingsEnvironmentName("TANDEM_CLAIM_EARLIER_MESSAGES", "VERA_CLAIM_EARLIER_MESSAGES"),
        SettingsEnvironmentName("TANDEM_CLAIM_MESSAGE_CHARACTERS", "VERA_CLAIM_MESSAGE_CHARACTERS"),
        SettingsEnvironmentName("TANDEM_SOURCES_OWN_SHARE_DIVISOR", "VERA_SOURCES_OWN_SHARE_DIVISOR"),
        SettingsEnvironmentName("TANDEM_TURN_CHECKPOINT_GRACE_SECONDS", "VERA_TURN_CHECKPOINT_GRACE_SECONDS"),
        SettingsEnvironmentName("TANDEM_NO_UPDATE", "VERA_NO_UPDATE"),
        configDirectory,
        SettingsEnvironmentName("TANDEM_COMPLETIONS_URL", "VERA_COMPLETIONS_URL"),
        SettingsEnvironmentName("TANDEM_DATA_DIR", "VERA_DATA_DIR"),
        SettingsEnvironmentName("TANDEM_TOOL_EVAL_BASE", "VERA_TOOL_EVAL_BASE"),
        SettingsEnvironmentName("TANDEM_TOOL_EVAL_MODEL", "VERA_TOOL_EVAL_MODEL"),
        SettingsEnvironmentName("TANDEM_TOOL_EVAL_KEY", "VERA_TOOL_EVAL_KEY"),
        SettingsEnvironmentName("TANDEM_TOOL_EVAL_HOME_ADDRESS", "VERA_TOOL_EVAL_HOME_ADDRESS"),
        SettingsEnvironmentName("TANDEM_TOOL_EVAL_HOME_TOKEN_FILE", "VERA_TOOL_EVAL_HOME_TOKEN_FILE"),
        SettingsEnvironmentName("TANDEM_TOOL_EVAL_COMPANION_HISTORY", "VERA_TOOL_EVAL_COMPANION_HISTORY"),
        SettingsEnvironmentName("TANDEM_IMAGE_LIVE_BASE", "VERA_IMAGE_LIVE_BASE"),
        SettingsEnvironmentName("TANDEM_MEMORY_LIVE_BASE", "VERA_MEMORY_LIVE_BASE"),
        SettingsEnvironmentName("TANDEM_MEMORY_LIVE_EMBED", "VERA_MEMORY_LIVE_EMBED"),
        SettingsEnvironmentName("TANDEM_MEMORY_LIVE_KEY", "VERA_MEMORY_LIVE_KEY"),
        SettingsEnvironmentName("TANDEM_MEMORY_LIVE_RERANK", "VERA_MEMORY_LIVE_RERANK"),
        SettingsEnvironmentName("TANDEM_PAGE_FETCH_LIVE_URL", "VERA_PAGE_FETCH_LIVE_URL"),
    ]

    private static let liveCredentialAddresses = [
        "TANDEM_TOOL_EVAL_KEY": "TANDEM_TOOL_EVAL_BASE",
        "TANDEM_TOOL_EVAL_HOME_TOKEN_FILE": "TANDEM_TOOL_EVAL_HOME_ADDRESS",
        "TANDEM_MEMORY_LIVE_KEY": "TANDEM_MEMORY_LIVE_BASE",
    ]

    static let olderNames: [String: String] = Dictionary(
        names.map { ($0.current, $0.older) }, uniquingKeysWith: { first, _ in first })

    static func bothNames(_ current: String) -> [String] {
        [current] + (olderNames[current].map { [$0] } ?? [])
    }

    let values: [String: String]

    init(_ values: [String: String] = ProcessInfo.processInfo.environment) {
        self.values = values
    }

    subscript(current: String) -> SettingsEnvironmentValue? {
        if let value = Self.nonblank(values[current]) {
            return SettingsEnvironmentValue(value: value, name: current, current: current)
        }
        guard let older = Self.olderNames[current], let value = Self.nonblank(values[older]) else { return nil }
        if let address = Self.liveCredentialAddresses[current], let previous = Self.olderNames[address],
           let selected = Self.nonblank(values[address]), let original = Self.nonblank(values[previous]),
           !Self.sameOrigin(selected, original) { return nil }
        return SettingsEnvironmentValue(value: value, name: older, current: current)
    }

    private static func sameOrigin(_ selected: String, _ original: String) -> Bool {
        guard let destination = URL(string: selected.trimmingCharacters(in: .whitespacesAndNewlines)),
              let source = URL(string: original.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = destination.scheme?.lowercased(), scheme == "http" || scheme == "https",
              scheme == source.scheme?.lowercased(), let host = destination.host?.lowercased(),
              !host.isEmpty, host == source.host?.lowercased() else { return false }
        let defaultPort = scheme == "https" ? 443 : 80
        return (destination.port ?? defaultPort) == (source.port ?? defaultPort)
    }

    private static func nonblank(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}

enum SettingsEnvironmentCopy {
    static func setBy(_ read: SettingsEnvironmentValue) -> String {
        "Set by \(read.name) in the environment\(read.olderNameNote). The environment value wins; change it there."
    }

    static func overridesEndpoint(_ read: SettingsEnvironmentValue) -> String {
        "\(read.subject) currently overrides this saved endpoint URL."
    }

    static func selectsModel(_ read: SettingsEnvironmentValue) -> String {
        "\(read.subject) selects the active model. Change that environment value to use the saved choice."
    }

    static func replacesTemplateEntries(_ read: SettingsEnvironmentValue) -> String {
        "\(read.subject) is set and replaces these entries for every request."
    }
}
