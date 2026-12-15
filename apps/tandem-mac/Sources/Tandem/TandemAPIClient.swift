import Foundation

struct TandemAPIClient: Sendable {
    let base: URL
    var model: String = ""

    static func effectiveBase(mode: String?, remote: String?, port: Int) -> URL? {
        let trimmedRemote = remote?.trimmingCharacters(in: .whitespaces)
        let hasRemote = (trimmedRemote?.isEmpty == false)
        let resolved = mode ?? (hasRemote ? "remote" : "off")
        switch resolved {
        case "local": return URL(string: "http://127.0.0.1:\(port)")
        case "off": return nil
        default: return hasRemote ? URL(string: trimmedRemote!) : nil
        }
    }

    static func environmentRemote(_ environment: [String: String]) -> String? {
        if let read = SettingsEnvironment(environment)["TANDEM_API_BASE"] { return read.value }
        return SettingsEnvironment.bothNames("TANDEM_API_BASE").contains { environment[$0] == "" } ? "" : nil
    }

    static func resolvedBase() -> URL? {
        let file = ConfigFile.read()
        let remote = environmentRemote(ProcessInfo.processInfo.environment) ?? file["tandem_api_base"] as? String
        let port = (file["engine_port"] as? Int)
            ?? Int((file["engine_port"] as? String)?.trimmingCharacters(in: .whitespaces) ?? "")
            ?? 8089
        return effectiveBase(mode: file["engine_mode"] as? String, remote: remote, port: port)
    }

    static func resolved(model: String = "") -> TandemAPIClient? {
        resolvedBase().map { TandemAPIClient(base: $0, model: model) }
    }
}
