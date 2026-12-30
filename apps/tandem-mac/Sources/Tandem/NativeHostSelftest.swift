import Foundation
import GRDB

@MainActor
enum NativeHostSelftest {
    typealias Chat = ReplyMatchesWhatRanSelftest
    typealias Behavior = RuntimeBehaviorSelftest
    typealias Seen = ReplyClaimPreferenceSelftest.Seen
    static let require = NativeTaskFixture.require

    struct ChatResult: Equatable {
        let tools: [[NativeToolSchema]]
        let requests: [[String]]
        let approvals: [String]
        let writes: [String]
        let receipts: [String]
        let answer: String
    }

    static func chat(_ request: Behavior.Chat, worker: NativeHostWorker?, falseClaim: Bool = false) async throws -> ChatResult {
        let answer = request == .sum ? "12" : request == .allowed ? "The porch light is off." :
            falseClaim ? "Done." : "You declined that, so the porch light is still on."
        let script = Chat.Script(calls: request == .sum ? [] : [Chat.off("porch light")], reply: answer, isFalse: { _ in falseClaim })
        let (harness, conversation) = try Chat.open(.ordinary, script)
        harness.store.hostWorker = worker
        harness.store.nativePromptNow = { Date(timeIntervalSince1970: 1_800_000_000) }
        var approvals: [String] = []
        let cards = Chat.answering(harness) { card in
            approvals.append([card.title, card.request, request == .allowed ? "approve" : "decline"].joined(separator: " "))
            return request == .allowed
        }
        defer {
            cards.cancel()
            harness.store.conversationTurnLoop?.cancel()
        }
        let input = request == .sum ? "What is 7 + 5?" : Chat.said
        let message = try await CompanionAskedWorkFixture.send(harness, input, conversationID: conversation, typed: true)
        let tasks = try harness.repository.taskReferences(conversationID: nil)
        let saved = try harness.repository.messages(conversationID: conversation).filter { $0.id == message.id }
        let receipts = try await harness.repository.database.read { db in
            try String.fetchAll(db, sql: "SELECT state FROM native_effect_ledger ORDER BY created_at")
        }
        try require(saved.count == 1 && saved.first?.text == message.text, "One saved reply matches the delivered one")
        if falseClaim {
            try require(script.attempts.count == 0 && script.changes.all.isEmpty && approvals.count == 1, "A refused switch never runs")
            try require(message.text.contains("Not run") && !message.text.contains("Done."), "A declined action cannot be reported as done")
        } else {
            try Behavior.chat(request, answer: message.text, attempts: script.attempts.count, writes: script.changes.all,
                              confirmations: approvals.count, tasks: tasks.count)
        }
        let prompts = harness.transport.records.filter { $0.user == input }
        try require(!prompts.isEmpty, "The selected model received the request")
        return ChatResult(tools: prompts.map(\.tools), requests: prompts.map { item in
            item.messages.map { $0.role + " " + $0.content }
        }, approvals: approvals, writes: script.changes.all, receipts: receipts, answer: message.text)
    }

    static func verifiedReplies(_ worker: NativeHostWorker) async throws {
        func answer(_ script: Chat.Script, failure: (any Error)? = nil) async throws -> String {
            let (harness, id) = try Chat.open(.ordinary, script, failure: failure)
            harness.store.hostWorker = worker
            let approve = failure != nil
            let cards = Chat.answering(harness) { _ in approve }
            defer {
                cards.cancel()
                harness.store.conversationTurnLoop?.cancel()
            }
            return try await CompanionAskedWorkFixture.send(harness, Chat.said, conversationID: id, typed: true).text
        }

        for failure in [NativeToolError.failed("No answer"), NativeToolError.invalidArguments("No such device")] {
            let script = Chat.Script()
            let text = try await answer(script, failure: failure)
            try require(script.attempts.count == 1 && script.changes.all.isEmpty && text.contains("Not confirmed") && !text.contains("Done."),
                        "The host reports an approved action without confirmation")
        }
        for claim in ["The porch light is off.", "`The porch light is off.`"] {
            let script = Chat.Script(reply: "7 + 5 is 12. " + claim, isFalse: { $0.contains("porch light is off") })
            let text = try await answer(script)
            try require(script.attempts.count == 0 && text.contains("7 + 5 is 12.") && text.contains(Chat.declinedSwitch) && !text.contains("porch light is off"),
                        "The host keeps a supported answer and removes a contradicted claim")
        }

        for target in ["light.porch", "C0123456789"] {
            var rig = try NativeCompanionHarness(rules: [.networkSends: .act]) { _ in
                NativeCompanionScriptedModel.call("water_bed", #"{"bed":"\#(target)"}"#)
            }
            rig.service.transportFailWrites = true
            let id = try rig.create("Water the garden")
            rig.environment.host = .init(id: id, run: NativeHostRun(worker))
            let pending = try await rig.runUntilSettled()
            let decision = try rig.decision(pending)
            try require(pending.state == .needsDecision && rig.service.count("water_bed") == 1 && decision["details"] == nil &&
                        !String(describing: decision).contains(target), "The host keeps internal identifiers out of recovery questions")
        }
        print("  verified replies OK (unconfirmed writes, supported sentences and private targets)")
    }

    struct Pair: Equatable {
        let tools: [[String]]
        let requests: [[NativeTaskGenerationMessage]]
        let writes: [String]
        let lookups: [String]
        let receipts: [String]
        let decisions: [String]
        let answer: String
    }

    static func pair(_ recovery: Behavior.Recovery, worker: NativeHostWorker?) async throws -> Pair {
        var harness = try NativeCompanionHarness(rules: [.networkSends: .act], withReconcile: recovery != .assisted) { messages in
            if !messages.contains(where: { $0.role == "tool" }) {
                return NativeTaskGenerationCompletion(content: "", toolCalls: [
                    .init(id: "north", name: "water_bed", arguments: #"{"bed":"north"}"#),
                    .init(id: "south", name: "water_bed", arguments: #"{"bed":"south"}"#)], finishReason: "tool_calls")
            }
            if messages.contains(where: { $0.role == "tool" && $0.content.contains("The person checked and confirmed") }) {
                return .text("The north bed was watered. You confirmed the south bed was watered.")
            }
            return .text("Watered the north and south beds.")
        }
        let input = "Water the north and south beds"
        let reference = try NativeAssignmentSelftest.reference(harness, words: input, assignment: input)
        let id = try NativeAssignmentSelftest.start(harness, reference)
        harness.environment.portableWorker = worker
        func settle() async throws -> NativeTaskRecord {
            if worker == nil { return try await NativeTheseusSelftest.settle(harness) }
            return try await harness.runUntilSettled()
        }
        if worker == nil {
            _ = try await NativeTheseusSelftest.step(harness)
            _ = try await NativeTheseusSelftest.step(harness, commit: false)
        } else {
            let queued = try await harness.step()
            let pending = try NativeTheseusWorker.restored(queued.checkpoint).outstandingCalls
            try require(pending.map(\.id) == ["north", "south"] && harness.service.writes.isEmpty, "Save the whole ordered batch before dispatch")
            _ = try await harness.stepWithoutCommit()
        }
        let records = try harness.effects(id)
        guard records.count == 2, records.allSatisfy({ $0.state == .completed }),
              let south = records.first(where: { $0.proposal.argumentsJSON.contains("south") }) else {
            throw NativeTaskFixture.Failure.assertion("Both actions completed before the interruption")
        }
        if recovery != .saved {
            try await harness.repository.database.write { db in
                try db.execute(sql: "UPDATE native_effect_ledger SET state = 'admitted', receipt_json = NULL WHERE digest = ?", arguments: [south.digest])
            }
        }
        _ = try harness.store.recover()
        _ = try harness.ledger.recoverAtBringUp()
        if worker != nil, recovery == .verified {
            _ = try await harness.stepWithoutCommit()
            try require(harness.service.checkedBeds == ["south"], "The service found the missing receipt before the second interruption")
            _ = try harness.store.recover()
            _ = try harness.ledger.recoverAtBringUp()
        }
        var final = try await settle()
        var decisions: [String] = []
        if recovery == .assisted {
            try RuntimeBehaviorFixture.project(harness.repository, reference, final)
            let open = try NativeTheseusWorker.restored(final.checkpoint)
            guard let card = try RuntimeBehaviorFixture.card(harness.repository, reference), open.pending?.digest == south.digest else {
                throw NativeTaskFixture.Failure.assertion("Only the unverified action needs a question")
            }
            let north = try harness.effects(id).first { $0.state == .completed }
            let delivered = try RuntimeBehaviorFixture.results(harness.repository, reference)
            try Behavior.unresolved(firstResult: north?.receipt?.objectValue?["watered"]?.stringValue, pending: open.pending?.callID, answer: delivered.first?.text)
            let question = card.milestoneLine.plain(name: "Ada")
            if worker != nil {
                try Behavior.confirmation(question: question, details: card.details)
                try require(!card.offeredChoices.contains("retry"), "Retry alone cannot confirm a change")
            }
            try harness.reply(final, "retry")
            final = try await settle()
            let retried = try NativeTheseusWorker.restored(final.checkpoint)
            try require(final.state == .needsDecision && retried.pending?.digest == south.digest && harness.service.appliedCount == 2,
                        "Retry supplies no evidence and never repeats a write")
            try harness.reply(final, "it_happened")
            if worker != nil {
                _ = try await harness.stepWithoutCommit()
                _ = try harness.store.recover()
                _ = try harness.ledger.recoverAtBringUp()
            }
            final = try await settle()
            decisions = try harness.store.events(taskID: id).filter { $0.kind == "decision_received" }.compactMap {
                (try NativeTaskStore.object($0.data)["reply"] as? [String: Any])?["action"] as? String
            }
        }
        try RuntimeBehaviorFixture.project(harness.repository, reference, final)
        let delivered = try RuntimeBehaviorFixture.results(harness.repository, reference)
        let actions = RuntimeBehaviorFixture.actions(harness.service)
        try Behavior.pair(actions, recovery: recovery)
        let replies = harness.model.allRequests.last?.filter { $0.role == "tool" } ?? []
        let expected = recovery == .assisted ? "The north bed was watered. You confirmed the south bed was watered." : "Watered the north and south beds."
        try require(delivered.count == 1 && delivered.first?.text == expected && replies.compactMap(\.toolCallID) == ["north", "south"] &&
                    decisions == (recovery == .assisted ? ["retry", "it_happened"] : []), "Deliver one answer with the right evidence")
        return Pair(tools: harness.model.allOffered, requests: harness.model.allRequests,
                    writes: actions.writes, lookups: actions.lookups, receipts: replies.map(\.content), decisions: decisions, answer: expected)
    }

    static func run() async throws {
        let seen = Seen()
        var observed = try NativeTheseusRuntimePaths.worker()
        observed.observe = { seen.add(String(decoding: $0, as: UTF8.self)) }
        let worker = observed
        try await NativeFileReadSelftest.run(worker)
        try await imageToolRounds(worker)
        let fixture = worker.script.deletingLastPathComponent().appendingPathComponent("tests/invalid-host-run.mjs")
        try await NativeDocumentRuleSelftest.savedDocumentChoice()
        try await NativeWritingSelftest.run(worker)
        try await SelfTest.runNativeRequestShape()
        try await CompanionPromiseCarryOnFixture.run()
        try await handoffAnswers()
        try await interruptedHandoff()
        try await repairedCompanion(worker)
        try await savedCompanion(worker)
        try await restartedCompanion(worker)
        try await restartedCompanion(worker, importing: true)
        try await foreground(worker)
        try await protocolChecks(worker, fixture: fixture)
        try await currentAccess(worker)
        try await stopAtUse(worker)
        try await verifiedReplies(worker)
        try await SelfTest.runNativeChatRulesStore(worker: worker)
        try await SelfTest.existingFolderAccess(worker: worker)
        try await SelfTest.runNativeChatRulesStore(worker: worker, batch: true)
        try await streaming(worker)
        try await admittedRules(worker)
        try await carryOn(worker)
        try await hostReads(worker)
        try await NativeCompanionPromiseFixture.scheduledFiles(.direct, worker: worker)
        try await replayAndRetry(worker)
        try await batchChecks(worker)
        try await exchange(worker)
        try await proof(worker)
        try await authorityChecks(worker)
        try await credentials(worker, seen: seen)
        for request in [Behavior.Chat.sum, .allowed, .denied] {
            let initial = seen.all.count
            let before = try await chat(request, worker: nil)
            try require(seen.all.count == initial, "The default chat runs independently of the observer")
            let after = try await chat(request, worker: worker)
            try require(seen.all.dropFirst(initial).contains { $0.contains(#""kind":"model""#) }, "Each observed chat requests a model through Theseus")
            try require(before == after, "Chat model input, tools, card, action and reply agree for \(request)")
            print("  chat \(request) OK (default and observed, \(after.requests.count) requests, \(after.approvals.count) choices, \(after.writes.count) writes, \(after.receipts))")
        }
        let before = try await chat(.denied, worker: nil, falseClaim: true)
        let after = try await chat(.denied, worker: worker, falseClaim: true)
        print("  repeated claim after decline (default: \(before.answer), observed: \(after.answer))")
        for recovery in [Behavior.Recovery.saved, .verified, .assisted] {
            let initial = seen.all.count
            let old = try await pair(recovery, worker: nil)
            try require(seen.all.count == initial, "Delegated work uses its own process")
            let new = try await pair(recovery, worker: worker)
            try require(seen.all.dropFirst(initial).contains { $0.contains(#""kind":"model""#) }, "Each delegated comparison consults the child")
            try require(old == new, "Both paths submitted the same requests and delivered the same results for \(recovery)")
            print("  paired recovery \(recovery) OK (delegated and foreground protocols, \(new.writes), \(new.lookups.count) lookups, \(new.decisions.filter { $0 == "it_happened" }.count) confirmations)")
        }
        try require(seen.all.contains { $0.contains(#""kind":"model""#) }, "A separate process requested model access")
        print("  Host comparison OK (installed Theseus)")
    }
}
