import Foundation
import GRDB

extension NativeHostSelftest {
    static func currentAccess(_ worker: NativeHostWorker) async throws {
        for duringInference in [true, false] {
            let removed = NativeChatRulesCounter()
            var rig = try NativeCompanionHarness(rules: [:]) { _ in
                if duringInference { removed.hit() }
                return NativeCompanionScriptedModel.call("garden_status", "{}")
            }
            let id = try rig.create("Check the garden")
            let original = rig.environment.context
            rig.environment.context = { mode in
                guard let context = await original(mode) else { return nil }
                if removed.count == 0 { return context }
                return .init(assistantName: context.assistantName, threadID: context.threadID, tools: [])
            }
            rig.environment.host = .init(id: id, run: NativeHostRun(worker))
            if duringInference {
                try await rejected("a call withdrawn during inference") { _ = try await rig.step() }
            } else {
                rig.service.readFailures = 1
                rig.environment.pause = { _ in removed.hit() }
                _ = try await rig.step()
                _ = try await rig.step()
            }
            try require(removed.count == 1 && rig.service.count("garden_status") == (duringInference ? 0 : 1),
                        "The current tool list controls both a new request and a read retry")
        }
    }

    static func stopAtUse(_ worker: NativeHostWorker) async throws {
        for mode in ["allow", "optional", "stop", "decline", "full", "companionTimeout", "nonzero", "retry", "timeout", "failedFirst", "completedFirst", "invalid", "unknown", "corrected", "different", "twoInvalid"] {
            let stop = mode == "stop"
            let decline = mode == "decline" || mode == "full"
            let repository = try LocalChatRepository(inMemory: true)
            let ledger = NativeEffectLedgerStore(database: repository.database)
            let (store, turn) = try SelfTest.chatLedgerTurn(repository)
            defer { store.conversationTurnLoop?.cancel() }
            let log = NativeChatLedgerLog()
            var tool = SelfTest.chatLedgerFixture(id: "garden", name: "water", action: .networkSends, confirmation: decline ? .required : .none, log: log) {
                let attempt = log.count("ran:water")
                if mode == "timeout" || mode == "companionTimeout" || (mode == "completedFirst" && attempt == 2) {
                    return .object(["command": .string("water"), "timed_out": .bool(true)])
                }
                if mode == "failedFirst", attempt == 2 { throw NativeToolError.failed("Connection closed") }
                if mode == "nonzero" || ((mode == "retry" || mode == "failedFirst") && attempt == 1) {
                    return .object(["command": .string("water"), "timed_out": .bool(false), "exit_code": .number(1)])
                }
                return .object(["ok": .bool(true), "log": .string(String(repeating: "a", count: 2048))])
            }
            tool.resultByteBudget = 512
            let hook = SelfTest.chatLedgerHook(ledger, turn: turn, rules: SelfTest.chatLedgerRules([.networkSends: decline ? .ask : .act]),
                                               grants: NativeFolderGrantSource(), log: log) { _ in NativeCardAnswer(kind: decline ? .decline : .allowOnce, byPerson: true) }
            let run = NativeHostRun(worker)
            let input = "Look after the garden"
            let host = NativeHostChat(run: run, conversation: turn.conversationID, turn: turn.id.uuidString,
                                      attempt: turn.attempt?.uuidString ?? "", input: input, ledger: ledger)
            let pair = mode == "failedFirst" || mode == "completedFirst"
            let count = mode == "full" ? NativeToolLoop.maximumCalls : pair || mode == "twoInvalid" ? 2 : 1
            let calls = (0..<count).map { index in
                let arguments: String
                switch mode {
                case "invalid", "corrected", "twoInvalid": arguments = "[]"
                case "optional": arguments = #"{"path":null}"#
                case "different": arguments = #"{"path":["south"]}"#
                default: arguments = pair && index == 1 ? #"{"path":"south"}"# : "{}"
                }
                return NativeChatToolCall(id: "water-\(index)", name: mode == "unknown" ? "watter" : tool.name, arguments: arguments)
            }
            var rounds = [[NativeChatStreamSnapshot(content: decline ? "Done." : "", toolCalls: calls, finishReason: "tool_calls")]]
            if ["retry", "corrected", "different", "twoInvalid"].contains(mode) {
                let fixed = NativeChatToolCall(id: "corrected", name: tool.name, arguments: #"{"path":"north"}"#)
                rounds.append([.init(content: "Watered on the first try.", toolCalls: [fixed], finishReason: "tool_calls")])
            }
            let final: String
            switch mode {
            case "retry": final = "The first command failed. The retry succeeded."
            case "full", "nonzero", "invalid", "unknown", "different", "twoInvalid": final = "Done."
            case "corrected": final = "7 + 5 is 12. Watered the garden."
            default: final = "Watered the garden."
            }
            rounds.append([.init(content: final, toolCalls: [], finishReason: "stop")])
            let transport = ScriptedNativeToolTransport(rounds: rounds)
            let start = SelfTest.chatLedgerFixture(id: NativeTaskTools.toolID, name: NativeTaskTools.toolName, action: nil, effect: .read, log: log)
            let enabled = mode == "companionTimeout" ? [tool, start] : [tool]
            let loop = NativeToolLoop(transport: transport, registry: .init(definitions: enabled), willExecute: { _ in
                log.add("ready")
                if stop { try? await run.control(.cancel) }
                return true
            }, request: .typed(NativeTypedWords(typed: input), messageID: UUID(), conversationID: turn.conversationID), effects: hook).comparing(host).inCompanionThread(mode == "companionTimeout")
            var answer = ""
            do {
                for try await snapshot in loop.stream(messages: [.init(role: "user", content: input)], model: "local-model", enabledToolIDs: Set(enabled.map(\.id))) {
                    answer = snapshot.content
                }
            } catch is CancellationError where stop {}
            if mode == "invalid" || mode == "unknown" {
                try require(log.count("ran:water") == 0 && answer.contains("Not run") && !answer.contains("Done."),
                            "Invalid arguments cannot turn into a successful change")
            } else if mode == "different" || mode == "twoInvalid" {
                try require(log.count("ran:water") == 1 && answer.contains("succeeded") && answer.components(separatedBy: "Not run").count == 2 &&
                            !answer.contains("Done."), "A receipt cannot resolve another target or cover two failed requests: \(answer)")
            } else if mode == "corrected" {
                try require(log.count("ran:water") == 1 && answer == final,
                            "The correction counts only after its own receipt: \(answer)")
            } else if decline {
                try require(transport.histories.count == 2 && log.count("ran:water") == 0 && answer.contains("Not run") && !answer.contains("Done.") && !answer.contains("Watered"),
                            "Neither a call preamble nor a repeated claim can contradict a decline")
            } else if pair || mode == "timeout" || mode == "companionTimeout" {
                try require(log.count("ran:water") == count && answer.contains("Not confirmed") && !answer.contains("Watered") &&
                            answer.contains("succeeded") == (mode == "completedFirst") && answer.contains("failed") == (mode == "failedFirst"),
                            "A missing receipt preserves only verified earlier outcomes (\(mode))")
            } else if mode == "retry" {
                try require(log.count("ran:water") == 2 && answer.contains("failed") && answer.contains("succeeded") && !answer.contains("Not run") && !answer.contains("Watered on the first try."),
                            "A failed command cannot hide the successful retry")
            } else if mode == "nonzero" {
                try require(log.count("ran:water") == 1 && answer.contains("failed") && !answer.contains("Done.") && !answer.contains("Not run"),
                            "An unsuccessful command ran once and cannot be described as successful or skipped")
            } else {
                if !stop {
                    let receipts = try ledger.records(turnID: turn.id.uuidString)
                    let shown = transport.histories.last?.first(where: { $0.role == "tool" })?.content
                    try require(receipts.count == 1 && receipts.first?.receipt?.objectValue?["log"]?.stringValue?.count == 2048 &&
                                shown?.contains("truncated") == true && answer == "Watered the garden.", "The prompt budget preserves the full receipt")
                }
                try require(log.count("ready") == 1 && log.count("ran:water") == (stop ? 0 : 1), "Stop during the final wait prevents dispatch")
            }
        }
    }

    static func admittedRules(_ worker: NativeHostWorker) async throws {
        var command = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#)
            }
            return .text("Done.")
        }
        command.service.exitNonzero = true
        let task = try command.create("Water the north bed")
        command.environment.host = .init(id: task, run: NativeHostRun(worker))
        let result = try await command.runUntilSettled()
        let effects = try command.effects(task)
        let report = try command.result(result)
        try require(result.state == .completed && command.service.count("water_bed") == 1 && effects.count == 1 &&
                    effects.first?.receipt?.objectValue?["exit_code"] == .number(1) && ["report", "summary"].allSatisfy {
                        guard let text = report[$0] as? String else { return false }
                        return text.contains("failed") && !text.contains("Done.") && !text.contains("Not run")
                    }, "A failed command retains its receipt and cannot be reported as a success or a skipped action")
        var mixed = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
            let results = NativeCompanionScriptedModel.toolResults(messages)
            if results.isEmpty { return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#) }
            if results.count == 1 { return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"south"}"#, id: "south") }
            return .text("Done.")
        }
        let id = try mixed.create("Water both beds")
        mixed.environment.host = .init(id: id, run: NativeHostRun(worker))
        _ = try await mixed.step()
        _ = try await mixed.step()
        mixed.service.exitNonzero = true
        let final = try await mixed.runUntilSettled()
        let response = try mixed.result(final)
        try require(mixed.service.writes == ["north", "partial"] && ["report", "summary"].allSatisfy {
            guard let text = response[$0] as? String else { return false }
            return text.contains("failed") && text.contains("succeeded") && !text.contains("Done.")
        }, "A failed second action keeps the confirmed first action in both answers")
        for mode in ["once", "here", "lookup", "withdraw"] {
            var rig = try NativeCompanionHarness(rules: [.networkSends: .ask], withReconcile: mode == "lookup") { messages in
                let results = NativeCompanionScriptedModel.toolResults(messages)
                if results.isEmpty { return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#) }
                if results.count == 1 { return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"south"}"#, id: "second") }
                return .text("Both beds were watered.")
            }
            let rules = rig.rules
            let records = rig.records
            if mode == "here" || mode == "lookup" {
                rig.environment.saveRules = { drafts in
                    guard let saved = try? drafts.map({ try records.add($0) }) else { return false }
                    rules.setRecords(saved)
                    return true
                }
            } else {
                try rig.saveRecords([.init(action: .networkSends, toolID: "garden", effect: .allow,
                                           statement: "Water a bed once", origin: .confirmCard, remainingUses: 1)])
                if mode == "withdraw" {
                    let publish = rig.environment.recordsChanged
                    rig.environment.recordsChanged = {
                        publish()
                        rules.setGlobal(.init(choices: [.networkSends: .handOff]))
                    }
                }
            }
            let id = try rig.create("Water both beds")
            rig.environment.host = .init(id: id, run: NativeHostRun(worker))
            if mode == "withdraw" {
                _ = try await rig.step()
                _ = try await rig.step()
                try require(rig.service.count("water_bed") == 0, "An unrelated change after spending an allow still prevents dispatch")
                continue
            }
            var waiting = try await rig.runUntilSettled()
            if mode == "lookup" {
                try rig.reply(waiting, "approve", digest: try rig.decision(waiting)["digest"] as? String)
                waiting = try await rig.runUntilSettled()
            }
            let digest = try rig.decision(waiting)["digest"] as? String
            if mode == "once" {
                let saved = try records.all()
                try require(rig.service.writes == ["north"] && saved.first?.remainingUses == 0,
                            "Spending a single use executes the first action and asks about the second")
            }
            try rig.reply(waiting, mode == "once" ? "approve" : "allow_here", digest: digest)
            if mode == "lookup", let digest {
                _ = try await rig.stepWithoutCommit()
                try await rig.repository.database.write { db in
                    try db.execute(sql: "UPDATE native_effect_ledger SET state = 'admitted', receipt_json = NULL WHERE digest = ?", arguments: [digest])
                }
                _ = try rig.store.recover()
                _ = try rig.ledger.recoverAtBringUp()
            }
            let done = try await rig.runUntilSettled()
            try require(rig.service.checkedBeds == (mode == "lookup" ? ["south"] : []), "A saved allow still permits one receipt lookup")
            let effects = try rig.effects(id)
            try require(done.state == .completed && rig.service.writes == ["north", "south"] && effects.count == 2 &&
                        effects.allSatisfy { $0.state == .completed } && effects.filter { $0.decisionID != nil }.count == (mode == "lookup" ? 2 : 1),
                        "The host recognizes only its own rule updates at admission")
        }
    }

    static func carryOn(_ worker: NativeHostWorker) async throws {
        typealias Fixture = NativeCompanionPromiseFixture
        var rig = try Fixture.harness { messages in
            if Fixture.hasTool(messages) { return .text(Fixture.answered) }
            if Fixture.carried(messages) { return NativeCompanionScriptedModel.call("garden_status", "{}") }
            return .text(Fixture.promise)
        }
        let id = try rig.create(Fixture.assignment)
        rig.environment.host = .init(id: id, run: NativeHostRun(worker))
        let done = try await rig.runUntilSettled()
        let text = try Fixture.report(done)
        let deliveries = try Fixture.delivered(rig, done)
        try require(done.state == .completed && text.contains(Fixture.answered) && !text.contains(Fixture.promise) &&
                    rig.model.callCount == 3 && rig.service.count("garden_status") == 1 && deliveries == 1,
                    "The host can decline a premature answer, continue the assignment and deliver once")
        let transport = ScriptedNativeToolTransport(rounds: [[.init(content: Fixture.promise, toolCalls: [], finishReason: "stop")],
                                                               [.init(content: "12", toolCalls: [], finishReason: "stop")]])
        let replies = NativeChatRulesCounter()
        let check = NativeCompanionPromiseCheck(assignment: "What is 7 + 5?", judge: { _ in
            replies.hit()
            return replies.count == 1 ? #"{"kind":"promise"}"# : #"{"kind":"outcome"}"#
        })
        let host = NativeHostChat(run: NativeHostRun(worker), conversation: "math", turn: "add", attempt: "first", input: check.assignment, ledger: rig.ledger)
        let loop = NativeToolLoop(transport: transport, registry: .init(definitions: []), promise: check).comparing(host)
        var answer = ""
        for try await snapshot in loop.stream(messages: [.init(role: "user", content: check.assignment)], model: "local-model", enabledToolIDs: []) {
            answer = snapshot.content
        }
        try require(transport.histories.count == 2 && answer == "12", "Chat can ask for a correction before delivering an answer")
        print("  saved permissions and corrected replies OK (single use, scope, withdrawal, chat and delegated follow-up)")
    }

    static func replayAndRetry(_ worker: NativeHostWorker) async throws {
        var rig = try NativeCompanionHarness(rules: [:], script: NativeCompanionScriptedModel.looked("Read the garden."))
        let id = try rig.create("Read the garden")
        rig.environment.host = .init(id: id, run: NativeHostRun(worker))
        guard let claimed = try rig.store.claim(workerTypes: ["companion"]) else { throw NativeHostRun.Failure.invalid }
        let failed = try await NativeCompanionWorker.step(claimed, environment: rig.environment) { _, _, _, _, _, _ in
            throw NativeTaskGenerationFailure(code: "provider_unavailable")
        }
        let retry = try rig.store.commitStep(id, generation: claimed.generation, step: failed)
        if retry.state == .needsDecision { try rig.reply(retry, "retry") }
        _ = try await rig.step()
        let read = try await rig.step()
        var edited = try NativeTheseusWorker.restored(read.checkpoint)
        guard let assistant = edited.transcript.first(where: { $0.role == "assistant" }), rig.service.count("garden_status") == 1 else {
            throw NativeTaskFixture.Failure.assertion("A transient failure resumes at the first read")
        }
        edited.transcript.append(assistant)
        let duplicate = String(decoding: try edited.encoded(), as: UTF8.self)
        try await rig.repository.database.write {
            try $0.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [duplicate, id])
        }
        try await rejected("a replayed proposal after its saved answer") { _ = try await rig.step() }
        try require(rig.service.count("garden_status") == 1, "An edited checkpoint does not repeat a read")
        _ = try rig.store.recover()
        let original = String(decoding: read.checkpoint, as: UTF8.self)
        try await rig.repository.database.write {
            try $0.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [original, id])
        }
        guard let followup = try rig.store.claim(workerTypes: ["companion"]) else { throw NativeHostRun.Failure.invalid }
        let offline = try await NativeCompanionWorker.step(followup, environment: rig.environment) { _, _, _, _, _, _ in
            throw NativeTaskGenerationFailure(code: "provider_unavailable")
        }
        let again = try rig.store.commitStep(id, generation: followup.generation, step: offline)
        if again.state == .needsDecision { try rig.reply(again, "retry") }
        let final = try await rig.runUntilSettled()
        try require(final.state == .completed && rig.service.count("garden_status") == 1, "A model retry reuses a verified read")

        typealias Promise = CompanionPromiseCarryOnFixture
        let second = "I'll get that research going for you now."
        let harness = try Promise.scripted { _, messages, _ in
            if Promise.judged(messages) { return Promise.verdict(messages, promises: [Promise.promise, second]) }
            return CompanionAskedWorkTransport.say(Promise.carried(messages) ? second : Promise.promise)
        }
        harness.store.hostWorker = worker
        defer { harness.store.conversationTurnLoop?.cancel() }
        let answer = try await CompanionAskedWorkFixture.send(harness, Promise.research, typed: true)
        let started = try Promise.references(harness)
        try require(started.count == 1 && started.first?.request.dot?.assignment == Promise.research &&
                    answer.toolActivities.contains { $0.toolID == NativeTaskTools.toolID && $0.state == .succeeded },
                    "The app starts the requested work once after two promises")
        print("  host follow-up OK (model retry, duplicate proposal and authorized start)")
    }

    static func hostReads(_ worker: NativeHostWorker) async throws {
        typealias Fixture = NativeCompanionPromiseFixture
        var scheduled = try Fixture.harness { messages in
            guard Fixture.hasTool(messages) else { return NativeCompanionScriptedModel.call("garden_status", "{}") }
            return .text(messages.first?.content.contains(NativeCompanionPromise.reportNote) == true ? Fixture.answered : Fixture.promise)
        }
        let checks = NativeChatRulesCounter()
        scheduled.model.judge {
            checks.hit()
            return .text(checks.count == 1 ? "unreadable" : #"{"finished":true}"#)
        }
        let scheduledID = try scheduled.create(Fixture.assignment, mode: "scheduled", scheduleID: Fixture.schedule)
        scheduled.environment.host = .init(id: scheduledID, run: NativeHostRun(worker))
        let answer = try await scheduled.runUntilSettled()
        let text = try Fixture.report(answer)
        try require(answer.state == .completed && text == Fixture.answered && scheduled.service.count("garden_status") == 1 && checks.count == 2,
                    "A second report uses the checked result without repeating the read")

        var large = try Fixture.harness { messages in
            Fixture.hasTool(messages) ? .text("Read the garden log.") : NativeCompanionScriptedModel.call("garden_status", "{}")
        }
        large.service.bigRead = true
        let largeID = try large.create("Read the garden log")
        large.environment.host = .init(id: largeID, run: NativeHostRun(worker))
        let log = try await large.runUntilSettled()
        try require(log.state == .completed && large.service.count("garden_status") == 1 &&
                    large.model.allRequests.last?.contains { $0.role == "tool" && $0.content.hasSuffix(" [result truncated]") } == true,
                    "A bounded tool result stays usable and keeps its truncation marker")

        var optional = try Fixture.harness { messages in
            Fixture.hasTool(messages) ? .text("Watered the north bed.") : NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#)
        }
        optional.rules.setGlobal(.init(choices: [.networkSends: .act]))
        let original = optional.environment.context
        let service = optional.service
        optional.environment.context = { mode in
            guard let context = await original(mode) else { return nil }
            var tools = context.tools
            if let index = tools.firstIndex(where: { $0.name == "water_bed" }) {
                tools[index].executeWithKey = { _, key in
                    service.apply(key, bed: "north")
                    return .object(["watered": .string("north"), "error": .null])
                }
            }
            return .init(assistantName: context.assistantName, threadID: context.threadID, tools: tools)
        }
        let changeID = try optional.create()
        optional.environment.host = .init(id: changeID, run: NativeHostRun(worker))
        let changed = try await optional.runUntilSettled()
        try require(changed.state == .completed && service.writes == ["north"], "A null error is not a failed action")

        let attempts = NativeChatLedgerLog()
        let read = SelfTest.chatLedgerFixture(id: "garden", name: "read_garden", action: nil, effect: .read, log: attempts) {
            if attempts.count("ran:read_garden") == 1 { throw NativeToolError.failed("No such bed") }
            return .object(["flowers": .number(3)])
        }
        let model = ScriptedNativeToolTransport(rounds: [
            [.init(content: "", toolCalls: [.init(id: "first", name: read.name, arguments: #"{"path":"missing"}"#)], finishReason: "tool_calls")],
            [.init(content: "", toolCalls: [.init(id: "second", name: read.name, arguments: #"{"path":"north"}"#)], finishReason: "tool_calls")],
            [.init(content: "Three flowers.", toolCalls: [], finishReason: "stop")],
        ])
        let adapter = NativeHostChat(run: NativeHostRun(worker), conversation: "garden", turn: "bed", attempt: "first",
                                     input: "Count the flowers.", ledger: large.ledger)
        let loop = NativeToolLoop(transport: model, registry: .init(definitions: [read])).comparing(adapter)
        var result = ""
        for try await update in loop.stream(messages: [.init(role: "user", content: adapter.input)], model: "local-model", enabledToolIDs: [read.id]) {
            result = update.content
        }
        try require(attempts.count("ran:read_garden") == 2 && result == "Three flowers.", "A corrected read preserves its answer")

        typealias Service = NativeServiceEvidenceSelftest
        let (manager, connection) = try await Service.service(Service.group)
        let host = NativeHostChat(run: NativeHostRun(worker), conversation: "lights", turn: "gallery", attempt: "first",
                                  input: Service.memberQuestion, ledger: large.ledger)
        let (last, transport) = try await Service.runLoop(manager, question: Service.memberQuestion, rounds: [
            Service.Calls.step([("find", Service.search, "{}")]), Service.Calls.say("The corner lamp and desk are on.")
        ], host: host) { messages in messages.first?.content.contains("every member") == true ? "yes" : "no" }
        try require(connection.count(Service.bulk) == 1 && last.activities.count == 2 && last.activities.allSatisfy {
            $0.state == .succeeded && $0.reads == true
        } && transport.histories.last?.last?.content.contains("Corner lamp") == true, "An authorized group read reaches the model exactly once")
        print("  host results OK (group reads, bounded logs, null errors and scheduled evidence)")
    }

    static func streaming(_ worker: NativeHostWorker) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let ledger = NativeEffectLedgerStore(database: repository.database)
        let prompt = [NativeChatMessage(role: "user", content: "What is 7 + 5?")]
        let window = NativeModelWindow.reported(8192)
        let usage = NativeChatUsage(promptTokens: 90, completionTokens: 2)
        let end = NativeChatStreamSnapshot(content: "12", toolCalls: [], finishReason: "stop")
        var trailer = end
        trailer.usage = usage
        let frames: [NativeChatStreamSnapshot] = [.init(content: "1", toolCalls: [], finishReason: nil), end, trailer]
        func adapter(_ observed: NativeHostWorker? = nil) -> NativeHostChat {
            .init(run: NativeHostRun(observed ?? worker), conversation: "math", turn: "add", attempt: "first", input: prompt[0].content, ledger: ledger)
        }
        func replay(_ snapshots: [NativeChatStreamSnapshot], observing: NativeHostWorker? = nil) async throws -> [NativeChatStreamSnapshot] {
            let budget = NativeChatBudget.measure(prompt, window: window, outputTokens: 256)
            let stream = adapter(observing).stream(round: 1, messages: prompt, budget: budget, window: window, offered: [],
                                          activities: [], record: .init(), promise: nil, validate: {}) {
                AsyncThrowingStream { continuation in
                    for snapshot in snapshots { continuation.yield(snapshot) }
                    continuation.finish()
                }
            }
            var result: [NativeChatStreamSnapshot] = []
            for try await snapshot in stream { result.append(snapshot) }
            return result
        }
        let bytes = Data("data: café\r\n\r\ndata: two\n\ndata: three\r\n\r\ndata: tail".utf8)
        for split in 0...bytes.count {
            var decoder = ChatSSEDecoder()
            let events = try decoder.feed(bytes.prefix(split)) + decoder.feed(bytes.dropFirst(split), finishing: true)
            try require(events == ["café", "two", "three", "tail"], "Event boundaries survive a split at byte \(split)")
        }
        let seen = Seen()
        var observed = worker
        observed.observe = { data in
            if let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               frame["kind"] as? String == "progress", let text = frame["text"] as? String { seen.add(text) }
        }
        let prefix = String(repeating: "k", count: 65536) + "e"
        let suffix = "\u{301}nd"
        let chunks = [prefix, prefix + suffix, "revised", "revised text"].map {
            NativeChatStreamSnapshot(content: $0, toolCalls: [], finishReason: nil)
        }
        let complete = NativeChatStreamSnapshot(content: "revised text", toolCalls: [], finishReason: "stop")
        let streamed = try await replay(chunks + [complete], observing: observed)
        try require(streamed == chunks + [complete] && seen.all == [prefix, suffix, "revised", " text"].flatMap { [$0, $0] },
                    "Progress verifies only new bytes, sends replacements whole and keeps each visible snapshot")
        let accepted = try await replay(frames)
        try require(accepted == [frames[0], trailer], "Usage follows the final content without a duplicate answer")
        let clipped = NativeChatStreamSnapshot(content: "12", toolCalls: [], finishReason: "stop", usage: .init(promptTokens: 8190, completionTokens: 2))
        let truncated = NativeChatStreamSnapshot(content: "12", toolCalls: [], finishReason: "length")
        for cut in [[clipped], [end, clipped], [truncated], [frames[0], truncated]] {
            let transport = ScriptedNativeToolTransport(rounds: [cut])
            let loop = NativeToolLoop(transport: transport, registry: .init(definitions: []), window: { window }).comparing(adapter())
            var last: NativeToolTurnSnapshot?
            for try await snapshot in loop.stream(messages: prompt, model: "local-model", enabledToolIDs: []) {
                last = snapshot
            }
            try require(last?.content == "12" && last?.isPartial == true, "A clipped reply keeps its words without claiming completion")
        }
        let call = NativeChatToolCall(id: "cut", name: "read", arguments: "{}")
        for malformed in [[end, end], [end, trailer, trailer], [.init(content: "12", toolCalls: [call], finishReason: "length")],
                          [end, .init(content: "13", toolCalls: [], finishReason: "stop", usage: usage)]] {
            try await rejected("a changed, repeated or clipped answer") { _ = try await replay(malformed) }
        }
        var observations: [[String]] = []
        for worker in [nil, adapter()] {
            let transport = ScriptedNativeToolTransport(rounds: [frames])
            let loop = NativeToolLoop(transport: transport, registry: .init(definitions: []), window: { window }).comparing(worker)
            var progress: [String] = []
            for try await snapshot in loop.stream(messages: prompt, model: "local-model", enabledToolIDs: []) {
                if !snapshot.content.isEmpty && snapshot.content != progress.last { progress.append(snapshot.content) }
            }
            observations.append(progress)
        }
        try require(observations == [["1", "12"], ["1", "12"]], "Native and replacement progress reach the same answer in order")
        print("  host boundary OK (current access, Stop at admission, paired progress, usage and clipping)")
    }
}
