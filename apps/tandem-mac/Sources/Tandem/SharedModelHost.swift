import Foundation
import ShareKit
import SwiftUI

@MainActor
final class SharedModelHost: ObservableObject {
    struct HostKey: Codable {
        var identity = UUID()
        var guests: [ShareGrant] = []
        var port: UInt16 = 0
    }

    @Published private(set) var model: String?
    @Published private(set) var port: UInt16?
    @Published private(set) var invitation: String?
    @Published private(set) var message: String?
    @Published private(set) var identity: UUID?
    private var process: Process?
    private var pipe: Pipe?
    private var notices: Task<Void, Never>?
    private let credentials: any NativeCredentialStore
    private let key = "shared-chat-host"

    init(credentials: any NativeCredentialStore = AppLocations.credentialStore()) {
        self.credentials = credentials
    }

    static var executable: URL {
        let app = Bundle.main.bundleURL
        if app.pathExtension == "app" { return app.appendingPathComponent("Contents/Helpers/TandemShare") }
        return URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("TandemShare")
    }

    func start(_ config: NativeChatConfig, model choice: String) {
        guard process == nil else { return }
        message = nil
        do {
            let choice = choice.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !choice.isEmpty, SharedModelEndpoint(config.baseURL) == nil else { throw URLError(.badURL) }
            try OutboundGuard.check(config.baseURL)
            var host = HostKey()
            if let stored = try credentials.read(for: key) {
                host = try JSONDecoder().decode(HostKey.self, from: Data(stored.utf8))
            }
            let settings = ShareSettings(endpoint: config.baseURL, model: choice, authorization: config.apiKey,
                                         identity: host.identity, guests: host.guests, port: host.port,
                                         isolated: AppLocations.isHeadless)
            let child = Process()
            let input = Pipe()
            let output = Pipe()
            child.executableURL = Self.executable
            child.environment = [:]
            child.standardInput = input
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
            child.terminationHandler = { [weak self] finished in
                Task { @MainActor in
                    guard let self, self.process === finished else { return }
                    self.stop()
                    self.message = "Sharing stopped. Check your connection and try again."
                }
            }
            try child.run()
            process = child
            pipe = input
            model = choice
            identity = host.identity
            var data = try JSONEncoder().encode(settings)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
            notices = Task { [weak self] in
                do {
                    for try await line in output.fileHandleForReading.bytes.lines {
                        guard let self, self.process === child, !Task.isCancelled else { return }
                        switch try JSONDecoder().decode(ShareNotice.self, from: Data(line.utf8)) {
                        case .ready(let port):
                            if host.port != port {
                                host.port = port
                                let saved = String(decoding: try JSONEncoder().encode(host), as: UTF8.self)
                                try self.credentials.set(saved, for: self.key)
                            }
                            self.port = port
                        case .invite(let code): self.invitation = code
                        case .paired(let grant):
                            host.guests.append(grant)
                            let saved = String(decoding: try JSONEncoder().encode(host), as: UTF8.self)
                            try self.credentials.set(saved, for: self.key)
                            try input.fileHandleForWriting.write(contentsOf: Data("saved\n".utf8))
                            self.invitation = nil
                            self.message = "Mac paired."
                        case .unavailable: throw URLError(.cannotConnectToHost)
                        }
                    }
                } catch {
                    guard let self, self.process === child else { return }
                    self.stop()
                    self.message = "Couldn’t share this model. Check network access and try again."
                }
            }
        } catch {
            stop()
            message = "Couldn’t start sharing. Check the model and Keychain access, then try again."
        }
    }

    func invite() {
        guard port != nil, let pipe else { return }
        message = nil
        invitation = nil
        do { try pipe.fileHandleForWriting.write(contentsOf: Data("pair\n".utf8)) }
        catch { message = "Couldn’t create a pairing code. Try sharing again." }
    }

    func stop() {
        notices?.cancel()
        notices = nil
        let child = process
        process = nil
        if let child, child.isRunning { child.terminate() }
        try? pipe?.fileHandleForWriting.close()
        pipe = nil
        invitation = nil
        port = nil
        model = nil
        identity = nil
        message = nil
    }
}

struct SharedModelSection: View {
    @EnvironmentObject var config: ConfigStore
    @ObservedObject var host: SharedModelHost
    @State private var choice = ""

    var body: some View {
        Section("Share a chat model") {
            if let model = host.model {
                HStack {
                    if host.port == nil { ProgressView().controlSize(.small) }
                    Text(verbatim: model).fontWeight(.medium)
                    Spacer()
                    Button("Stop sharing") { host.stop() }
                }
                if host.port != nil {
                    if let invitation = host.invitation {
                        LabeledContent("One-time code") {
                            Text(verbatim: invitation).monospaced().textSelection(.enabled)
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(invitation, forType: .string)
                            }
                        }
                    }
                    Button(host.invitation == nil ? "Pair a Mac" : "New code") { host.invite() }
                }
            } else if let current = config.nativeResolved, SharedModelEndpoint(current.baseURL) == nil {
                let models = Set((config.activeNativeProfile?.discoveredModels ?? []) + [current.model]).sorted()
                let selected = models.contains(choice) ? choice : current.model
                Picker("Model", selection: Binding(get: { selected }, set: { choice = $0 })) {
                    ForEach(models, id: \.self) { model in Text(verbatim: model).tag(model) }
                }
                Button("Share this model") { host.start(current, model: selected) }
            } else {
                Text("Choose a model on your own server to share it.")
            }
            if let message = host.message { Text(message).foregroundStyle(.secondary) }
        }
    }
}
