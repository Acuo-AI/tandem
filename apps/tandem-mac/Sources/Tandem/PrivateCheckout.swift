import Foundation

@MainActor
extension PrivateDelivery {
    func open(_ url: URL, parent: PrivateDocument? = nil) async throws -> PrivateDocument {
        try check()
        return try await browser.page(url, parent: parent, check: check)
    }

    func run() async -> String {
        do {
            try check()
            browser.goal = intent.purpose
            let history = try job.ledger.privateOperations(conversation: intent.source.conversationID)
            if intent.purpose == .status {
                let page = checkoutProof(intent.site)
                let found = history.filter { record in
                    let proof = identity(record)
                    return record.proposal.action == .payments && [.completed, .admitted, .uncertain].contains(record.state) &&
                        proof["site"] == siteProof && (proof["request"] == page || proof["checkout"] == page)
                }
                guard let previous = found.first else { return "I couldn’t find an order for this page in this conversation." }
                if found.count == 1 { return try await reconcile(previous) }
                var results = [String]()
                for order in found {
                    let outcome: String
                    do { outcome = try await reconcile(order) }
                    catch let error as PrivateSiteError { outcome = error.message }
                    results.append(order.createdAt.formatted(date: .abbreviated, time: .standard) + " · " + outcome)
                }
                return results.joined(separator: "\n")
            }
            if intent.purpose == .purchase, let previous = history.first(where: {
                $0.proposal.idempotencyKey == operation("purchase") && [.admitted,.uncertain,.completed].contains($0.state)
            }) {
                return try await reconcile(previous)
            }
            if intent.purpose == .purchase { _ = try decision(.payments) }
            var document = try await open(intent.site)
            if document.page.kind == "unknown", document.page.account.isEmpty, let next = URL(string: document.page.next), next.host != nil {
                document = try await open(next)
            }
            if document.page.kind == "login" {
                document = try await login(document)
            }
            if document.page.kind == "challenge" || document.page.status == "challenge" { throw PrivateSiteError.challenge }
            if intent.purpose == .login {
                guard !document.page.account.isEmpty else { throw PrivateSiteError.unavailable }
                try verifyAccount(document.page)
                return "You’re signed in."
            }
            if !document.page.account.isEmpty { try verifyAccount(document.page) }
            if document.page.kind != "purchase", let next = URL(string: document.page.next), next.host != nil {
                document = try await open(next)
            }
            let page = document.page!
            try verifyAccount(page)
            if intent.purpose == .estimate {
                guard page.order.complete else { throw PrivateSiteError.unavailable }
                _ = try await ask(.estimate(page.order, browser.top))
                return "I showed the estimate privately. No order was placed."
            }
            return try await checkout(document)
        } catch let error as PrivateSiteError {
            if [.challenge,.handoff,.unavailable].contains(error) {
                let url = browser.current?.url ?? intent.site
                let accepted = error == .handoff ? true : (try? await asksForControl(url)) == true
                if accepted {
                    if error != .challenge { browser.takeOver() }
                    return error == .challenge ? PrivateSiteError.challenge.message : PrivateSiteError.handoff.message
                }
            }
            return error.message
        } catch is CompanionVault.Failure {
            return "I couldn’t open the selected details. Check Vault in Settings."
        } catch {
            return "I couldn’t verify the site. Check your connection and the website address."
        }
    }

    private func asksForControl(_ url: URL) async throws -> Bool {
        try check()
        if case .takeOver = try await prompt(.handoff(url)) { return true }
        return false
    }

    private func destination(_ form: PrivateDocument) throws -> URL {
        guard !form.page.unsafe, let destination = URL(string: form.page.action),
              try browser.checked(destination) == form.page.origin else { throw PrivateSiteError.destination }
        return destination
    }

    private func login(_ form: PrivateDocument) async throws -> PrivateDocument {
        let site = form.page.origin
        let url = try destination(form)
        _ = try decision(.credentialEntry)
        let pick = try await choose(.login, origin: site, expected: form.page.account)
        guard case .login(let login) = pick.item, login.origin == site else { throw PrivateSiteError.destination }
        var inputs = [String: String]()
        for field in form.page.fields {
            switch field.purpose {
            case "current-password": inputs[field.name] = login.password
            case "username", "email": inputs[field.name] = login.username
            default: throw PrivateSiteError.unavailable
            }
        }
        guard form.page.fields.filter({ $0.purpose == "current-password" }).count == 1,
              form.page.account == login.username || inputs.count == 2 else { throw PrivateSiteError.unavailable }
        let review = PrivateReview(merchant: site, action: .credentialEntry, purpose: "login", account: login.username)
        let record = try await authorize(review, document: form)
        let body = try await fill(form, inputs: inputs, record: record)
        let reply: PrivateDocument
        do {
            let post = try await form.prepare(body, to: url)
            reply = try await browser.page(url, post: post, submitting: form, operation: record.proposal.idempotencyKey) { try self.valid(record) }
        } catch {
            try? job.ledger.markUncertain(digest: record.digest, reason: "sign_in_unknown")
            throw PrivateSiteError.uncertain
        }
        if reply.page.kind == "challenge" || reply.page.status == "challenge" {
            try finish(record, "verification_requested")
            throw PrivateSiteError.challenge
        }
        if reply.page.status == "rejected" {
            try finish(record, "rejected")
            throw PrivateSiteError.rejected
        }
        guard reply.page.account == login.username, reply.page.kind != "login" else {
            try job.ledger.markUncertain(digest: record.digest, reason: "account_unknown")
            throw PrivateSiteError.uncertain
        }
        try finish(record, "signed_in")
        return reply
    }

    private func fill(_ form: PrivateDocument, inputs: [String: String], record: NativeEffectRecord) async throws -> String {
        do {
            try valid(record)
            try await form.fill(inputs)
            try valid(record)
            return try await form.encoded()
        } catch {
            try? job.ledger.markUncertain(digest: record.digest, reason: "entry_interrupted")
            throw PrivateSiteError.partial
        }
    }

    private func cardFrame(_ document: PrivateDocument) async throws -> PrivateDocument? {
        guard !document.page.frame.isEmpty else { return nil }
        guard !document.page.card, let url = URL(string: document.page.frame) else { throw PrivateSiteError.destination }
        let origin = try PrivateSiteRequest.origin(url)
        if !browser.origins.contains(origin) {
            guard case .approve = try await ask(.recipient(origin)) else { throw PrivateSiteError.decline }
            browser.grant(origin)
        }
        try await document.validate()
        let frame: PrivateDocument
        if let chrome = document.chrome {
            let reply = try await chrome.tab.call("card", document: chrome.token, fields: ["url":url.absoluteString])
            guard reply.url == url else { throw PrivateSiteError.destination }
            frame = try PrivateDocument(tab:chrome.tab, reply:reply, origin:origin)
        } else {
            frame = try await open(url, parent: document)
        }
        guard frame.page.kind == "card", frame.page.card, !frame.page.delivery, !frame.page.billing,
              frame.page.fields.allSatisfy({ $0.purpose.hasPrefix("cc-") }) else { throw PrivateSiteError.destination }
        _ = try destination(frame)
        return frame
    }

    private func checkout(_ document: PrivateDocument) async throws -> String {
        let page = document.page!
        let order = page.order
        _ = try decision(.payments)
        guard page.kind == "purchase", order.complete, intent.requests(order), !page.unsafe else { throw PrivateSiteError.unavailable }
        let url = try destination(document)
        if !page.delivery, let name = intent.choice(.contact), !NativeTypedWords.holds(order.delivery, name) {
            throw PrivateSiteError.changed
        }
        if !page.card, page.frame.isEmpty, let method = intent.choice(.card), !NativeTypedWords.holds(order.payment, method) {
            throw PrivateSiteError.changed
        }
        let requiresEntry = !page.fields.isEmpty || !page.frame.isEmpty
        if requiresEntry { _ = try decision(.credentialEntry) }
        let frame = try await cardFrame(document)
        let lastFour = order.payment.filter(\.isNumber).suffix(4)
        let method = lastFour.count == 4 ? "Card •••• " + lastFour : (order.payment.isEmpty ? "" : "Selected payment method")
        var details = PrivateReview(merchant: browser.top, action: .credentialEntry, purpose: "fill", account: page.account,
                                    payment: String(method), delivery: order.delivery, billing: order.billing)
        let values = try await checkoutValues(document, cardFrame: frame, details: &details)
        guard !details.payment.isEmpty else { throw PrivateSiteError.unavailable }
        var entry: NativeEffectRecord?
        if requiresEntry {
            var review = details
            if let frame { review.merchant += "\n" + frame.page.origin }
            entry = try await authorize(review, document: document)
        }
        var topInputs = values.top
        if let frame, let entry {
            do {
                try await document.validate()
                let body = try await fill(frame, inputs: values.frame, record: entry)
                let endpoint = try destination(frame)
                let post = try await frame.prepare(body, to: endpoint)
                try await document.validate()
                let response = try await browser.page(endpoint, post: post, submitting: frame, operation: entry.proposal.idempotencyKey, parent: document) {
                    try self.valid(entry)
                }
                guard !response.page.token.isEmpty, response.page.status == "tokenized" else { throw PrivateSiteError.uncertain }
                topInputs["payment_token"] = response.page.token
            } catch {
                try? job.ledger.markUncertain(digest: entry.digest, reason: "card_entry_unknown")
                throw PrivateSiteError.uncertain
            }
        }
        var staged: NativeEffectRecord?
        if let entry {
            _ = try await fill(document, inputs: topInputs, record: entry)
            if document.chrome != nil { staged = entry }
            else { try finish(entry, "filled") }
        }
        defer {
            if let staged {
                if frame != nil { try? finish(staged, "card_entered") }
                else { try? absent(staged) }
            }
        }
        try await document.validate()
        try check()
        details.action = .payments
        details.purpose = "purchase"
        details.order = order
        let purchase = try await authorize(details, document: document)
        let post: PrivatePost
        do {
            if document.canRefresh {
                let fresh = try await browser.page(document.url, preview: true) { try self.valid(purchase) }
                guard fresh.url == document.url, fresh.page == page else { throw PrivateSiteError.changed }
            }
            try await document.validate()
            let body = try await document.encoded()
            try valid(purchase)
            if let staged { try valid(staged) }
            post = try await document.prepare(body, to: url)
            if let staged { try valid(staged) }
            try valid(purchase)
            guard try destination(document) == url else { throw PrivateSiteError.changed }
        } catch {
            try absent(purchase)
            throw PrivateSiteError.changed
        }
        let result: PrivateDocument
        do {
            result = try await browser.page(url, post: post, submitting: document, operation: purchase.proposal.idempotencyKey) {
                try self.valid(purchase)
                if let staged { try self.valid(staged) }
            }
            if let delivered = staged {
                try finish(delivered, "filled")
                staged = nil
            }
        } catch {
            if let delivered = staged {
                try? job.ledger.markUncertain(digest: delivered.digest, reason: "entry_interrupted")
                staged = nil
            }
            try? job.ledger.markUncertain(digest: purchase.digest, reason: "missing_reply")
            return try await reconcile(purchase, lookup: page.lookup)
        }
        if result.page.kind == "challenge" || result.page.status == "challenge" {
            try job.ledger.markUncertain(digest: purchase.digest, reason: "verification_requested")
            throw PrivateSiteError.challenge
        }
        guard try matches(result.page, purchase), !result.page.receipt.isEmpty, result.page.status == "confirmed" else {
            try job.ledger.markUncertain(digest: purchase.digest, reason: "unconfirmed")
            return try await reconcile(purchase, lookup: page.lookup)
        }
        try finish(purchase, "ordered")
        return "The store confirmed your order."
    }

    private func matches(_ page: PrivatePage, _ record: NativeEffectRecord) throws -> Bool {
        guard page.origin == browser.top, page.order.complete, identity(record)["site"] == siteProof else { return false }
        var proof = page.order
        if page.operation == record.proposal.idempotencyKey {
            if try identity(record)["order"] == fingerprint(proof) { return true }
            proof.reservedOrder = ""
        } else {
            guard page.operation.isEmpty, !page.receipt.isEmpty, page.receipt == proof.reservedOrder else { return false }
        }
        return try identity(record)["order"] == fingerprint(proof)
    }

    private func reconcile(_ record: NativeEffectRecord, lookup: String? = nil) async throws -> String {
        try check()
        guard identity(record)["site"] == siteProof, let saved = try job.ledger.record(digest: record.digest) else { throw PrivateSiteError.uncertain }
        if saved.state == .completed { return "The store already confirmed this order." }
        guard saved.state == .uncertain else { throw PrivateSiteError.uncertain }
        if NativeCompanionWorker.observedAbsent(saved) { throw PrivateSiteError.absent }
        let location: String
        if let lookup { location = lookup } else { location = try await open(intent.site).page.lookup }
        guard !location.isEmpty, let url = URL(string: location), try browser.checked(url) == browser.top else {
            throw PrivateSiteError.uncertain
        }
        let result: PrivateDocument
        do { result = try await browser.page(url, operation: saved.proposal.idempotencyKey, check: check) }
        catch { throw PrivateSiteError.uncertain }
        guard try matches(result.page, saved) else { throw PrivateSiteError.uncertain }
        if result.page.status == "absent" {
            try job.ledger.observe(digest: saved.digest, .absent)
            throw PrivateSiteError.absent
        }
        guard result.page.status == "confirmed", !result.page.receipt.isEmpty else { throw PrivateSiteError.uncertain }
        try job.ledger.observe(digest: saved.digest, .applied(.object(["outcome": .string("ordered")])))
        return "The store confirmed your original order. I didn’t submit it again."
    }
}
