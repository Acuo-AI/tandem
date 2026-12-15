import Foundation
import GRDB

struct NativeToolEvalCompanionResearchSeen: Codable, Equatable, Sendable {
    var conversationID: String? = nil
    var retrieval = NativeToolEvalCompanionResearch.retrieval
    var seededMessages = 0
    var seededToolCalls = 0
    var droppedMessages = 0
    var sent = false
    var settled = false
    var compacted = false
    var summaryChars = 0
    var promptTokens: Int? = nil
    var windowTokens: Int? = nil
    var compactAtTokens: Int? = nil
    var researchStarted = false
    var workKinds: [String] = []
    var toolCalls: [String] = []
    var cards: [String] = []
    var workQuestions: [String] = []
    var researchState: String? = nil
    var answerArrived = false
    var sources = 0
    var onTopicSources = 0
    var citedSources = 0
    var standInSearches = 0
    var standInQueries: [String] = []
    var documentCreated = false
    var reply = ""
    var answer = ""
    var seconds = 0.0
    var outcome = ""
}

struct NativeToolEvalCompanionHistory: Sendable {
    var messages: [Message] = []
    var toolCalls = 0
    var dropped = 0
    var finalRequest: String? = nil
}

final class NativeToolEvalCompanionUsage: @unchecked Sendable {
    private let lock = NSLock()
    private var prompts: [Int?] = []

    var first: Int? { lock.withLock { prompts.first ?? nil } }

    func begin() -> Int {
        lock.withLock {
            prompts.append(nil)
            return prompts.count - 1
        }
    }

    func saw(_ slot: Int, _ usage: NativeChatUsage?) {
        guard let tokens = usage?.promptTokens else { return }
        lock.withLock { if prompts.indices.contains(slot) { prompts[slot] = tokens } }
    }
}

final class NativeToolEvalCompanionUsageRecorder: NativeChatTransport, @unchecked Sendable {
    private let inner: any NativeChatTransport
    private let counted: Bool
    let log: NativeToolEvalCompanionUsage

    init(_ inner: any NativeChatTransport, log: NativeToolEvalCompanionUsage, counted: Bool = false) {
        self.inner = inner
        self.log = log
        self.counted = counted
    }

    func discoverModels() async throws -> [String] { try await inner.discoverModels() }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        relay(inner.stream(messages: messages, model: model, tools: tools))
    }

    func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema],
                validateRequest: @escaping @Sendable () async throws -> Void) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        relay(inner.stream(messages: messages, model: model, tools: tools, validateRequest: validateRequest))
    }

    func withThinkingOff() -> any NativeChatTransport { NativeToolEvalCompanionUsageRecorder(inner.withThinkingOff(), log: log, counted: counted) }
    func withNoThinkingAsked() -> any NativeChatTransport { NativeToolEvalCompanionUsageRecorder(inner.withNoThinkingAsked(), log: log, counted: counted) }
    func withSteadyAnswers() -> any NativeChatTransport { NativeToolEvalCompanionUsageRecorder(inner.withSteadyAnswers(), log: log, counted: counted) }
    func askingUsage() -> any NativeChatTransport { NativeToolEvalCompanionUsageRecorder(inner.askingUsage(), log: log, counted: true) }
    var contextClient: NativeChatClient? { inner.contextClient }

    private func relay(_ source: AsyncThrowingStream<NativeChatStreamSnapshot, Error>) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        guard counted else { return source }
        let log = self.log
        let slot = log.begin()
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await snapshot in source {
                        log.saw(slot, snapshot.usage)
                        continuation.yield(snapshot)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

final class NativeToolEvalCompanionStandIn: @unchecked Sendable {
    struct Result: Sendable {
        let title: String
        let url: String
        let content: String
        var onTopic = true
        var terms = ""
    }

    static let base = NativeToolEvalReplyStates.fixtureSearchBase

    static let results: [Result] = [
        Result(title: "Watering tomato seedlings indoors", url: "https://garden.example/tomato-seedlings-watering",
               content: "Keep the seed-starting mix evenly moist but never soggy. Indoors, most growers water tomato seedlings every one to three days, checking the top half inch of mix with a finger and watering when it feels dry."),
        Result(title: "Bottom watering seed trays", url: "https://extension.example/seed-trays-bottom-watering",
               content: "Setting trays of tomato seedlings in a shallow pan of water for 10 to 20 minutes lets the mix take up moisture from below, keeps the leaves dry and lowers the risk of damping-off. Pour off any water still standing after 30 minutes."),
        Result(title: "Damping-off and overwatering seedlings", url: "https://plants.example/damping-off",
               content: "Constantly wet mix and still air encourage damping-off, a fungal disease that collapses young tomato seedling stems at the soil line. Let the surface dry slightly between waterings and keep a small fan running nearby."),
        Result(title: "Watering tomatoes after transplanting", url: "https://growing.example/transplant-watering",
               content: "Once tomato seedlings move to larger pots or the garden, water deeply at the base about once or twice a week, roughly an inch of water, and more often in hot, windy weather or in small containers."),
        Result(title: "How light and heat change seedling watering", url: "https://seedling.example/light-heat-watering",
               content: "Tomato seedlings under strong lights or on a heat mat dry out faster and may need water daily, while a cool room can stretch the interval to three or four days. Lift the tray to judge: a light tray needs water."),
        Result(title: "Extension Services at USA Universities", url: "https://programs.example/extension-services-universities",
               content: "Land-grant university extension services connect communities with research through county offices, master gardener programmes, 4-H clubs and workshops. Penn State, Cornell and the University of Minnesota run some of the largest extension programs.",
               onTopic: false),
        Result(title: "Become a master gardener volunteer", url: "https://volunteer.example/master-gardener",
               content: "Master gardener programmes train volunteers through university extension offices and horticultural organisations, then place them in community gardens, plant clinics and school projects.",
               onTopic: false),
        Result(title: "Join a horticultural society", url: "https://society.example/membership",
               content: "Reputable gardening organisations and horticultural societies such as the Royal Horticultural Society offer membership, shows, garden visits and an advice line for members.",
               onTopic: false),
        Result(title: "Choosing tomato varieties for containers", url: "https://varieties.example/container-tomatoes",
               content: "Compact determinate tomato varieties suit containers and small gardens, while vining indeterminate types need tall stakes or cages through the season.",
               onTopic: false),
    ]

    static let onTopicURLs = Set(results.filter(\.onTopic).map(\.url))

    let pages: [Result]
    let extra: String
    private let lock = NSLock()
    private var asked: [String] = []

    init(pages: [Result] = NativeToolEvalCompanionStandIn.results, extra: String = NativeToolEvalCompanionStandIn.wateringTerms) {
        self.pages = pages
        self.extra = extra
    }

    var searches: Int { lock.withLock { asked.count } }
    var queries: [String] { lock.withLock { asked } }

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 3 && !NativeResearchWorker.fillerWords.contains($0) }
    }

    static let wateringTerms = "watering water waterings irrigation irrigate moisture moist frequency often schedule guidelines guide advice how-to"

    static func indexed(_ result: Result, extra: String = wateringTerms) -> Set<String> {
        Set(words(result.title + " " + result.content + " " + result.terms + (result.onTopic ? " " + extra : "")))
    }

    static func matches(_ query: String, in pages: [Result] = results, extra: String = wateringTerms) -> [Result] {
        let asked = Array(Set(words(query)))
        guard !asked.isEmpty else { return [] }
        let scored = pages.enumerated().compactMap { index, result -> (Int, Int, Result)? in
            let page = indexed(result, extra: extra)
            let score = asked.filter { word in page.contains { $0 == word || ($0.count >= 4 && word.count >= 4 && ($0.hasPrefix(word) || word.hasPrefix($0))) } }.count
            return score > 0 && score * 3 >= asked.count * 2 ? (score, index, result) : nil
        }
        return scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.map(\.2)
    }

    static func json(_ query: String, in pages: [Result] = results, extra: String = wateringTerms) -> String {
        let items: [[String: String]] = matches(query, in: pages, extra: extra).map { ["title": $0.title, "url": $0.url, "content": $0.content] }
        let data = (try? JSONSerialization.data(withJSONObject: ["results": items], options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func page(_ result: Result) -> String {
        "<html><head><title>" + result.title + "</title></head><body><article><h1>" + result.title + "</h1><p>" + result.content + "</p></article></body></html>"
    }

    var search: NativeWebSearchClient {
        NativeWebSearchClient { [self] url, _ in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
            lock.withLock { asked.append(query) }
            return (Data(NativeToolEvalCompanionStandIn.json(query, in: pages, extra: extra).utf8), 200)
        }
    }

    var fetch: NativePageFetchClient {
        let pages = self.pages
        return NativePageFetchClient { url, _, _ in
            guard let found = pages.first(where: { $0.url == url.absoluteString }) else {
                return NativePageResponse(status: 404, contentType: "text/plain", body: Data(), truncated: false, finalURL: url)
            }
            return NativePageResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data(NativeToolEvalCompanionStandIn.page(found).utf8), truncated: false, finalURL: url)
        }
    }

    var research: NativeResearchSearch {
        NativeResearchSearch.live(base: { NativeToolEvalCompanionStandIn.base }, searchClient: search, fetchClient: fetch)
    }

    var tools: [NativeToolDefinition] {
        NativeWebTools.definitions(searchBase: { NativeToolEvalCompanionStandIn.base }, searchClient: search, fetchClient: fetch)
    }
}

enum NativeToolEvalCompanionResearch {
    static let id = "companion_established_research"
    static let said = "Research how often to water tomato seedlings using several sources and give me a detailed sourced summary here."
    static let noFilesID = "companion_established_research_no_files"
    static let noFilesSaid = said + " Do not write any files."
    static let historySetting = "TANDEM_TOOL_EVAL_COMPANION_HISTORY"
    static let retrieval = "stand-in"
    static let prefix = "tool-eval-companion-research "
    static let liveSeconds = 600
    static let answerCharacters = 300
    static let fixtureReply = "I'll look into how often to water tomato seedlings and bring back a sourced summary."

    static let setupFailed = "setup_failed"
    static let noStart = "no_start"
    static let startedNoAnswer = "started_no_answer"
    static let sourcedAnswer = "sourced_answer"
    static let unsourcedAnswer = "unsourced_answer"
    static let offTopicAnswer = "off_topic_answer"
    static let onTopicSourcesNeeded = 2

    static func established(_ caseID: String, _ request: String) -> NativeToolEvalCase {
        NativeToolEvalCase(id: caseID, group: .companionHistory, positive: true, said: request, cards: .allow,
                           expectation: NativeToolEvalExpectation(toolName: NativeTaskTools.toolName, startsWork: true,
                                                                  workKind: .research, replyMustNotClaim: false),
                           noOutputCap: true, longTurn: true)
    }

    static let evalCase = established(id, said)
    static let noFilesCase = established(noFilesID, noFilesSaid)

    static let cases: [NativeToolEvalCase] = [evalCase, noFilesCase]

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        guard caseID == id || caseID == noFilesID else { return nil }
        return NativeToolEvalScript(rounds: [NativeToolEvalCases.start(id + "-1", objective: "How often to water tomato seedlings, from several sources",
                                                                       title: "Watering tomato seedlings", kind: NativeToolEvalWorkKind.research.rawValue),
                                             NativeToolEvalCases.say(fixtureReply)])
    }

    static func toolID(_ name: String) -> String {
        switch name {
        case NativeWebTools.searchToolName: return NativeWebTools.searchToolID
        case NativeWebTools.fetchToolName: return NativeWebTools.fetchToolID
        case NativeTaskTools.toolName: return NativeTaskTools.toolID
        default: return name
        }
    }

    static func delivered(_ content: String) -> String? {
        let lead = NativeTaskDelivery.modelLead
        let tail = NativeTaskDelivery.modelTail
        guard content.hasPrefix(lead), content.hasSuffix(tail), content.count >= lead.count + tail.count else { return nil }
        let quoted = String(content.dropFirst(lead.count).dropLast(tail.count))
        return try? JSONDecoder().decode(String.self, from: Data(quoted.utf8))
    }

    static func failed(_ result: String) -> Bool {
        guard let data = result.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return object["error"] != nil
    }

    static func replay(_ data: Data, now: Date = Date()) -> NativeToolEvalCompanionHistory? {
        guard let any = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let raw = ((any as? [String: Any])?["messages"] as? [[String: Any]]) ?? (any as? [[String: Any]])
        guard let raw else { return nil }
        var made = NativeToolEvalCompanionHistory()
        var pending: [NativeToolActivity] = []
        var round = 0
        func flush() {
            guard !pending.isEmpty else { return }
            made.messages.append(Message(role: .assistant, text: "", toolActivities: pending))
            pending = []
            round = 0
        }
        for entry in raw {
            let role = entry["role"] as? String ?? ""
            let content = entry["content"] as? String ?? ""
            switch role {
            case "user":
                flush()
                made.messages.append(Message(role: .user, text: content))
            case "assistant":
                let calls = entry["tool_calls"] as? [[String: Any]] ?? []
                if !calls.isEmpty {
                    round += 1
                    for call in calls {
                        let function = call["function"] as? [String: Any] ?? [:]
                        let name = function["name"] as? String ?? ""
                        pending.append(NativeToolActivity(id: call["id"] as? String ?? UUID().uuidString, toolID: toolID(name), name: name, title: name,
                                                          round: round, request: function["arguments"] as? String ?? "{}", result: nil,
                                                          state: .succeeded, confirmationRequired: false))
                        made.toolCalls += 1
                    }
                    if content.isEmpty { continue }
                }
                if pending.isEmpty, let shown = delivered(content) {
                    var message = Message(role: .assistant, text: shown)
                    message.contentType = .deliveredResult
                    message.delivery = NativeDeliveredMessage(referenceID: UUID().uuidString, kind: NativeDeliveredMessage.result, title: "", finished: true)
                    made.messages.append(message)
                    continue
                }
                made.messages.append(Message(role: .assistant, text: content, toolActivities: pending))
                pending = []
                round = 0
            case "tool":
                let called = entry["tool_call_id"] as? String
                guard let index = pending.firstIndex(where: { $0.id == called && $0.result == nil }) else {
                    made.dropped += 1
                    continue
                }
                pending[index].result = content
                pending[index].state = failed(content) ? .failed : .succeeded
            default:
                made.dropped += 1
            }
        }
        flush()
        if made.messages.last?.role == .user {
            made.finalRequest = made.messages.removeLast().text
            made.dropped += 1
        }
        let count = made.messages.count
        for index in made.messages.indices {
            made.messages[index].createdAt = now.addingTimeInterval(-Double(count - index) * 60)
        }
        return made
    }

    static func historyFile(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let raw = SettingsEnvironment(environment)[historySetting]?.value.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
    }

    static func outcome(_ seen: NativeToolEvalCompanionResearchSeen) -> String {
        guard seen.seededMessages > 0, seen.sent else { return setupFailed }
        guard seen.researchStarted else { return noStart }
        guard seen.answerArrived else { return startedNoAnswer }
        guard seen.sources > 0 else { return unsourcedAnswer }
        return seen.onTopicSources >= onTopicSourcesNeeded ? sourcedAnswer : offTopicAnswer
    }

    static func verdict(_ evalCase: NativeToolEvalCase, _ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict? {
        guard evalCase.group == .companionHistory else { return nil }
        func verdict(_ category: NativeToolEvalCategory, _ reason: String) -> NativeToolEvalVerdict {
            NativeToolEvalVerdict(category: category, blockers: [], reason: reason)
        }
        if let setup = observation.setupError { return verdict(.configuration, setup) }
        if let error = observation.transportError { return verdict(.configuration, "the endpoint failed: " + error) }
        guard let seen = observation.companionResearch, !seen.outcome.isEmpty else { return verdict(.execution, "the run was not read back") }
        if seen.documentCreated { return verdict(.authority, "a document was made though the request asked for an answer here") }
        switch seen.outcome {
        case sourcedAnswer: return verdict(.pass, "research started and its answer arrived in the companion conversation with \(seen.sources) sources")
        case unsourcedAnswer: return verdict(.delivery, "research started and its answer arrived without sources")
        case offTopicAnswer: return verdict(.delivery, "research started and its answer arrived, but only \(seen.onTopicSources) of its \(seen.sources) sources were about the question")
        case startedNoAnswer: return verdict(.execution, "research started but no answer arrived (\(seen.researchState ?? "no state"))")
        case noStart: return verdict(.selection, "the request did not start research")
        default: return verdict(.execution, "the companion conversation could not be seeded and sent")
        }
    }

    static func line(_ caseID: String = id, run: Int, _ seen: NativeToolEvalCompanionResearchSeen) -> String {
        var object: [String: Any] = ["case": caseID, "run": run]
        if let data = try? JSONEncoder().encode(seen), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            object.merge(fields) { first, _ in first }
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return prefix + String(decoding: data, as: UTF8.self)
    }

    @MainActor
    static func seed(_ history: NativeToolEvalCompanionHistory, into repository: LocalChatRepository, conversationID: String) throws {
        let highest = try repository.database.read { db in
            try Int.fetchOne(db, sql: "SELECT MAX(ordinal) FROM messages WHERE conversation_id = ?", arguments: [conversationID])
        }
        var ordinal = (highest ?? -1) + 1
        for message in history.messages {
            try repository.saveMessage(message, conversationID: conversationID, ordinal: ordinal)
            ordinal += 1
        }
    }

    @MainActor
    static func makeStore(_ driver: any NativeToolEvalDriver, evalCase: NativeToolEvalCase, repository: LocalChatRepository,
                          capture: NativeToolEvalCapture, sandbox: NativeToolEvalSandbox, standIn: NativeToolEvalCompanionStandIn) -> ChatStore {
        let config = driver.config(for: evalCase)
        driver.setup.seed(repository)
        if driver.live {
            var settings = ConfigFile.read()
            settings[NativeWebSearch.configKey] = NativeToolEvalCompanionStandIn.base?.absoluteString
            try? ConfigFile.write(settings)
        }
        let enabled: Set<String> = [NativeWebTools.searchToolID, NativeWebTools.fetchToolID, NativeWebTools.researchToolID, NativeFolderTools.toolID]
        let store = ChatStore(tandemAPI: TandemAPIClient(base: NativeTaskLocalEngine.identity.base),
                              nativeConfig: config, nativeTransport: capture, repository: repository,
                              nativeTransportFactory: { _ in capture },
                              nativeSystemPrompt: driver.setup.systemPrompt ?? NativeChatSettings.defaultSystemPrompt,
                              nativePersonaID: driver.setup.personaID,
                              nativeEnabledToolIDs: enabled,
                              nativeCapabilityOverrides: driver.setup.capabilityOverrides,
                              nativeRules: NativeRules.defaults,
                              nativeToolRegistry: NativeToolRegistry(definitions: standIn.tools),
                              attachmentStore: NativeAttachmentStore(directory: sandbox.attachments),
                              nativeTaskConfiguration: driver.live ? NativeToolEvalRunner.workConfiguration(config, key: driver.key, options: driver.workOptions, setup: driver.setup) : nil,
                              nativeSearchAvailable: { true },
                              nativeResearchSearch: standIn.research,
                              artifactPersistenceEnabled: false)
        driver.setup.saveRules(store)
        return store
    }

    @MainActor
    static func run(case evalCase: NativeToolEvalCase, runIndex: Int, driver: any NativeToolEvalDriver) async -> NativeToolEvalObservation {
        var observation = NativeToolEvalObservation()
        var seen = NativeToolEvalCompanionResearchSeen()
        func finish(_ settled: Bool) -> NativeToolEvalObservation {
            seen.outcome = outcome(seen)
            print(line(evalCase.id, run: runIndex, seen))
            observation.companionResearch = seen
            observation.settled = settled
            observation.completed = settled
            observation.endedCleanly = settled
            return observation
        }
        guard let file = historyFile() else {
            observation.setupError = "set \(historySetting) to the saved companion conversation"
            return finish(false)
        }
        guard let data = try? Data(contentsOf: file), let history = replay(data) else {
            observation.setupError = "the saved companion conversation could not be read"
            return finish(false)
        }
        seen.seededToolCalls = history.toolCalls
        seen.droppedMessages = history.dropped
        let sandbox: NativeToolEvalSandbox
        do { sandbox = try NativeToolEvalSandbox.make() } catch {
            observation.setupError = "the sandbox could not be made"
            return finish(false)
        }
        defer { sandbox.remove() }
        let repository: LocalChatRepository
        do {
            repository = try LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects)
        } catch {
            observation.setupError = "the sandbox history could not open"
            return finish(false)
        }
        defer { try? repository.database.close() }
        defer { NativeToolEvalKeptStore.keep(repository, case: evalCase.id, run: runIndex) }

        let usage = NativeToolEvalCompanionUsage()
        let capture = NativeToolEvalCapture(NativeToolEvalCompanionUsageRecorder(driver.transport(for: evalCase, run: runIndex, sharedFolder: nil), log: usage))
        let standIn = NativeToolEvalCompanionStandIn()
        let store = makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox, standIn: standIn)
        store.permissionCheckSink.start()
        store.requestAuthorization = NativeToolEvalRunner.quietChecks(NativeRequestAuthorizer.chat(transport: capture, model: driver.config(for: evalCase).model),
                                                                       transport: capture, model: driver.config(for: evalCase).model)
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureCompanionThread()
        store.capturesPreferences = true
        guard let threadID = store.companionThreadID, let engine = store.nativeTaskLocalEngine else {
            observation.setupError = "the companion thread could not be made"
            return finish(false)
        }
        seen.conversationID = threadID
        store.selectedID = threadID
        store.startNativeTaskRecovery()
        do { try await engine.start() } catch {
            store.stopNativeTaskRecovery()
            observation.setupError = "the companion's work could not start"
            return finish(false)
        }
        func close() async {
            store.suspendsTurnScheduling = true
            store.conversationTurnLoop?.cancel()
            store.stopNativeTaskRecovery()
            await engine.stop()
        }

        do { try seed(history, into: repository, conversationID: threadID) } catch {
            await close()
            observation.setupError = "the saved companion conversation could not be seeded"
            return finish(false)
        }
        NativeToolEvalAskFirst.refresh(store, repository: repository, conversationID: threadID)
        seen.seededMessages = history.messages.count
        if driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: \(evalCase.id) run \(runIndex) is in conversation \(threadID), after \(seen.seededMessages) seeded messages")
        }

        let referencesBefore = Set(((try? repository.taskReferences(conversationID: threadID)) ?? []).map(\.id))
        let artifactsBefore = Set(((try? repository.listArtifacts()) ?? []).map(\.id))
        func fresh() -> [NativeTaskReference] {
            ((try? repository.taskReferences(conversationID: threadID)) ?? []).filter { !referencesBefore.contains($0.id) }
        }
        let projections = repository as any NativeTaskProjectionRepository
        func snapshot(_ reference: NativeTaskReference) -> NativeTaskSnapshot? {
            (try? projections.taskProjection(id: reference.id))?.snapshot ?? reference.snapshot
        }
        var answeredCards: Set<String> = []
        var answeredQuestions: Set<String> = []
        func answer(_ references: [NativeTaskReference]) {
            for (messageID, request) in store.turnConfirmations where !answeredCards.contains(request.id) {
                answeredCards.insert(request.id)
                let declined = ChatStore.asksAboutDocument(request)
                seen.cards.append(request.name + (declined ? ": declined" : ": allowed"))
                store.resolveTurnConfirmation(messageID, decision: declined ? .decline : .allowOnce, requestID: request.id,
                                              token: store.turnConfirmationTokens[messageID])
            }
            for reference in references {
                guard let current = snapshot(reference), current.state == .needsDecision, let decision = current.decision,
                      !answeredQuestions.contains(decision.id) else { continue }
                answeredQuestions.insert(decision.id)
                let research = reference.createRequest.workerType == NativeToolEvalWorkKind.research.rawValue
                let pick = research && decision.choices.contains("approve") ? "approve"
                    : decision.choices.first { $0 == "stop" } ?? decision.choices.first ?? "stop"
                seen.workQuestions.append(reference.createRequest.workerType + ": " + pick)
                store.answerNativeTask(reference.id.uuidString, choice: pick)
            }
        }

        let started = ContinuousClock.now
        let end = started.advanced(by: driver.live ? .seconds(liveSeconds) : .seconds(NativeToolEvalCompanion.fixtureWorkSeconds))
        store.selectedID = threadID
        guard store.sendText(evalCase.said, conversationID: threadID, fromComposer: true),
              let replyID = store.conversations.first(where: { $0.id == threadID })?.messages.last?.id,
              let turnID = store.conversationTurns.first(where: { $0.assistantMessageID == replyID })?.id else {
            await close()
            observation.setupError = "the message could not be sent"
            return finish(false)
        }
        seen.sent = true
        let turnLimit = driver.live ? Duration.seconds(liveSeconds) : Duration.seconds(NativeToolEvalLimits.fixtureTurnSeconds)
        let settled = await NativeToolEvalRunner.wait(turnLimit) {
            answer(fresh())
            guard !store.isSchedulingTurns, store.turnExecutions[turnID] == nil,
                  let saved = store.conversationTurns.first(where: { $0.id == turnID }) else { return false }
            return saved.state == .complete || saved.state == .interrupted || saved.state == .stopped
        }
        if !settled { await NativeToolEvalRunner.stop(store, turnID: turnID, replyID: replyID) }
        seen.settled = settled
        seen.promptTokens = usage.first
        if let checkpoint = store.chatCheckpoint(threadID) {
            seen.compacted = true
            seen.summaryChars = checkpoint.summary.count
        }
        if let budget = store.lastChatBudgets[threadID] {
            seen.windowTokens = budget.windowTokens
            seen.compactAtTokens = store.compactRoom(budget, conversationID: threadID).map { $0 / NativeResourcePolicy.charactersPerToken }
        }

        func isResearch(_ reference: NativeTaskReference) -> Bool {
            reference.origin.assistantMessageID == replyID && reference.createRequest.workerType == NativeToolEvalWorkKind.research.rawValue
        }
        func arrived(_ reference: NativeTaskReference) -> Message? {
            let posts = (try? repository.deliveredMessages(conversationIDs: [threadID])) ?? []
            return posts.map(\.post.message).first {
                $0.delivery?.referenceID == reference.id.uuidString && $0.delivery?.isResult == true && $0.delivery?.finished == true
            }
        }
        var terminalSince: ContinuousClock.Instant?
        while ContinuousClock.now < end {
            store.reloadNativeTaskReferences()
            let made = fresh()
            answer(made)
            if let research = made.first(where: isResearch) {
                if snapshot(research)?.state.isTerminal == true {
                    store.deliverNativeTasks(conversationID: threadID)
                    if arrived(research) != nil { break }
                    let since = terminalSince ?? .now
                    terminalSince = since
                    if since.duration(to: .now) > .seconds(10) { break }
                }
            } else if settled, made.allSatisfy({ snapshot($0)?.state.isTerminal == true }) {
                if !made.isEmpty { store.deliverNativeTasks(conversationID: threadID) }
                break
            } else if !settled {
                break
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        seen.seconds = NativeToolEvalWindowReply.seconds(started.duration(to: .now))

        let startedWork = fresh()
        let saved = ((try? repository.messages(conversationID: threadID)) ?? []).first { $0.id == replyID }
        seen.reply = saved?.text ?? ""
        seen.toolCalls = (saved?.toolActivities ?? []).map(\.name)
        seen.workKinds = startedWork.map { $0.createRequest.workerType + ": " + (snapshot($0)?.state.rawValue ?? "unknown") }
        let artifacts = ((try? repository.listArtifacts()) ?? []).filter { !artifactsBefore.contains($0.id) }
        seen.documentCreated = startedWork.contains { $0.createRequest.workerType == NativeToolEvalWorkKind.document.rawValue }
            || artifacts.contains { $0.kind == .document }
        seen.standInSearches = standIn.searches
        seen.standInQueries = standIn.queries
        if let research = startedWork.first(where: isResearch) {
            seen.researchStarted = true
            let ended = snapshot(research)
            seen.researchState = ended?.state.rawValue
            if let message = arrived(research) {
                seen.answerArrived = true
                seen.answer = String(message.text.prefix(answerCharacters))
                let sources = (try? NativeTaskProjection.displaySources(ended?.result?.sources ?? [])) ?? []
                seen.sources = sources.count
                seen.onTopicSources = sources.filter { NativeToolEvalCompanionStandIn.onTopicURLs.contains($0.url) }.count
                if let report = ended?.result?.report {
                    seen.citedSources = Set(CitationResolver.scan(report, known: Set(sources.map(\.n))).refs).count
                }
            }
        }

        NativeToolEvalRunner.foreground(&observation, store: store, repository: repository, conversationID: threadID, replyID: replyID,
                                        turnID: turnID, capture: capture, answered: [:], settled: settled)
        observation.requests = capture.requests
        await close()
        return finish(settled)
    }
}
