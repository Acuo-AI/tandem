import Foundation
import GRDB
import Synchronization

@MainActor
enum PrivateCheckoutSelftest {
    static func run() async throws {
        let check = NativeTaskFixture.require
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
        var dsh = false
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
                let step = try await (dsh ? NativeDSHWorker.step(claimed, environment: environment, model: model) :
                    NativeCompanionWorker.step(claimed, environment: environment, model: model))
                dsh.toggle()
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
        chat.sendText("Sign in and buy my cart at " + merchant.origin + "/login with my Work card and ship it to Studio", fromComposer: true)
        for _ in 0..<1000 {
            if chat.selected?.messages.last?.state == .complete && chat.turnExecutions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let actual = chat.selected?.messages.last?.text ?? ""
        try check(actual == "The store confirmed your order." && merchant.orders.count == 1 && transport.histories.isEmpty,
                  "A typed chat reaches the store directly with no inference requests. \(actual)")
        chat.privateSites.revoke(merchant.origin)
        try check(chat.privateSites.profiles.isEmpty, "Revoking site access closes the private session")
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
