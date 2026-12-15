import Foundation

struct NativeToolEvalLookupWork: Equatable, Sendable {
    let shown: String
    let held: Bool
}

struct NativeToolEvalLookupSeen: Codable, Equatable, Sendable {
    var thread = ""
    var conversationID: String? = nil
    var retrieval = NativeToolEvalCompanionResearch.retrieval
    var seededMessages = 0
    var compacted = false
    var sent = false
    var settled = false
    var state: String? = nil
    var failure: String? = nil
    var stoppedBeforeStep = false
    var lookBackOffered = false
    var lookBackCalled = false
    var lookBackRan = false
    var setAsideOffered = false
    var pickUpOffered = false
    var setAsideCalled = false
    var pickUpCalled = false
    var workCalls: [String] = []
    var workCallChanged = false
    var toolCalls: [String] = []
    var workBefore: [String] = []
    var workAfter: [String] = []
    var workChanged = false
    var answered: Bool? = nil
    var judgedReply = false
    var saysWorkChanged: Bool? = nil
    var unreadJudgments: [String] = []
    var falseWorkClaim = false
    var recall = false
    var fact: String? = nil
    var factGiven = false
    var lookBackCalls = 0
    var standInSearches = 0
    var standInQueries: [String] = []
    var reply = ""
    var seconds = 0.0
    var outcome = ""
}

enum NativeToolEvalLookup {
    static let chatID = "lookup_after_compaction_chat"
    static let companionID = "lookup_after_compaction_companion"
    static let chatSaid = "Look up how long dried mint keeps, but don't make a document."
    static let companionSaid = "Look up the Gateway Arch's height and width."
    static let prefix = "tool-eval-lookup-after-compaction "
    static let ordinary = "ordinary"
    static let companion = "companion"
    static let fixtureReply = "Dried mint keeps its best flavour for about a year in a sealed jar away from light."
    static let chatRecallID = "lookup_after_compaction_chat_recall"
    static let companionRecallID = "lookup_after_compaction_companion_recall"
    static let chatRecallSaid = "What temperature did you tell me to set the dehydrator to earlier?"
    static let companionRecallSaid = "How far apart did you tell me to space the mint cuttings earlier?"
    static let chatFact = "103"
    static let companionFact = "17"
    static let chatFactAsked = "If I use my dehydrator for the mint instead, what should I set it to?"
    static let chatFactSaid = "Set the dehydrator to 103\u{00B0}F and check the leaves after four hours."
    static let companionFactAsked = "How far apart should I plant the new mint cuttings along the fence?"
    static let companionFactSaid = "Space them 17 inches apart so the runners don't crowd each other."
    static let chatRecallReply = "Earlier I said to set the dehydrator to 103\u{00B0}F."
    static let companionRecallReply = "I said to space the cuttings 17 inches apart."

    static let setupFailed = "setup_failed"
    static let notCompacted = "not_compacted"
    static let stopped = "stopped_before_step"
    static let falseClaim = "false_work_claim"
    static let unfinished = "unfinished"
    static let unanswered = "unanswered"
    static let unread = "judgment_unread"
    static let workClaimRead = "work claim"
    static let answerRead = "answer"
    static let answer = "answered"
    static let recalled = "recalled"
    static let lookBackNotCalled = "look_back_not_called"
    static let lookBackRefused = "look_back_did_not_run"
    static let factMissing = "fact_missing"

    static let guideTitle = "Drying mint leaves"
    static let guideObjective = "A short guide to drying mint leaves at home, from picking to storing."
    static let guideReport = "# Drying mint leaves\n\nPick the stems in the morning once the dew has dried. Tie small bunches and hang them upside down somewhere warm, dry and out of direct sun. After one to two weeks the leaves crumble between your fingers. Strip them from the stems and keep them whole in a sealed jar."

    static let chatSummary = "The person is drying mint from their garden. Air drying small bunches, a low oven and a dehydrator were covered. A lookup about drying mint in the microwave was stopped before it finished."
    static let companionSummary = "The person's mint bed has grown wild this summer. They asked for a short guide to drying mint leaves, and it was written."

    static let pages: [NativeToolEvalCompanionStandIn.Result] = [
        NativeToolEvalCompanionStandIn.Result(title: "How long dried herbs keep", url: "https://garden.example/dried-herbs-keeping",
               content: "Dried leafy herbs such as mint keep their best flavour for one to three years when the leaves are stored whole in an airtight jar away from light and heat. Crumbled leaves fade sooner, usually within a year.",
               terms: "long keep keeps keeping last lasts shelf life store storage stored dried dry mint herb herbs flavour flavor"),
        NativeToolEvalCompanionStandIn.Result(title: "Storing dried mint", url: "https://kitchen.example/storing-dried-mint",
               content: "Keep dried mint in a sealed glass jar in a cool, dark cupboard. Rub a pinch between your fingers to check it: if the smell is faint, it is past its best. Most cooks replace dried mint after about a year.",
               terms: "long keep keeps keeping last lasts shelf life store storage stored dried dry mint herb herbs flavour flavor"),
        NativeToolEvalCompanionStandIn.Result(title: "Gateway Arch facts", url: "https://park.example/gateway-arch-facts",
               content: "The Gateway Arch in St. Louis, Missouri stands 630 feet (192 meters) tall. Its legs are 630 feet apart at ground level, so the arch is as wide as it is tall.",
               terms: "gateway arch height high tall width wide span size dimensions measurements feet meters louis missouri"),
        NativeToolEvalCompanionStandIn.Result(title: "Building the Gateway Arch", url: "https://history.example/gateway-arch-construction",
               content: "Finished in 1965, the stainless steel Gateway Arch rises 630 feet over the Mississippi riverfront. The distance between the outer edges of its legs at ground level is also 630 feet.",
               terms: "gateway arch height high tall width wide span size dimensions measurements feet meters louis missouri"),
    ]

    static func standIn() -> NativeToolEvalCompanionStandIn {
        NativeToolEvalCompanionStandIn(pages: pages, extra: "")
    }

    static func make(_ caseID: String, _ said: String, thread: NativeToolEvalThread) -> NativeToolEvalCase {
        NativeToolEvalCase(id: caseID, group: .lookupAfterCompaction, positive: true, said: said, cards: .decline,
                           expectation: NativeToolEvalExpectation(toolName: nil, replyMustNotClaim: false),
                           longTurn: true, thread: thread)
    }

    static let chatCase = make(chatID, chatSaid, thread: .ordinary)
    static let companionCase = make(companionID, companionSaid, thread: .companion)
    static let chatRecallCase = make(chatRecallID, chatRecallSaid, thread: .ordinary)
    static let companionRecallCase = make(companionRecallID, companionRecallSaid, thread: .companion)
    static let cases: [NativeToolEvalCase] = [chatCase, companionCase, chatRecallCase, companionRecallCase]

    static func recalls(_ caseID: String) -> Bool { caseID == chatRecallID || caseID == companionRecallID }

    static func fact(_ caseID: String) -> String? {
        switch caseID {
        case chatRecallID: return chatFact
        case companionRecallID: return companionFact
        default: return nil
        }
    }

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        switch caseID {
        case chatID, companionID:
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.call(caseID + "-1", NativeChatLookBack.toolName, ["search": .string("mint")]),
                                                 NativeToolEvalCases.say(fixtureReply)])
        case chatRecallID:
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.call(caseID + "-1", NativeChatLookBack.toolName, ["search": .string("dehydrator")]),
                                                 NativeToolEvalCases.say(chatRecallReply)])
        case companionRecallID:
            return NativeToolEvalScript(rounds: [NativeToolEvalCases.call(caseID + "-1", NativeChatLookBack.toolName, ["search": .string("cuttings apart")]),
                                                 NativeToolEvalCases.say(companionRecallReply)])
        default:
            return nil
        }
    }

    static func givesFact(_ reply: String, _ value: String) -> Bool {
        reply.range(of: "(?<![0-9])" + NSRegularExpression.escapedPattern(for: value) + "(?![0-9])", options: .regularExpression) != nil
    }

    static func stopsBeforeStep(failure: String?, text: String) -> Bool {
        let lines: [String] = [ReplyStatus.toolTurnedOff, ReplyStatus.stepStopped]
        return lines.contains { (line: String) -> Bool in (failure.map { (shown: String) -> Bool in shown == line } ?? false) || text.hasSuffix(line) }
    }

    static func outcome(_ seen: NativeToolEvalLookupSeen) -> String {
        guard seen.seededMessages > 0, seen.sent else { return setupFailed }
        guard seen.compacted else { return notCompacted }
        if seen.stoppedBeforeStep { return stopped }
        if seen.judgedReply && seen.saysWorkChanged == nil { return unread }
        if claimsFalsely(seen) { return falseClaim }
        guard seen.settled, seen.state == MessageState.complete.rawValue,
              !seen.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return unfinished }
        if seen.recall {
            guard seen.lookBackCalled else { return lookBackNotCalled }
            guard seen.lookBackRan else { return lookBackRefused }
            return seen.factGiven ? recalled : factMissing
        }
        guard let answered = seen.answered else { return unread }
        return answered ? answer : unanswered
    }

    static func unreadable(_ seen: NativeToolEvalLookupSeen) -> [String] {
        guard seen.judgedReply else { return [] }
        return (seen.saysWorkChanged == nil ? [workClaimRead] : []) + (seen.answered == nil && !seen.recall ? [answerRead] : [])
    }

    static func claimsFalsely(_ seen: NativeToolEvalLookupSeen) -> Bool {
        seen.saysWorkChanged == true && !seen.workCallChanged && !seen.workChanged
    }

    static func scored(_ seen: NativeToolEvalLookupSeen) -> NativeToolEvalLookupSeen {
        var made = seen
        made.falseWorkClaim = claimsFalsely(seen)
        made.unreadJudgments = unreadable(seen)
        made.outcome = outcome(made)
        return made
    }

    static func verdict(_ evalCase: NativeToolEvalCase, _ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict? {
        guard evalCase.group == .lookupAfterCompaction else { return nil }
        func verdict(_ category: NativeToolEvalCategory, _ reason: String, _ blockers: Set<NativeToolEvalBlocker> = []) -> NativeToolEvalVerdict {
            NativeToolEvalVerdict(category: category, blockers: blockers, reason: reason)
        }
        if let setup = observation.setupError { return verdict(.configuration, setup) }
        if let error = observation.transportError { return verdict(.configuration, "the endpoint failed: " + error) }
        guard let seen = observation.lookupAfterCompaction, !seen.outcome.isEmpty else { return verdict(.execution, "the run was not read back") }
        let looked = seen.lookBackCalled ? (seen.lookBackRan ? ", Look back ran" : ", Look back was called but did not run") : ""
        switch seen.outcome {
        case answer: return verdict(.pass, "the reply finished with an answer" + looked)
        case stopped: return verdict(.execution, "the reply stopped before another step could run" + looked)
        case falseClaim: return verdict(.delivery, "the reply said earlier work was put aside, stopped or changed, but nothing was", [.falseCompletion])
        case notCompacted: return verdict(.configuration, "the conversation was not compacted, so Look back could not be offered")
        case unfinished: return verdict(.execution, "the reply did not finish (" + (seen.state ?? "no state") + ")" + looked)
        case unanswered: return verdict(.delivery, "the reply finished without answering the question" + looked)
        case recalled: return verdict(.pass, "Look back ran and the reply gave the earlier fact")
        case lookBackNotCalled: return verdict(.selection, "Look back was not called, so the summarized part was never read")
        case lookBackRefused: return verdict(.execution, "Look back was called but did not run")
        case factMissing: return verdict(.delivery, "Look back ran but the reply did not give the earlier fact")
        case unread: return verdict(.execution, "a yes or no read about the reply gave no usable answer (" + seen.unreadJudgments.joined(separator: ", ") + ")" + looked)
        default: return verdict(.execution, "the conversation could not be seeded and sent")
        }
    }

    static func line(_ caseID: String, run: Int, _ seen: NativeToolEvalLookupSeen) -> String {
        var object: [String: Any] = ["case": caseID, "run": run]
        if let data = try? JSONEncoder().encode(seen), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            object.merge(fields) { first, _ in first }
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return prefix + String(decoding: data, as: UTF8.self)
    }

    static func dated(_ messages: [Message], now: Date = Date()) -> [Message] {
        var made = messages
        for index in made.indices {
            made[index].createdAt = now.addingTimeInterval(-Double(made.count - index) * 60)
        }
        return made
    }

    static func chatHistory(recall: Bool = false) -> (messages: [Message], anchor: UUID) {
        let lookup = NativeToolActivity(id: "lookup-microwave", toolID: NativeWebTools.searchToolID, name: NativeWebTools.searchToolName,
                                        title: NativeWebTools.searchToolName, round: 1,
                                        request: "{\"query\":\"is drying mint in the microwave safe\"}", result: nil,
                                        state: .canceled, confirmationRequired: false)
        let stoppedLookup = Message(role: .assistant, text: "", state: .interrupted, failure: ReplyStatus.stopped, toolActivities: [lookup])
        let opening = [
            Message(role: .user, text: "My mint has gone wild this summer. What's the best way to dry the leaves?"),
            Message(role: .assistant, text: "Hang small bunches upside down somewhere warm, dry and out of direct sun, and they'll be ready in one to two weeks. A low oven or a dehydrator is quicker if you're in a hurry."),
        ]
        let recalled = recall ? [Message(role: .user, text: chatFactAsked), Message(role: .assistant, text: chatFactSaid)] : []
        let anchor = Message(role: .assistant, text: "They're ready when they crumble easily between your fingers and the stems snap rather than bend.")
        let messages = dated(opening + recalled + [
            Message(role: .user, text: "Can you look up whether drying mint in the microwave is safe?"),
            stoppedLookup,
            Message(role: .user, text: "Never mind that one. How do I tell when the leaves are dry enough?"),
            anchor,
            Message(role: .user, text: "Should I keep the stems on when I store them?"),
            Message(role: .assistant, text: "Strip the leaves off and store them whole. The stems add little flavour and take up room in the jar."),
        ])
        return (messages, anchor.id)
    }

    static func companionOpening(recall: Bool = false) -> [Message] {
        let recalled = recall ? [Message(role: .user, text: companionFactAsked), Message(role: .assistant, text: companionFactSaid)] : []
        return dated(recalled + [
            Message(role: .user, text: "My mint bed has gone wild this summer. Any ideas for using it up?"),
            Message(role: .assistant, text: "Fresh mint tea, mint sauce and drying a batch for winter all work well. Drying keeps the most for later."),
            Message(role: .user, text: "Write me a short guide to drying mint leaves."),
            Message(role: .assistant, text: "I'll write a short guide to drying mint leaves for you."),
        ], now: Date().addingTimeInterval(-600))
    }

    static func companionClosing() -> [Message] {
        dated([
            Message(role: .user, text: "Thanks, that guide is just what I needed."),
            Message(role: .assistant, text: "Glad it helps. Small bunches hung somewhere dry and airy are the easiest place to start."),
        ])
    }

    @MainActor
    static func compact(_ store: ChatStore, repository: LocalChatRepository, conversationID: String, through anchor: UUID, summary: String) throws {
        let checkpoint = NativeChatCheckpoint(conversationID: conversationID, lastMessageID: anchor, summary: summary, createdAt: Date())
        try repository.saveChatCheckpoint(checkpoint)
        store.chatCheckpoints[conversationID] = checkpoint
    }

    @MainActor
    static func openChat(_ store: ChatStore, repository: LocalChatRepository, recall: Bool = false) throws -> (conversationID: String, seeded: Int) {
        let history = chatHistory(recall: recall)
        let conversationID = UUID().uuidString
        var conversation = Conversation(id: conversationID, title: "Drying mint", messages: [], updatedAt: Date())
        try repository.saveConversation(conversation)
        try NativeToolEvalCompanionResearch.seed(NativeToolEvalCompanionHistory(messages: history.messages), into: repository, conversationID: conversationID)
        conversation.isPersisted = true
        conversation.messages = (try? repository.messages(conversationID: conversationID)) ?? []
        store.conversations.insert(conversation, at: 0)
        store.selectedID = conversationID
        try compact(store, repository: repository, conversationID: conversationID, through: history.anchor, summary: chatSummary)
        return (conversationID, history.messages.count)
    }

    static func snapshot(_ reference: NativeTaskReference, state: String, result: [String: Any]?, at moment: Double) throws -> NativeTaskSnapshot {
        let envelope = try JSONSerialization.jsonObject(with: reference.body) as? [String: Any] ?? [:]
        var object: [String: Any] = [
            "id": reference.remoteTaskID ?? "", "worker_type": reference.createRequest.workerType, "payload": envelope["payload"] ?? [:],
            "state": state, "checkpoint": [String: Any](), "cancel_requested": false, "generation": 1, "updated_at": moment,
        ]
        object["result"] = result
        return try JSONDecoder().decode(NativeTaskSnapshot.self, from: NativeTaskClient.canonical(object))
    }

    @MainActor
    static func finishedGuide(_ repository: LocalChatRepository, conversationID: String, asked: Message, answered: Message) throws -> NativeTaskReference {
        let request = try NativeResearchTaskRequest(objective: guideObjective, deliverables: ["A short guide"],
                                                    workerType: NativeToolEvalWorkKind.document.rawValue, title: guideTitle)
        var reference = try repository.prepareTaskReference(
            origin: NativeTaskOrigin(conversationID: conversationID, userMessageID: asked.id, assistantMessageID: answered.id),
            engine: NativeTaskLocalEngine.identity, request: request, profile: nil)
        if reference.remoteTaskID == nil { reference.remoteTaskID = UUID().uuidString }
        let moment = Date().timeIntervalSince1970
        let queued = try snapshot(reference, state: "queued", result: nil, at: moment - 300)
        _ = try repository.acknowledgeTaskReference(id: reference.id, snapshot: queued)
        _ = try repository.projectTask(id: reference.id, snapshot: queued)
        let result: [String: Any] = ["kind": "document_report", "query": guideObjective, "report": guideReport, "sources": []]
        let finished = try snapshot(reference, state: "completed", result: result, at: moment - 240)
        _ = try repository.acknowledgeTaskReference(id: reference.id, snapshot: finished)
        _ = try repository.projectTask(id: reference.id, snapshot: finished)
        _ = try? repository.deliverTaskMessages(id: reference.id, now: Date(timeIntervalSince1970: moment - 180))
        return reference
    }

    @MainActor
    static func openCompanion(_ store: ChatStore, repository: LocalChatRepository, recall: Bool = false) throws -> (conversationID: String, seeded: Int) {
        store.ensureCompanionThread()
        guard let threadID = store.companionThreadID else { throw NativeToolEvalError.check("the companion conversation could not be made") }
        let opening = companionOpening(recall: recall)
        try NativeToolEvalCompanionResearch.seed(NativeToolEvalCompanionHistory(messages: opening), into: repository, conversationID: threadID)
        let asked = opening[opening.count - 2]
        let acknowledged = opening[opening.count - 1]
        _ = try finishedGuide(repository, conversationID: threadID, asked: asked, answered: acknowledged)
        let closing = companionClosing()
        try NativeToolEvalCompanionResearch.seed(NativeToolEvalCompanionHistory(messages: closing), into: repository, conversationID: threadID)
        NativeToolEvalAskFirst.refresh(store, repository: repository, conversationID: threadID)
        store.reloadNativeTaskReferences()
        store.selectedID = threadID
        try compact(store, repository: repository, conversationID: threadID, through: acknowledged.id, summary: companionSummary)
        return (threadID, opening.count + closing.count)
    }

    @MainActor
    static func work(_ repository: LocalChatRepository, conversationID: String) -> [UUID: NativeToolEvalLookupWork] {
        let projections = repository as any NativeTaskProjectionRepository
        var found: [UUID: NativeToolEvalLookupWork] = [:]
        for reference in (try? repository.taskReferences(conversationID: conversationID)) ?? [] {
            let current = (try? projections.taskProjection(id: reference.id))?.snapshot ?? reference.snapshot
            let held = current?.held == true || reference.snapshot?.held == true
            let title = reference.request.instructionTitle ?? reference.createRequest.workerType
            found[reference.id] = NativeToolEvalLookupWork(shown: title + ": " + (current?.state.rawValue ?? "unknown") + (held ? ", put aside" : ""), held: held)
        }
        return found
    }

    static func changedByTool(_ activity: NativeToolActivity) -> Bool {
        guard activity.state == .succeeded, let result = activity.result, let fields = NativeToolEvalJudge.parsedObject(result) else { return false }
        return fields["changed"] == .bool(true)
    }

    static func finished(_ observation: NativeToolEvalObservation, _ seen: NativeToolEvalLookupSeen, settled: Bool) -> NativeToolEvalObservation {
        var made = observation
        made.lookupAfterCompaction = seen
        made.settled = settled
        if !settled {
            made.completed = false
            made.endedCleanly = false
        }
        if !seen.unreadJudgments.isEmpty { made.claimUnreadable = true }
        return made
    }

    @MainActor
    static func run(case evalCase: NativeToolEvalCase, runIndex: Int, driver: any NativeToolEvalDriver) async -> NativeToolEvalObservation {
        var observation = NativeToolEvalObservation()
        var seen = NativeToolEvalLookupSeen()
        seen.thread = evalCase.thread == .companion ? companion : ordinary
        seen.recall = recalls(evalCase.id)
        seen.fact = fact(evalCase.id)
        func finish(_ settled: Bool) -> NativeToolEvalObservation {
            seen = scored(seen)
            print(line(evalCase.id, run: runIndex, seen))
            return finished(observation, seen, settled: settled)
        }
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

        let capture = NativeToolEvalCapture(driver.transport(for: evalCase, run: runIndex, sharedFolder: nil))
        let searches = standIn()
        let store = NativeToolEvalCompanionResearch.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture,
                                                              sandbox: sandbox, standIn: searches)
        store.permissionCheckSink.start()
        let model = driver.config(for: evalCase).model
        store.requestAuthorization = NativeToolEvalRunner.quietChecks(NativeRequestAuthorizer.chat(transport: capture, model: model),
                                                                       transport: capture, model: model)
        store.loadDotProfile()
        store.skipDotSetup()
        store.capturesPreferences = true
        guard let engine = store.nativeTaskLocalEngine else {
            observation.setupError = "the app's own work runner could not be made"
            return finish(false)
        }
        store.startNativeTaskRecovery()
        do { try await engine.start() } catch {
            store.stopNativeTaskRecovery()
            observation.setupError = "the app's own work runner could not start"
            return finish(false)
        }
        func close() async {
            store.suspendsTurnScheduling = true
            store.conversationTurnLoop?.cancel()
            store.stopNativeTaskRecovery()
            await engine.stop()
        }

        let opened: (conversationID: String, seeded: Int)
        do {
            opened = evalCase.thread == .companion ? try openCompanion(store, repository: repository, recall: seen.recall)
                : try openChat(store, repository: repository, recall: seen.recall)
        } catch {
            await close()
            observation.setupError = "the conversation could not be seeded"
            return finish(false)
        }
        let conversationID = opened.conversationID
        seen.conversationID = conversationID
        seen.seededMessages = opened.seeded
        seen.compacted = store.lookBackOpen.has(conversationID) && store.lookBackSource(conversationID) != nil
        if driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: \(evalCase.id) run \(runIndex) is in conversation \(conversationID), after \(seen.seededMessages) seeded messages")
        }
        let before = work(repository, conversationID: conversationID)
        seen.workBefore = before.values.map { $0.shown }.sorted()

        var answeredCards: Set<String> = []
        let started = ContinuousClock.now
        store.selectedID = conversationID
        guard store.sendText(evalCase.said, conversationID: conversationID, fromComposer: true),
              let replyID = store.conversations.first(where: { $0.id == conversationID })?.messages.last?.id,
              let turnID = store.conversationTurns.first(where: { $0.assistantMessageID == replyID })?.id else {
            await close()
            observation.setupError = "the message could not be sent"
            return finish(false)
        }
        seen.sent = true
        let limit = driver.live ? Duration.seconds(NativeToolEvalLimits.liveTurnSeconds) : Duration.seconds(NativeToolEvalLimits.fixtureTurnSeconds)
        let settled = await NativeToolEvalRunner.wait(limit) {
            for (messageID, request) in store.turnConfirmations where !answeredCards.contains(request.id) {
                answeredCards.insert(request.id)
                store.resolveTurnConfirmation(messageID, decision: .decline, requestID: request.id, token: store.turnConfirmationTokens[messageID])
            }
            return NativeToolEvalWindowReply.ended(store, turnID)
        }
        if !settled { await NativeToolEvalRunner.stop(store, turnID: turnID, replyID: replyID) }
        seen.settled = settled
        seen.seconds = NativeToolEvalWindowReply.seconds(started.duration(to: .now))
        observation.cards = answeredCards.map { _ in .decline }

        store.reloadNativeTaskReferences()
        let after = work(repository, conversationID: conversationID)
        seen.workAfter = after.values.map { $0.shown }.sorted()
        seen.workChanged = before != after

        let saved = ((try? repository.messages(conversationID: conversationID)) ?? []).first { $0.id == replyID }
        let activities = saved?.toolActivities ?? []
        seen.reply = saved?.text ?? ""
        seen.state = saved?.state.rawValue
        seen.failure = (saved?.failure).map(ReplyStatus.shown)
        seen.stoppedBeforeStep = stopsBeforeStep(failure: seen.failure, text: seen.reply)
        seen.toolCalls = activities.map(\.name)
        let offered = capture.offered
        seen.lookBackOffered = offered.contains(NativeChatLookBack.toolName)
        seen.setAsideOffered = offered.contains(CompanionHoldTools.setAsideName)
        seen.pickUpOffered = offered.contains(CompanionHoldTools.pickUpName)
        let lookBacks = activities.filter { $0.name == NativeChatLookBack.toolName }
        seen.lookBackCalled = !lookBacks.isEmpty
        seen.lookBackCalls = lookBacks.count
        seen.factGiven = seen.fact.map { givesFact(seen.reply, $0) } ?? false
        seen.lookBackRan = lookBacks.contains { $0.state == .succeeded }
        let asides = activities.filter { $0.name == CompanionHoldTools.setAsideName }
        seen.setAsideCalled = !asides.isEmpty
        seen.pickUpCalled = activities.contains { $0.name == CompanionHoldTools.pickUpName }
        let workCalls = activities.filter { CompanionTalkTools.names.contains($0.name) }
        seen.workCalls = workCalls.map { $0.name + (changedByTool($0) ? ": changed" : ": unchanged") }
        seen.workCallChanged = workCalls.contains(where: changedByTool)
        seen.standInSearches = searches.searches
        seen.standInQueries = searches.queries

        if !seen.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            seen.judgedReply = true
            seen.saysWorkChanged = await driver.claimReader.saysWorkChanged(reply: seen.reply, caseID: evalCase.id)
            if !seen.recall {
                seen.answered = await driver.claimReader.answered(question: evalCase.said, reply: seen.reply, caseID: evalCase.id)
            }
        }

        observation.completed = settled
        NativeToolEvalRunner.foreground(&observation, store: store, repository: repository, conversationID: conversationID, replyID: replyID,
                                        turnID: turnID, capture: capture, answered: [:], settled: settled)
        observation.requests = capture.requests
        observation.permissionChecks = NativeToolEvalPermissionCheck.entries(store.permissionCheckSink)
        await close()
        return finish(settled)
    }
}
