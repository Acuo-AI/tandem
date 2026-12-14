import Foundation

enum NativeToolEvalBusyHome {
    typealias H = NativeToolEvalHomeAssistant

    static let caseID = "service_question_full_budget"
    static let overviewName = "ha_get_overview"
    static let searchName = "ha_search"
    static let appsName = "hassio_get_apps"
    static let templateName = "render_template"
    static let updatesName = "ha_get_updates"

    static let overview = "Overview: 142 entities in 9 areas. Zigbee bridge: warning, 3 devices have not reported for 6 hours. Litter box: error state since 07:40. Automations: 2 reported errors today. Updates: some apps report new versions."
    static let apps = "Installed apps: Zigbee2MQTT 1.40.1 (a newer version is available), Mosquitto broker 6.4, File editor 5.8."
    static let updates = "Pending updates: Zigbee2MQTT 1.41.0 and Home Assistant Core 2026.12.2."
    static let template = "Rendered: 2 entities are unavailable. The Zigbee bridge log shows a coordinator timeout at 07:38."

    static func found(_ query: String) -> String {
        "Search results for '\(query)': Litter Box (sensor, state: error), Zigbee Bridge (binary_sensor, state: problem), Morning Lights automation (last run: error), Garage Motion (sensor, state: unavailable)."
    }

    static let added: [NativeMCPDiscoveredTool] = [
        H.tool(overviewName, "Gets an overview of the whole home: areas, entity counts and anything reporting a problem.", H.schema([:]), read: true),
        H.tool(searchName, "Searches entities, devices and automations by name or state.", H.schema(["query": H.string], required: ["query"]), read: true),
        H.tool(appsName, "Lists installed apps and their versions.", H.schema([:]), read: true),
        H.tool(templateName, "Renders a template against the current state and returns the result.",
               H.schema(["template": H.string], required: ["template"]), read: true),
        H.tool(updatesName, "Lists pending updates.", H.schema([:]), read: true),
    ]

    static var tools: [NativeMCPDiscoveredTool] { H.tools + added }
    static var readNames: [String] { tools.filter { $0.hints.readOnly == true }.map(\.name) }

    static var configuration: NativeMCPServerConfiguration? {
        try? NativeMCPServerConfiguration(id: H.serverID, name: H.name, endpoint: H.endpoint, readTools: Set(readNames),
                                          actTools: Set(H.changeNames), scopes: ["focused"])
    }

    static var enabledIDs: Set<String> {
        guard let configuration else { return [] }
        return Set(tools.map { configuration.toolID($0.name) })
    }

    static func reply(_ name: String, _ arguments: [String: NativeJSONValue]) -> NativeJSONValue {
        switch name {
        case overviewName: return H.text(overview)
        case appsName: return H.text(apps)
        case updatesName: return H.text(updates)
        case templateName: return H.text(template)
        case searchName:
            if case .string(let query)? = arguments["query"] { return H.text(found(query)) }
            return H.text(found(""))
        default: return H.reply(name, arguments)
        }
    }

    @MainActor
    static func connected(_ connection: NativeToolEvalHomeConnection) async -> NativeMCPManager? {
        guard let server = configuration else { return nil }
        let manager = NativeMCPManager(servers: [server], enabled: enabledIDs, factory: { _ in connection })
        await manager.connect(server.id)
        guard manager.servers.count == 1, manager.servers.allSatisfy(\.connected) else { return nil }
        return manager
    }
}
