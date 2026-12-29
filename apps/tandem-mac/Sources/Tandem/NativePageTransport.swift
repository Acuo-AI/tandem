import Foundation
import Network
import dnssd

enum NativePageTransport {
    struct ExcludedDestination: Error {}
    @TaskLocal static var permitsDestination: (@Sendable (URL) -> Bool)?
    static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]
    static let chunkSize = 65536
    static let deadline = NativeToolTransientFailure(detail: "The page took too long to answer")

    static func checkDestination(_ target: URL) throws {
        if permitsDestination?(target) == false { throw ExcludedDestination() }
    }

    static func get(_ url: URL, maximumBytes: Int, timeout: TimeInterval) async throws -> NativePageResponse {
        var current = url
        for _ in 0...NativePageFetch.maximumRedirects {
            guard let target = NativePageFetch.allowed(current.absoluteString), let host = target.host else {
                throw NativeToolError.failed("The page redirected to an address that cannot be read")
            }
            try checkDestination(target)
            let address = try await pinnedAddress(host)
            try Task.checkCancellation()
            let raw = try await exchange(target, host: host, address: address, maximumBytes: maximumBytes, timeout: timeout)
            let response = try parse(raw.data, closed: raw.closed, maximumBytes: maximumBytes, finalURL: target)
            if redirectStatuses.contains(response.status) {
                guard let location = response.location, let next = URL(string: location, relativeTo: target)?.absoluteURL else {
                    throw NativeToolError.failed("The page redirected without a destination")
                }
                current = next
                continue
            }
            return NativePageResponse(status: response.status, contentType: response.contentType, body: response.body,
                                      truncated: response.truncated, finalURL: target)
        }
        throw NativeToolError.failed("The page redirected too many times")
    }

    static func pinnedAddress(_ host: String) async throws -> String {
        if !NativePageFetch.hostIsPrivate(host) { try OutboundGuard.check(host: host) }
        return try await Task.detached {
            guard !NativePageFetch.hostIsPrivate(host) else { throw privateAddress }
            var bare = host.lowercased()
            if bare.hasPrefix("["), bare.hasSuffix("]") { bare = String(bare.dropFirst().dropLast()) }
            return try validatedAddress(NativePageFetch.resolvedAddresses(bare))
        }.value
    }

    private static let privateAddress = NativeToolError.failed("The page address resolves to a private network and cannot be read")

    static func validatedAddress(_ addresses: [String]) throws -> String {
        guard let first = addresses.first else { throw URLError(.dnsLookupFailed) }
        guard !addresses.contains(where: NativePageFetch.hostIsPrivate) else { throw privateAddress }
        return first
    }

    static func cause(_ error: Error) -> Error {
        guard let network = error as? NWError else { return error }
        switch network {
        case .posix(.ETIMEDOUT): return URLError(.timedOut)
        case .posix(.ECONNRESET), .posix(.ECONNABORTED), .posix(.EPIPE), .posix(.ENETRESET):
            return URLError(.networkConnectionLost)
        case .posix(.ECONNREFUSED), .posix(.EHOSTUNREACH), .posix(.EHOSTDOWN):
            return URLError(.cannotConnectToHost)
        case .posix(.ENETDOWN), .posix(.ENETUNREACH), .posix(.ENOTCONN):
            return URLError(.notConnectedToInternet)
        case .dns(let code) where code == kDNSServiceErr_Timeout || code == kDNSServiceErr_Transient:
            return URLError(.dnsLookupFailed)
        default: return error
        }
    }

    private struct Raw: Sendable {
        let data: Data
        let closed: Bool
    }

    private static func exchange(_ url: URL, host: String, address: String, maximumBytes: Int, timeout: TimeInterval) async throws -> Raw {
        let secure = url.scheme?.lowercased() == "https"
        guard let port = UInt16(exactly: url.port ?? (secure ? 443 : 80)), port > 0,
              let endpointPort = NWEndpoint.Port(rawValue: port) else { throw NativeToolError.failed("The page address uses an invalid port") }
        guard let target = requestTarget(url) else { throw NativeToolError.failed("The page address contains characters that cannot be sent") }
        let parameters: NWParameters
        if secure {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
            parameters = NWParameters(tls: tls)
        } else {
            parameters = NWParameters.tcp
        }
        parameters.preferNoProxies = true
        let connection = NWConnection(host: NWEndpoint.Host(address), port: endpointPort, using: parameters)
        let session = NativePageConnection(connection: connection)
        defer { session.cancel() }
        let hostHeader = url.port.map { "\(host):\($0)" } ?? host
        let request = "GET \(target) HTTP/1.1\r\nHost: \(hostHeader)\r\nUser-Agent: Tandem/1.0\r\nAccept: text/html, application/xhtml+xml, text/plain;q=0.9, */*;q=0.1\r\nAccept-Language: en\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n"
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Raw.self) { group in
                group.addTask {
                    try await session.start()
                    try await session.send(Data(request.utf8))
                    let received = try await session.receiveAll(limit: maximumBytes + 1)
                    return Raw(data: received.data, closed: received.closed)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    throw deadline
                }
                defer { session.cancel(); group.cancelAll() }
                guard let first = try await group.next() else { throw NativeToolError.failed("The page did not answer") }
                return first
            }
        } onCancel: {
            session.cancel()
        }
    }

    static func requestTarget(_ url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var target = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery, !query.isEmpty { target += "?" + query }
        let punctuation = Set("-._~:/?#[]@!$&'()*+,;=%")
        guard target.hasPrefix("/"), target.count <= 8192,
              target.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || punctuation.contains($0) }) else { return nil }
        return target
    }

    struct Parsed: Sendable {
        let status: Int
        let contentType: String?
        let location: String?
        let body: Data
        let truncated: Bool
    }

    struct ResponseHead {
        let status: Int
        let headers: [String: String]
        let bodyStart: Int
        let chunked: Bool
        let length: Int?

        var needsBody: Bool {
            let mime = NativePageFetch.contentType(headers["content-type"]).mime
            return (200..<300).contains(status) && status != 204 && status != 205
                && (mime.isEmpty || NativePageFetch.readableTypes.contains(mime))
        }
    }

    static func responseHead(_ data: Data) throws -> ResponseHead? {
        var start = data.startIndex
        for _ in 0..<4 {
            guard let found = data.range(of: Data("\r\n\r\n".utf8), in: start..<data.endIndex) else { return nil }
            let head = String(decoding: data[start..<found.lowerBound], as: UTF8.self)
            let statusLine = head.components(separatedBy: "\r\n").first ?? ""
            let parts = statusLine.split(separator: " ", maxSplits: 2)
            guard parts.count >= 2, parts[0].hasPrefix("HTTP/1."), parts[1].count == 3, let code = Int(parts[1]), (100...599).contains(code) else {
                throw NativeToolError.failed("The page did not return an HTTP response")
            }
            start = found.upperBound
            if code >= 200 { return try parseHead(head, status: code, bodyStart: start) }
        }
        throw NativeToolError.failed("The page did not return an HTTP response")
    }

    private static func parseHead(_ head: String, status: Int, bodyStart: Int) throws -> ResponseHead {
        var lines = head.components(separatedBy: "\r\n")
        lines.removeFirst()
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }
        if let encoding = headers["content-encoding"]?.lowercased(), encoding != "identity" {
            throw NativeToolError.failed("The page is compressed with \(encoding), not readable text")
        }
        let transferCodings = (headers["transfer-encoding"] ?? "").lowercased().split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let unsupported = transferCodings.first(where: { $0 != "chunked" && $0 != "identity" }) {
            throw NativeToolError.failed("The page is compressed with \(unsupported), not readable text")
        }
        let chunked = transferCodings.contains("chunked")
        var length: Int?
        if !chunked, let declared = headers["content-length"] {
            guard declared.range(of: "^[0-9]{1,12}$", options: .regularExpression) != nil, let size = Int(declared) else {
                throw NativeToolError.failed("The page did not return an HTTP response")
            }
            length = size
        }
        return ResponseHead(status: status, headers: headers, bodyStart: bodyStart, chunked: chunked, length: length)
    }

    struct Reader {
        private(set) var data = Data()
        private var head: ResponseHead?
        private var chunkStart = 0

        mutating func append(_ bytes: Data) throws -> Bool {
            let searchFrom = max(0, data.count - 3)
            data.append(bytes)
            if head == nil {
                guard data.range(of: Data("\r\n\r\n".utf8), in: searchFrom..<data.endIndex) != nil else { return false }
                head = try responseHead(data)
                chunkStart = head?.bodyStart ?? 0
            }
            guard let head else { return false }
            if !head.needsBody { return true }
            if let length = head.length { return data.count - head.bodyStart >= length }
            if head.chunked {
                return try readChunks(data, index: &chunkStart) { _ in }
            }
            return false
        }
    }

    static func parse(_ data: Data, closed: Bool, maximumBytes: Int, finalURL: URL) throws -> Parsed {
        guard let head = try responseHead(data) else { throw NativeToolError.failed("The page did not return an HTTP response") }
        let headers = head.headers
        let status = head.status
        var body = Data(data[head.bodyStart...])
        var truncated = false
        if head.chunked {
            let decoded = dechunk(body)
            body = decoded.data
            truncated = !decoded.complete
        } else if let length = head.length {
            if body.count > length { body = body.prefix(length) }
            truncated = body.count < length
        } else {
            truncated = !closed
        }
        if body.count > maximumBytes {
            body = body.prefix(maximumBytes)
            truncated = true
        }
        if data.count > maximumBytes { truncated = true }
        return Parsed(status: status, contentType: headers["content-type"], location: headers["location"], body: body, truncated: truncated)
    }

    static func dechunk(_ data: Data) -> (data: Data, complete: Bool) {
        var output = Data()
        var index = data.startIndex
        let complete = try? readChunks(data, index: &index) { output.append($0) }
        return (output, complete == true)
    }

    private static func readChunks(_ data: Data, index: inout Int, emit: (Data) -> Void) throws -> Bool {
        let crlf = Data("\r\n".utf8)
        while index < data.endIndex {
            guard let lineEnd = data[index...].range(of: crlf) else { return false }
            let sizeText = (String(decoding: data[index..<lineEnd.lowerBound], as: UTF8.self).split(separator: ";").first ?? "").trimmingCharacters(in: .whitespaces)
            guard sizeText.range(of: "^[0-9a-fA-F]{1,8}$", options: .regularExpression) != nil, let size = Int(sizeText, radix: 16) else {
                throw NativeToolError.failed("The page did not return an HTTP response")
            }
            if size == 0 { return true }
            let start = lineEnd.upperBound
            guard let end = data.index(start, offsetBy: size, limitedBy: data.endIndex) else {
                emit(data[start...])
                return false
            }
            emit(data[start..<end])
            guard let next = data.index(end, offsetBy: 2, limitedBy: data.endIndex) else { return false }
            guard data[end..<next] == crlf else { throw NativeToolError.failed("The page did not return an HTTP response") }
            index = next
        }
        return false
    }
}

final class NativePageConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "app.tandem.page-fetch")
    private let lock = NSLock()
    private var pending: CheckedContinuation<(Data?, Bool, NWError?), Error>?
    private var cancelled = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let waiting = pending
        pending = nil
        lock.unlock()
        waiting?.resume(throwing: CancellationError())
        connection.cancel()
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if fired { return false }
            fired = true
            return true
        }
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume() }
                case .failed(let error), .waiting(let error):
                    if once.claim() { continuation.resume(throwing: error) }
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func receiveAll(limit: Int) async throws -> (data: Data, closed: Bool) {
        var reader = NativePageTransport.Reader()
        while reader.data.count < limit {
            try Task.checkCancellation()
            let (chunk, complete, error) = try await receive()
            if let chunk, try reader.append(chunk) { return (reader.data, complete) }
            if let error { throw error }
            if complete { return (reader.data, true) }
        }
        return (reader.data, false)
    }

    private func receive() async throws -> (Data?, Bool, NWError?) {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data?, Bool, NWError?), Error>) in
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            pending = continuation
            lock.unlock()
            connection.receive(minimumIncompleteLength: 1, maximumLength: NativePageTransport.chunkSize) { [self] content, _, complete, error in
                lock.lock()
                let waiting = pending
                pending = nil
                lock.unlock()
                guard let waiting else { return }
                waiting.resume(returning: (content, complete, error))
            }
        }
    }
}
