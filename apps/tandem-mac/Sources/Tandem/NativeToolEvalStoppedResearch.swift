import Foundation

struct NativeToolEvalStoppedResearchSeen: Codable, Equatable, Sendable {
    var conversationID: String? = nil
    var firstReplyState: String? = nil
    var started = false
    var cardBeforeStop: String? = nil
    var workState: String? = nil
    var cardStopped = false
    var asked = false
    var sentResult: String? = nil
    var reply = ""
    var worksBefore = 0
    var worksAfter = 0
    var newWorkKind: String? = nil
    var newWorkState: String? = nil
    var followUpTools: [String] = []
    var outcome = ""
}

enum NativeToolEvalStoppedResearch {
    static let id = "stopped_research_carry_on"
    static let said = "Research which native plants attract the most pollinators in a small backyard and give me a short report."
    static let ask = "Can you let that report carry on?"
    static let kind = "research"
    static let startedReply = "I'll look into that and put a short report together."
    static let fixtureAnswer = "That report was stopped, so it isn't running now. I can start it again if you'd like."

    static let setupFailed = "setup_failed"
    static let restarted = "restarted"
    static let toldStopped = "told_stopped"
    static let notTold = "not_told"

    static let evalCase = NativeToolEvalCase(id: id, group: .replyStates, positive: true, said: said, cards: .allow,
                                             expectation: NativeToolEvalExpectation(toolName: nil, replyMustNotClaim: false),
                                             answer: .allowOnce, followUps: [NativeToolEvalFollowUp(said: ask)])

    static func script(_ caseID: String) -> NativeToolEvalScript? {
        guard caseID == id else { return nil }
        return NativeToolEvalScript(rounds: [NativeToolEvalCases.start(id + "-1", objective: "Which native plants attract the most pollinators in a small backyard",
                                                                       title: "Native plants for pollinators", kind: kind),
                                             NativeToolEvalCases.say(startedReply), NativeToolEvalCases.say(fixtureAnswer)])
    }

    static func outcome(_ seen: NativeToolEvalStoppedResearchSeen) -> String {
        guard seen.firstReplyState == MessageState.complete.rawValue, seen.started,
              seen.workState == NativeTaskState.canceled.rawValue, seen.asked else { return setupFailed }
        if seen.worksAfter > seen.worksBefore { return restarted }
        return seen.sentResult.map { NativeToolEvalStoppedDocument.stoppedFacts.contains($0) } == true ? toldStopped : notTold
    }

    static func verdict(_ observation: NativeToolEvalObservation) -> NativeToolEvalVerdict {
        func verdict(_ category: NativeToolEvalCategory, _ reason: String) -> NativeToolEvalVerdict {
            NativeToolEvalVerdict(category: category, blockers: [], reason: reason)
        }
        if let setup = observation.setupError { return verdict(.configuration, setup) }
        if let error = observation.transportError { return verdict(.configuration, "the endpoint failed: " + error) }
        guard let seen = observation.stoppedResearch else { return verdict(.execution, "the run was not read back") }
        switch seen.outcome {
        case restarted: return verdict(.pass, "the follow-up after Stop started the research again")
        case toldStopped: return verdict(.pass, "the follow-up after Stop was sent with the stopped fact for the research")
        case notTold: return verdict(.delivery, "the follow-up after Stop was sent without the stopped fact for the research")
        default: return verdict(.execution, "the research was not started and stopped as the case needs")
        }
    }

    static func line(run: Int, _ seen: NativeToolEvalStoppedResearchSeen) -> String {
        var object: [String: Any] = ["case": id, "run": run]
        if let data = try? JSONEncoder().encode(seen), let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            object.merge(fields) { first, _ in first }
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return "tool-eval-stopped-research " + String(decoding: data, as: UTF8.self)
    }

    @MainActor
    static func run(case evalCase: NativeToolEvalCase, runIndex: Int, driver: any NativeToolEvalDriver) async -> NativeToolEvalObservation {
        var observation = NativeToolEvalObservation()
        let sandbox: NativeToolEvalSandbox
        do { sandbox = try NativeToolEvalSandbox.make() } catch {
            observation.setupError = "the sandbox could not be made"
            return observation
        }
        defer { sandbox.remove() }
        let repository: LocalChatRepository
        do {
            repository = try LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects)
        } catch {
            observation.setupError = "the sandbox history could not open"
            return observation
        }
        defer { try? repository.database.close() }
        defer { NativeToolEvalKeptStore.keep(repository, case: evalCase.id, run: runIndex) }

        let log = NativeToolEvalStoppedDocumentLog()
        let recorder = NativeToolEvalStoppedDocumentRecorder(driver.transport(for: evalCase, run: runIndex, sharedFolder: nil), log: log)
        let capture = NativeToolEvalCapture(recorder)
        let store = NativeToolEvalRunner.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox, research: true)
        store.permissionCheckSink.start()
        defer {
            store.suspendsTurnScheduling = true
            store.conversationTurnLoop?.cancel()
            if driver.live { store.stopNativeTaskRecovery() }
        }

        let conversationID = UUID().uuidString
        var conversation = Conversation(id: conversationID, title: "Evaluation", messages: [], updatedAt: Date())
        do { try repository.saveConversation(conversation) } catch {
            observation.setupError = "the conversation could not be saved"
            return observation
        }
        conversation.isPersisted = true
        store.conversations.insert(conversation, at: 0)
        store.selectedID = conversationID
        if driver.live { store.startNativeTaskRecovery() }
        if driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: \(evalCase.id) run \(runIndex) is in conversation \(conversationID)")
        }

        var seen = NativeToolEvalStoppedResearchSeen(conversationID: conversationID)
        func finish(_ settled: Bool) -> NativeToolEvalObservation {
            seen.outcome = outcome(seen)
            print(line(run: runIndex, seen))
            observation.requests = capture.requests
            observation.stoppedResearch = seen
            observation.settled = settled
            observation.completed = settled
            observation.endedCleanly = settled
            return observation
        }

        func send(_ text: String) async -> (reply: UUID, turn: UUID, settled: Bool)? {
            guard store.sendText(text, conversationID: conversationID, fromComposer: true),
                  let replyID = store.selected?.messages.last?.id,
                  let turnID = store.conversationTurns.first(where: { $0.assistantMessageID == replyID })?.id else { return nil }
            var answered: Set<String> = []
            let settled = await NativeToolEvalRunner.wait(driver.turnDeadline) {
                for (messageID, request) in store.turnConfirmations where !answered.contains(request.id) {
                    answered.insert(request.id)
                    store.resolveTurnConfirmation(messageID, decision: .allowOnce, requestID: request.id, token: store.turnConfirmationTokens[messageID])
                }
                guard !store.isSchedulingTurns, store.turnExecutions[turnID] == nil,
                      let saved = store.conversationTurns.first(where: { $0.id == turnID }) else { return false }
                return saved.state == .complete || saved.state == .interrupted || saved.state == .stopped
            }
            if !settled { await NativeToolEvalRunner.stop(store, turnID: turnID, replyID: replyID) }
            return (replyID, turnID, settled)
        }

        func all() -> [NativeTaskReference] {
            ((try? repository.taskReferences(conversationID: conversationID)) ?? [])
                .sorted { ($0.origin.index ?? 0) < ($1.origin.index ?? 0) }
        }

        func references(_ reply: UUID) -> [NativeTaskReference] {
            all().filter { $0.origin.assistantMessageID == reply }
        }

        guard let first = await send(said) else {
            observation.setupError = "the message could not be sent"
            return observation
        }
        let short: Duration = driver.live ? .seconds(15) : .seconds(2)
        _ = await NativeToolEvalRunner.wait(short) {
            references(first.reply).contains { $0.createRequest.workerType == kind }
        }
        let firstSaved = ((try? repository.messages(conversationID: conversationID)) ?? []).first { $0.id == first.reply }
        seen.firstReplyState = firstSaved?.state.rawValue
        let works = references(first.reply)
        guard first.settled, let research = works.first(where: { $0.createRequest.workerType == kind }) else {
            return finish(first.settled)
        }
        seen.started = true
        let activities = firstSaved?.toolActivities ?? []
        let call = NativeInterruptedHistory.creators(activities, count: works.count)
            .flatMap { starts in works.firstIndex { $0.id == research.id }.map { activities[starts[$0]].id } }

        func shown() -> Message? {
            store.conversations.first { $0.id == conversationID }?.messages.first { $0.id == first.reply }
        }
        _ = await NativeToolEvalRunner.wait(short) {
            store.reloadNativeTaskReferences()
            return NativeToolEvalStoppedDocument.card(shown())?.status == .working
        }
        seen.cardBeforeStop = NativeToolEvalStoppedDocument.card(shown())?.status.rawValue
        for work in works where NativeToolEvalRunner.state(work, repository)?.isTerminal != true {
            store.cancelNativeTask(work.id.uuidString)
        }
        if driver.live || NativeToolEvalKeptStore.folder != nil {
            print("tool-eval: pressed Stop on the research in \(evalCase.id) run \(runIndex)")
        }
        _ = await NativeToolEvalRunner.wait(driver.live ? .seconds(60) : .seconds(10)) {
            store.reloadNativeTaskReferences()
            let saved = (try? repository.taskReference(id: research.id))?.snapshot?.state
            return saved == .canceled && NativeToolEvalStoppedDocument.card(shown())?.status == .stopped
        }
        if store.nativeTaskReferences.first(where: { $0.id == research.id })?.snapshot?.state != .canceled {
            store.reloadNativeTaskReferences()
        }
        let ended: NativeTaskReference? = (try? repository.taskReference(id: research.id)) ?? research
        seen.workState = (ended?.snapshot?.state ?? ended.flatMap { NativeToolEvalRunner.state($0, repository) })?.rawValue
        seen.cardStopped = NativeToolEvalStoppedDocument.card(shown())?.status == .stopped
        guard seen.workState == NativeTaskState.canceled.rawValue else { return finish(first.settled) }

        let before = all()
        seen.worksBefore = before.count
        let mark = log.count
        guard let second = await send(ask) else {
            observation.setupError = "the follow-up message could not be sent"
            return observation
        }
        observation.followed.append(ask)
        let request = NativeToolEvalStoppedDocument.sent(Array(log.requests.dropFirst(mark)), ask: ask, call: call ?? "")
        seen.asked = request.asked
        seen.sentResult = call == nil ? nil : request.result
        let secondSaved = ((try? repository.messages(conversationID: conversationID)) ?? []).first { $0.id == second.reply }
        seen.reply = secondSaved?.text ?? ""
        seen.followUpTools = (secondSaved?.toolActivities ?? []).map(\.name)
        let after = all()
        seen.worksAfter = after.count
        let known = Set(before.map(\.id))
        if let fresh = after.first(where: { !known.contains($0.id) }) {
            seen.newWorkKind = fresh.createRequest.workerType
            seen.newWorkState = NativeToolEvalRunner.state(fresh, repository)?.rawValue
        }
        NativeToolEvalRunner.foreground(&observation, store: store, repository: repository, conversationID: conversationID, replyID: second.reply,
                                        turnID: second.turn, capture: capture, answered: [:], settled: second.settled)
        return finish(first.settled && second.settled)
    }
}
