import Foundation
import Network
import Synchronization

final class PrivateMerchantSelftest: Sendable {
    struct Hit: Sendable, VaultPrivateValue {
        let path: String
        let fields: [String:String]
        let operation: String
        let signedIn: Bool
    }
    let marker = UUID().uuidString
    let server: OwnSettingsLoopbackServer
    private let requests = Mutex([Hit]())
    var hits: [Hit] { requests.withLock { $0 } }
    var orders: [Hit] { hits.filter { $0.path.hasPrefix("/receive/") } }
    var origin: String { "http://127.0.0.1:\(server.port)" }
    let foreign: String

    init(foreign: String = "") async throws {
        self.foreign = foreign
        server = try await OwnSettingsLoopbackServer()
        server.respond { [weak self] connection in
            self?.read(connection, buffer: Data())
        }
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] part, _, end, _ in
            guard let self, let part, !part.isEmpty else { connection.cancel(); return }
            let data = buffer + part
            let raw = String(decoding: data, as: UTF8.self)
            let sections = raw.components(separatedBy: "\r\n\r\n")
            let lines = sections[0].components(separatedBy: "\r\n")
            func header(_ name: String) -> String {
                lines.first { $0.lowercased().hasPrefix(name + ":") }.map { String($0.dropFirst(name.count+1)).trimmingCharacters(in: .whitespaces) } ?? ""
            }
            guard sections.count > 1, sections[1].utf8.count >= (Int(header("content-length")) ?? 0) else {
                if end { connection.cancel() } else { self.read(connection, buffer: data) }
                return
            }
            let path = String(lines[0].split(separator:" ").dropFirst().first ?? "")
            var fields = [String:String]()
            for pair in sections[1].split(separator:"&") {
                let parts = pair.split(separator:"=", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 { fields[String(parts[0])] = String(parts[1]).replacingOccurrences(of:"+", with:" ").removingPercentEncoding }
            }
            if header("content-type").hasPrefix("application/json"),
               let json = try? JSONDecoder().decode([String:String].self, from: Data(sections[1].utf8)) {
                fields = json
            }
            let hit = Hit(path: path, fields: fields, operation: header("idempotency-key"),
                          signedIn: header("cookie").contains("session=" + self.marker))
            self.requests.withLock { $0.append(hit) }
            if path == "/receive/lost" || path == "/receive/unknown" || path == "/receive/recover" { connection.cancel(); return }
            let redirect = path == "/hop" ? self.foreign + "/blocked" : path == "/redirect" ? self.origin + "/hop" : nil
            let script = path == "/shop.js"
            let type = script ? "text/javascript" : "text/html"
            let body = script ? self.shopScript : "<!doctype html><html><body>" + self.render(hit) + "</body></html>"
            let line = redirect.map { "302 Found\r\nLocation: " + $0 } ?? "200 OK"
            let cookie = ["/auth/login", "/auth/shop", "/auth/shop-inline"].contains(path) ? "Set-Cookie: session=\(self.marker); Path=/; HttpOnly\r\n" : ""
            let message = "HTTP/1.1 " + line + "\r\n" + cookie + "Content-Type: \(type)\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body
            connection.send(content: Data(message.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func render(_ hit: Hit) -> String {
        let path = hit.path
        if let content = shopPage(hit) { return content }
        let suffix = String(path.split(separator:"/").last ?? "")
        let repriced = path == "/reprice" && hits.filter({ $0.path == path }).count > 1
        let amount = path == "/echo" ? String(marker.filter(\.isNumber).reversed()) : repriced ? "23.00" : "21.50"
        let order = """
        <section data-account="\(marker)" data-currency="USD" data-order-total="\(amount)" data-cart-version="one">
        <div data-order-item="Notebook" data-quantity="2"></div></section>
        """
        let form = """
        <input required name="number" autocomplete="cc-number">
        <input name="expiry" autocomplete="cc-exp">
        <input name="verify" autocomplete="cc-csc" \(suffix == "optional" ? "" : "required")>
        """
        if path == "/switch" { return "<p data-account='old'></p><a rel='checkout' href='/cart'>Continue</a>" }
        if path == "/session" {
            return hit.signedIn ? "<p data-account='\(marker)'></p>" : "<form></form>"
        }
        if path == "/standard" || path == "/receive/standard" {
            let facts = """
            <section itemscope itemtype="https://schema.org/Order">
            <div itemprop="customer"><span itemprop="email">\(marker)</span></div>
            <div itemprop="orderedItem"><span itemprop="name">Notebook</span><span itemprop="orderQuantity">2</span></div>
            <meta itemprop="price" content="21.50"><meta itemprop="priceCurrency" content="USD">
            <span itemprop="orderNumber">\(marker)</span></section>
            """
            if path == "/standard" {
                return facts + "<form method='post' action='/receive/standard'>\(form)<button>Buy now</button></form>"
            }
            return facts + "<meta itemprop='orderStatus' content='https://schema.org/OrderProcessing'>"
        }
        if path == "/login" || path == "/factor" || path == "/bad" {
            return """
            <form action="/auth/\(suffix)" method="post"><input name="user" autocomplete="username">
            <input type="password" name="pass" autocomplete="current-password"><button>Sign in</button></form>
            """
        }
        if path.hasPrefix("/auth/") {
            if suffix == "bad" { return "<main data-status='rejected'></main>" }
            if suffix == "factor" { return "<main data-status='challenge'></main>" }
            return "<output>\(String(marker.reversed()))</output><p data-account='\(marker)'></p><a rel='checkout' href='/cart'>Next</a>"
        }
        if path == "/cards" {
            let intent = hits.filter { $0.path == "/cards" }.count
            return "<form method='post' action='/token'><input type='hidden' name='intent' value='\(intent)'>\(form)<button>Continue</button></form>"
        }
        if path == "/token" { return "<input name='payment_token' value='\(marker)' data-status='tokenized'>" }
        if path.hasPrefix("/receive/") || path.hasPrefix("/lookup/") {
            let found = orders.contains { $0.operation == hit.operation }
            let state = suffix == "absent" ? "absent" : "confirmed"
            let pending = path == "/lookup/recover" && hits.filter({ $0.path == path }).count == 1
            let operation = suffix == "unknown" || !found || pending ? "different" : hit.operation
            return order + (suffix.hasPrefix("existing") ? "<span data-payment-method='Card ending 1010'></span>" : "") + "<div data-order-id='ok' data-status='\(state)' data-operation='\(operation)'>\(marker)</div>"
        }
        let card = suffix == "frame" ? "<iframe title='Payment' src='\(foreign)/cards'></iframe><input type='hidden' name='payment_token'>" : form
        let entry = """
        <input name="name" autocomplete="shipping name"><input required name="ship" autocomplete="shipping address-line1">
        <input name="unit" value="old" autocomplete="shipping address-line2">
        <input name="bill" autocomplete="billing address-line1">\(card)
        """
        let partial = "<input type='hidden' name='shipping_id' value='Home'><input name='name' autocomplete='shipping name'>\(form)"
        let preserve = "<input name='tel' autocomplete='shipping tel' value='saved'>"
        let action = suffix == "wrong" ? "formaction='\(foreign)/blocked'" : ""
        return """
        \(order)<link rel="status" href="/lookup/\(suffix)">
        <form method="post" action="/receive/\(suffix)">
        <input type="hidden" name="merchant" value="\(marker)"><input type="hidden" name="cost" value="\(amount)">
        <input type="hidden" name="units" value="2"><input type="hidden" name="item" value="Notebook">
        \(suffix.hasPrefix("existing") ? "<span data-payment-method='Card ending 1010'></span>" : suffix == "partial" ? partial : entry)
        \(suffix == "preserve" ? preserve : "")
        \(suffix == "existing-optional" ? "<input name='verify' autocomplete='cc-csc' value='unused'>" : "")
        <button \(action)>Place order</button></form>
        \(suffix == "existing-late" ? "<script>document.forms[0].onsubmit = () => {setTimeout(() => document.querySelector('[data-order-total]').dataset.orderTotal = '99.00', 15)}</script>" : "")
        """
    }
}
