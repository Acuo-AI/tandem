import Darwin
import Foundation

@MainActor
final class ChromeTab {
    struct Reply: Decodable, VaultPrivateValue {
        let id: String
        let failed: Bool?
        let ok: Bool?
        let url: URL?
        let document: String?
        let page: PrivatePage?
        let status: String?
        let text: String?
        let request: [String: String]?
    }

    private let pipe: FileHandle
    private let queue = DispatchQueue(label: "app.tandem.browser")
    private var closed = false

    init(pipe: FileHandle) { self.pipe = pipe }

    static func shared() throws -> ChromeTab? {
        guard !AppLocations.isHeadless else { return nil }
        let path = ChromeHost.path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let pipe = try ChromeHost.socketAt(path, listening: false)
        try ChromeHost.verify(pipe.fileDescriptor)
        return ChromeTab(pipe: pipe)
    }

    func stop() {
        guard !closed else { return }
        closed = true
        shutdown(pipe.fileDescriptor, SHUT_RDWR)
    }

    var connected: Bool {
        guard !closed else { return false }
        var info = pollfd(fd: pipe.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&info, 1, 0) >= 0 else { return false }
        guard info.revents & Int16(POLLHUP | POLLERR | POLLNVAL) == 0 else { return false }
        guard info.revents & Int16(POLLIN) != 0 else { return true }
        var byte: UInt8 = 0
        return recv(pipe.fileDescriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT) != 0
    }

    func call(_ op: String, document: String? = nil, fields: [String: Any] = [:]) async throws -> Reply {
        guard connected else { throw PrivateSiteError.closed }
        let id = UUID().uuidString
        var request = fields
        request["op"] = op
        request["id"] = id
        request["document"] = document
        let data = try JSONSerialization.data(withJSONObject: request)
        let pipe = pipe
        let result: Data = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try ChromeHost.write(data, to: pipe)
                    continuation.resume(returning: try ChromeHost.read(pipe))
                } catch { continuation.resume(throwing: PrivateSiteError.closed) }
            }
        }
        guard connected, let answer = try? JSONDecoder().decode(Reply.self, from: result), answer.id == id,
            answer.failed != true
        else { throw PrivateSiteError.changed }
        return answer
    }

    func open(_ url: URL, origin: String, operation: String?, goal: String) async throws -> PrivateDocument {
        var fields = ["url": url.absoluteString, "goal": goal]
        if let operation { fields["operation"] = operation }
        let reply = try await call("open", fields: fields)
        guard reply.url == url else { throw PrivateSiteError.changed }
        return try PrivateDocument(tab: self, reply: reply, origin: origin)
    }
}

@MainActor
final class ChromeForm {
    let tab: ChromeTab
    let token: String
    private var values = [String: String]()
    private var slots = [String: String]()

    init(tab: ChromeTab, token: String) {
        self.tab = tab
        self.token = token
    }

    func validate() async throws {
        guard try await tab.call("check", document: token).ok == true else { throw PrivateSiteError.changed }
    }

    func stage(_ values: [String: String], fields: [PrivatePage.Field]) throws {
        guard self.values.isEmpty else { throw PrivateSiteError.changed }
        var markers = [String: String]()
        for (name, value) in values {
            let marker = UUID().uuidString.lowercased()
            if name == "payment_token" {
                markers[name] = marker
                continue
            }
            guard let field = fields.first(where: { $0.name == name }) else { throw PrivateSiteError.destination }
            if let options = field.options {
                guard options.contains(value), let surrogate = options.first(where: { !$0.isEmpty }) else {
                    throw PrivateSiteError.changed
                }
                markers[name] = surrogate
                continue
            }
            switch field.purpose {
            case "cc-number", "cc-csc", "tel", "postal-code":
                markers[name] = String(repeating: "0", count: value.count)
            case "cc-exp": markers[name] = "12/99"
            case "cc-exp-month": markers[name] = "12"
            case "cc-exp-year": markers[name] = "2099"
            case "email", "username": markers[name] = marker + "@example.invalid"
            default: markers[name] = value.isEmpty ? "" : marker
            }
        }
        self.values = values
        slots = markers
    }

    func encoded() async throws -> String {
        guard let text = try await tab.call("pack", document: token).text, text.hasPrefix("ok:") else {
            throw PrivateSiteError.changed
        }
        return String(text.dropFirst(3))
    }

    func prepare(destination: URL, scriptOnly: Bool) async throws -> PrivatePost {
        if !slots.isEmpty {
            let response = try await tab.call("fill", document: token, fields: ["values": slots])
            guard response.status == "ok" else { throw PrivateSiteError.partial }
        }
        let body = try await encoded()
        guard let request = try await tab.call("prepare", document: token).request else { throw PrivateSiteError.changed }
        let validated = try PrivatePost(request, destination: destination, expected: body, scriptOnly: scriptOnly)
        try await validate()
        guard try await encoded() == body else { throw PrivateSiteError.changed }
        return try validated.resolving(slots: slots, values: values, body: body)
    }

    func submit(_ post: PrivatePost, origin: String, operation: String, goal: String) async throws -> PrivateDocument {
        let result = try await tab.call(
            "submit", document: token,
            fields: [
                "body": Data(post.body.utf8).base64EncodedString(),
                "type": post.type, "operation": operation, "goal": goal,
            ])
        return try PrivateDocument(tab: tab, reply: result, origin: origin)
    }
}
