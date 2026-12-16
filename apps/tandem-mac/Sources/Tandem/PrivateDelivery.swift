import Foundation
import CryptoKit

struct PrivateSiteJob: Sendable {
    let task: String
    let generation: Int
    let turn: String?
    let attempt: String?
    let thread: String
    let ledger: NativeEffectLedgerStore
    let authority: @Sendable () -> NativeCompanionWorkerAuthority
    var active: @MainActor @Sendable () -> Bool
}

struct PrivateReview: VaultPrivateValue {
    var merchant: String
    var action: NativeActionClass
    var purpose: String
    var account: String = ""
    var payment: String = ""
    var delivery: String = ""
    var billing: String = ""
    var order: PrivateOrder?
}

enum PrivatePrompt: VaultPrivateValue {
    case choose(VaultCategory, [CompanionVault.Summary], String)
    case address([CompanionVault.Address])
    case code(String, String)
    case recipient(String)
    case review(PrivateReview)
    case estimate(PrivateOrder, String)
    case handoff(URL)
}

enum PrivateAnswer: VaultPrivateValue {
    case approve
    case select(CompanionVault.Selection)
    case enter(VaultEntry, save: Bool)
    case address(Int)
    case code(String)
    case decline
    case takeOver
}

struct PrivateSelection: VaultPrivateValue {
    let item: CompanionVault.Item
    let reference: CompanionVault.Selection?
    let summary: CompanionVault.Summary?
    var oneTimeCode: String?

    func verify(_ access: VaultAccess) throws {
        if let reference, let summary {
            guard try access.store.read(reference, for: summary.use) == item else { throw PrivateSiteError.changed }
        }
    }
}

@MainActor
final class PrivateDelivery {
    typealias Prompt = @MainActor (PrivatePrompt) async throws -> PrivateAnswer
    let job: PrivateSiteJob
    let intent: PrivateSiteRequest
    let access: VaultAccess
    let browser: PrivateBrowser
    let controller: UUID
    let prompt: Prompt
    var picks: [PrivateSelection] = []
    var preferred: CompanionVault.Selection?
    var beforeDelivery: ((NativeActionClass, PrivateDocument) async throws -> Void)?
    private var delivered = Set<String>()
    private var opening: (rules: Int, grants: Int)?
    private var verified: CompanionVault.Version?
    private var account: String?

    init(job: PrivateSiteJob, intent: PrivateSiteRequest, access: VaultAccess, browser: PrivateBrowser, prompt: @escaping Prompt) {
        self.job = job
        self.intent = intent
        self.access = access
        self.browser = browser
        controller = browser.generation
        self.prompt = prompt
    }

    func check() throws {
        guard !Task.isCancelled, job.active(), browser.generation == controller,
              job.thread.lowercased() == access.scope.companion.uuidString.lowercased(),
              try browser.checked(intent.site) == browser.top else { throw PrivateSiteError.closed }
        try access.verify()
        if let opening {
            let live = job.authority()
            guard opening.rules == live.resolver.revision, opening.grants == live.grantsRevision else { throw PrivateSiteError.changed }
        }
        if picks.contains(where: { $0.reference != nil }) {
            let version = try access.current(for: access.scope).version
            if verified == nil || version != verified {
                for pick in picks { try pick.verify(access) }
                if let preferred, try access.store.catalog().preferred != preferred { throw PrivateSiteError.changed }
                verified = version
            }
        }
    }

    func ask(_ question: PrivatePrompt) async throws -> PrivateAnswer {
        try check()
        let answer = try await prompt(question)
        try check()
        switch answer {
        case .decline: throw PrivateSiteError.decline
        case .takeOver: throw PrivateSiteError.handoff
        default: return answer
        }
    }

    func matchesRequest(_ row: CompanionVault.Summary) -> Bool {
        guard let choice = intent.choice(row.category) else { return false }
        if row.category == .card && choice.contains(#/^\d{4}$/#) { return row.subtitle.hasSuffix(choice) }
        return [row.title, row.subtitle].contains { !$0.isEmpty && choice.localizedCaseInsensitiveCompare($0) == .orderedSame }
    }

    func verifyAccount(_ page: PrivatePage) throws {
        if let account, page.account != account { throw PrivateSiteError.changed }
        if !page.account.isEmpty { account = page.account }
        if let first = picks.first(where: { if case .login = $0.item { return true }; return false }),
           case .login(let used) = first.item {
            guard page.account == used.username else { throw PrivateSiteError.changed }
        } else if let requested = intent.choice(.login) {
            let known = try access.enrolled() ? access.store.list().filter { $0.use == .login(origin: browser.top) && matchesRequest($0) } : []
            guard !page.account.isEmpty, known.isEmpty ? requested == page.account.lowercased() :
                known.count == 1 && known[0].subtitle == page.account else { throw PrivateSiteError.changed }
        }
    }

    func choose(_ category: VaultCategory, origin: String, expected: String = "") async throws -> PrivateSelection {
        try check()
        let catalog = try access.enrolled() ? access.store.catalog() : CompanionVaultStore.Catalog()
        let rows = catalog.rows(category).filter { row in
            if category == .card && !expected.isEmpty { return row.subtitle.hasSuffix(expected) }
            if case .login(let site) = row.use { return site == origin && (expected.isEmpty || row.subtitle == expected) }
            return true
        }
        let matches = rows.filter { matchesRequest($0) }
        let answer: PrivateAnswer
        let specified = intent.choice(category) != nil
        if let row = matches.first, matches.count == 1 {
            answer = .select(row.selection)
        } else if !specified, matches.isEmpty, category == .card, let preferred = catalog.preferred, rows.contains(where: { $0.selection == preferred }) {
            self.preferred = preferred
            answer = .select(preferred)
        } else if !specified, rows.count == 1, let row = rows.first {
            answer = .select(row.selection)
        } else {
            answer = try await ask(.choose(category, rows, origin))
        }
        let pick: PrivateSelection
        switch answer {
        case .select(let selection):
            guard let row = rows.first(where: { $0.selection == selection }) else { throw PrivateSiteError.changed }
            pick = .init(item: try access.store.read(selection, for: row.use), reference: selection, summary: row)
        case .enter(let entry, let save):
            guard entry.category == category, entry.source == nil, category != .login || entry.origin == origin else {
                throw PrivateSiteError.destination
            }
            let item = try entry.contents().0
            if save {
                if try !access.enrolled() { try access.enroll() }
                let selection = try entry.save(in: access.store)
                pick = .init(item: item, reference: selection, summary: try item.summary(for: selection))
            } else {
                pick = .init(item: item, reference: nil, summary: nil, oneTimeCode: entry.keepCode ? entry.code : nil)
            }
        default: throw PrivateSiteError.decline
        }
        if case .login(let login) = pick.item, !expected.isEmpty, login.username != expected { throw PrivateSiteError.changed }
        if case .card(let card) = pick.item, !expected.isEmpty, !card.digits.hasSuffix(expected) { throw PrivateSiteError.changed }
        picks.append(pick)
        verified = nil
        return pick
    }

    func decision(_ action: NativeActionClass) throws -> NativeRuleDecision {
        try check()
        let live = job.authority()
        if opening == nil { opening = (live.resolver.revision, live.grantsRevision) }
        let rule = live.resolver.decide(for: action, honoringLimitedUse: true).decision
        guard rule != .handOff else { throw PrivateSiteError.held }
        return rule
    }

    func operation(_ purpose: String) -> String {
        nativeTaskDigest(Data([job.thread, intent.source.conversationID, intent.source.messageID.uuidString, purpose].joined(separator: "\n").utf8))
    }

    var siteProof: String {
        nativeTaskDigest(Data((access.account + "\n" + browser.top).utf8))
    }

    func checkoutProof(_ url: URL) -> String {
        nativeTaskDigest(Data((access.account + "\n" + url.absoluteString).utf8))
    }

    func identity(_ record: NativeEffectRecord) -> [String:String] {
        (try? JSONDecoder().decode([String:String].self, from: Data(record.proposal.argumentsJSON.utf8))) ?? [:]
    }

    func fingerprint(_ order: PrivateOrder) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let proof = try encoder.encode(order) + Data(browser.top.utf8)
        if try access.enrolled() {
            let head = try access.current(for: access.scope)
            return Data(HMAC<SHA256>.authenticationCode(for: proof, using: head.key)).base64EncodedString()
        }
        return nativeTaskDigest(proof + Data(access.account.utf8))
    }

    func authorize(_ details: PrivateReview, document: PrivateDocument, parent: PrivateDocument? = nil) async throws -> NativeEffectRecord {
        let ledger = job.ledger
        let action = details.action
        let initial = job.authority()
        let choice = try decision(action)
        let key = operation(details.purpose)
        let identity = UUID().uuidString
        let revisions = picks.compactMap { $0.reference?.revision.uuidString }
        let scope = [identity, controller.uuidString, browser.profile.uuidString, document.id.uuidString, document.page.origin] + revisions
        let binding = nativeTaskDigest(Data(scope.joined(separator: "\n").utf8))
        var arguments: [String: NativeJSONValue] = ["binding": .string(binding), "purpose": .string(details.purpose), "site": .string(siteProof)]
        if let order = details.order {
            arguments["order"] = .string(try fingerprint(order))
            arguments["request"] = .string(checkoutProof(intent.site))
            arguments["checkout"] = .string(checkoutProof(document.url))
        }
        let proposal = NativeEffectProposal(
            id: identity, taskID: job.task, generation: job.generation, toolID: "private_site", function: details.purpose,
            argumentsJSON: NativeEffectProposal.canonicalArguments(.object(arguments)), target: nil, action: action,
            rulesRevision: initial.resolver.revision, grantsRevision: initial.grantsRevision, conversationID: intent.source.conversationID,
            expiresAtMilliseconds: NativeEffectProposal.expiry(from: ledger.now()), idempotencyKey: key, turnID: job.turn, turnAttempt: job.attempt)
        let record = try ledger.propose(proposal)
        if choice.requiresConfirmation {
            do {
                guard case .approve = try await ask(.review(details)) else { throw PrivateSiteError.decline }
            } catch {
                try ledger.decline(digest: record.digest, decisionID: nil, reply: nil)
                throw error
            }
        }
        try await document.validate()
        try await parent?.validate()
        try check()
        let active = job.authority()
        let resolved = active.resolver.decide(for: action, honoringLimitedUse: true)
        guard browser.current === (parent ?? document), active.resolver.revision == initial.resolver.revision,
              active.grantsRevision == initial.grantsRevision, choice == resolved.decision else { throw PrivateSiteError.changed }
        let reply: NativeJSONValue? = choice.requiresConfirmation ? .object(["digest":.string(record.digest)]) : nil
        let authority = job.authority
        let admission = try ledger.admit(digest: record.digest, generation: job.generation, rulesRevision: active.resolver.revision,
                                         grantsRevision: active.grantsRevision, decision: choice, decisionID: reply == nil ? nil : identity,
                                         reply: reply, live: {
            let latest = authority()
            return (latest.resolver.revision, latest.grantsRevision)
        }, rulesDurable: active.resolver.durable, authorizedBy: resolved.authorizedBy)
        guard case .admitted = admission else { throw PrivateSiteError.changed }
        do {
            try await beforeDelivery?(action, document)
            try await document.validate()
            try await parent?.validate()
            try valid(record)
            guard browser.current === (parent ?? document), delivered.insert(record.digest).inserted else { throw PrivateSiteError.changed }
        } catch {
            try absent(record)
            throw error
        }
        return record
    }

    func valid(_ record: NativeEffectRecord) throws {
        try check()
        let live = job.authority()
        guard live.resolver.revision == record.proposal.rulesRevision,
              live.grantsRevision == record.proposal.grantsRevision, job.ledger.now() < record.proposal.expiresAt,
              try job.ledger.record(digest: record.digest)?.state == .admitted else { throw PrivateSiteError.changed }
    }

    func absent(_ record: NativeEffectRecord) throws {
        try job.ledger.markUncertain(digest: record.digest, reason: "stopped")
        try job.ledger.observe(digest: record.digest, .absent)
    }

    func finish(_ record: NativeEffectRecord, _ outcome: String) throws {
        try job.ledger.settle(digest: record.digest, receipt: .object(["outcome":.string(outcome)]), modelClaim: nil)
    }
}
