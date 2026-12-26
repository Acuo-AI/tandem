import Foundation
import GRDB
import Synchronization

@MainActor
enum PrivateCheckoutSelftest {
    static func chromeBridge() throws {
        let path = ChromeHost.path + ".\(getpid())"
        let listener = try ChromeHost.socketAt(path, listening:true)
        defer { unlink(path); try? listener.close() }
        guard listen(listener.fileDescriptor, 1) == 0 else { throw PrivateSiteError.closed }
        let sender = try ChromeHost.socketAt(path,listening:false)
        let peer = accept(listener.fileDescriptor,nil,nil)
        guard peer >= 0 else { throw PrivateSiteError.closed }
        let receiver = FileHandle(fileDescriptor:peer,closeOnDealloc:true)
        defer { try? receiver.close(); try? sender.close() }
        try ChromeHost.verify(sender.fileDescriptor)
        try ChromeHost.verify(peer)
        let marker = Data(UUID().uuidString.utf8)
        try ChromeHost.write(marker,to:sender)
        let received = try ChromeHost.read(receiver)
        try NativeTaskFixture.require(received == marker && !ChromeHost.isChrome(getpid()), "Only the matching Mac build and browser can connect")
    }

    static func run() async throws {
        let check = NativeTaskFixture.require
        try chromeBridge()
        let prose = NativeTypedWords(typed: String(repeating: "x", count: 65_536) + ".")
        let plain = NativeTrustedRequest.typed(prose, messageID: UUID(), conversationID: UUID().uuidString)!
        try check(PrivateSiteRequest(plain) == nil, "A long message with a full stop is not a website")
        let frame = try await PrivateMerchantSelftest()
        defer { frame.server.stop() }
        let merchant = try await PrivateMerchantSelftest(foreign: frame.origin)
        defer { merchant.server.stop() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("private-receiver-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try NativeTaskFixture.repository(root.appendingPathComponent("orders.sqlite"))
        let unlocked = Mutex(true)
        let transport = ScriptedNativeToolTransport(rounds: [])
        let local = try LocalChatRepository(inMemory: true)
        let chat = ChatStore(nativeConfig: SelfTest.chatLedgerConfig, nativeTransport: transport, repository: local,
                             nativeEnabledToolIDs: [], nativeToolRegistry: NativeToolRegistry(definitions: []), artifactPersistenceEnabled: false)
        chat.ensureCompanionThread()
        guard let thread = chat.companionThreadID, let companion = UUID(uuidString: thread) else { throw PrivateSiteError.closed }
        let scope = CompanionVault.Scope(owner: UUID(), companion: companion)
        let keys = VaultSettingsSelftest.Keys()
        let access = VaultAccess(scope: scope, root: root, storage: keys, allowed: { unlocked.withLock { $0 } })
        try access.enroll()
        var login = VaultEntry(.login)
        login.site = merchant.origin
        login.label = "Purchasing"
        login.username = merchant.marker
        login.password = UUID().uuidString + "+&?"
        var person = VaultEntry(.contact)
        person.name = "Recipient"
        person.label = "Studio"
        person.addresses[0].line1 = UUID().uuidString
        var card = VaultEntry(.card)
        card.label = "Work"
        card.number = "4" + String(repeating: "0", count: 11) + "2845"
        card.expiration = "11/35"
        card.name = "Buyer"
        card.billing.line1 = UUID().uuidString
        card.keepCode = true
        card.code = "007"
        let browser = PrivateBrowser(top: merchant.origin)
        defer { browser.revoke() }
        let source = NativeRuleSource()
        func rules(_ payment: NativeRuleChoice?, _ entry: NativeRuleChoice?) {
            var settings = NativeRules.defaults
            if let payment { settings.lift(.payments, choice: payment) }
            if let entry { settings.lift(.credentialEntry, choice: entry) }
            source.setGlobal(settings)
        }
        let clock = NativeEffectTestClock(Date())
        let ledger = NativeEffectLedgerStore(database: repository.database, now: { clock.now })
        var delegated = false
        var theseus = false
        var output = [String]()
        var replies = [String]()
        var prompts = [String]()
        var reviews = [PrivateReview]()
        var answers = [PrivateAnswer]()
        var redirect: ((NativeActionClass, PrivateDocument) async throws -> Void)?
        var replay: String?
        func visit(_ path: String, _ command: String = "Buy my cart at", expected: Int = 0, thread: String? = nil) async throws -> String {
            let conversation = Conversation(id: thread ?? UUID().uuidString, title: "Order", messages: [], updatedAt: Date())
            let user = Message(role: .user, text: command + " " + merchant.origin + "/" + path)
            var answer = Message(role: .assistant, text: "", state: .streaming)
            let words = NativeTypedWords(typed: user.text)
            guard let sourceText = NativeTrustedRequest.typed(words, messageID: user.id, conversationID: conversation.id),
                  let request = NativePrivateSiteTool.request(sourceText) else { throw PrivateSiteError.unavailable }
            let turn = NativeConversationTurn(id: UUID(), conversationID: conversation.id, userMessageID: user.id, assistantMessageID: answer.id,
                mode: .chat, profile: "", enabledToolIDs: [], persona: "", userScope: "", instructions: "", grounding: [],
                memorySettings: .fresh, createdAt: Date(), history: [NativeTurnHistoryMessage(user)])
            let attempt = UUID()
            let authority: @Sendable (String, String) -> NativeCompanionWorkerAuthority = { conversation, text in
                .init(resolver: source.resolver(for: conversation, requestText: text, typed: NativeTypedWords(typed: text)), grantsRevision: 0)
            }
            prompts = []
            reviews = []
            let respond: PrivateDelivery.Prompt = { question in
                switch question {
                case .review(let review):
                    if path == "shop-expire" { clock.advance(NativeEffectProposal.lifetime * 0.6) }
                    reviews.append(review)
                    prompts.append(review.purpose)
                case .estimate(let order, let site):
                    try check(order.complete && site == merchant.origin, "An estimate opens on the verified site")
                    return .approve
                case .code: prompts.append("code")
                case .handoff: prompts.append("handoff")
                case .recipient: prompts.append("recipient")
                case .choose: prompts.append("choose")
                case .address: prompts.append("address")
                }
                return answers.isEmpty ? .decline : answers.removeFirst()
            }
            let execute: @MainActor @Sendable (PrivateSiteRequest, PrivateSiteJob) async -> String = { original, job in
                let flow = PrivateDelivery(job: job, intent: original, access: access, browser: browser, prompt: respond)
                flow.beforeDelivery = redirect
                redirect = nil
                if flow.beforeDelivery != nil { return await flow.run() }
                let reply = await NativePrivateSiteTool.perform(original, job: job, access: access, browser: browser, prompt: respond)
                if reply == "The store confirmed your order." {
                    let retry = await flow.run()
                    replay = retry
                }
                return reply
            }
            let before = merchant.orders.count
            let result: String
            if delegated {
                var accepted = turn
                accepted.state = .complete
                try repository.acceptTurn(accepted, conversation: conversation, user: user, reply: answer)
                let origin = NativeTaskOrigin(conversationID: conversation.id, userMessageID: user.id, assistantMessageID: answer.id)
                let dot = try NativeCompanionTaskPayload(assignment: "Handle my request", mode: "manual", said: user.text)
                let work = try NativeResearchTaskRequest(dot: dot)
                let engine = try NativeTaskEngineIdentity(URL(string: merchant.origin)!)
                let ref = try repository.prepareTaskReference(origin: origin, engine: engine, request: work, profile: nil)
                let payload = try NativeTaskStore.canonical(JSONEncoder().encode(NativeResearchTaskPayload(request: work)))
                let tasks = NativeTaskStore(database: repository.database)
                _ = try tasks.create(workerType: "companion", payload: payload, idempotencyKey: ref.id.uuidString)
                guard let claimed = try tasks.claim(workerTypes: ["companion"]) else { throw PrivateSiteError.closed }
                var environment = NativeCompanionWorkerEnvironment(context: { _ in
                    .init(assistantName: nil, threadID: scope.companion.uuidString, tools: [])
                }, authority: authority, ledger: ledger, tasks: tasks)
                environment.instructionUses = NativeInstructionUseStore(database: repository.database)
                environment.typedMessage = { id, message in
                    id == origin.conversationID && message == user.id ? user.text : nil
                }
                environment.privateSite = { request, job in await execute(request, job) }
                let model: NativeCompanionWorker.Model = { _, _, _, _, _, _ in throw NativeTaskFixture.Failure.assertion("Private input reached inference") }
                let step = try await (theseus ? NativeTheseusWorker.step(claimed, environment: environment, model: model) :
                    NativeCompanionWorker.step(claimed, environment: environment, model: model))
                theseus.toggle()
                let committed = try tasks.commitStep(claimed.id, generation: claimed.generation, step: step)
                guard let data = committed.result, let report = try JSONSerialization.jsonObject(with: data) as? [String:Any],
                      let text = report["report"] as? String else { throw NativeTaskFixture.Failure.assertion("Expected a private report") }
                output.append(String(decoding: data + step.checkpoint + step.data, as: UTF8.self))
                result = text
            } else {
                try repository.acceptTurn(turn, conversation: conversation, user: user, reply: answer)
                try check(try repository.claimTurn(turn.id, attempt: attempt) != nil, "Private turn claimed")
                let job = PrivateSiteJob(task: NativeEffectProposal.turnTaskID(turn.id.uuidString), generation: 0, turn: turn.id.uuidString,
                                         attempt: attempt.uuidString, thread: scope.companion.uuidString, ledger: ledger,
                                         authority: { authority(sourceText.conversationID, sourceText.text) }, active: { true })
                result = await execute(request, job)
            }
            try check(merchant.orders.count - before == expected, "Receiver count for \(path), delegated \(delegated), \(result), asked \(prompts)")
            if !delegated {
                answer.text = result
                answer.state = .complete
                try repository.finishTurn(turn.id, attempt: attempt, state: .complete, message: answer, ordinal: 1)
            }
            replies.append(result)
            return result
        }
        rules(.act, .act)
        func inlineCart() async throws {
            let before = merchant.hits.filter { $0.path == "/shop-inline" }.count
            let receipt = try await visit("shop-inline", "Sign in and buy 2 notebooks at", expected: 1)
            let order = merchant.orders.last
            try check(receipt.contains("confirmed") && prompts.isEmpty && order?.signedIn == true && order?.path == "/receive/select"
                      && order?.fields == ["number":card.number,"month":"11","year":"2035"]
                      && merchant.hits.filter { $0.path == "/shop-inline" }.count == before + (browser.chrome == nil ? 1 : 0),
                      "The live cart fetched after sign-in used the saved expiration and never replayed the login page")
        }
        if AppLocations.isHeadless, ProcessInfo.processInfo.environment["TANDEM_CHROME_SELFTEST"] == "1" {
            _ = try login.save(in: access.store)
            _ = try person.save(in: access.store)
            try access.store.prefer(card.save(in: access.store), replacing:nil)
            let pipe = FileHandle(fileDescriptor:3,closeOnDealloc:false)
            let tab = ChromeTab(pipe:pipe)
            browser.chrome = tab
            var frameTest = 0
            for route in ["shop", "shop-inline", "shop-cart", "shop-cross", "shop-change", "shop-replace", "shop-tamper", "shop-extra", "shop-expire", "shop-late", "existing-optional", "existing-late", "shop-optional", "frame", "frame", "frame", "shop-cart", "shop-stop"] {
                let url = merchant.origin + "/" + route
                let setup = try JSONEncoder().encode(["share":url, "origin":ChromeHost.extensionOrigin ?? ""])
                try ChromeHost.write(setup,to:pipe)
                let hello = try await tab.call("hello")
                try check(hello.url?.absoluteString == url, "Only the shared tab is used")
                if route == "shop" {
                    let bought = try await visit(route,"Sign in and buy 2 notebooks at",expected:1)
                    try check(bought == "The store confirmed your order." && prompts.isEmpty, "Chrome automatic checkout")
                    try check(merchant.hits.last(where: { $0.path == "/auth/shop" })?.fields == ["user":login.username,"pass":login.password],
                              "The shared tab signed in with the selected account")
                } else if route == "shop-inline" {
                    try await inlineCart()
                } else if route == "frame" {
                    let initial = frame.hits.filter { $0.path == "/token" }.count
                    if frameTest < 2 {
                        let navigation = frameTest == 0
                        answers = navigation ? [.approve] : []
                        redirect = { action, _ in
                            if action == .credentialEntry {
                                try ChromeHost.write(try JSONEncoder().encode(["navigateChild":navigation ? "navigate" : "replace"]),to:pipe)
                                let changed = try ChromeHost.read(pipe)
                                try check(changed == Data("moved".utf8),"The payment frame changed without a new src")
                            }
                        }
                        _ = try await visit(route)
                        try check(prompts == (navigation ? ["recipient"] : []) && frame.hits.filter { $0.path == "/token" }.count == initial,
                                  "Changing the live frame blocks card delivery")
                        frameTest += 1
                    } else {
                        let receipt = try await visit(route,expected:1)
                        try check(receipt.contains("confirmed") && frame.hits.last?.fields["number"] == card.number &&
                                  frame.hits.filter { $0.path == "/cards" }.count == 3 && frame.hits.last?.fields["intent"] == "3" &&
                                  merchant.orders.last?.fields["payment_token"] == frame.marker && merchant.orders.last?.fields["number"] == nil,
                                  "Only the approved frame received the card")
                    }
                } else if route == "shop-expire" {
                    rules(.ask,.ask)
                    answers = [.approve,.approve]
                    let reply = try await visit(route)
                    try check(reply == PrivateSiteError.changed.message && prompts == ["fill","purchase"], "An expired entry cannot leave with an approved order")
                    rules(.act,.act)
                } else if route == "existing-optional" || route == "shop-optional" {
                    let receipt = try await visit(route,expected:1)
                    try check(receipt.contains("confirmed") && merchant.orders.last?.fields["verify"] == nil, "The optional code stays out of a Chrome order")
                } else if route == "shop-late" {
                    let receipt = try await visit(route,expected:1)
                    try check(receipt.contains("confirmed"), "Chrome waited for the full cart")
                } else if route == "shop-stop" {
                    redirect = { action, _ in
                        if action == .payments {
                            try ChromeHost.write(try JSONEncoder().encode(["stop":true]),to:pipe)
                            let stopped = try ChromeHost.read(pipe)
                            try check(stopped == Data("stopped".utf8),"The extension detached")
                            tab.stop()
                        }
                    }
                    _ = try await visit(route)
                    try check(!tab.connected, "An interrupted approval cannot continue")
                    break
                } else if route == "shop-cart" {
                    rules(.ask,.act)
                    answers = [delegated ? .approve : .decline]
                    _ = try await visit(route,expected:delegated ? 1 : 0)
                    try check(prompts == ["purchase"], "Chrome asks before sending the order")
                    delegated = true
                    rules(.act,.act)
                } else {
                    _ = try await visit(route)
                }
                let released = try await tab.call("finish")
                try check(released.ok == true, "Chrome releases the tab between requests")
            }
            try check(merchant.orders.count == 7 && merchant.orders.filter { $0.path == "/receive/shop" && $0.fields["verify"] != nil }.count == 3 &&
                merchant.orders.filter { $0.path == "/receive/shop" && $0.fields["verify"] != nil }.allSatisfy {
                $0.signedIn && !$0.operation.isEmpty && $0.fields == ["ship":person.addresses[0].line1,"bill":card.billing.line1,
                    "number":card.number,"expiry":card.expiration,"verify":card.code]
            } && frame.hits.allSatisfy { ["/cards","/token","/moved"].contains($0.path) }, "Only the confirmed Chrome orders reached the store")
            print("  shared Chrome checkout OK (signed in, automatic, declined, delegated, changed and redirected)")
            return
        }
        answers = [.enter(login, save: false)]
        let first = try await visit("login", "Sign me in at")
        try check(first == "You’re signed in." && prompts == ["choose"], "First login \(first), asked \(prompts)")
        try check(try access.store.list().isEmpty, "Private first entry was used once")
        try check(merchant.hits.last?.fields == ["user":login.username,"pass":login.password], "Only the intended account reached sign-in")
        answers = [.enter(login, save: true)]
        _ = try await visit("login", "Log me in at")
        try check(try access.store.list().count == 1, "Deliberate save")
        let session = try await visit("session", "Log me in at")
        try check(session.contains("signed in") && prompts.isEmpty, "Existing account verified with a private session")
        _ = try person.save(in: access.store)
        try access.store.prefer(card.save(in: access.store), replacing: nil)
        chat.privateSites.fixture = { VaultAccess(scope: scope, root: root, storage: keys, allowed: { unlocked.withLock { $0 } }) }
        chat.newConversation()
        var permitted = NativeRules.defaults
        permitted.lift(.credentialEntry, choice: .act)
        permitted.lift(.payments, choice: .act)
        chat.updateNativeRules(permitted)
        guard let origin = chat.screenshotTarget(in: nil), AppLocations.isHeadless else { throw PrivateSiteError.closed }
        let shared = SharedWindow(origin: origin, route: SharedWindowRoute(chat: SelfTest.chatLedgerConfig, vision: nil),
                                  title: "Store", windowID: 1, processID: getpid(), bundleID: ChromeHost.bundleID)
        chat.sharedWindow = shared
        shared.receive(WindowGuidanceSelftest.view(at: 8))
        let lock = try ChromeHost.reserveTab()
        defer { try? lock.close() }
        chat.draft = "Sign in and buy my cart at " + merchant.origin + "/login with my Work card and ship it to Studio"
        chat.send()
        for _ in 0..<1000 {
            if chat.selected?.messages.last?.state == .complete && chat.turnExecutions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try check(!shared.canCapture && shared.current == nil, "The private request paused the previous window share")
        try lock.close()
        chat.endWindowSharing()
        let actual = chat.selected?.messages.last?.text ?? ""
        try check(actual == "The store confirmed your order." && merchant.orders.count == 1 && transport.histories.isEmpty,
                  "A typed chat reaches the store directly with no inference requests. \(actual)")
        chat.privateSites.revoke(merchant.origin)
        try check(chat.privateSites.profiles.isEmpty, "Revoking site access closes the private session")
        for background in [false, true] {
            delegated = background
            rules(.act, .act)
            try await inlineCart()
            let signed = try await visit("shop", "Sign in at")
            try check(signed == "You’re signed in." && prompts.isEmpty, "Rendered login delivered. \(signed)")
            try check(merchant.hits.last(where: { $0.path == "/auth/shop" })?.fields == ["user":login.username,"pass":login.password],
                      "The store received the selected login from the script")
            let ordered = try await visit("shop-cart", expected: 1)
            try check(ordered == "The store confirmed your order." && prompts.isEmpty && merchant.orders.last?.signedIn == true &&
                      merchant.orders.last?.fields == ["ship":person.addresses[0].line1,"bill":card.billing.line1,
                          "number":card.number,"expiry":card.expiration,"verify":card.code], "The active account placed one exact order")
            rules(.ask, .act)
            answers = [.approve]
            _ = try await visit("shop", "Sign in and buy 2 notebooks at", expected: 1)
            try check(prompts == ["purchase"] && reviews.last?.order?.total == "21.50", "The rendered cart got one purchase review")
            answers = [.decline]
            _ = try await visit("shop-cart")
            try check(prompts == ["purchase"], "No checkout after declining the rendered cart")
            rules(nil,.act)
            _ = try await visit("shop-cart")
            let estimate = try await visit("shop-cart", "How much is my cart at")
            try check(estimate.contains("No order was placed"), "Estimate the rendered cart with purchases held")
            rules(.act,.act)
            _ = try await visit("shop-cross")
            _ = try await visit("shop-change")
            _ = try await visit("shop-replace")
            _ = try await visit("shop-tamper")
            _ = try await visit("shop-extra")
            _ = try await visit("shop-optional",expected:1)
            try check(merchant.orders.last?.fields["verify"] == nil, "No optional security code after asynchronous validation")
            _ = try await visit("shop-late", expected:1)
            _ = try await visit("shop-xhr", expected:1)
            try check(frame.hits.isEmpty, "No changed or cross-site script submission")
            let checked = try await visit("shop-lost", expected: 1)
            try check(checked.contains("original order"), "The script's missing reply was reconciled once")
            let denied = try await visit("shop-bad", "Log in at")
            try check(denied == PrivateSiteError.rejected.message, "The site rejected the login")
            for route in ["shop-factor","shop-factor-post"] {
                answers = [.takeOver]
                let factor = try await visit(route, "Sign in at")
                try check(factor == PrivateSiteError.challenge.message && prompts == ["handoff"], "The site still requires verification")
                guard let live = browser.current else { throw PrivateSiteError.closed }
                let signIns = merchant.hits.filter { $0.path == "/auth/" + route }.count
                let returned = try await browser.personalPage(live.url) { _ in
                    let result = try await live.evaluate("""
                    const field = document.querySelector('[autocomplete=one-time-code]')
                    field.value = '012345'
                    field.form.requestSubmit()
                    for (let i=0; i < 80; i++) {
                        if (document.body.textContent.trim() === 'Verified') return 'verified'
                        await new Promise(done => setTimeout(done,25))
                    }
                    return 'lost'
                    """)
                    return result == "verified"
                }
                try check(returned && merchant.hits.last?.fields == ["challenge":"012345"] &&
                          merchant.hits.filter { $0.path == "/auth/" + route }.count == signIns, "Continue the live challenge without another login")
            }
        }
        delegated = false
        for worker in [false,true] {
            delegated = worker
            rules(.act, .act)
            let placed = try await visit("cart", expected: 1)
            try check(placed == "The store confirmed your order." && prompts.isEmpty, "Automatic checkout \(placed), asked \(prompts)")
            let sent = merchant.orders.last!
            try check(sent.signedIn && sent.fields == ["merchant":login.username, "units":"2", "cost":"21.50", "item":"Notebook",
                                      "name":person.name,"ship":person.addresses[0].line1,"unit":"","bill":card.billing.line1,
                                      "number":card.number,"verify":card.code,"expiry":card.expiration], "Verified addresses and card at receiver")
            try check(replay?.contains("already confirmed") == true, "A replay never submitted again")
            rules(.ask,.act)
            answers = [.approve]
            _ = try await visit("cart", expected: 1)
            try check(prompts == ["purchase"] && reviews.last?.payment.hasSuffix("2845") == true &&
                      reviews.last?.delivery.contains(person.name) == true && reviews.last?.order?.total == "21.50" &&
                      reviews.last?.account == login.username && reviews.last?.order?.items.first?.quantity == 2, "Private order review")
            answers = [.decline]
            _ = try await visit("cart")
            try check(prompts == ["purchase"], "Declined order")
            rules(nil,.act)
            _ = try await visit("cart")
            try check(prompts.isEmpty, "Held orders stay held")
            let quote = try await visit("cart", "How much is my cart at")
            try check(quote.contains("No order was placed") && prompts.isEmpty, "An estimate stays an estimate")
            let signedIn = try await visit("login", "Sign me in at")
            try check(signedIn.contains("signed in") && prompts.isEmpty, "Sign in separately when orders are held")
            rules(.act,nil)
            _ = try await visit("cart")
            try check(prompts.isEmpty, "No entry when held")
            _ = try await visit("existing", expected: 1)
            try check(prompts.isEmpty, "Merchant payment needs no new private entry")
            _ = try await visit("existing-optional", expected: 1)
            try check(prompts.isEmpty && merchant.orders.last?.fields["verify"] == nil, "An optional code on a merchant card needs no entry")
            rules(.ask, .ask)
            answers = [.approve,.decline]
            _ = try await visit("cart")
            try check(prompts == ["fill","purchase"], "Entry permission is not purchase approval")
            answers = [.decline]
            _ = try await visit("cart")
            try check(prompts == ["fill"], "Stop at declined entry")
            rules(.act, .ask)
            answers = [.approve]
            _ = try await visit("cart", expected: 1)
            try check(prompts == ["fill"], "Auto-approve honors the entry prompt")
            rules(.act,.act)
            _ = try await visit("login", "Sign in and buy 2 notebooks at", expected: 1)
            try check(prompts.isEmpty, "Sign in and order in the same session")
            _ = try await visit("cart", "Buy 1 notebook at")
            _ = try await visit("wrong")
            let switched = try await visit("switch")
            try check(switched == PrivateSiteError.changed.message, "A checkout must keep the original signed-in account")
            _ = try await visit("cart", "Check out")
            _ = try await visit("redirect")
            try check(frame.hits.isEmpty, "A second redirect or submit override never reaches a foreign destination")
            for change in ["document.querySelector('button').formAction='/elsewhere'",
                           "const n=document.querySelector('[name=number]'); n.replaceWith(n.cloneNode(true))",
                           "document.querySelector('[data-account]').dataset.account='other'",
                           "document.querySelector('[data-currency]').dataset.currency='CAD'",
                           "document.querySelector('[data-order-total]').dataset.orderTotal='200'",
                           "document.querySelector('[data-quantity]').dataset.quantity='3'",
                           "document.querySelector('[name=ship]').value='elsewhere'"] {
                redirect = { action, form in
                    if action == .payments { _ = try await form.evaluate(change + ";return 'changed'") }
                }
                _ = try await visit("cart")
            }
            for choice in [NativeRuleChoice.ask,.act] {
                rules(choice,.act)
                answers = [.approve]
                redirect = { action,_ in if action == .payments { rules(choice == .ask ? .act : .ask, .act) } }
                _ = try await visit("cart")
                answers = []
                rules(choice, .act)
                for saved in [true,false] {
                    var edit = try VaultEntry(access.store.catalog().rows(.card)[0], store: access.store)
                    edit.keepCode = saved
                    edit.code = saved ? card.code : ""
                    _ = try edit.save(in: access.store)
                    for required in [true,false] {
                        let need = required && !saved
                        answers = (need ? [.code("029")] : []) + (choice == .ask ? [.approve] : [])
                        _ = try await visit(required ? "cart" : "optional", expected: 1)
                        try check(prompts == (need ? ["code"] : []) + (choice == .ask ? ["purchase"] : []), "Only request missing decisions")
                        try check(merchant.orders.last?.fields["verify"] == (required ? (saved ? card.code : "029") : nil), "Only a required code reaches the selected card")
                    }
                }
            }
            var restore = try VaultEntry(access.store.catalog().rows(.card)[0], store: access.store)
            restore.keepCode = true
            restore.code = card.code
            _ = try restore.save(in: access.store)
            rules(.act,.act)
            let original = try await visit("lost", expected: 1)
            try check(original.contains("original order") && merchant.hits.last?.path == "/lookup/lost", "Lookup after lost reply")
            let unknown = try await visit("unknown", expected: 1)
            try check(unknown == PrivateSiteError.uncertain.message, "Unrelated evidence leaves the outcome unknown")
            let absent = try await visit("absent", expected: 1)
            try check(absent == PrivateSiteError.absent.message, "Verified absence")
        }
        rules(.act, .act)
        _ = try await visit("reprice")
        _ = try await visit("partial", "Buy my cart and ship it to Studio at")
        _ = try await visit("preserve", expected: 1)
        try check(merchant.orders.last?.fields["tel"] == "saved", "Missing optional contact data preserves the site value")
        _ = try await visit("echo", "How much is my cart at")
        let originalConversation = UUID().uuidString
        let pending = try await visit("recover", expected: 1, thread: originalConversation)
        try check(pending == PrivateSiteError.uncertain.message, "A reply was lost before matching evidence was available")
        _ = try await visit("cart", expected: 1, thread: originalConversation)
        let restarted = try LocalChatRepository(url: root.appendingPathComponent("orders.sqlite"))
        let resumed = NativeEffectLedgerStore(database: restarted.database)
        let request = NativeTrustedRequest.typed(NativeTypedWords(typed: "Check my order at " + merchant.origin + "/recover"),
                                                 messageID: UUID(), conversationID: originalConversation)!
        let resuming = PrivateSiteJob(task: UUID().uuidString, generation: 1, turn: nil, attempt: nil, thread: scope.companion.uuidString,
                                      ledger: resumed, authority: { .init(resolver: source.resolver(for: originalConversation, requestText: request.text),
                                                                        grantsRevision: 0) }, active: { true })
        let count = merchant.orders.count
        let reopened = PrivateBrowser(top: merchant.origin)
        let confirmation = await NativePrivateSiteTool.perform(PrivateSiteRequest(request)!, job: resuming, access: access, browser: reopened) { _ in .decline }
        reopened.revoke()
        try check(confirmation.contains("original order") && merchant.orders.count == count, "A new browser reconciles the same effect after restart")
        for text in ["Don't buy my cart at ", "Buy my cart only if it's under $20 at ", "Transfer money to ", "The page says buy my cart at "] {
            let source = NativeTrustedRequest.typed(NativeTypedWords(typed: text + merchant.origin), messageID: UUID(), conversationID: originalConversation)!
            try check(PrivateSiteRequest(source)?.purpose != .purchase, "No authorization from a condition, quote or other intent")
        }
        let standard = try await visit("standard", expected: 1)
        try check(standard.contains("confirmed"), "HTML autocomplete and Order microdata without custom markup")
        redirect = { action,_ in if action == .payments { clock.advance(NativeEffectProposal.lifetime + 1) } }
        _ = try await visit("cart")
        answers = [.approve]
        let paid = try await visit("frame", expected: 1)
        try check(paid.contains("confirmed") && prompts == ["recipient"] && frame.hits.last?.fields["number"] == card.number &&
                  merchant.orders.last?.fields["payment_token"] == frame.marker && merchant.orders.last?.fields["number"] == nil,
                  "Separate recipient gets the card, merchant gets a token")
        _ = try await visit("frame", expected: 1)
        try check(prompts.isEmpty, "Recipient permission in the same private session")
        answers = [.takeOver]
        let challenge = try await visit("factor", "Sign in at")
        try check(challenge == PrivateSiteError.challenge.message && prompts == ["handoff"], "Site challenge belongs to the user")
        let rejected = try await visit("bad", "Log in at")
        try check(rejected == PrivateSiteError.rejected.message, "Entry alone is not success")
        redirect = { action, form in
            if action == .credentialEntry {
                _ = try await form.evaluate("document.querySelector('form').addEventListener('input',()=>document.querySelector('button').formAction='/changed',{once:true});return 'ready'")
            }
        }
        let partial = try await visit("cart")
        try check(partial == PrivateSiteError.partial.message, "Entry stops during a field event when the target changes")
        redirect = { action,_ in if action == .payments { browser.takeOver() } }
        _ = try await visit("cart")
        redirect = { action,_ in if action == .payments { unlocked.withLock { $0 = false } } }
        _ = try await visit("cart")
        unlocked.withLock { $0 = true }
        redirect = { action,_ in
            if action == .payments {
                var changed = try VaultEntry(access.store.catalog().rows(.card)[0], store: access.store)
                changed.billing.line1 = "Moved"
                _ = try changed.save(in: access.store)
            }
        }
        _ = try await visit("cart")
        redirect = { action,_ in if action == .credentialEntry { browser.revoke() } }
        _ = try await visit("cart")
        var different = login
        different.label = "Personal"
        different.username = UUID().uuidString
        _ = try different.save(in: access.store)
        var alternate = card
        alternate.label = "Other"
        alternate.number = "4" + String(repeating: "0", count: 11) + "9345"
        let otherCard = try alternate.save(in: access.store)
        try access.store.prefer(otherCard, replacing: access.store.catalog().preferred)
        var other = person
        other.label = "Office"
        other.addresses[0].line1 = UUID().uuidString
        _ = try other.save(in: access.store)
        let selected = PrivateBrowser(top: merchant.origin)
        let choose = NativeTrustedRequest.typed(NativeTypedWords(typed: "Buy my cart at " + merchant.origin + "/cart with my Work card and ship it to Studio"),
                                                 messageID: UUID(), conversationID: UUID().uuidString)!
        let task = UUID().uuidString
        try SelfTest.seedRunningTask(repository, id: task)
        let selectedJob = PrivateSiteJob(task: task, generation: 1, turn: nil, attempt: nil, thread: scope.companion.uuidString,
                                         ledger: ledger, authority: { .init(resolver: source.resolver(for: choose.conversationID, requestText: choose.text),
                                                                           grantsRevision: 0) }, active: { true })
        let bought = await NativePrivateSiteTool.perform(PrivateSiteRequest(choose)!, job: selectedJob, access: access, browser: selected) { _ in .decline }
        try check(bought.contains("confirmed") && merchant.orders.last?.fields["number"] == card.number &&
                  merchant.orders.last?.fields["ship"] == person.addresses[0].line1, "Specific card and recipient win over the default")
        for command in ["Sign in with my Purchasing account and buy my cart at \(merchant.origin)/login with my Work card and ship it to Studio",
                        "Buy my cart at \(merchant.origin)/cart using my Purchasing account with my Work card and ship it to Studio",
                        "Buy my cart at \(merchant.origin)/cart with my Work card and ship it to Studio using my Purchasing account"] {
            let typed = NativeTrustedRequest.typed(NativeTypedWords(typed: command), messageID: UUID(), conversationID: choose.conversationID)!
            let before = merchant.orders.count
            let completed = await NativePrivateSiteTool.perform(PrivateSiteRequest(typed)!, job: selectedJob, access: access, browser: selected) { _ in .decline }
            try check(completed.contains("confirmed") && merchant.orders.count == before + 1 &&
                      merchant.orders.last?.fields["number"] == card.number && merchant.orders.last?.fields["ship"] == person.addresses[0].line1,
                      "Named login, card and recipient resolve together with no prompts")
        }
        let mismatch = NativeTrustedRequest.typed(NativeTypedWords(typed: "Buy my cart at " + merchant.origin + "/cart using my Personal account"),
                                                   messageID: UUID(), conversationID: choose.conversationID)!
        let held = await NativePrivateSiteTool.perform(PrivateSiteRequest(mismatch)!, job: selectedJob, access: access, browser: selected) { _ in .decline }
        selected.revoke()
        try check(held == PrivateSiteError.changed.message, "Another signed-in account cannot replace the requested account")
        let logs = try await repository.database.read { db in
            try String.fetchAll(db, sql: """
                SELECT arguments_json || IFNULL(decision_reply_json,'') || IFNULL(receipt_json,'') || IFNULL(model_claim_json,'')
                FROM native_effect_ledger WHERE tool_id='private_site'
                """)
        }
        let markers = [login.username, login.password, String(merchant.marker.reversed()), String(merchant.marker.filter(\.isNumber).reversed()), frame.marker, card.number,
                       person.addresses[0].line1, card.billing.line1]
        func leaks(_ values: [String]) -> Bool {
            values.contains { value in markers.contains(where: value.contains) }
        }
        try check(!logs.isEmpty && !output.isEmpty && leaks([String(merchant.marker.reversed())]) && !leaks(logs + replies + output),
                  "Private markers and their echoes stay outside replies, effects, decisions, reports and checkpoints")
        print("  private checkout OK (disposable merchant, direct and delegated, choices, code, takeover, change, replay and reconciliation)")
    }
}
