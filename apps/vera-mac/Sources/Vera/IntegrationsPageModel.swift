import Foundation

enum IntegrationsPageModel {
    static let contentWidth: CGFloat = 728
    static let twoColumnWidth: CGFloat = 660
    static let headerRowWidth: CGFloat = 520
    static let detailHeight: CGFloat = 520
    static let foldAfter = 6
    static let subtitle = "Connect the services {name} can use."
    static let noMatch = "Nothing matches."
    static let installedTitle = "Installed"
    static let emptyTitle = "Nothing installed yet."
    static let seeAll = "See all"
    static let showFewer = "Show fewer"
    static let reconnect = "Reconnect"
    static let added = "Added"
    static let failed = "Couldn't connect"
    static let connectorKind = "Connector"

    struct Section: Identifiable, Equatable {
        let title: String
        let entries: [NativeMCPStarterEntry]
        var id: String { title }
    }

    enum Trailing: Equatable {
        case install
        case added
    }

    enum MenuAction: String, CaseIterable, Identifiable {
        case open, manage, connect, signIn, cancel, disconnect, remove
        var id: Self { self }
        var title: String {
            switch self {
            case .open: return "Open"
            case .manage: return "Manage…"
            case .connect: return "Turn on"
            case .signIn: return "Sign in"
            case .cancel: return "Cancel connection"
            case .disconnect: return "Turn off"
            case .remove: return "Remove…"
            }
        }
        var symbol: String {
            switch self {
            case .open: return "arrow.up.right"
            case .manage: return "slider.horizontal.3"
            case .connect: return "power"
            case .signIn: return "person.badge.key"
            case .cancel: return "xmark"
            case .disconnect: return "power"
            case .remove: return "trash"
            }
        }
    }

    struct Connection: Equatable {
        var authentication: NativeMCPServerConfiguration.Authentication
        var connected = false
        var connecting = false
        var signingIn = false
        var reconnecting = false
        var kept = false

        var on: Bool { connected || connecting || signingIn || reconnecting }

        var action: MenuAction {
            guard on else { return authentication == .oauth ? .signIn : .connect }
            return !kept && (connecting || signingIn) ? .cancel : .disconnect
        }
    }

    static func menu(_ connection: Connection) -> [MenuAction] { [.open, .manage, connection.action, .remove] }

    static func columns(for width: CGFloat) -> Int { width >= twoColumnWidth ? 2 : 1 }

    static func sections(_ entries: [NativeMCPStarterEntry]) -> [Section] {
        var order: [String] = []
        for entry in entries where !order.contains(entry.category) { order.append(entry.category) }
        return order.map { title in Section(title: title, entries: entries.filter { $0.category == title }) }
    }

    static func shown(_ section: Section, expanded: Bool) -> [NativeMCPStarterEntry] {
        expanded ? section.entries : Array(section.entries.prefix(foldAfter))
    }

    static func folds(_ section: Section) -> Bool { section.entries.count > foldAfter }

    static func installed(_ entry: NativeMCPStarterEntry, in servers: [NativeMCPServerState]) -> [NativeMCPServerState] {
        servers.filter { entry.matches($0.configuration) }
    }

    static func trailing(_ entry: NativeMCPStarterEntry, in servers: [NativeMCPServerState]) -> Trailing {
        installed(entry, in: servers).isEmpty ? .install : .added
    }

    static func entry(for server: NativeMCPServerState, in entries: [NativeMCPStarterEntry]) -> NativeMCPStarterEntry? {
        entries.first { $0.matches(server.configuration) }
    }

    static func matching(_ servers: [NativeMCPServerState], entries: [NativeMCPStarterEntry], query: String) -> [NativeMCPServerState] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return servers }
        return servers.filter { server in
            let listed = entry(for: server, in: entries)
            return [server.configuration.name, server.configuration.publisher ?? listed?.publisher ?? "", listed?.description ?? "", listed?.category ?? ""]
                .contains { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    static let quietStatuses: Set<String> = ["Not connected", "Refreshing sign-in", NativeMCPManager.tokenUnremoved, NativeMCPManager.disconnectUnsaved]

    static func broken(_ server: NativeMCPServerState, _ connection: Connection) -> Bool {
        guard !connection.on else { return false }
        if quietStatuses.contains(server.status) { return false }
        return server.refused || !server.status.isEmpty
    }

    static func state(_ server: NativeMCPServerState, shown: String, connection: Connection) -> String {
        broken(server, connection) ? failed : shown
    }

    static func line(kind: String, state: String) -> String { "\(kind) · \(state)" }
}
