import Foundation
import WebKit

struct PrivatePost: VaultPrivateValue {
    let body: String
    private(set) var endpoint: URL?
    let type: String

    init(form: String) {
        body = form
        type = "application/x-www-form-urlencoded"
    }

    init(_ candidate: [String: String], destination: URL, expected: String, scriptOnly: Bool) throws {
        guard candidate["method"] == "POST", let address = candidate["url"], let url = URL(string: address),
            try PrivateSiteRequest.origin(url) == PrivateSiteRequest.origin(destination), OutboundGuard.permits(url),
            address == destination.absoluteString || (scriptOnly && url.query == nil && url.fragment == nil),
            let mime = candidate["type"]?.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces).lowercased(),
            let payload = candidate["body"]
        else { throw PrivateSiteError.destination }
        type = mime
        endpoint = url
        let fields = try Self.fields(expected)
        switch type {
        case "application/x-www-form-urlencoded":
            guard try Self.fields(payload) == fields else { throw PrivateSiteError.changed }
            body = expected
        case "application/json":
            guard let object = try? JSONDecoder().decode([String: String].self, from: Data(payload.utf8)),
                object == fields
            else { throw PrivateSiteError.changed }
            body = String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
        default: throw PrivateSiteError.destination
        }
    }

    private init(body: String, type: String) {
        self.body = body
        self.type = type
    }

    func resolving(slots: [String: String], values: [String: String], body encoded: String) throws -> PrivatePost {
        var fields = try Self.fields(encoded)
        guard slots.keys == values.keys, slots.allSatisfy({ fields[$0.key] == $0.value }) else { throw PrivateSiteError.changed }
        for (name, value) in values { fields[name] = value }
        if type == "application/json" {
            return PrivatePost(body: String(decoding: try JSONEncoder().encode(fields), as: UTF8.self), type: type)
        }
        let allowed = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "\u{0}"..."\u{7F}"))
        let pairs = try encoded.split(separator: "&").map { part -> String in
            let key = String(part.prefix { $0 != "=" })
            guard let name = key.replacingOccurrences(of: "+", with: " ").removingPercentEncoding, let value = fields[name],
                let escaped = value.addingPercentEncoding(withAllowedCharacters: allowed)
            else { throw PrivateSiteError.changed }
            return key + "=" + escaped
        }
        return PrivatePost(form: pairs.joined(separator: "&"))
    }

    private static func fields(_ encoded: String) throws -> [String: String] {
        var result = [String: String]()
        for part in encoded.split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, let key = String(pair[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                let value = String(pair[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                result.updateValue(value, forKey: key) == nil
            else { throw PrivateSiteError.changed }
        }
        return result
    }
}

@MainActor
final class PrivateScriptSession: NSObject, WKScriptMessageHandlerWithReply, WKURLSchemeHandler {
    typealias Reply = @MainActor (Any?, String?) -> Void
    private weak var browser: PrivateBrowser?
    private var controller: UUID
    private var personal = false
    let origin: String
    private var rendering = true
    private var armed = false
    private var invalid = false
    private var pending: (request: [String: String], reply: Reply)?
    private var assets = [ObjectIdentifier: Task<Void, Never>]()
    private(set) var reads = 0

    init(browser: PrivateBrowser, origin: String) {
        self.browser = browser
        self.controller = browser.generation
        self.origin = origin
    }

    private func read(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        guard rendering, let browser, browser.generation == controller, try browser.checked(url) == origin else {
            throw PrivateSiteError.destination
        }
        reads += 1
        defer { reads -= 1 }
        let result = try await browser.resource(url, origin: origin, controller: controller)
        guard rendering, browser.generation == controller else { throw PrivateSiteError.closed }
        return result
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        assets[id] = Task { @MainActor in
            defer { assets[id] = nil }
            do {
                guard let asset = urlSchemeTask.request.url, var parts = URLComponents(url: asset, resolvingAgainstBaseURL: false),
                    parts.scheme == Self.scheme, let base = URL(string: origin)
                else { throw PrivateSiteError.destination }
                parts.scheme = base.scheme
                guard let url = parts.url else { throw PrivateSiteError.destination }
                let (bytes, http) = try await read(url)
                try Task.checkCancellation()
                guard let type = http.mimeType,
                    ["application/javascript", "text/javascript", "application/ecmascript", "text/css"].contains(type),
                    let response = HTTPURLResponse(
                        url: asset, statusCode: 200, httpVersion: nil,
                        headerFields: ["Content-Type": type, "Access-Control-Allow-Origin": origin])
                else { throw PrivateSiteError.unavailable }
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(bytes)
                urlSchemeTask.didFinish()
            } catch {
                if !Task.isCancelled { urlSchemeTask.didFailWithError(PrivateSiteError.unavailable) }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        assets.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard message.frameInfo.isMainFrame, let request = message.body as? [String: String],
            let address = request["url"], let url = URL(string: address),
            let browser, browser.generation == controller, (try? browser.checked(url)) == origin
        else {
            if armed { invalid = true }
            replyHandler(nil, "Blocked")
            return
        }
        if personal, request["method"] == "POST" || request["method"] == "GET" {
            let owner = controller
            Task { @MainActor in
                do {
                    guard personal, controller == owner else { throw PrivateSiteError.closed }
                    let form = request["method"] == "POST" ? request : nil
                    let (bytes, response) = try await browser.resource(url, origin: origin, controller: owner, submission: form)
                    guard personal, controller == owner else { throw PrivateSiteError.closed }
                    replyHandler(try Self.result(bytes, response), nil)
                } catch { replyHandler(nil, "Unavailable") }
            }
            return
        }
        if rendering, request["method"] == "GET" {
            Task { @MainActor in
                do {
                    let (bytes, response) = try await read(url)
                    replyHandler(try Self.result(bytes, response), nil)
                } catch { replyHandler(nil, "Unavailable") }
            }
            return
        }
        guard armed, !invalid, pending == nil, request["method"] == "POST" else {
            if !rendering { invalid = true }
            replyHandler(nil, "Blocked")
            return
        }
        pending = (request, replyHandler)
    }

    static func result(_ bytes: Data, _ response: HTTPURLResponse) throws -> [String: Any] {
        guard let body = String(data: bytes, encoding: .utf8), let url = response.url, let type = response.mimeType else {
            throw PrivateSiteError.uncertain
        }
        return ["url": url.absoluteString, "type": type, "status": response.statusCode, "body": body]
    }

    func seal() {
        rendering = false
        for task in assets.values { task.cancel() }
    }

    func giveControl(_ handoff: UUID) {
        cancel()
        controller = handoff
        personal = true
    }

    func cancel() {
        personal = false
        seal()
        invalid = true
        armed = false
        let reply = pending?.reply
        pending = nil
        reply?(nil, "Closed")
    }

    func prepare(_ document: PrivateDocument, destination: URL, body: String) async throws -> PrivatePost {
        guard !rendering, !invalid, !armed, pending == nil else { throw PrivateSiteError.changed }
        armed = true
        defer { armed = false }
        let mode = try await document.evaluate("return binding.activate()")
        if mode == "native" {
            guard pending == nil, !invalid else { throw PrivateSiteError.changed }
            return PrivatePost(form: body)
        }
        guard mode == "script" else { throw PrivateSiteError.changed }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while pending == nil && !invalid && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard let pending, !invalid else { throw PrivateSiteError.changed }
        return try PrivatePost(pending.request, destination: destination, expected: body, scriptOnly: document.page.scriptOnly)
    }

    var awaitingReply: Bool { pending != nil }

    func receive(_ bytes: Data, response: HTTPURLResponse) throws {
        guard let delivery = pending else { throw PrivateSiteError.uncertain }
        let value = try Self.result(bytes, response)
        pending = nil
        rendering = true
        delivery.reply(value, nil)
    }

    static let scheme = "tandem-asset"

    static func source() throws -> String {
        guard let file = TandemResources.url("PrivateSource", ext: "js") else { throw PrivateSiteError.unavailable }
        return try String(contentsOf: file, encoding: .utf8) + "\nreturn privateSource(values)"
    }
}
