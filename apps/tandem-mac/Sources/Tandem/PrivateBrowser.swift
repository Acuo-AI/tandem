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
    var chrome: ChromeTab?
    var goal: PrivateSiteRequest.Purpose = .login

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
        chrome?.stop()
        chrome = nil
        current?.scripts?.cancel()
        generation = UUID()
        origins.removeAll()
        current = nil
        session.invalidateAndCancel()
    }

    func takeOver() {
        current?.scripts?.cancel()
        generation = UUID()
        current = nil
    }

    func checked(_ url: URL) throws -> String {
        let origin = try PrivateSiteRequest.origin(url)
        guard origins.contains(origin), OutboundGuard.permits(url) else { throw PrivateSiteError.destination }
        return origin
    }

    func resource(_ url: URL, origin: String, controller: UUID, submission: [String:String]? = nil) async throws -> (Data, HTTPURLResponse) {
        guard controller == generation, try checked(url) == origin else { throw PrivateSiteError.closed }
        var request = URLRequest(url: url)
        if let submission {
            guard submission["method"] == "POST", let body = submission["body"] else { throw PrivateSiteError.destination }
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue(submission["type"], forHTTPHeaderField: "Content-Type")
        }
        request.mainDocumentURL = url
        let (bytes, response) = try await session.data(for: request)
        guard generation == controller, let http = response as? HTTPURLResponse, http.url == url, (200...299).contains(http.statusCode) else {
            throw PrivateSiteError.unavailable
        }
        return (bytes, http)
    }

    func page(_ url: URL, post: PrivatePost? = nil, submitting: PrivateDocument? = nil, operation: String? = nil, parent: PrivateDocument? = nil,
              preview: Bool = false, check: @MainActor () throws -> Void) async throws -> PrivateDocument {
        let recipient = try checked(url)
        let targetGoal = parent == nil ? (operation != nil && post == nil ? "status" : goal.rawValue) : "card"
        if let chrome {
            guard !preview, parent != nil || recipient == top else { throw PrivateSiteError.unavailable }
            try check()
            let result: PrivateDocument
            if let post {
                guard let operation, let submitting, current === (parent ?? submitting), let live = submitting.chrome, live.tab === chrome else {
                    throw PrivateSiteError.changed
                }
                result = try await live.submit(post,origin:recipient,operation:operation,goal:targetGoal)
            } else {
                result = try await chrome.open(url,origin:top,operation:operation,goal:targetGoal)
            }
            try check()
            guard self.chrome === chrome else { throw PrivateSiteError.closed }
            if parent == nil { current = result }
            return result
        }
        let endpoint = post?.endpoint ?? url
        guard try checked(endpoint) == recipient else { throw PrivateSiteError.destination }
        var request = URLRequest(url: endpoint)
        let controller = generation
        guard parent != nil || recipient == top else { throw PrivateSiteError.destination }
        if let post {
            request.httpMethod = "POST"
            request.httpBody = Data(post.body.utf8)
            request.setValue(post.type, forHTTPHeaderField: "Content-Type")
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
            if let submitting, let scripts = submitting.scripts, scripts.awaitingReply {
                try scripts.receive(bytes, response: response)
                defer { scripts.seal() }
                submitting.canRefresh = false
                try await submitting.observe(goal: targetGoal, afterSubmission: true)
                try check()
                guard generation == controller else { throw PrivateSiteError.closed }
                return submitting
            }
            guard (200...299).contains(response.statusCode), response.mimeType == "text/html" else {
                throw PrivateSiteError.uncertain
            }
            let result = try await PrivateDocument.open(bytes, at: target, browser: self, goal: targetGoal)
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
        let options: [String]?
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
    let scriptOnly: Bool
    let ready: Bool

    var card: Bool { fields.contains { $0.purpose.hasPrefix("cc-") } }
    var delivery: Bool { fields.contains { $0.group == "shipping" } }
    var billing: Bool { fields.contains { $0.group == "billing" } }
}

@MainActor
final class PrivateDocument: NSObject, WKNavigationDelegate {
    let id = UUID()
    fileprivate(set) var canRefresh = false
    fileprivate let web: WKWebView?
    let url: URL
    private let world = WKContentWorld.world(name: "Private form")
    private var loading: CheckedContinuation<Void, Error>?
    private(set) var page: PrivatePage!
    private var initial = true

    let scripts: PrivateScriptSession?
    let chrome: ChromeForm?

    init(tab: ChromeTab, reply: ChromeTab.Reply, origin: String) throws {
        guard let url = reply.url, try PrivateSiteRequest.origin(url) == origin, OutboundGuard.permits(url),
              let page = reply.page, page.origin == origin, let token = reply.document, !token.isEmpty else {
            throw PrivateSiteError.destination
        }
        self.url = url
        self.page = page
        chrome = ChromeForm(tab:tab,token:token)
        scripts = nil
        web = nil
        super.init()
    }

    private init(_ url: URL, rules: WKContentRuleList, scripts: PrivateScriptSession? = nil) {
        self.url = url
        self.scripts = scripts
        chrome = nil
        web = OutboundGuard.privateWebView(blocking: rules, scripts: scripts)
        super.init()
        web?.navigationDelegate = self
    }

    static func open(_ bytes: Data, at url: URL, browser: PrivateBrowser, goal: String) async throws -> PrivateDocument {
        let encoded = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#
        guard let rules = try await GuardedWebRules.compiled(encoded) else { throw PrivateSiteError.closed }
        let html = String(decoding: bytes, as: UTF8.self)
        var source = ""
        if html.localizedCaseInsensitiveContains("<script") {
            let loader = PrivateScriptSession(browser: browser, origin: try browser.checked(url))
            let parser = PrivateDocument(url, rules: rules, scripts: loader)
            try await parser.load(Data("<!doctype html><html><body></body></html>".utf8))
            do { source = try await parser.evaluate(PrivateScriptSession.source(), values: ["html":html]) }
            catch { throw PrivateSiteError.unavailable }
            loader.cancel()
        }
        if source.isEmpty {
            let document = PrivateDocument(url, rules: rules)
            try await document.load(bytes)
            try await document.observe(goal: goal)
            return document
        }
        let scripts = PrivateScriptSession(browser: browser, origin: try browser.checked(url))
        let onlyAssets = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^tandem-asset:","resource-type":["script","style-sheet"]},"action":{"type":"ignore-previous-rules"}}]"#
        guard let filter = try await GuardedWebRules.compiled(onlyAssets) else { throw PrivateSiteError.closed }
        let live = PrivateDocument(url, rules: filter, scripts: scripts)
        try await live.load(Data(source.utf8))
        try await live.observe(goal: goal)
        return live
    }

    private func load(_ bytes: Data) async throws {
        guard let web else { throw PrivateSiteError.closed }
        try await withCheckedThrowingContinuation { continuation in
            loading = continuation
            if web.load(bytes, mimeType: "text/html", characterEncodingName: "UTF-8", baseURL: url) == nil {
                finish(false)
            }
        }
    }

    func observe(goal: String, afterSubmission: Bool = false) async throws {
        guard let bind = Self.bind else { throw PrivateSiteError.unavailable }
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        var last: PrivatePage?
        repeat {
            try Task.checkCancellation()
            let text = try await evaluate(bind, values: ["live": scripts == nil ? "no" : "yes", "goal":goal])
            let snapshot = try JSONDecoder().decode(PrivatePage.self, from: Data(text.utf8))
            guard snapshot.origin == (try PrivateSiteRequest.origin(url)) else { throw PrivateSiteError.destination }
            if scripts == nil || (snapshot.ready && last == snapshot && scripts?.reads == 0 && (!afterSubmission || snapshot != page)) {
                scripts?.seal()
                page = snapshot
                return
            }
            last = snapshot
            try await Task.sleep(for: .milliseconds(60))
        } while ContinuousClock.now < deadline
        throw afterSubmission ? PrivateSiteError.uncertain : PrivateSiteError.unavailable
    }

    func prepare(_ body: String, to url: URL) async throws -> PrivatePost {
        if let chrome { return try await chrome.prepare(destination:url, scriptOnly:page.scriptOnly) }
        guard let scripts else { return PrivatePost(form: body) }
        do {
            let request = try await scripts.prepare(self, destination: url, body: body)
            try await validate()
            guard try await encoded() == body else { throw PrivateSiteError.changed }
            return request
        } catch {
            scripts.cancel()
            throw error
        }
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

    func evaluate(_ code: String, values: [String: String] = [:], in context: WKContentWorld? = nil) async throws -> String {
        guard let web else { throw PrivateSiteError.closed }
        return try await withCheckedThrowingContinuation { continuation in
            web.callAsyncJavaScript(code, arguments: ["values": values], in: nil, in: context ?? world) { result in
                if case .success(let value as String) = result { continuation.resume(returning: value) }
                else { continuation.resume(throwing: PrivateSiteError.changed) }
            }
        }
    }

    func validate() async throws {
        if let chrome { return try await chrome.validate() }
        guard try await evaluate("return valid() ? 'yes' : 'no'") == "yes" else { throw PrivateSiteError.changed }
    }

    func fill(_ values: [String: String]) async throws {
        if let chrome { return try chrome.stage(values,fields:page.fields) }
        let result = try await evaluate("return deliver(values)", values: values)
        guard result == "ok" else { throw result == "partial" ? PrivateSiteError.partial : PrivateSiteError.changed }
    }

    func encoded() async throws -> String {
        if chrome != nil { return "" }
        let result = try await evaluate("return pack()")
        guard result.hasPrefix("ok:") else { throw PrivateSiteError.changed }
        return String(result.dropFirst(3))
    }
}

extension PrivateBrowser {
    func personalPage(_ url: URL, present: (WKWebView) async throws -> Bool) async throws -> Bool {
        _ = try checked(url)
        if let live = current, live.url == url, let web = live.web, let scripts = live.scripts,
           live.page.kind == "challenge" || live.page.status == "challenge" {
            let handoff = UUID()
            generation = handoff
            scripts.giveControl(handoff)
            defer {
                web.stopLoading()
                scripts.cancel()
                if current === live { current = nil }
            }
            _ = try await live.evaluate("""
            window.addEventListener("submit", async event => {
                const form = event.target
                const button = event.submitter
                if (event.defaultPrevented || !(form instanceof HTMLFormElement)) return
                const url = new URL(button?.hasAttribute("formaction") ? button.formAction : form.action)
                const method = button?.hasAttribute("formmethod") ? button.formMethod : form.method
                if (url.origin !== location.origin || method !== "post") return
                event.preventDefault()
                const response = await fetch(url, {method:"POST",body:new URLSearchParams(new FormData(form,button))})
                const html = new DOMParser().parseFromString(await response.text(),"text/html")
                document.body.replaceWith(html.body)
            })
            return "ok"
            """, in: .page)
            let returned = try await present(web)
            return returned && generation == handoff
        }
        takeOver()
        let handoff = generation
        let web = OutboundGuard.privateWebView()
        let cookies = web.configuration.websiteDataStore.httpCookieStore
        for cookie in session.configuration.httpCookieStorage?.cookies(for: url) ?? [] {
            await cookies.setCookie(cookie)
        }
        web.load(URLRequest(url: url))
        let resume = try await present(web)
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
