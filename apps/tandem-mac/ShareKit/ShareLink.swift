import CryptoKit
import Foundation
import Network
import Security

package struct ShareGrant: Codable, Sendable, Equatable {
    package let port: UInt16
    package let secret: Data

    package init(port: UInt16, secret: Data) {
        self.port = port
        self.secret = secret
    }
}

package struct ShareSettings: Codable, Sendable {
    package let endpoint: URL
    package let model: String
    package let authorization: String?
    package let identity: UUID
    package let guests: [ShareGrant]
    package let port: UInt16
    package let isolated: Bool

    package init(endpoint: URL, model: String, authorization: String?, identity: UUID, guests: [ShareGrant], port: UInt16, isolated: Bool) {
        self.endpoint = endpoint
        self.model = model
        self.authorization = authorization
        self.identity = identity
        self.guests = guests
        self.port = port
        self.isolated = isolated
    }
}

package enum ShareNotice: Codable, Sendable {
    case ready(UInt16)
    case invite(String)
    case paired(ShareGrant)
    case unavailable
}

package struct ShareLink: Sendable {
    package let connection: NWConnection

    package static func key() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    package static func parameters(secret: Data, identity: UUID, pairing: Bool, isolated: Bool) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let label = Data("Tandem \(pairing ? "pair" : "chat") 1 \(identity.uuidString)".utf8)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), info: label, outputByteCount: 32)
        let bytes = key.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
        let hint = label.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: TLS_PSK_WITH_AES_128_GCM_SHA256)!)
        sec_protocol_options_add_pre_shared_key(options, bytes, hint)
        sec_protocol_options_set_verify_block(options, { _, _, finish in finish(false) }, .global())
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 8
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        if isolated { parameters.requiredInterfaceType = .loopback }
        return parameters
    }

    package init(_ connection: NWConnection) {
        self.connection = connection
    }

    package init(host: String, port: UInt16, secret: Data, identity: UUID, pairing: Bool, isolated: Bool) throws {
        guard port != 0, let number = NWEndpoint.Port(rawValue: port) else { throw URLError(.badURL) }
        let params = Self.parameters(secret: secret, identity: identity, pairing: pairing, isolated: isolated)
        connection = NWConnection(host: NWEndpoint.Host(host), port: number, using: params)
    }

    package func exchange<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        connection.stateUpdateHandler = { [weak connection] state in
            if case .waiting = state { connection?.cancel() }
        }
        connection.start(queue: .global(qos: .userInitiated))
        defer { connection.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await operation()
        } onCancel: { connection.cancel() }
    }

    package func send(_ bytes: Data) async throws {
        try Task.checkCancellation()
        guard let count = UInt32(exactly: bytes.count) else { throw URLError(.dataLengthExceedsMaximum) }
        var frame = withUnsafeBytes(of: count.bigEndian) { Data($0) }
        frame.append(bytes)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) }
                else { done.resume() }
            })
        }
    }

    private func read(count: Int) async throws -> Data {
        var bytes = Data()
        while bytes.count < count {
            try Task.checkCancellation()
            let size = min(count - bytes.count, 65536)
            let piece: Data = try await withCheckedThrowingContinuation { done in
                connection.receive(minimumIncompleteLength: 1, maximumLength: size) { piece, _, _, error in
                    if let error { done.resume(throwing: error) }
                    else if let piece, !piece.isEmpty { done.resume(returning: piece) }
                    else { done.resume(throwing: URLError(.networkConnectionLost)) }
                }
            }
            bytes.append(piece)
        }
        return bytes
    }

    package func receive() async throws -> Data {
        let header = try await read(count: 4)
        let length = header.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).bigEndian) }
        return try await read(count: length)
    }
}
