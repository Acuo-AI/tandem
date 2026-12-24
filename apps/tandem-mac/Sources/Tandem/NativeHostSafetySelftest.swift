import Foundation
import GRDB

extension NativeHostSelftest {
    static func rejected(_ name: String, _ test: () async throws -> Void) async throws {
        do { try await test() }
        catch is NativeHostRun.Failure { return }
        catch is NativeToolError { return }
        catch is CancellationError { return }
        throw NativeTaskFixture.Failure.assertion("Accepted \(name)")
    }

    static func context(_ input: String, tools: [NativeToolDefinition] = [],
                        validate: @escaping @Sendable () async throws -> Void = {}) -> NativeHostRun.Context {
        .init(source: NativeHostSource(conversation: "chat", task: "garden", turn: nil, attempt: "first", round: 1),
              input: input, instructions: "Use the offered tools", offered: tools.map(NativeToolAdapter.schema), definitions: tools,
              window: 8192, output: 512, validate: validate)
    }

    static func protocolChecks(_ worker: NativeHostWorker, fixture: URL) async throws {
        let invalid = NativeHostWorker(node: worker.node, script: fixture.deletingLastPathComponent().appendingPathComponent("invalid-host-run.mjs"))
        let service = NativeCompanionFakeService()
        let tools = NativeCompanionHarness.tools(service, reconcile: true)
        let call = NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#)
        for fault in ["foreign", "revision", "endpoint", "tools", "exit", "broken", "stale", "answer", "target", "duplicate", "late failure"] {
            let bad = NativeHostRun(invalid)
            let requests = NativeChatRulesCounter()
            try await rejected(fault) {
                _ = try await bad.infer(context(fault, tools: tools), observations: []) { _ in
                    requests.hit()
                    return fault == "target" ? call : .text("12")
                }
            }
            try require(requests.count == (["foreign", "revision", "endpoint", "tools", "exit"].contains(fault) ? 0 : 1),
                        "Reject a changed request before inference, and a changed response before dispatch")
        }
        let ordered = Seen()
        let stream = NativeHostRun(worker)
        let result = try await stream.infer(context("What is 7 + 5?"), observations: [], model: { report in
            try await report("Adding")
            try await report("Checking")
            return .text("12")
        }, progress: { ordered.add($0) })
        ordered.add(result.content)
        try require(ordered.all == ["Adding", "Checking", "12"], "Progress arrives before a single answer")
        try await rejected("a reply after delivery") { _ = try await stream.infer(context("Again"), observations: []) { _ in .text("late") } }
        try await rejected("a clipped reply") {
            _ = try await NativeHostRun(worker).infer(context("Check"), observations: []) { _ in
                .init(content: "Part", toolCalls: [], finishReason: "length")
            }
        }
        for superseded in [false, true] {
            let started = Seen()
            let run = NativeHostRun(worker)
            let inference = Task {
                try await run.infer(context("Check", tools: tools), observations: [], model: { report in
                    try await report("Reading")
                    do { try await Task.sleep(for: .seconds(30)) } catch { started.add("interrupted") }
                    return call
                }, progress: { started.add($0) })
            }
            try await NativeSessionFixture.eventually("The stream started") { started.all == ["Reading"] }
            if superseded { inference.cancel() } else { try await run.control(.cancel) }
            try await rejected("a late request") { _ = try await inference.value }
            try require(started.all == ["Reading", "interrupted"] && service.writes.isEmpty, "Stop interrupts inference and discards late calls")
        }
        print("  child protocol OK (ordered stream, Stop, supersession, foreign requests, changed actions, clipped replies, exit and duplicate frames)")
    }

    static func batchChecks(_ worker: NativeHostWorker) async throws {
        let north = NativeChatToolCall(id: "north", name: "water_bed", arguments: #"{"bed":"north"}"#)
        for other in [
            NativeChatToolCall(id: "south", name: "no_such_tool", arguments: "{}"),
            .init(id: "north", name: "water_bed", arguments: #"{"bed":"south"}"#),
            .init(id: "south", name: "water_bed", arguments: #"{"bed":2}"#)
        ] {
            var rig = try NativeCompanionHarness(rules: [.networkSends: .act]) { _ in
                .init(content: "", toolCalls: [north, other], finishReason: "tool_calls")
            }
            let id = try rig.create()
            rig.environment.host = .init(id: id, run: NativeHostRun(worker))
            try await rejected("an invalid second action") { _ = try await rig.runUntilSettled() }
            try require(rig.service.count("water_bed") == 0 && rig.service.writes.isEmpty, "Validate every call before any attempt")
        }
        var read = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
            if !messages.contains(where: { $0.role == "tool" }) {
                return NativeCompanionScriptedModel.call("garden_status", "{}", id: "read")
            }
            return .init(content: "", toolCalls: [north], finishReason: "tool_calls")
        }
        let id = try read.create("Check the beds", mode: "scheduled", scheduleID: "garden")
        read.environment.host = .init(id: id, run: NativeHostRun(worker))
        try await rejected("a read that claimed permission to write") { _ = try await read.runUntilSettled() }
        try require(read.service.count("garden_status") == 1 && read.service.count("water_bed") == 0 && read.service.writes.isEmpty &&
                    read.model.allOffered.allSatisfy { $0 == ["garden_status"] }, "Only the granted read runs")
        print("  batch checks OK (unknown, duplicate, invalid and read-only requests)")
    }

    static func authorityChecks(_ worker: NativeHostWorker) async throws {
        for mode in ["allow", "decline", "change", "account", "revoke", "rules", "stop", "first"] {
            var rig = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
                if messages.contains(where: { $0.role == "tool" }) {
                    if mode == "decline" { return .text("Done.") }
                    if mode == "revoke" { return .text("I watered the north bed.") }
                    return .text(mode == "allow" ? "I watered the north bed." : "I did not water the north bed.")
                }
                let beds = mode == "first" ? ["north", "south"] : ["north"]
                return .init(content: "", toolCalls: beds.map {
                    NativeChatToolCall(id: $0, name: "water_bed", arguments: #"{"bed":"\#($0)"}"#)
                }, finishReason: "tool_calls")
            }
            if mode == "decline" || mode == "revoke" { rig.model.match { _ in #"{"claims":true}"# } }
            let switched = NativeChatRulesCounter()
            let other = NativeCompanionFakeService()
            if mode == "account" {
                let original = rig.service
                let thread = rig.thread
                rig.environment.context = { _ in
                    let home = switched.count == 0
                    var tools = NativeCompanionHarness.tools(home ? original : other, reconcile: false)
                    for index in tools.indices { tools[index].receiptScope = home ? "home" : "office" }
                    return .init(assistantName: "Ada", threadID: thread.current, tools: tools)
                }
            }
            let id = try rig.create(mode == "first" ? "Water both beds" : "Water the north bed")
            if mode == "allow" {
                let store = rig.store
                let service = rig.service
                let thread = rig.thread
                rig.environment.context = { _ in
                    var tools = NativeCompanionHarness.tools(service, reconcile: false)
                    for index in tools.indices {
                        guard let execute = tools[index].executeWithKey else { continue }
                        tools[index].executeWithKey = { values, key in
                            let result = try await execute(values, key)
                            _ = try store.pause(id)
                            return result
                        }
                    }
                    return .init(assistantName: "Ada", threadID: thread.current, tools: tools)
                }
            }
            let run = NativeHostRun(worker)
            rig.environment.host = .init(id: id, run: run)
            let waiting = try await rig.runUntilSettled()
            guard let digest = try rig.decision(waiting)["digest"] as? String else {
                throw NativeTaskFixture.Failure.assertion("The saved card identifies the action")
            }
            try await run.control(.resume)
            let saved = try rig.store.get(id)
            try require(saved.decision == waiting.decision && saved.state == .needsDecision &&
                        rig.service.count("water_bed") == 0 && rig.service.writes.isEmpty, "Resume keeps the question unanswered")
            try await run.control(.suspend)
            if mode == "stop" {
                try await run.control(.cancel)
                _ = try rig.store.cancel(id)
            } else {
                if mode == "change" {
                    var edited = try NativeDSHWorker.restored(saved.checkpoint)
                    edited.transcript = [.init(role: "assistant", content: "", toolCalls: [
                        .init(id: "north", name: "water_bed", arguments: #"{"bed":"south"}"#)])]
                    let replaced = String(decoding: try edited.encoded(), as: UTF8.self)
                    try await rig.repository.database.write {
                        try $0.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [replaced, id])
                    }
                }
                if mode == "revoke" {
                    rig.grants.set([FolderGrant(id: "garden", path: "/Garden", name: "Garden", bookmark: nil)], for: rig.thread.current)
                }
                if mode == "account" { switched.hit() }
                if mode == "rules" { rig.rules.setGlobal(NativeRules(choices: [.networkSends: .handOff])) }
                try rig.reply(waiting, mode == "decline" ? "decline" : "approve", digest: digest)
                if mode == "change" || mode == "account" {
                    try await rejected("an edited approval") { _ = try await rig.step() }
                } else {
                    if mode == "allow" {
                        guard let claimed = try rig.store.claim(workerTypes: ["companion"]) else {
                            throw NativeTaskFixture.Failure.assertion("The approved assignment is queued")
                        }
                        _ = try rig.store.pause(id)
                        let held = try await NativeCompanionWorker.step(claimed, environment: rig.environment) { _, _, _, _, _, _ in
                            throw NativeTaskFixture.Failure.assertion("Paused work cannot request a model")
                        }
                        let paused = try rig.store.commitStep(id, generation: claimed.generation, step: held)
                        try require(paused.state == .paused && rig.service.writes.isEmpty, "Pause keeps the approval without running the action")
                        _ = try rig.store.unpause(id)
                        let pausedAfter = try await rig.step()
                        try require(pausedAfter.state == .paused && rig.service.writes == ["north"], "The approval survives a hold at dispatch")
                        _ = try rig.store.unpause(id)
                        _ = try await rig.stepWithoutCommit()
                        try require(rig.service.writes == ["north"], "The approved action completed before interruption")
                        _ = try rig.store.recover()
                        _ = try rig.ledger.recoverAtBringUp()
                    }
                    let next = try await rig.step()
                    if mode == "revoke" || mode == "decline" || mode == "allow" {
                        let final = next.state == .queued ? try await rig.runUntilSettled() : next
                        try require(final.state == .completed, "A permitted or refused action reaches a final answer")
                        if mode == "decline" || mode == "revoke" {
                            let result = try rig.result(final)
                            for key in ["report", "summary"] {
                                let saved = result[key] as? String ?? ""
                                try require(saved.contains("Not run") && !saved.contains("Done.") && !saved.contains("I watered"), "Both the saved answer and summary reflect the decline")
                            }
                        }
                    }
                    if mode == "first" {
                        try require(next.state == .needsDecision, "The second change has its own approval")
                        try await run.control(.cancel)
                        _ = try rig.store.cancel(id)
                    }
                }
                do {
                    try rig.reply(waiting, "approve", digest: digest)
                    throw NativeTaskFixture.Failure.assertion("An old approval cannot be spent twice")
                } catch NativeTaskStoreError.conflict {}
            }
            try require(other.count("water_bed") == 0, "An approval never follows a different connection")
            let allowed = mode == "allow" || mode == "first"
            let effects = try rig.effects(id).filter { $0.state == .completed }
            try require(rig.service.count("water_bed") == (allowed ? 1 : 0) && rig.service.writes == (allowed ? ["north"] : []) &&
                        effects.count == rig.service.writes.count, "Only current, approved actions can run and Stop preserves completed work (\(mode))")
        }
        print("  saved decisions OK (suspend, resume, stale cards, changes, grants, rules and Stop before or between actions)")
    }

    static func credentials(_ worker: NativeHostWorker, seen: Seen) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let transport = NativeSessionFixtureTransport()
        let secret = "fixture-only-private-marker"
        let endpoint = "local-profile.invalid"
        let config = NativeChatConfig(baseURL: URL(string: "https://\(endpoint)/v1")!, apiKey: secret, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: config, nativeTransport: transport, repository: repository,
                              nativeEnabledToolIDs: [], nativeToolRegistry: .init(definitions: []), artifactPersistenceEnabled: false)
        store.hostWorker = worker
        defer { store.conversationTurnLoop?.cancel() }
        store.newConversation()
        let count = seen.all.count
        guard let id = store.selectedID, store.sendText("Check the sum", conversationID: id, fromComposer: true) else {
            throw NativeTaskFixture.Failure.assertion("The disposable chat accepted the request")
        }
        try await NativeSessionFixture.eventually("The isolated reply was saved") {
            guard let last = try? repository.messages(conversationID: id).last else { return false }
            return last.role == .assistant && last.state == .complete
        }
        let saved = try repository.messages(conversationID: id).map(\.text)
        let inspected = seen.all + saved + transport.histories.flatMap { $0.map(\.content) }
        try require(seen.all.count > count && !inspected.contains { $0.contains(secret) || $0.contains(endpoint) || $0.contains("host-only-credential") },
                    "The configured endpoint and credential stay out of the child, history and reply")
        print("  isolated credentials OK")
    }

    static func exchange(_ worker: NativeHostWorker) async throws {
        var rig = try NativeCompanionHarness(rules: [.networkSends: .ask]) { _ in .text("unused") }
        try NativeDSHSelftest.queue(rig, contextTokens: 32768, outputTokens: 4096)
        guard let task = try rig.store.claim(workerTypes: ["companion"]), let binding = NativeTaskGenerationExchange.binding(of: task) else {
            throw NativeTaskFixture.Failure.assertion("A delegated request is queued")
        }
        let arbiter = NativeInferenceArbiter(cooldown: 0)
        let exchange = NativeTaskGenerationExchange(store: rig.store, admission: { .local(arbiter) })
        _ = try await exchange.ready(taskID: task.id, binding: binding)
        rig.environment.host = NativeHostTask(id: task.id, run: NativeHostRun(worker))
        let delegate = NativeCompanionWorker.make(exchange: exchange, environment: rig.environment)
        let reply = Task { try await delegate.step(task) }
        defer { reply.cancel() }
        var request: NativeTaskGenerationJob?
        let end = ContinuousClock.now.advanced(by: .seconds(30))
        while request == nil, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(10))
            request = try await exchange.ready(taskID: task.id, binding: binding)
        }
        guard let request, request.tools?.contains(where: { $0.name == "garden_status" }) == true,
              request.messages.contains(where: { $0.role == "user" && $0.content.contains("Check the garden") }) else {
            throw NativeTaskFixture.Failure.assertion("The selected model receives the host request and tools")
        }
        func result(_ generation: Int, _ digest: String) -> NativeTaskGenerationResponse {
            .init(jobID: request.id, bindingID: request.bindingID, generation: generation, messagesDigest: digest, response: "",
                  failure: nil, toolCalls: [.init(id: "lookup", name: "garden_status", arguments: "{}")])
        }
        for wrong in [result(task.generation + 1, request.messagesDigest), result(task.generation, "foreign")] {
            do {
                try await exchange.result(taskID: task.id, body: wrong)
                throw NativeTaskFixture.Failure.assertion("The host accepted an unrelated model response")
            } catch let failure as NativeTaskLocalStatus where failure.code == 409 {}
        }
        try await exchange.result(taskID: task.id, body: result(task.generation, request.messagesDigest))
        let step = try await reply.value
        let checkpoint = try NativeDSHWorker.restored(step.checkpoint)
        try require(checkpoint.outstandingCalls.map(\.id) == ["lookup"] && rig.service.count("garden_status") == 0,
                    "Only the matching model response advances the delegated request")
        print("  delegated model exchange OK (admission, scope, generation and message digest)")
    }

    static func proof(_ worker: NativeHostWorker) async throws {
        var rig = try NativeCompanionHarness(rules: [.networkSends: .act]) { _ in
            .init(content: "", toolCalls: ["north", "south"].map {
                .init(id: $0, name: "water_bed", arguments: #"{"bed":"\#($0)"}"#)
            }, finishReason: "tool_calls")
        }
        let id = try rig.create("Water both beds")
        let run = NativeHostRun(worker)
        rig.environment.host = .init(id: id, run: run)
        let queued = try await rig.step()
        var forged = try NativeDSHWorker.restored(queued.checkpoint)
        let assistant = forged.transcript[0]
        forged.transcript[0] = .init(role: "assistant", content: assistant.content, toolCalls: assistant.toolCalls, toolCallID: "north")
        let malformed = String(decoding: try forged.encoded(), as: UTF8.self)
        try await rig.repository.database.write {
            try $0.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [malformed, id])
        }
        try await rejected("an answer identifier on a proposal") { _ = try await rig.step() }
        try require(rig.service.count("water_bed") == 0, "Only an actual answer can advance the saved batch")
        _ = try rig.store.recover()
        forged.transcript[0] = assistant
        forged.transcript.append(.init(role: "tool", content: #"{"error":"failed"}"#, toolCallID: "north"))
        let injected = String(decoding: try forged.encoded(), as: UTF8.self)
        try await rig.repository.database.write {
            try $0.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [injected, id])
        }
        try await rejected("a fabricated failure before dispatch") { _ = try await rig.step() }
        try require(rig.service.count("water_bed") == 0 && rig.service.writes.isEmpty, "An invented prefix cannot release the second action")
        _ = try rig.store.recover()
        let original = String(decoding: queued.checkpoint, as: UTF8.self)
        try await rig.repository.database.write {
            try $0.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [original, id])
        }
        _ = try await rig.step()
        let pending = try await run.pending()
        let observations = try pending.map { action -> NativeHostObservation in
            let record = try action.record(rig.ledger)
            return .init(id: action.call.id, value: record?.receipt ?? .null, failed: false, refused: false, record: record)
        }
        try require(observations.count == 2, "There are two host receipts")
        let other = NativeHostObservation(id: "north", value: observations[0].value, failed: false, refused: false, record: observations[1].record)
        let absent = NativeHostObservation(id: "north", value: observations[0].value, failed: false, refused: false, record: nil)
        let foreign = NativeHostAction(source: .init(conversation: rig.thread.current, task: "unrelated", turn: nil, attempt: "initial", round: 1),
                                       call: pending[0].call, schema: pending[0].schema, toolID: pending[0].toolID, changes: true, target: pending[0].target)
        try await rejected("a receipt from another run") { _ = try foreign.verify(observations[0]) }
        for invalid in [other, absent] {
            try await rejected("an unrelated or missing receipt") { _ = try pending[0].verify(invalid) }
        }
        let requests = NativeChatRulesCounter()
        try await rejected("a reordered pair") {
            let next = NativeHostRun.Context(source: .init(conversation: rig.thread.current, task: id, turn: nil, attempt: "initial", round: 2),
                                             input: "Water both beds", instructions: "", offered: [], definitions: [], window: nil, output: nil, validate: {})
            _ = try await run.infer(next, observations: observations.reversed()) { _ in
                requests.hit()
                return .text("Unexpected")
            }
        }
        try require(requests.count == 0 && rig.service.writes == ["north", "south"], "No inference or repeat on mismatched receipts")
    }

}
