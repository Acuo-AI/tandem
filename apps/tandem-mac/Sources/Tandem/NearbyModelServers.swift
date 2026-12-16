import Foundation
import SwiftUI

struct NearbyModelServer: Equatable, Identifiable {
    enum Kind {
        case chat, image

        var types: [String] {
            switch self {
            case .chat: NearbyModelServer.types
            case .image: ["_comfyui._tcp."]
            }
        }
    }

    static let types = ["_estia._tcp.", "_openai._tcp.", "_ollama._tcp.", "_llamacpp._tcp.", "_lmstudio._tcp.", "_llm-api._tcp.", "_tandem-chat._tcp."]
    let name: String
    let address: String
    var id: String { address }

    init?(name: String, type: String, host: String, port: Int, txt: [String: String], kind: Kind = .chat) {
        let type = type.lowercased()
        let host = (host.hasSuffix(".") ? String(host.dropLast()) : host).lowercased()
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard kind.types.contains(type), (1...65535).contains(port),
              labels.count > 1, labels.last == "local",
              labels.allSatisfy({ label in
                  (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                  label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else { return nil }
        if type == "_llm-api._tcp." {
            guard txt["txtvers"] == "1", txt["scheme"] != nil, txt["base"] != nil,
                  ["openai", "openai-chat-completions", "chat-completions"].contains(txt["api"]?.lowercased() ?? "") else { return nil }
        }
        let scheme: String
        let base: String
        if type == "_tandem-chat._tcp." {
            guard let id = txt["id"].flatMap(UUID.init(uuidString:)) else { return nil }
            scheme = "https"
            base = "/tandem-share/" + id.uuidString + "/v1"
        } else {
            scheme = txt["scheme"]?.lowercased() ?? "http"
            base = txt["base"] ?? txt["path"] ?? (kind == .chat ? "/v1" : "/")
            guard !base.hasPrefix("/tandem-share/") else { return nil }
        }
        let path = base.hasSuffix("/") ? String(base.dropLast()) : base
        guard scheme == "http" || scheme == "https", base.hasPrefix("/"), !base.contains("//"),
              kind == .image || path.hasSuffix("/v1"), !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }),
              path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/-_.~".contains($0)) }) else { return nil }
        let title = name.filter { !$0.isNewline && !$0.unicodeScalars.contains(where: { $0.properties.isBidiControl }) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = title.isEmpty ? host : title
        address = "\(scheme)://\(host):\(port)\(path)"
    }
}

@MainActor
final class NearbyModelBrowser: NSObject, ObservableObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    @Published private(set) var browsing = false
    @Published private(set) var servers: [NearbyModelServer] = []
    @Published private(set) var message: String?
    private var browsers: [NetServiceBrowser] = []
    private var services: [NetService] = []
    private var resolved: [ObjectIdentifier: NearbyModelServer] = [:]
    private var reminder: Task<Void, Never>?

    private var kind = NearbyModelServer.Kind.chat

    func start(_ kind: NearbyModelServer.Kind = .chat) {
        stop()
        self.kind = kind
        guard OutboundGuard.policy == .open else { return }
        browsing = true
        for type in kind.types {
            let browser = NetServiceBrowser()
            browsers.append(browser)
            browser.delegate = self
            browser.searchForServices(ofType: type, inDomain: "local.")
        }
        reminder = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, servers.isEmpty, message == nil else { return }
            message = "No servers found yet. Check Local Network access in System Settings or enter the server address above."
        }
    }

    func stop() {
        reminder?.cancel()
        reminder = nil
        for browser in browsers {
            browser.delegate = nil
            browser.stop()
        }
        for service in services {
            service.delegate = nil
            service.stop()
        }
        browsers.removeAll()
        services.removeAll()
        resolved.removeAll()
        servers = []
        browsing = false
        message = nil
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        guard browsers.contains(browser) else { return }
        message = "Can’t look for servers. Check Local Network access for Tandem in System Settings or enter the address above."
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard browsers.contains(browser), !services.contains(service) else { return }
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 8)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        guard browsers.contains(browser), let index = services.firstIndex(of: service) else { return }
        let removed = services.remove(at: index)
        removed.delegate = nil
        removed.stop()
        guard resolved.removeValue(forKey: ObjectIdentifier(removed)) != nil else { return }
        refresh()
        if servers.isEmpty { message = "The server stopped sharing its address. You can still enter an address above." }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard services.contains(where: { $0 === sender }), let host = sender.hostName else { return }
        var txt: [String: String] = [:]
        if let data = sender.txtRecordData() {
            for (key, value) in NetService.dictionary(fromTXTRecord: data) {
                txt[key.lowercased()] = String(data: value, encoding: .utf8)
            }
        }
        guard let server = NearbyModelServer(name: sender.name, type: sender.type, host: host, port: sender.port, txt: txt, kind: kind) else { return }
        resolved[ObjectIdentifier(sender)] = server
        refresh()
        message = nil
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard services.contains(where: { $0 === sender }), servers.isEmpty else { return }
        message = "Couldn’t get a server address. Try again or enter it above."
    }

    private func refresh() {
        var seen: Set<String> = []
        servers = resolved.values.sorted { ($0.name, $0.address) < ($1.name, $1.address) }
            .filter { seen.insert($0.address).inserted }
    }
}

struct NearbyModelPicker: View {
    @EnvironmentObject private var config: ConfigStore
    @StateObject private var browser = NearbyModelBrowser()
    var imageSelection: ((NearbyModelServer) -> Void)?
    var onSharedConnection: (() -> Void)?
    var preview: [NearbyModelServer] = []

    private var images: Bool { imageSelection != nil }
    private var servers: [NearbyModelServer] { preview.isEmpty ? browser.servers : preview }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if browser.browsing || !preview.isEmpty {
                    Button("Stop looking") { browser.stop() }
                    if browser.message != nil { Button("Try again") { browser.start(images ? .image : .chat) } }
                } else {
                    Button("Find nearby servers") { browser.start(images ? .image : .chat) }
                }
            }
            if browser.browsing || !preview.isEmpty {
                if let message = browser.message {
                    Text(message).foregroundStyle(Theme.textSecondary)
                } else if servers.isEmpty {
                    Text(images ? "Looking for image servers…" : "Looking for model servers on your network…").foregroundStyle(Theme.textSecondary)
                }
                ForEach(servers) { server in
                    if let url = URL(string: server.address), let share = SharedModelEndpoint(url) {
                        SharedModelChoice(server: server, endpoint: share) {
                            browser.stop()
                            onSharedConnection?()
                        }
                    } else {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: server.name).fontWeight(.medium)
                                Text(verbatim: server.address).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                            }
                            Spacer(minLength: 6)
                            Button("Use server") {
                                if let imageSelection { imageSelection(server) }
                                else { config.useNearbyServer(server) }
                                browser.stop()
                            }
                            .accessibilityLabel("Use \(server.name) at \(server.address)")
                        }
                    }
                }
            }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { browser.stop() }
    }
}

final class NearbyListSession: NSObject, URLSessionTaskDelegate {
    static func make() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return OutboundGuard.session(configuration: configuration, delegate: NearbyListSession())
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
