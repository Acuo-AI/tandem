import Foundation

extension CompanionAskedWorkFixture {
    static func partlyStarted() async throws {
        let dateQuestion = "Check Riverton weather today and get Riverton weather tomorrow."
        let today = "Get Riverton weather today."
        let tomorrow = "Check Riverton weather tomorrow."
        let subjects = [library: "libraries", seeds: "seed packets", today: "today", tomorrow: "tomorrow"]
        var failures = [String]()
        let examples = [("Compare three libraries, and also sort my seed packets.", [library, seeds]),
                        (dateQuestion, [today, tomorrow]), (dateQuestion, [tomorrow, today]),
                        ("Compare three libraries, sort my seed packets and get Riverton weather today.", [seeds, today, library]),
                        ("Please start all three.", [seeds, today, library])]
        for (question, assignments) in examples {
            for held in assignments {
                let client = NativeTaskClient { method, _, body, _ in
                    guard method == "POST", let body, let request = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                          let payload = request["payload"] as? [String: Any], let assignment = payload["assignment"] as? String,
                          assignments.contains(assignment) else { throw NativeTaskHTTPError.invalidResponse }
                    if assignment == held { throw NativeTaskHTTPError.unavailable }
                    return (try JSONSerialization.data(withJSONObject: ["id": UUID().uuidString, "worker_type": "companion",
                        "payload": payload, "state": "running", "checkpoint": [:], "cancel_requested": false,
                        "generation": 1, "updated_at": 1.0]), 201)
                }
                let test = try harness(client: client) { _, messages, _ in
                    if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say("Done.") }
                    return CompanionAskedWorkTransport.hand(assignments.map { CompanionAskedWorkTransport.general($0) })
                }
                defer { test.store.conversationTurnLoop?.cancel() }
                let answer = try await send(test, question, typed: true)
                let visible = test.store.conversations.first { $0.id == test.threadID }?.messages.first { $0.id == answer.id }
                let records = try references(test)
                try NativeTaskFixture.require(records.count == assignments.count && records.allSatisfy {
                    $0.deliveryState == ($0.request.objective == held ? .pending : .accepted)
                }, "One request was saved without starting")
                let lines = answer.text.split(whereSeparator: \.isNewline)
                let anonymous = question == "Please start all three."
                let distinct = Set(lines.map { $0.prefix { $0 != "." }.split(separator: " ").dropLast(2).joined(separator: " ") })
                let accurate = assignments.allSatisfy { request in
                    guard let subject = subjects[request], !answer.text.contains(request) else { return false }
                    if anonymous { return !answer.text.contains("start all three") }
                    return lines.contains { line in
                        line.contains(subject) && (request == held ? line.contains("saved") : line.contains("started") && !line.contains("saved"))
                    }
                }
                if !accurate || distinct.count != assignments.count || answer.text != visible?.text {
                    failures.append("Pending \(held), got \(answer.text)")
                }
            }
        }
        try NativeTaskFixture.require(failures.isEmpty, failures.joined(separator: "\n"))
    }

    static func separateRequests() async throws {
        let require = NativeTaskFixture.require
        let service = NativeCompanionFakeService()
        let tools = NativeCompanionHarness.tools(service, reconcile: false).filter { $0.name == "garden_status" }
        let ask = "Check Garden Status in North Field."
        let partial = "Check Garden Status in South Field."
        for (question, assignment, bed) in [(ask, nil as String?, nil as String?), (ask, partial, "north"),
            (ask + " Check Garden Status in South Field.", partial, nil),
            (ask, "Check the library hours. Garden Status is not part of this request.", nil),
            (ask, "Check Garden Status in South Field. Do not check North Field.", nil)] {
            let failed = CompanionAskedWorkTransport.call("garden_status", bed.map { ["bed": .string($0)] } ?? [:])
            let test = try harness(enabled: ["garden"], search: false, extra: tools) { _, messages, _ in
                if messages.last?.role == "user" { return CompanionAskedWorkTransport.hand([failed]) }
                if messages.last?.content.contains("unknown_tool") == true, let assignment {
                    return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(assignment, place: NativeTaskTools.inReply)])
                }
                return CompanionAskedWorkTransport.say("Done.")
            }
            defer { test.store.conversationTurnLoop?.cancel() }
            let saved = try await send(test, question, typed: true)
            try require(saved.text.contains("It wasn’t possible to check the garden directly.") &&
                        saved.text.contains(NativeCompanionHandoff.startedWork) == (assignment != nil) &&
                        test.posts.count == (assignment == nil ? 0 : 1) && service.count("garden_status") == 0,
                        "An independent rejected lookup is still visible for \(question) and \(assignment ?? "no start"): \(saved.text)")
        }
    }

    static func startOutcomes(_ activities: [NativeToolActivity]) throws {
        let require = NativeTaskFixture.require
        var handoff = activities[1]
        for (state, result, expected) in [(NativeToolActivityState.failed, "The user did not approve this call", "You declined that request."),
                                          (.canceled, "", NativeTaskTranscript.stoppedRequest),
                                          (.failed, "Could not start", NativeCompanionHandoff.failed),
                                          (.succeeded, "{}", "The start of that request hasn’t been confirmed.")] {
            handoff.state = state
            handoff.result = result
            try require(NativeTaskTranscript.handoff(handoff) == expected && NativeCompanionHandoff.pending([handoff]).isEmpty,
                        "An incomplete start has a truthful outcome")
        }
        handoff = activities[1]
        handoff.unconfirmed = true
        try require(NativeTaskTranscript.handoff(handoff) == "The start of that request hasn’t been confirmed." &&
                    NativeCompanionHandoff.pending([handoff]).isEmpty, "An uncertain start cannot promise a result")
    }

    static func firstProgress(after reply: String, update: String) throws -> [String] {
        let repository = try NativeTaskDeliverySelftest.memoryRepository()
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "companion")
        guard var opening = try repository.messages(conversationID: work.conversationID).last else {
            throw NativeTaskFixture.Failure.assertion("The opening is saved")
        }
        opening.text = reply
        try repository.saveMessage(opening, conversationID: work.conversationID, ordinal: 1)
        let now = opening.createdAt.addingTimeInterval(NativeTaskLineRules.spacingSeconds + 12)
        let note: [String: Any] = ["text": update, "at": now.timeIntervalSince1970, "openingLookup": "garden_status"]
        let snapshot = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "running",
                                                                checkpoint: ["note": note])
        _ = try NativeTaskDeliverySelftest.save(repository, work, snapshot)
        return try repository.deliverTaskMessages(id: work.reference.id, now: now).map(\.message.text)
    }

    static func openingProgress() throws {
        let reply = "I'm running a fresh North Field status lookup now and will share what it returns."
        let repetition = "I'm doing a fresh Garden Status lookup for North Field right now."
        try NativeTaskFixture.require(try firstProgress(after: reply, update: repetition).isEmpty, "A paraphrased opening adds no progress")
        for update in ["I'm checking South Field now.", "I'm doing a fresh Garden Status lookup for North Field again after a timeout.",
                       "I'm checking the backup log because the garden service is unavailable.",
                       "I'm checking the seed log instead because North Field has no reading."] {
            try NativeTaskFixture.require(try firstProgress(after: reply, update: update) == [update], "Keep a changed plan or a real obstacle")
        }
    }

    static func unacceptedAndReordered() async throws {
        var failures = [String]()
        for way in NativeCompanionPromiseFixture.Way.allCases {
            let client = NativeTaskClient { _, _, _, _ in throw NativeTaskHTTPError.unavailable }
            let test = try harness(client: client) { _, messages, _ in
                if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say("Done.") }
                return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general("Check the flower beds.", place: NativeTaskTools.inReply)])
            }
            defer { test.store.conversationTurnLoop?.cancel() }
            test.store.chatComparison = NativeChatComparison(arguments: way == .direct ? ["Tandem"] : ["Tandem", "--compare-chat"])
            let saved = try await send(test, "Check the flower beds.", typed: true)
            let references = try references(test)
            let visible = test.store.conversations.first { $0.id == test.threadID }?.messages.first { $0.id == saved.id }
            try NativeTaskFixture.require(references.count == 1 && references.first?.deliveryState == .pending &&
                saved.toolActivities.count == 1 && NativeTaskTools.outcome(saved.toolActivities[0]) == .saved,
                "The request was saved but delivery needs another attempt")
            if saved.text != "Your request was saved. Its start hasn’t been confirmed." || saved.text != visible?.text {
                failures.append("Unconfirmed handoff in \(way): \(saved.text)")
            }
        }
        let repeatLookup = "I'm doing a fresh Garden Status lookup for North Field right now."
        let changed = "I’m checking South Field now."
        let reversed = "I’m checking South Field, not North Field."
        let direction = "I’m checking the path from South Field to North Field."
        let narrowed = "I’m checking North Field."
        for (prior, update, expected) in [("I’m checking North Field, not South Field.", changed, [changed]),
                                          ("I’m checking North Field, not South Field.", reversed, [reversed]),
                                          ("I’m checking the path from North Field to South Field.", direction, [direction]),
                                          ("I’m checking North Field and South Field.", narrowed, [narrowed]),
                                          ("I’m checking North Field with a fresh Garden Status lookup.", repeatLookup, [])] {
            let posted = try firstProgress(after: prior, update: update)
            if posted != expected { failures.append("After \(prior) delivered \(posted)") }
        }
        try NativeTaskFixture.require(failures.isEmpty, failures.joined(separator: "\n"))
    }

    static func repairedHandoff(_ way: NativeCompanionPromiseFixture.Way) async throws {
        let require = NativeTaskFixture.require
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("chat.sqlite")
        let repository = try NativeTaskFixture.repository(file)
        let ask = "Use North Field as the test garden. Get the current status there. Do not use my location."
        let work = "Get the current status in North Field with a fresh Garden Status lookup.\nNorth Field is the test garden. Do not use my location."
        let answer = "There are 3 beds in North Field."
        let rig = try NativeCompanionHarness(rules: [:], saved: repository) { messages in
            guard NativeCompanionScriptedModel.toolResults(messages).isEmpty else { return .text(answer) }
            return NativeTaskGenerationCompletion(content: "I'm doing a fresh Garden Status lookup for North Field right now.",
                toolCalls: [NativeTaskGenerationToolCall(id: "read", name: "garden_status", arguments: "{}")], finishReason: "tool_calls")
        }
        let engine = NativeTaskLocalEngine(database: repository.database, workers: { _ in
            ["companion": NativeTaskLocalEngine.companionPlaceholder()]
        })
        let attempts = NativeChatRulesCounter()
        let transport = CompanionAskedWorkTransport { _, messages, _ in
            if messages.last?.role == "user" {
                attempts.hit()
                if attempts.count == 1 { return nil }
                return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.call("garden_status", [:])])
            }
            if messages.last?.content.contains("unknown_tool") == true {
                return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(work, place: NativeTaskTools.inReply)])
            }
            return CompanionAskedWorkTransport.say("Done.")
        }
        let tools = NativeCompanionHarness.tools(rig.service, reconcile: false).filter { $0.name == "garden_status" }
        let store = ChatStore(tandemAPI: TandemAPIClient(base: NativeTaskLocalEngine.identity.base),
            nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
            nativeEnabledToolIDs: ["garden"], nativeToolRegistry: NativeToolRegistry(definitions: tools),
            nativeTaskClient: engine.client, nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.chatComparison = NativeChatComparison(arguments: way == .direct ? ["Tandem"] : ["Tandem", "--compare-chat"])
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureCompanionThread()
        guard let thread = store.companionThreadID else { throw NativeTaskFixture.Failure.assertion("A companion is ready") }
        rig.thread.replace(thread)
        try require(store.sendText(ask, conversationID: thread, fromComposer: true), "The request is accepted")
        try await NativeSessionFixture.eventually("The reply pauses before dispatch") { transport.holding }
        guard let turn = store.conversationTurns.first else { throw NativeTaskFixture.Failure.assertion("A reply is pending") }
        store.stopAnswer(turn.assistantMessageID, by: .app)
        try await NativeSessionFixture.eventually("The reply stops") {
            store.conversationTurns.first { $0.id == turn.id }?.state == .stopped
        }
        try require(try repository.taskReferences(conversationID: nil).isEmpty, "The interruption started no work")
        store.retryAnswer(turn.assistantMessageID)
        try await NativeSessionFixture.eventually("The retried reply completes") {
            (try? repository.messages(conversationID: thread).first { $0.id == turn.assistantMessageID }?.state) == .complete
        }
        let references = try repository.taskReferences(conversationID: nil)
        guard let reference = references.first,
              let saved = try repository.messages(conversationID: thread).first(where: { $0.id == turn.assistantMessageID }),
              let visible = store.conversations.first(where: { $0.id == thread })?.messages.first(where: { $0.id == saved.id }) else {
            throw NativeTaskFixture.Failure.assertion("The retried request was saved and displayed")
        }
        let activity = saved.toolActivities
        try require(references.count == 1 && attempts.count == 2 && rig.service.count("garden_status") == 0 &&
                    activity.map(\.name) == ["garden_status", NativeTaskTools.toolName] && activity[0].state == .failed &&
                    activity[0].result?.contains("unknown_tool") == true && NativeTaskTools.outcome(activity[1]) == .started,
                    "The rejected proposal and one real start are recorded in order")
        try require(saved.text == NativeCompanionHandoff.startedWork + "\nIt wasn’t possible to check the garden directly." && saved.text == visible.text &&
                    NativeTaskTranscript.showsCompanionMessage(visible, awaitingDecision: false) &&
                    NativeTaskTranscript.visibleActivities(in: visible, companionThread: true).isEmpty,
                    "Retry acknowledges only the verified start in \(way): \(saved.text)")
        try startOutcomes(activity)
        let requests = NativeCompanionSavedRequests()
        let first = try await way == .theseus ? NativeCompanionRelaunchSelftest.step(rig, requests) : rig.step()
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: first.snapshotJSON())
        try require(snapshot.checkpoint.note?.openingLookup == "garden_status", "The first note belongs to a single read in \(way)")
        let record = try await way == .theseus ? NativeCompanionRelaunchSelftest.settle(rig, requests) : rig.runUntilSettled()
        try RuntimeBehaviorFixture.project(repository, reference, record)
        let reopened = try NativeTaskFixture.repository(file)
        try require(try reopened.deliverTaskMessages(id: reference.id).isEmpty, "Reopening delivers nothing twice")
        let results = try RuntimeBehaviorFixture.results(reopened, reference)
        let original = try reopened.messages(conversationID: thread).first { $0.id == saved.id }
        try require(rig.service.count("garden_status") == 1 && results.map(\.text) == [answer] && original?.text == saved.text &&
                    original?.toolActivities == activity, "One read and one answer survive reopening with their original evidence")
    }
}
