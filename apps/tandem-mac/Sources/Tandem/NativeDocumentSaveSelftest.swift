import Foundation

final class NativeDocumentSaveFlip: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var isOn: Bool { lock.withLock { on } }
    func turnOn() { lock.withLock { on = true } }
}

final class NativeDocumentSaveDrafts: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [NativeRuleRecord] = []
    var records: [NativeRuleRecord] { lock.withLock { kept } }
    func add(_ next: [NativeRuleRecord]) { lock.withLock { kept += next } }
}

@MainActor
enum NativeDocumentSaveSelftest {
    typealias Require = (Bool, String) throws -> Void

    nonisolated static let assignment = "Write me a short guide to saving seeds"
    nonisolated static let essay = "# Seed saving\n\nDry the seeds for a week before you store them.\n\n## Storing\n\nKeep them cool and dark."
    nonisolated static let line = "Dry the seeds for a week before you store them."
    nonisolated static let prompt = CompanionSavedText.marker + " wants to save the document \"Seed saving\"."
    nonisolated static let longAssignment = "Tell me how seeds keep"
    nonisolated static let longText = String(repeating: "Seeds keep best when they are dry and cool. ", count: 50)
    nonisolated static let soilAssignment = "Write up my soil notes"
    nonisolated static let soilText = "# Soil notes\n\n" + String(repeating: "Loam holds water and air in balance. ", count: 5600)
    nonisolated static let resultKeys: Set<String> = ["effects", "keep", "kind", "query", "report", "shape", "sources", "summary", "title"]

    static func run() async throws {
        let counter = NativeRuleRecordsCounter()
        let require: Require = { condition, name in
            try NativeTaskFixture.require(condition, name)
            counter.bump()
        }
        let baseline = try await plainRun(require)
        try await spokenRuleAsks(require, baseline: baseline)
        try await longTextAsks(require)
        try await survivesReopening(require, baseline: baseline)
        try await largeResultHeldBeside(require)
        try await settingsAskFirst(require, baseline: baseline)
        try await settingsNotAllowed(require)
        try await noQuestion(require)
        for theseus in [false, true] {
            try await unattachedRules(require, theseus: theseus, duringClassification: false)
            try await unattachedRules(require, theseus: theseus, duringClassification: true)
            for change in RuleChange.allCases {
                try await revisedRule(require, theseus: theseus, change: change)
            }
        }
        print("NATIVE DOCUMENT SAVE SELFTEST OK (\(counter.value) checks)")
    }

    static func fail(_ message: String) -> NativeTaskFixture.Failure { .assertion(message) }

    nonisolated static func spokenRule(_ thread: String) -> NativeRuleRecord {
        NativeSpokenAsk.record(.documents, conversationID: thread, messageID: "spoken-documents", quote: "Ask me before you write documents.")
    }

    static func harness(_ rules: [NativeActionClass: NativeRuleChoice] = [:], text: String = essay, keep: Bool = true,
                        spoken: Bool = false) throws -> NativeCompanionHarness {
        let reply = text
        let harness = try NativeCompanionHarness(rules: rules) { _ in .text(reply) }
        let answer = keep ? "{\"keep\": true}" : "{\"keep\": false}"
        harness.model.classifier { .text(answer) }
        if spoken { try harness.setRecords([spokenRule(harness.thread.current)]) }
        return harness
    }

    static func settle(_ harness: NativeCompanionHarness, limit: Int = 12) async throws -> (record: NativeTaskRecord, steps: Int) {
        var steps = 0
        while steps < limit {
            let record = try await harness.step()
            steps += 1
            if record.state != .queued { return (record, steps) }
        }
        throw fail("The work settles")
    }

    static func pending(_ record: NativeTaskRecord) throws -> NativeCompanionPending? {
        try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: record.checkpoint).pending
    }

    static func shown(_ result: [String: Any], title: String = assignment) throws -> (card: NativeTaskCardPresentation, artifact: NativeResearchArtifact?) {
        var result = result
        result["query"] = title
        let reference = try OngoingWorkFixture.reference(conversationID: "document-save", title: title, workerType: "companion",
                                                         state: "completed", result: result)
        let display = try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot)
        return (display.card, display.artifact)
    }

    static func plainRun(_ require: Require) async throws -> (record: NativeTaskRecord, steps: Int) {
        let plain = try harness()
        _ = try plain.create(assignment)
        let done = try await settle(plain)
        let result = try plain.result(done.record)
        try require(done.record.state == .completed && result["shape"] as? String == NativeCompanionShape.document && done.record.decision == nil,
                    "Without a rule the guide finishes as a document and nothing asks")
        try require(try shown(result).artifact != nil, "Without a rule the guide shows as a document")
        try require(Set(result.keys) == resultKeys, "The default run's result carries only the fields it always had: \(result.keys.sorted())")
        try require(try pending(done.record) == nil, "The default run leaves nothing waiting")
        return done
    }

    static func spokenRuleAsks(_ require: Require, baseline: (record: NativeTaskRecord, steps: Int)) async throws {
        let asking = try harness(spoken: true)
        _ = try asking.create(assignment)
        let paused = try await settle(asking)
        try require(paused.record.state == .needsDecision, "With the rule said in conversation the finished guide waits for an answer")
        let decision = try asking.decision(paused.record)
        try require(decision["choices"] as? [String] == ["decline", "approve"], "The card offers exactly Decline and Allow: \(decision["choices"] ?? "none")")
        try require(decision["prompt"] as? String == prompt, "The card asks to save the document by name: \(decision["prompt"] ?? "none")")
        try require(decision["covers"] == nil && decision["never"] == nil, "The card offers nothing to save")
        let held = try pending(paused.record)
        try require(held?.kind == NativeCompanionWorker.documentKind && held?.held?.result != nil && held?.held?.revision == nil,
                    "The finished guide is kept in the saved progress while it waits")
        try require(paused.record.result == nil, "Nothing is delivered while it waits")

        try asking.reply(paused.record, "approve")
        let allowed = try await settle(asking)
        try require(allowed.record.state == .completed && allowed.record.result == baseline.record.result,
                    "Allow delivers exactly the document that would have been saved without the rule")
        try require(allowed.record.checkpoint == baseline.record.checkpoint, "Allow leaves the saved progress exactly as it would have been")
        try require(try shown(try asking.result(allowed.record)).artifact != nil, "After Allow the guide shows as a document")

        let again = try harness(spoken: true)
        _ = try again.create(assignment)
        let second = try await settle(again)
        try require(second.record.state == .needsDecision, "The rule still stands for the next document")
        try again.reply(second.record, "decline")
        let declined = try await settle(again)
        let result = try again.result(declined.record)
        try require(declined.record.state == .completed, "Decline finishes the work")
        try require(result["report"] as? String == line && result["summary"] as? String == line,
                    "Decline keeps only the short summary: \(result["report"] ?? "none")")
        try require(result["shape"] as? String == NativeCompanionShape.answer && result["keep"] as? Bool == false,
                    "Decline finishes as an answer that is not kept")
        let display = try shown(result)
        try require(display.artifact == nil && display.card.answer == line, "Decline shows the summary with no document")
        try require(again.rules.currentRecords.count == 1 && again.rules.currentRecords.first.map(NativeSpokenAsk.isSpoken) == true,
                    "The rule said in conversation is the only rule after Decline")
    }

    static func longTextAsks(_ require: Require) async throws {
        let long = try harness(text: longText, keep: false, spoken: true)
        _ = try long.create(longAssignment)
        let paused = try await settle(long)
        try require(paused.record.state == .needsDecision, "A long reply that was not asked to be kept still asks before it is saved as a document")
        guard let named = NativeToolRepair.quoted(longAssignment) else { throw fail("The assignment names the document") }
        let expected = CompanionSavedText.marker + " wants to save the document \(named)."
        let asked = try long.decision(paused.record)["prompt"] as? String
        try require(asked == expected, "Without a heading the card names the document after the request: \(asked ?? "none")")
        let checkpoint = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: paused.record.checkpoint)
        try require(checkpoint.keep == false, "The decision not to keep it is unchanged")
    }

    static func reopened(_ harness: NativeCompanionHarness, rules: NativeRuleSource) -> (NativeTaskStore, NativeCompanionWorkerEnvironment) {
        let database = harness.repository.database
        let tasks = NativeTaskStore(database: database)
        let clock = harness.clock
        let ledger = NativeEffectLedgerStore(database: database, now: { clock.now })
        let thread = harness.thread.current
        let tools = NativeCompanionHarness.tools(NativeCompanionFakeService(), reconcile: false)
        let environment = NativeCompanionWorkerEnvironment(
            context: { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: thread, tools: tools) },
            authority: { conversation, request in
                NativeCompanionWorkerAuthority(resolver: rules.resolver(for: conversation, requestText: request), grantsRevision: 0)
            },
            ledger: ledger, tasks: tasks, now: { clock.now }, pause: { _ in })
        return (tasks, environment)
    }

    static func step(_ tasks: NativeTaskStore, _ environment: NativeCompanionWorkerEnvironment,
                     _ model: NativeCompanionScriptedModel) async throws -> NativeTaskRecord {
        guard let claimed = try tasks.claim(workerTypes: ["companion"]) else { throw fail("The reopened work is waiting to run") }
        let result = try await NativeCompanionWorker.step(claimed, environment: environment) { phase, attempt, _, messages, tools, _ in
            try model.complete(phase, attempt, messages, tools)
        }
        return try tasks.commitStep(claimed.id, generation: claimed.generation, step: result)
    }

    static func survivesReopening(_ require: Require, baseline: (record: NativeTaskRecord, steps: Int)) async throws {
        let first = try harness(spoken: true)
        let id = try first.create(assignment)
        let paused = try await settle(first)
        let decisionID = paused.record.decisionID()
        let asked = try first.decision(paused.record)["prompt"] as? String
        try require(paused.record.state == .needsDecision && decisionID != nil, "The guide waits for an answer before reopening")

        let rules = NativeRuleSource()
        rules.setRecords([spokenRule(first.thread.current)])
        let (tasks, environment) = reopened(first, rules: rules)
        let model = NativeCompanionScriptedModel { _ in .text("A different reply.") }
        let reread = try tasks.get(id)
        let rereadPrompt = try reread.decision.flatMap { try NativeTaskStore.object($0)["prompt"] as? String }
        try require(reread.state == .needsDecision && reread.decisionID() == decisionID && rereadPrompt == asked && asked == prompt,
                    "After reopening the same question waits with the same wording")
        guard let replyTo = reread.decisionID() else { throw fail("The reopened question has an id") }
        _ = try tasks.respond(id, decisionID: replyTo, replyKey: UUID().uuidString, reply: try NativeTaskStore.canonical(["action": "approve"]))
        var done = try await step(tasks, environment, model)
        var guardSteps = 0
        while done.state == .queued && guardSteps < 6 {
            done = try await step(tasks, environment, model)
            guardSteps += 1
        }
        try require(done.state == .completed && done.result == baseline.record.result,
                    "Allow after reopening delivers the guide that was held")
        try require(model.callCount == 0 && model.classifierCalls.isEmpty, "Nothing is written again after reopening")
    }

    static func planted(_ harness: NativeCompanionHarness, _ id: String) throws {
        guard let claimed = try harness.store.claim(workerTypes: ["companion"]) else { throw fail("The work is waiting to run") }
        var saved = NativeCompanionCheckpoint()
        saved.rounds = 1
        saved.transcript = [
            NativeTaskGenerationMessage(role: "assistant", content: "",
                                        toolCalls: [NativeTaskGenerationToolCall(id: "soil-1", name: "garden_status", arguments: "{}")]),
            NativeTaskGenerationMessage(role: "tool", content: String(repeating: "soil ", count: 110_000), toolCallID: "soil-1"),
        ]
        _ = try harness.store.commitStep(id, generation: claimed.generation,
                                         step: NativeTaskStepResult(state: .queued, checkpoint: try saved.encoded(), event: "progress"))
    }

    static func soilHarness(spoken: Bool) throws -> NativeCompanionHarness {
        var made = try harness(text: soilText, keep: false, spoken: spoken)
        made.environment.budget = NativeCompanionWorkerBudget(transcriptBytes: 4_000_000)
        return made
    }

    static func largeResultHeldBeside(_ require: Require) async throws {
        let plain = try soilHarness(spoken: false)
        try planted(plain, try plain.create(soilAssignment))
        let expected = try await settle(plain)
        try require(expected.record.state == .completed && (try plain.result(expected.record))["shape"] as? String == NativeCompanionShape.document,
                    "A large write-up after a long read finishes as a document without a rule")

        let asking = try soilHarness(spoken: true)
        try planted(asking, try asking.create(soilAssignment))
        let paused = try await settle(asking)
        try require(paused.record.state == .needsDecision, "A large write-up asks before it is saved")
        let held = try pending(paused.record)?.held
        try require(held?.result == nil && held?.revision != nil && paused.record.checkpoint.count <= NativeTaskStore.maximumCheckpointBytes,
                    "A write-up too large for the saved progress is kept beside it")
        try asking.reply(paused.record, "approve")
        let allowed = try await settle(asking)
        try require(allowed.record.state == .completed && allowed.record.result == expected.record.result,
                    "Allow delivers the large write-up exactly")
    }

    static func settingsAskFirst(_ require: Require, baseline: (record: NativeTaskRecord, steps: Int)) async throws {
        var asking = try harness([.documents: .ask])
        let drafts = NativeDocumentSaveDrafts()
        let store = asking.records
        let rules = asking.rules
        asking.environment.saveRules = { next in
            guard let saved = try? next.map({ try store.add($0) }) else { return false }
            drafts.add(saved)
            rules.setRecords(saved)
            return true
        }
        let id = try asking.create(assignment)
        let paused = try await settle(asking)
        try require(paused.record.state == .needsDecision, "Ask first in Settings asks before the document is saved")
        let decision = try asking.decision(paused.record)
        let subject = NativeCardSubject(action: .documents, toolID: NativeTaskTools.toolID, toolTitle: NativeActionClass.documents.title,
                                        phrase: NativeCompanionWorker.documentPhrase("\"Seed saving\""))
        let ordinary = NativeCardChoices.offered(subject, place: .task(taskID: id, conversationID: asking.thread.current, scheduleID: nil))
            .map { NativeCardChoices.wire($0, subject: subject) }
        try require(decision["choices"] as? [String] == ordinary && ordinary == ["decline", "never", "allow_always", "allow_here", "approve"],
                    "The card offers the ordinary choices: \(decision["choices"] ?? "none")")
        try require(decision["prompt"] as? String == prompt, "The card asks in the same words")
        try require(decision["covers"] as? String == NativeCardChoices.scope(subject) && decision["never"] != nil,
                    "The card says what the saved choices cover")

        try asking.reply(paused.record, "allow_always")
        let allowed = try await settle(asking)
        try require(allowed.record.state == .completed && allowed.record.result == baseline.record.result && asking.model.callCount == 1,
                    "Saving the approval itself delivers the same document without rewriting it")
        let saved = drafts.records
        try require(saved.count == 1 && saved.first?.action == .documents && saved.first?.effect == .allow && saved.first?.scope == .everywhere,
                    "Always allow saves one rule to allow documents everywhere")
    }

    static func settingsNotAllowed(_ require: Require) async throws {
        let refusing = try harness([.documents: .handOff])
        _ = try refusing.create(assignment)
        let done = try await settle(refusing)
        let result = try refusing.result(done.record)
        try require(done.record.state == .completed && done.record.decision == nil, "Not allowed finishes without asking")
        let report = result["report"] as? String ?? ""
        let step = NativeCompanionWorker.documentStep("\"Seed saving\"")
        try require(report.hasPrefix(line + "\n\n") && report.contains(NativeCompanionWorker.handOffLead(title: step)),
                    "Not allowed keeps the summary and says the document was not saved: \(report)")
        try require(result["why"] != nil && result["summary"] as? String == line, "Not allowed carries its reason")
        try require(result["shape"] as? String == NativeCompanionShape.answer && result["keep"] as? Bool == false,
                    "Not allowed finishes as an answer that is not kept")
        try require(try shown(result).artifact == nil, "Not allowed shows no document")
    }

    static func noQuestion(_ require: Require) async throws {
        let here = try harness(spoken: true)
        _ = try here.create(assignment, inReply: true)
        let inReply = try await settle(here)
        try require(inReply.record.state == .completed && (try here.result(inReply.record))["shape"] as? String == NativeCompanionShape.answer,
                    "Work written in the reply never asks about a document")

        let short = try harness(text: "Three beds.", keep: false, spoken: true)
        _ = try short.create("What's in the garden?")
        let answered = try await settle(short)
        try require(answered.record.state == .completed && (try short.result(answered.record))["shape"] as? String == NativeCompanionShape.answer,
                    "A short answer never asks about a document")

        let water: @Sendable ([NativeTaskGenerationMessage]) -> NativeTaskGenerationCompletion = { messages in
            NativeCompanionScriptedModel.toolResults(messages).isEmpty
                ? NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}") : .text(essay)
        }
        let unsure = try NativeCompanionHarness(rules: [.networkSends: .act], script: water)
        unsure.model.classifier { .text("{\"keep\": true}") }
        try unsure.setRecords([spokenRule(unsure.thread.current)])
        unsure.service.transportFailWrites = true
        _ = try unsure.create()
        let checking = try await settle(unsure)
        try require(checking.record.state == .needsDecision && (try pending(checking.record))?.kind == "reconcile",
                    "The person is asked whether the step happened")
        try unsure.reply(checking.record, "stop")
        let stopped = try await settle(unsure)
        let result = try unsure.result(stopped.record)
        try require(stopped.record.state == .completed && result["stop"] != nil && result["shape"] as? String == NativeCompanionShape.document,
                    "Stopped work finishes without a question about a document")
    }

    enum RuleChange: CaseIterable {
        case classifying, approve, decline, never, handOff, duringSave
    }

    static func revisedRule(_ require: Require, theseus: Bool, change: RuleChange) async throws {
        let waitingForApproval = change != .classifying
        let answerOnly = change != .classifying && change != .approve
        let french = "# Conservation des graines\n\nGardez les graines au sec."
        var harness = try NativeCompanionHarness(rules: [.networkSends: .act, .documents: waitingForApproval ? .ask : .act]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}")
            }
            return .text(messages.first?.content.contains("Reply in French.") == true ? french : essay)
        }
        let rules = harness.rules
        let language = NativeRulePromptSelftest.record("Reply in French.")
        let drafts = NativeDocumentSaveDrafts()
        harness.environment.saveRules = { next in
            drafts.add(next)
            if change == .duringSave {
                rules.setRecords([language])
                rules.setGlobal(NativeRules(choices: [.networkSends: .act, .documents: .handOff]))
            }
            return true
        }
        harness.model.classifier {
            if !waitingForApproval, rules.currentRecords.isEmpty { rules.setRecords([language]) }
            return .text("{\"keep\":true}")
        }
        let id = try harness.create("Water the north bed, then write me a short guide to saving seeds.")
        func next() async throws -> NativeTaskRecord {
            try await theseus ? NativeTheseusSelftest.settle(harness) : harness.runUntilSettled()
        }
        if waitingForApproval {
            let first = try await next()
            try require(first.state == .needsDecision && (try harness.decision(first))["prompt"] as? String == prompt,
                        "The English draft waits for save approval")
            if change != .duringSave { rules.setRecords([language]) }
            if change == .handOff { rules.setGlobal(NativeRules(choices: [.networkSends: .act, .documents: .handOff])) }
            let choice = switch change {
            case .decline: "decline"
            case .never: "never"
            case .duringSave: "allow_always"
            default: "approve"
            }
            try harness.reply(first, choice)
            if !answerOnly {
                let replacement = try await next()
                try require(replacement.state == .needsDecision && replacement.result == nil
                            && ((try harness.decision(replacement))["prompt"] as? String)?.contains("Conservation des graines") == true,
                            "A changed rule needs a fresh decision on the replacement (Theseus \(theseus))")
                try harness.reply(replacement, "approve")
            }
        }
        let done = try await next()
        let result = try harness.result(done)
        let latest = harness.model.allRequests.last ?? []
        try require(done.state == .completed && harness.model.callCount == 3 && !latest.contains(where: { $0.content.contains(essay) }),
                    "A new rule replaces the outdated draft (Theseus \(theseus), \(change))")
        if answerOnly {
            let report = result["report"] as? String ?? ""
            try require(result["shape"] as? String == NativeCompanionShape.answer && result["keep"] as? Bool == false
                        && report.contains("Gardez les graines au sec.") && !report.contains(line)
                        && harness.model.allOffered.last?.isEmpty == true,
                        "Only a current answer is delivered without another action or question (Theseus \(theseus), \(change))")
            if change == .handOff || change == .duringSave { try require(result["why"] != nil, "The answer preserves the reason saving stopped") }
            if change == .never { try require(drafts.records.map(\.effect) == [.forbid], "The standing refusal is saved only once") }
        } else {
            try require(result["report"] as? String == french && harness.model.classifierCalls.count == 2, "The replacement was classified and delivered")
        }
        let receipts = try harness.effects(id)
        try require(harness.service.count("water_bed") == 1 && receipts.count == 1 && receipts.first?.state == .completed
                    && receipts.first?.receipt == .object(["watered": .string("north")]),
                    "The replacement uses the existing action and its receipt")
    }

    static func unattachedRules(_ require: Require, theseus: Bool, duringClassification: Bool) async throws {
        let flip = NativeDocumentSaveFlip()
        var unattached = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}")
            }
            if flip.isOn { return .text(essay) }
            if !duringClassification { flip.turnOn() }
            return .text("# Outdated guide\n\nDo not save this version.")
        }
        unattached.model.classifier {
            if duringClassification { flip.turnOn() }
            return .text("{\"keep\": true}")
        }
        try unattached.setRecords([spokenRule(unattached.thread.current)])
        let connected = unattached.environment.authority
        unattached.environment.authority = { conversation, request in
            guard flip.isOn else { return connected(conversation, request) }
            let closed = NativeRules(choices: Dictionary(uniqueKeysWithValues: NativeActionClass.allCases.map { ($0, NativeRuleChoice.handOff) }))
            return NativeCompanionWorkerAuthority(resolver: NativeRuleResolver(global: closed, conversation: NativeConversationRules(),
                                                                               requestText: request, revision: -1), grantsRevision: -1)
        }
        func next() async throws -> NativeTaskRecord {
            try await theseus ? NativeTheseusSelftest.settle(unattached) : unattached.runUntilSettled()
        }
        let id = try unattached.create("Water the north bed, then write me a short guide to saving seeds.")
        let waiting = try await next()
        try require(waiting.state == .needsDecision && waiting.result == nil && (try pending(waiting))?.kind == "retry",
                    "A missing rule source pauses the save for retry (Theseus \(theseus), classifying \(duringClassification))")
        let receipts = try unattached.effects(id)
        try require(unattached.model.callCount == 2 && receipts.count == 1 && receipts.first?.state == .completed
                    && receipts.first?.receipt == .object(["watered": .string("north")]),
                    "The completed action still has its receipt and the draft waits")
        unattached.environment.authority = connected
        try unattached.reply(waiting, "retry")
        let asking = try await next()
        try require(asking.state == .needsDecision && asking.result == nil && (try unattached.decision(asking))["prompt"] as? String == prompt,
                    "Retry asks under the restored rule before saving the current guide")
        try unattached.reply(asking, "approve")
        let done = try await next()
        let result = try unattached.result(done)
        try require(done.state == .completed && result["report"] as? String == essay && result["shape"] as? String == NativeCompanionShape.document
                    && unattached.model.callCount == 3, "Only the approved replacement is delivered, without rewriting it")
        try require(unattached.service.count("water_bed") == 1 && (try unattached.effects(id)) == receipts,
                    "Retry preserves the receipt and never repeats the earlier action")
    }
}
