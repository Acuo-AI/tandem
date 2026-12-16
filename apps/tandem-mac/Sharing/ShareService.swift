import Foundation
import Network
import ShareKit

@main
@MainActor
final class ShareService {
    private let settings: ShareSettings
    private let relay: Relay
    private var server: NWListener?
    private var invitation: NWListener?
    private var channels: [NWListener] = []
    private var pending: (ShareGrant, CheckedContinuation<ShareGrant?, Never>)?
    private var guests = [UUID: Task<Void, Never>]()

    init(_ settings: ShareSettings) {
        self.settings = settings
        relay = Relay(settings)
    }

    static func main() async {
        do {
            var input = FileHandle.standardInput.bytes.lines.makeAsyncIterator()
            guard let first = try await input.next() else { return }
            let settings = try JSONDecoder().decode(ShareSettings.self, from: Data(first.utf8))
            guard settings.guests.allSatisfy({ $0.secret.count == 32 && $0.port > 0 }), !settings.model.isEmpty,
                  let host = settings.endpoint.host, !host.isEmpty,
                  ["https", "http"].contains(settings.endpoint.scheme),
                  !settings.isolated || host == "127.0.0.1" else { throw URLError(.badURL) }
            let service = ShareService(settings)
            try service.start()
            while let instruction = try await input.next() {
                if instruction == "pair" { try service.invite() }
                else if instruction == "saved" { service.saved() }
                else { break }
            }
            service.stop()
        } catch { notify(.unavailable) }
    }

    private static func notify(_ notice: ShareNotice) {
        guard var bytes = try? JSONEncoder().encode(notice) else { return }
        bytes.append(10)
        try? FileHandle.standardOutput.write(contentsOf: bytes)
    }

    private func start() throws {
        for guest in settings.guests { try open(secret: guest.secret, port: guest.port) }
        let params = ShareLink.parameters(secret: ShareLink.key(), identity: settings.identity, pairing: false, isolated: settings.isolated)
        let listener = try NWListener(using: params, on: .init(rawValue: settings.port) ?? .any)
        server = listener
        if !settings.isolated {
            var txt = NWTXTRecord()
            txt["id"] = settings.identity.uuidString
            let name = String(decoding: settings.model.utf8.prefix(46), as: UTF8.self)
            listener.service = .init(name: "Tandem · " + name, type: "_tandem-chat._tcp", txtRecord: txt)
        }
        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                if case .ready = state, let port = self.server?.port { Self.notify(.ready(port.rawValue)) }
                if case .failed = state { self.stop(); Self.notify(.unavailable) }
            }
        }
        listener.newConnectionHandler = { connection in connection.cancel() }
        listener.start(queue: .main)
    }

    private func open(secret: Data, port: UInt16) throws {
        let params = ShareLink.parameters(secret: secret, identity: settings.identity, pairing: false, isolated: settings.isolated)
        let listener = try NWListener(using: params, on: .init(rawValue: port) ?? .any)
        channels.append(listener)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor in
                guard let self, let listener, self.channels.contains(where: { $0 === listener }) else { return }
                if case .ready = state, port == 0, let actual = listener.port, let pending = self.pending {
                    let grant = ShareGrant(port: actual.rawValue, secret: secret)
                    self.pending = (grant, pending.1)
                    Self.notify(.paired(grant))
                }
                if case .failed = state { self.stop(); Self.notify(.unavailable) }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self, self.server != nil else { connection.cancel(); return }
                let id = UUID()
                let link = ShareLink(connection)
                self.guests[id] = Task { [weak self, relay = self.relay] in
                    try? await link.exchange { try await relay.serve(link) }
                    self?.guests.removeValue(forKey: id)
                }
            }
        }
        listener.start(queue: .main)
    }

    private func invite() throws {
        guard pending == nil else { return }
        invitation?.cancel()
        let secret = Data(ShareLink.key().prefix(16))
        let params = ShareLink.parameters(secret: secret, identity: settings.identity, pairing: true, isolated: settings.isolated)
        let listener = try NWListener(using: params)
        invitation = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor in
                guard let self, let listener, self.invitation === listener else { return }
                if case .ready = state, let port = listener.port {
                    let code = secret.base64EncodedString().replacingOccurrences(of: "=", with: "")
                    Self.notify(.invite("\(port.rawValue).\(code)"))
                }
                if case .failed = state { Self.notify(.unavailable) }
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            Task { @MainActor in
                guard let self, let listener, self.invitation === listener else { connection.cancel(); return }
                let link = ShareLink(connection)
                try? await link.exchange {
                    guard try await link.receive() == Data("pair".utf8),
                          let value = await self.redeem(listener) else { return }
                    try await link.send(JSONEncoder().encode(value))
                }
            }
        }
        listener.start(queue: .main)
    }

    private func redeem(_ listener: NWListener) async -> ShareGrant? {
        guard invitation === listener, pending == nil else { return nil }
        listener.cancel()
        invitation = nil
        let secret = ShareLink.key()
        return await withCheckedContinuation { continuation in
            pending = (ShareGrant(port: 0, secret: secret), continuation)
            do { try open(secret: secret, port: 0) }
            catch { stop(); Self.notify(.unavailable) }
        }
    }

    private func saved() {
        guard let (grant, reply) = pending, grant.port != 0 else { return }
        pending = nil
        reply.resume(returning: grant)
    }

    private func stop() {
        server?.cancel()
        server = nil
        invitation?.cancel()
        invitation = nil
        for channel in channels { channel.cancel() }
        channels.removeAll()
        pending?.1.resume(returning: nil)
        pending = nil
        for guest in guests.values { guest.cancel() }
    }
}
