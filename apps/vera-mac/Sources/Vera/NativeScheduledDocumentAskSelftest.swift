import Foundation

actor NativeScheduledDocumentAskPhases {
    private var phases: [String: [String]] = [:]
    func record(_ job: NativeTaskGenerationJob) { phases[job.taskID, default: []].append(job.phase) }
    func of(_ id: String) -> [String] { phases[id] ?? [] }
}

@MainActor
enum NativeScheduledDocumentAskSelftest {
    typealias Require = (Bool, String) throws -> Void

    static let title = "Luma note"
    static let instruction = "Write a short note about the fictional moon Luma"
    static let question = "Write the document \"Luma note\"?"
    static let spokenQuote = "Ask me before you write documents."

    static func run() async throws {
        let require: Require = NativeTaskFixture.require
        try await asksBeforeWriting(require)
        try await approveWrites(require)
        try await declineWritesNothing(require)
        try await settingsNotAllowed(require)
        try await settingsAskFirst(require)
        try await chatStartNotAsked(require)
        try await defaultsUnchanged(require)
        print("NATIVE SCHEDULED DOCUMENT ASK SELFTEST OK")
    }

    nonisolated static func reply(_ job: NativeTaskGenerationJob) -> String {
        switch job.phase {
        case "outline": return "{\"sections\":[{\"heading\":\"Overview\",\"instructions\":\"Describe the moon\"}]}"
        case let phase where phase.hasPrefix("draft"): return "{\"text\":\"Draft of the overview.\"}"
        case let phase where phase.hasPrefix("revise"): return "{\"text\":\"Revised overview.\"}"
        default: return "Luma is blue."
        }
    }

    static func spokenRules() -> NativeRuleSource {
        let rules = NativeRuleSource()
        rules.setRecords([NativeSpokenAsk.record(.documents, conversationID: "earlier-chat", messageID: UUID().uuidString, quote: spokenQuote)])
        return rules
    }

    static func settings(_ choice: NativeRuleChoice) -> NativeRuleSource {
        let rules = NativeRuleSource()
        var global = NativeRules.defaults
        global.set(choice, for: .documents)
        rules.setGlobal(global)
        return rules
    }

    static func harness(_ repository: LocalChatRepository, rules: NativeRuleSource?,
                        phases: NativeScheduledDocumentAskPhases) throws -> NativeTaskEngineHarness {
        let source = NativeWorkerIdentitySource()
        if let rules { source.attach(rules: rules) }
        source.update(assistantName: nil, ownerName: "Jordan")
        let database = repository.database
        let identity: (@Sendable (NativeTaskRecord) -> NativeWorkerIdentity)? = rules.map { _ in NativeWorkerOrigin.resolver(source, database: database) }
        return try NativeTaskEngineHarness.make(repository: repository, counter: NativeTaskEngineCounter(), identity: identity) { job in
            await phases.record(job)
            return reply(job)
        }
    }

    static func turn(_ repository: LocalChatRepository, conversationID: String) throws -> NativeTaskOrigin {
        let ordinal = try repository.messages(conversationID: conversationID).count
        let user = Message(role: .user, text: instruction)
        let answer = Message(role: .assistant, text: "", state: .complete)
        try repository.saveMessage(user, conversationID: conversationID, ordinal: ordinal)
        try repository.saveMessage(answer, conversationID: conversationID, ordinal: ordinal + 1)
        return NativeTaskOrigin(conversationID: conversationID, userMessageID: user.id, assistantMessageID: answer.id)
    }

    static func schedule(_ repository: LocalChatRepository, advanced: Bool = false) throws -> NativeSchedule {
        var schedule = try NativeSchedule(owner: .conversation, workerType: "document", title: title, instruction: instruction,
                                          cadence: .everyHours(6), timeZone: .current)
        if advanced { schedule.advance(after: Date(), from: nil) }
        let conversation = Conversation(id: UUID().uuidString, title: schedule.title, messages: [], updatedAt: Date(),
                                        originType: ChatStore.scheduleOriginType, originID: schedule.id)
        try repository.saveConversation(conversation)
        schedule.conversationID = conversation.id
        try NativeScheduleStore(database: repository.database).save(schedule)
        return schedule
    }

    static func submitScheduled(_ harness: NativeTaskEngineHarness) async throws -> NativeTaskReference {
        let saved = try schedule(harness.repository)
        guard let conversationID = saved.conversationID else { throw NativeTaskFixture.Failure.assertion("The schedule has its chat") }
        let origin = try turn(harness.repository, conversationID: conversationID)
        return try await harness.service.submit(origin: origin, request: try saved.taskRequest(), profile: harness.profile)
    }

    static func record(_ harness: NativeTaskEngineHarness, _ reference: NativeTaskReference) throws -> NativeTaskRecord {
        guard let id = try harness.repository.taskReference(id: reference.id)?.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("The run was saved")
        }
        return try harness.engine.store.get(id)
    }

    static func checkpoint(_ record: NativeTaskRecord) throws -> NativeDocumentCheckpoint {
        try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: record.checkpoint)
    }

    static func keys(_ record: NativeTaskRecord) -> Set<String> {
        Set(((try? JSONSerialization.jsonObject(with: record.checkpoint)) as? [String: Any] ?? [:]).keys)
    }

    static func events(_ harness: NativeTaskEngineHarness, _ record: NativeTaskRecord) throws -> [NativeTaskEventRecord] {
        try harness.engine.store.events(taskID: record.id, limit: 1000)
    }

    static func failedMessage(_ harness: NativeTaskEngineHarness, _ record: NativeTaskRecord) throws -> String? {
        guard let failed = try events(harness, record).last(where: { $0.kind == "failed" }) else { return nil }
        return (try? NativeTaskStore.object(failed.data))?["message"] as? String
    }

    static func asked(_ harness: NativeTaskEngineHarness, _ reference: NativeTaskReference) throws -> NativeTaskDecision? {
        try harness.repository.taskProjection(id: reference.id)?.snapshot?.decision
    }

    static func checkQuestion(_ require: Require, _ harness: NativeTaskEngineHarness, _ reference: NativeTaskReference,
                              phases: NativeScheduledDocumentAskPhases, _ label: String) async throws {
        try require(try await harness.wait(seconds: 20) { try harness.state(reference) == .needsDecision }, "\(label): the run stops to ask")
        let decision = try asked(harness, reference)
        try require(decision?.prompt == question, "\(label): the question is the start's own words: \(decision?.prompt ?? "none")")
        try require(decision?.choices == [NativeDocumentWorker.declineChoice, NativeDocumentWorker.approveChoice],
                    "\(label): the only answers are Decline and Allow: \(decision?.choices ?? [])")
        let saved = try record(harness, reference)
        let written = await phases.of(saved.id)
        try require(written.isEmpty && saved.result == nil, "\(label): nothing is written before the answer: \(written)")
        try require(try checkpoint(saved).documentAllowed == nil && !keys(saved).contains("document_allowed"),
                    "\(label): nothing is recorded before the answer")
    }

    static func asksBeforeWriting(_ require: Require) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let phases = NativeScheduledDocumentAskPhases()
        let harness = try Self.harness(repository, rules: spokenRules(), phases: phases)
        try await harness.start()
        let store = NativeScheduleStore(database: repository.database)
        let saved = try schedule(repository, advanced: true)
        guard let conversationID = saved.conversationID else { throw NativeTaskFixture.Failure.assertion("The schedule has its chat") }
        let service = harness.service
        let profile = harness.profile
        let scheduler = NativeScheduler(store: store, now: { Date().addingTimeInterval(6 * 3600 + 30) }, lookup: { run in
            guard let id = run.taskReferenceID, let uuid = UUID(uuidString: id), let reference = try? repository.taskReference(id: uuid) else { return nil }
            let snapshot = (try? repository.taskProjection(id: uuid))?.snapshot ?? reference.snapshot
            switch snapshot?.state {
            case .completed: return NativeScheduleTaskLink(referenceID: id, status: .completed)
            case .failed: return NativeScheduleTaskLink(referenceID: id, status: .failed)
            case .canceled: return NativeScheduleTaskLink(referenceID: id, status: .stopped)
            case .needsDecision:
                let prompt = snapshot?.decision.map { SavedWording.question($0.prompt) } ?? NativeScheduler.waitingNote
                return NativeScheduleTaskLink(referenceID: id, status: .waiting(CompanionSavedText.sanitized(prompt)))
            case .blocked: return NativeScheduleTaskLink(referenceID: id, status: .blocked(NativeScheduler.blockedNote))
            default: return NativeScheduleTaskLink(referenceID: id, status: .active)
            }
        }, fire: { fired, _, bind in
            let user = Message(role: .user, text: fired.instruction)
            let answer = Message(role: .assistant, text: "", state: .complete)
            do {
                let ordinal = try repository.messages(conversationID: conversationID).count
                try repository.saveMessage(user, conversationID: conversationID, ordinal: ordinal)
                try repository.saveMessage(answer, conversationID: conversationID, ordinal: ordinal + 1)
                await bind(conversationID, answer.id.uuidString)
                let origin = NativeTaskOrigin(conversationID: conversationID, userMessageID: user.id, assistantMessageID: answer.id)
                let reference = try await service.submit(origin: origin, request: try fired.taskRequest(), profile: profile)
                return .started(taskReferenceID: reference.id.uuidString)
            } catch {
                return .failed(error.localizedDescription)
            }
        })
        try require(await scheduler.tick(), "The due schedule fires")
        let runs = try store.runs(scheduleID: saved.id)
        guard let first = runs.first, let id = first.taskReferenceID, let uuid = UUID(uuidString: id),
              let reference = try repository.taskReference(id: uuid) else {
            throw NativeTaskFixture.Failure.assertion("The scheduled run is bound to what it started")
        }
        try await checkQuestion(require, harness, reference, phases: phases, "A scheduled document with a spoken rule")
        try require(NativeRunOrigin(payload: try record(harness, reference).payload).scheduleID == saved.id, "The run knows its schedule")
        try require(try await harness.waitAsync(seconds: 20) {
            _ = await scheduler.tick()
            guard let latest = try store.runs(scheduleID: saved.id).first else { return false }
            return latest.outcome == .waiting && latest.detail == question
        }, "The schedule shows the run as waiting for an answer, with the question")
        await harness.stop()
    }

    static func approveWrites(_ require: Require) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("chat.sqlite")
        let phases = NativeScheduledDocumentAskPhases()
        let rules = spokenRules()
        let first = try Self.harness(try LocalChatRepository(url: url), rules: rules, phases: phases)
        try await first.start()
        let reference = try await submitScheduled(first)
        try await checkQuestion(require, first, reference, phases: phases, "Before a relaunch")
        let before = try asked(first, reference)
        await first.stop()
        let second = try Self.harness(try LocalChatRepository(url: url), rules: rules, phases: phases)
        try await second.start()
        try await checkQuestion(require, second, reference, phases: phases, "After a relaunch")
        try require(try asked(second, reference)?.id == before?.id, "After a relaunch the same question is still waiting")
        let sent = try await second.waitAsync(seconds: 20) { await second.tracker.decide(reference.id, choice: NativeDocumentWorker.approveChoice) }
        try require(sent, "Allow is accepted")
        try require(try await second.wait(seconds: 30) { try second.state(reference) == .completed }, "After Allow the document is written")
        let finished = try record(second, reference)
        let report = try second.repository.taskProjection(id: reference.id)?.snapshot?.result?.report ?? ""
        try require(report.contains("Revised overview."), "The finished document holds what was written: \(report)")
        try require(try checkpoint(finished).documentAllowed == true, "The run records that it was allowed")
        try require(!(await phases.of(finished.id)).isEmpty, "Writing happened after the answer")
        try require(!(try events(second, finished)).contains { $0.kind == "failed" }, "The allowed run doesn't fail")
        let next = try await submitScheduled(second)
        try await checkQuestion(require, second, next, phases: phases, "The next scheduled run")
        await second.stop()
    }

    static func declineWritesNothing(_ require: Require) async throws {
        let phases = NativeScheduledDocumentAskPhases()
        let harness = try Self.harness(try LocalChatRepository(inMemory: true), rules: spokenRules(), phases: phases)
        try await harness.start()
        let reference = try await submitScheduled(harness)
        try await checkQuestion(require, harness, reference, phases: phases, "Before Decline")
        let sent = try await harness.waitAsync(seconds: 20) { await harness.tracker.decide(reference.id, choice: NativeDocumentWorker.declineChoice) }
        try require(sent, "Decline is accepted")
        try require(try await harness.wait(seconds: 20) { try harness.state(reference) == .failed }, "After Decline the run ends")
        let ended = try record(harness, reference)
        let declined = try failedMessage(harness, ended)
        try require(declined == NativeDocumentWorker.declinedMessage, "The run ends with the plain line: \(declined ?? "none")")
        try require(try checkpoint(ended).failureReason == NativeDocumentWorker.declinedReason, "The run remembers that it was declined")
        try require(NativeDocumentWorker.declinedMessage == "You declined this document, so nothing was written.", "The decline line reads as written")
        try require((await phases.of(ended.id)).isEmpty && ended.result == nil, "Nothing was written after Decline")
        await harness.stop()
    }

    static func settingsNotAllowed(_ require: Require) async throws {
        let phases = NativeScheduledDocumentAskPhases()
        let harness = try Self.harness(try LocalChatRepository(inMemory: true), rules: settings(.handOff), phases: phases)
        try await harness.start()
        let reference = try await submitScheduled(harness)
        try require(try await harness.wait(seconds: 20) { try harness.state(reference) == .failed }, "With Not allowed the run ends")
        let ended = try record(harness, reference)
        let refused = try failedMessage(harness, ended)
        try require(refused == NativeDocumentWorker.notAllowedMessage, "The run ends with the Not allowed line: \(refused ?? "none")")
        try require(try checkpoint(ended).failureReason == NativeDocumentWorker.notAllowedReason, "The run remembers that it wasn't allowed")
        try require(NativeDocumentWorker.notAllowedMessage == "Creating documents is set to Not allowed, so nothing was written.",
                    "The Not allowed line reads as written")
        try require(!(try events(harness, ended)).contains { $0.state == .needsDecision }, "With Not allowed nothing is asked")
        try require((await phases.of(ended.id)).isEmpty && ended.result == nil, "With Not allowed nothing is written")
        await harness.stop()
    }

    static func settingsAskFirst(_ require: Require) async throws {
        let phases = NativeScheduledDocumentAskPhases()
        let harness = try Self.harness(try LocalChatRepository(inMemory: true), rules: settings(.ask), phases: phases)
        try await harness.start()
        let reference = try await submitScheduled(harness)
        try await checkQuestion(require, harness, reference, phases: phases, "Ask first in Settings without a spoken rule")
        await harness.stop()
    }

    static func chatStartNotAsked(_ require: Require) async throws {
        let phases = NativeScheduledDocumentAskPhases()
        let harness = try Self.harness(try LocalChatRepository(inMemory: true), rules: spokenRules(), phases: phases)
        try await harness.start()
        let reference = try await harness.submitDocument(title: title, brief: instruction, inputs: ["Luma is blue"])
        try require(try await harness.wait(seconds: 30) { try harness.state(reference) == .completed },
                    "A document started from a chat is written with the rule standing")
        let finished = try record(harness, reference)
        try require(NativeRunOrigin(payload: finished.payload).scheduleID == nil, "The chat start has no schedule")
        try require(!(try events(harness, finished)).contains { $0.state == .needsDecision }, "A chat start isn't asked again here")
        try require(try checkpoint(finished).documentAllowed == nil, "A chat start records nothing new")
        await harness.stop()
    }

    static func defaultsUnchanged(_ require: Require) async throws {
        var results: [([String], NativeDocumentCheckpoint, Set<String>)] = []
        for rules in [NativeRuleSource(), nil] as [NativeRuleSource?] {
            let phases = NativeScheduledDocumentAskPhases()
            let harness = try Self.harness(try LocalChatRepository(inMemory: true), rules: rules, phases: phases)
            try await harness.start()
            let reference = try await submitScheduled(harness)
            let label = rules == nil ? "Without rules attached" : "With default settings and no rule"
            try require(try await harness.wait(seconds: 30) { try harness.state(reference) == .completed }, "\(label) the scheduled document is written")
            let finished = try record(harness, reference)
            try require(!(try events(harness, finished)).contains { $0.state == .needsDecision }, "\(label) nothing is asked")
            results.append((await phases.of(finished.id), try checkpoint(finished), keys(finished)))
            await harness.stop()
        }
        try require(results.count == 2 && results[0].0 == results[1].0 && !results[0].0.isEmpty,
                    "Default settings take the same steps as before: \(results.map { $0.0 })")
        try require(results[0].1 == results[1].1, "Default settings leave the same saved progress as before")
        try require(results[0].2 == results[1].2 && !results[0].2.contains("document_allowed"), "Default settings record nothing new")
    }
}
