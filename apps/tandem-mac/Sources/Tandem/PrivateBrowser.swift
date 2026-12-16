import Foundation
import WebKit

private final class PrivateRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class PrivateBrowser {
    let profile = UUID()
    private let session: URLSession
    private(set) var generation = UUID()
    private(set) var current: PrivateDocument?
    private(set) var origins: Set<String>
    let top: String

    init(top: String) {
        self.top = top
        origins = [top]
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieAcceptPolicy = .onlyFromMainDocumentDomain
        session = OutboundGuard.session(configuration: config, delegate: PrivateRedirects())
    }

    func grant(_ origin: String) { origins.insert(origin) }

    func revoke() {
        generation = UUID()
        origins.removeAll()
        current = nil
        session.invalidateAndCancel()
    }

    func takeOver() {
        generation = UUID()
        current = nil
    }

    func checked(_ url: URL) throws -> String {
        let origin = try PrivateSiteRequest.origin(url)
        guard origins.contains(origin), OutboundGuard.permits(url) else { throw PrivateSiteError.destination }
        return origin
    }

    func page(_ url: URL, body: String? = nil, operation: String? = nil, parent: PrivateDocument? = nil,
              preview: Bool = false, check: @MainActor () throws -> Void) async throws -> PrivateDocument {
        var request = URLRequest(url: url)
        let recipient = try checked(url)
        let controller = generation
        guard parent != nil || recipient == top else { throw PrivateSiteError.destination }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.setValue(recipient, forHTTPHeaderField: "Origin")
        }
        if let operation { request.setValue(operation, forHTTPHeaderField: "Idempotency-Key") }
        var visited = Set<String>()
        while let target = request.url {
            guard controller == generation, try checked(target) == recipient, visited.insert((request.httpMethod ?? "GET") + target.absoluteString).inserted else {
                throw PrivateSiteError.destination
            }
            try check()
            request.mainDocumentURL = target
            let (bytes, raw) = try await session.data(for: request)
            guard let response = raw as? HTTPURLResponse, response.url == target, controller == generation else {
                throw PrivateSiteError.uncertain
            }
            try check()
            if (300...399).contains(response.statusCode) {
                guard let address = response.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: address, relativeTo: target)?.absoluteURL,
                      try checked(next) == recipient,
                      request.httpBody == nil || [301,302,303].contains(response.statusCode) else { throw PrivateSiteError.destination }
                request = URLRequest(url: next)
                continue
            }
            guard (200...299).contains(response.statusCode), response.mimeType == "text/html" else {
                throw PrivateSiteError.uncertain
            }
            let result = try await PrivateDocument.open(bytes, at: target)
            try check()
            guard generation == controller else { throw PrivateSiteError.closed }
            result.canRefresh = request.httpBody == nil
            if parent == nil && !preview { current = result }
            return result
        }
        throw PrivateSiteError.destination
    }
}

struct PrivatePage: Decodable, Equatable, VaultPrivateValue {
    struct Field: Decodable, Equatable, VaultPrivateValue {
        let name: String
        let purpose: String
        let group: String
        let required: Bool
    }

    let origin: String
    let account: String
    let status: String
    let fields: [Field]
    let action: String
    let formState: String
    let kind: String
    let order: PrivateOrder
    let frame: String
    let token: String
    let receipt: String
    let operation: String
    let lookup: String
    let next: String
    let unsafe: Bool

    var card: Bool { fields.contains { $0.purpose.hasPrefix("cc-") } }
    var delivery: Bool { fields.contains { $0.group == "shipping" } }
    var billing: Bool { fields.contains { $0.group == "billing" } }
}

@MainActor
final class PrivateDocument: NSObject, WKNavigationDelegate {
    let id = UUID()
    fileprivate(set) var canRefresh = false
    let web: WKWebView
    let url: URL
    private let world = WKContentWorld.world(name: "Private form")
    private var loading: CheckedContinuation<Void, Error>?
    private(set) var page: PrivatePage!
    private var initial = true

    private init(_ url: URL, rules: WKContentRuleList) {
        self.url = url
        web = OutboundGuard.privateWebView(blocking: rules)
        super.init()
        web.navigationDelegate = self
    }

    static func open(_ bytes: Data, at url: URL) async throws -> PrivateDocument {
        let encoded = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#
        guard let rules = try await GuardedWebRules.compiled(encoded) else { throw PrivateSiteError.closed }
        let document = PrivateDocument(url, rules: rules)
        try await withCheckedThrowingContinuation { continuation in
            document.loading = continuation
            if document.web.load(bytes, mimeType: "text/html", characterEncodingName: "UTF-8", baseURL: url) == nil {
                document.finish(false)
            }
        }
        let text = try await document.evaluate(Self.bind)
        let snapshot = try JSONDecoder().decode(PrivatePage.self, from: Data(text.utf8))
        guard snapshot.origin == (try PrivateSiteRequest.origin(url)) else { throw PrivateSiteError.destination }
        document.page = snapshot
        return document
    }

    private func finish(_ success: Bool) {
        guard let pending = loading else { return }
        loading = nil
        if success { pending.resume() } else { pending.resume(throwing: PrivateSiteError.unavailable) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard initial, navigationAction.targetFrame?.isMainFrame == true else { decisionHandler(.cancel); return }
        initial = false
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }

    func evaluate(_ code: String, values: [String: String] = [:]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            web.callAsyncJavaScript(code, arguments: ["values": values], in: nil, in: world) { result in
                if case .success(let value as String) = result { continuation.resume(returning: value) }
                else { continuation.resume(throwing: PrivateSiteError.changed) }
            }
        }
    }

    func validate() async throws {
        guard try await evaluate("return valid() ? 'yes' : 'no'") == "yes" else { throw PrivateSiteError.changed }
    }

    func fill(_ values: [String: String]) async throws {
        let result = try await evaluate("return deliver(values)", values: values)
        guard result == "ok" else { throw result == "partial" ? PrivateSiteError.partial : PrivateSiteError.changed }
    }

    func encoded() async throws -> String {
        let result = try await evaluate("return pack()")
        guard result.hasPrefix("ok:") else { throw PrivateSiteError.changed }
        return String(result.dropFirst(3))
    }
}

extension PrivateBrowser {
    func personalPage(_ url: URL, panel: PrivatePanel) async throws -> Bool {
        _ = try checked(url)
        takeOver()
        let handoff = generation
        let web = OutboundGuard.privateWebView()
        let cookies = web.configuration.websiteDataStore.httpCookieStore
        for cookie in session.configuration.httpCookieStorage?.cookies(for: url) ?? [] {
            await cookies.setCookie(cookie)
        }
        web.load(URLRequest(url: url))
        let resume = await panel.personal(web)
        web.stopLoading()
        guard resume, generation == handoff, let now = web.url, try checked(now) == top else { return false }
        let updated = await cookies.allCookies()
        guard generation == handoff else { return false }
        let storage = session.configuration.httpCookieStorage
        for old in storage?.cookies(for: url) ?? [] { storage?.deleteCookie(old) }
        storage?.setCookies(updated, for: url, mainDocumentURL: url)
        return true
    }
}
