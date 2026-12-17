import Foundation
import ShareKit
import Synchronization

struct SharedModelEndpoint: Sendable {
    let host: String
    let port: UInt16
    let identity: UUID

    init?(_ url: URL) {
        let path = url.pathComponents
        guard url.scheme == "https", let host = url.host, !host.isEmpty,
              let port = url.port.flatMap(UInt16.init(exactly:)), port > 0,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              path.count >= 4, path[1] == "tandem-share", let id = UUID(uuidString: path[2]),
              path[3] == "v1" else { return nil }
        self.host = host
        self.port = port
        identity = id
    }

    private var credentialID: String { "shared-chat-guest-" + identity.uuidString }

    func pairedKey(in credentials: any NativeCredentialStore = AppLocations.credentialStore()) throws -> ShareGrant {
        guard let saved = try credentials.read(for: credentialID),
              let key = try? JSONDecoder().decode(ShareGrant.self, from: Data(saved.utf8)),
              key.secret.count == 32, key.port > 0 else {
            throw URLError(.userAuthenticationRequired)
        }
        return key
    }

    @MainActor
    func pair(code: String, credentials: any NativeCredentialStore = AppLocations.credentialStore()) async throws {
        try OutboundGuard.check(host: host)
        let parts = code.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count == 2, let invitePort = UInt16(parts[0]), parts[1].count == 22,
              let secret = Data(base64Encoded: String(parts[1]) + "=="), secret.count == 16 else {
            throw URLError(.userAuthenticationRequired)
        }
        let link = try ShareLink(host: host, port: invitePort, secret: secret, identity: identity,
                                 pairing: true, isolated: AppLocations.isHeadless)
        let value = try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await link.exchange {
                    try await link.send(Data("pair".utf8))
                    return try await link.receive()
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(15))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw URLError(.badServerResponse) }
            return value
        }
        try Task.checkCancellation()
        let grant = try JSONDecoder().decode(ShareGrant.self, from: value)
        guard grant.secret.count == 32, grant.port > 0 else { throw URLError(.badServerResponse) }
        try credentials.set(String(decoding: value, as: UTF8.self), for: credentialID)
    }
}

final class SharedModelTransport: URLProtocol, @unchecked Sendable {
    private let operation = Mutex<Task<Void, Never>?>(nil)
    private static let observerKey = "TandemSharedModelSend"

    static func observing(_ request: URLRequest, send: @escaping @Sendable (Int64) -> Void) -> URLRequest {
        guard request.url.flatMap(SharedModelEndpoint.init) != nil,
              let copy = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else { return request }
        URLProtocol.setProperty(send, forKey: observerKey, in: copy)
        return copy as URLRequest
    }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SharedModelTransport.self]
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return OutboundGuard.session(configuration: configuration)
    }()

    override class func canInit(with request: URLRequest) -> Bool {
        request.url.flatMap(SharedModelEndpoint.init) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        operation.withLock { task in
            task = Task { @Sendable [self] in
                do { try await transfer() }
                catch {
                    if !Task.isCancelled { client?.urlProtocol(self, didFailWithError: error) }
                }
            }
        }
    }

    override func stopLoading() {
        operation.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    private func requestBody() throws -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { throw URLError(.badURL) }
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            try Task.checkCancellation()
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
            if count == 0 { return body }
            body.append(buffer, count: count)
        }
    }

    private func transfer() async throws {
        try OutboundGuard.check(request.url)
        guard let url = request.url, let endpoint = SharedModelEndpoint(url) else { throw URLError(.badURL) }
        let payload: Data
        switch (request.httpMethod, Array(url.pathComponents.dropFirst(4))) {
        case ("GET", ["models"]): payload = Data("models".utf8)
        case ("POST", ["chat", "completions"]):
            payload = try requestBody()
        default: throw URLError(.unsupportedURL)
        }
        let streaming = (try? JSONSerialization.jsonObject(with: payload) as? [String: Any])?["stream"] as? Bool == true
        let headers = ["Content-Type": streaming ? "text/event-stream" : "application/json",
                       "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"]
        let grant = try endpoint.pairedKey()
        let link = try ShareLink(host: endpoint.host, port: grant.port, secret: grant.secret,
                                 identity: endpoint.identity, pairing: false, isolated: AppLocations.isHeadless)
        try await link.exchange { [self] in
            try await link.send(payload)
            if let sent = URLProtocol.property(forKey: Self.observerKey, in: request) as? @Sendable (Int64) -> Void {
                sent(Int64(payload.count))
            }
            let status = try await link.receive()
            guard let code = Int(String(decoding: status, as: UTF8.self)),
                  let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)
            else { throw URLError(.badServerResponse) }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            while true {
                let data = try await link.receive()
                if data.isEmpty { break }
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
