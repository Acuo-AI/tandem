import Foundation

extension NativeHostSelftest {
    static func handoffAnswers() async throws {
        let opening = [NativeTaskGenerationMessage(role: "system", content: "Do not send anything."),
                       NativeTaskGenerationMessage(role: "user", content: "Read all beds.")]
        let pairs = (1...8).flatMap { index -> [NativeTaskGenerationMessage] in
            let call = NativeChatToolCall(id: String(index), name: "garden_status", arguments: "{}")
            return [.init(role: "assistant", content: "", toolCalls: [call]),
                    .init(role: "tool", content: "Reading \(index)", toolCallID: call.id)]
        }
        let saved = try NativeWorkerSnapshot.companion(NativeTaskStore.emptyObject)
        let compacted = NativeHostTask.compact(opening + pairs, checkpoint: saved) { $0.count <= 7 }
        try require(compacted.prefix(2).elementsEqual(opening) && compacted.suffix(4).elementsEqual(pairs.suffix(4)) &&
                    compacted.count == 7, "Compaction keeps the instructions, assignment and complete recent call pairs")
        let request = #"{"worker_type":"general","asked_for_in":"reply","objective":"Read the house thermostat"}"#
        var activity = NativeToolActivity(id: "check", toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName,
                                          title: NativeTaskTools.title, round: 1, request: request,
                                          result: #"{"started":true}"#, state: .succeeded, confirmationRequired: false)
        let pending = NativeCompanionHandoff.pending([activity])
        let prompt = NativeCompanionPromiseCheck(assignment: "What about the one for the rest of the house?", judge: { messages in
            if messages.first?.content == NativeReplyMatch.sentencesPrompt { return #"{"supported":[0],"unsupported":[1]}"# }
            return messages.last?.content.contains("72") == true ? #"{"claims":true}"# : #"{"claims":false}"#
        })
        let initial = "I’ll check the house thermostat."
        let progress = try await NativeCompanionHandoff.checked(initial, pending: pending, promise: prompt)
        let falseReading = try await NativeCompanionHandoff.checked("It reads 72 degrees.", pending: pending, promise: prompt)
        let mixed = try await NativeCompanionHandoff.checked("Seven plus five is twelve. It reads 72 degrees.", pending: pending, promise: prompt)
        try require(progress == initial && falseReading == NativeCompanionHandoff.progress &&
                    mixed.contains("twelve") && !mixed.contains("72"), "Wait for the actual reading")
        activity.result = #"{"started":false}"#
        try require(NativeCompanionHandoff.pending([activity]).isEmpty, "A rejected handoff cannot imply progress")
    }

    @MainActor
    static func interruptedHandoff() async throws {
        let call = CompanionAskedWorkTransport.general("Read the house thermostat")
        let start = NativeChatStreamSnapshot(content: "It reads 72 degrees.", toolCalls: [call], finishReason: "tool_calls")
        let finish = CompanionAskedWorkTransport.say("I’ll check.")
        let prefix = NativeChatStreamSnapshot(content: start.content, toolCalls: [], finishReason: nil)
        let partial = NativeChatToolCall(id: call.id, name: String(call.name.prefix(6)), arguments: "")
        let forming = NativeChatStreamSnapshot(content: start.content, toolCalls: [partial], finishReason: nil)
        let malformed = NativeChatToolCall(id: "malformed", name: call.name, arguments: "{")
        let attempt = NativeChatStreamSnapshot(content: start.content, toolCalls: [malformed], finishReason: "tool_calls")
        let transport = ScriptedNativeToolTransport(rounds: [[attempt], [prefix, forming, start], [finish]])
        let definition = NativeToolDefinition(id: NativeTaskTools.toolID, name: NativeTaskTools.toolName,
            title: NativeTaskTools.title, description: NativeTaskTools.generalDescription,
            parameters: .object(["type": .string("object"), "properties": .object([
                "worker_type": .object(["type": .string("string")]), "objective": .object(["type": .string("string")]),
                NativeTaskTools.placeKey: .object(["type": .string("string")])])]),
            confirmation: .none, effect: .read, isAvailable: { true }, execute: { _ in .object(["started": .bool(true)]) })
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: [definition])).inCompanionThread(true)
        var repaired = false
        var pending = false
        var started = false
        for try await snapshot in loop.stream(messages: [.init(role: "user", content: "How warm is it?")],
                                              model: "local-model", enabledToolIDs: [NativeTaskTools.toolID]) {
            if snapshot.activities.contains(where: { $0.id == malformed.id && $0.state == .failed }) { repaired = true }
            if snapshot.activities.contains(where: { $0.id == call.id && $0.state == .pending }) { pending = true }
            if snapshot.activities.contains(where: { $0.state == .succeeded }) { started = true }
            try require(!snapshot.content.contains("72"), "An unverified reading must never reach a streaming checkpoint")
        }
        try require(repaired && pending && started, "A failed call is repaired, then the handoff is accepted")
        let rejected = ScriptedNativeToolTransport(rounds: [[attempt], [CompanionAskedWorkTransport.say("")]])
        let failed = NativeToolLoop(transport: rejected, registry: NativeToolRegistry(definitions: [definition])).inCompanionThread(true)
        var last = ""
        for try await update in failed.stream(messages: [.init(role: "user", content: "How warm is it?")],
                                              model: "local-model", enabledToolIDs: [NativeTaskTools.toolID]) {
            try require(!update.content.contains("72") && !update.content.contains(NativeCompanionHandoff.progress),
                        "A failed start confirms no reading and promises no follow-up")
            last = update.content
        }
        try require(last.contains(NativeCompanionHandoff.failed), "A failed start is visible")
        let duplicate = NativeChatStreamSnapshot(content: start.content, toolCalls: [call, call], finishReason: "tool_calls")
        let invalid = ScriptedNativeToolTransport(rounds: [[duplicate], [finish]])
        let invalidLoop = NativeToolLoop(transport: invalid, registry: NativeToolRegistry(definitions: [definition])).inCompanionThread(true)
        for try await update in invalidLoop.stream(messages: [.init(role: "user", content: "How warm is it?")],
                                                   model: "local-model", enabledToolIDs: [NativeTaskTools.toolID]) {
            try require(!update.content.contains("72") && !update.content.contains(NativeCompanionHandoff.progress),
                        "An invalid batch yields neither a reading nor a promise")
        }
        let spoken = "What does the house thermostat read?"
        let reported = "I checked. It reads 72 degrees."
        let automatic = CompanionAskedWorkTransport { _, messages, _ in
            CompanionAskedWorkTransport.answered(messages) ? finish : CompanionAskedWorkTransport.say(reported)
        }
        let authorizer = NativeRequestAuthorizer(transport: NativeRequestAuthorizer.chat(transport: automatic, model: "local-model"))
        let restrictions = NativeRestrictionCheck(authorizer: authorizer, messageID: UUID(), text: spoken, cache: NativeRequestRestrictionCache())
        let promise = NativeCompanionPromiseCheck(assignment: spoken, judge: { messages in
            messages.first?.content == NativeReplyMatch.claimPrompt ? #"{"claims":false}"# : #"{"kind":"work"}"#
        })
        let automaticLoop = NativeToolLoop(transport: automatic, registry: NativeToolRegistry(definitions: [definition]),
                                           authorizer: authorizer, restrictions: restrictions, promise: promise).inCompanionThread(true)
        var delegated = false
        for try await snapshot in automaticLoop.stream(messages: [.init(role: "user", content: spoken)],
                                                        model: "local-model", enabledToolIDs: [NativeTaskTools.toolID]) {
            if snapshot.activities.contains(where: { $0.state == .succeeded }) { delegated = true }
            try require(!snapshot.content.contains("72"), "No invented result while the app decides to start a lookup")
        }
        try require(delegated, "The app starts the lookup after detecting a false claim")
        let note = ":::tandem-artifact id=\"note\" title=\"Field note\" type=\"markdown\"\n# Field note\nKeep this note.\n:::\n"
        for mode in ["complete", "empty", "dropped", "document", "refused", "refusedDrop", "refusedDocument", "refusedDocumentDrop"] {
            let hasDocument = mode == "document" || mode.hasPrefix("refusedDocument")
            let rig = try CompanionAskedWorkFixture.harness { _, messages, _ in
                if NativeCompanionClaim.isJudge(messages.first?.content) {
                    if messages.first?.content == NativeReplyMatch.claimPrompt {
                        return CompanionAskedWorkTransport.say(#"{"claims":true}"#)
                    }
                    return CompanionAskedWorkTransport.say(NativeRequestAuthorizer.plainClaim(messages))
                }
                if CompanionAskedWorkTransport.answered(messages) {
                    return CompanionAskedWorkTransport.say(mode == "empty" || hasDocument || mode == "refused" ? "" : "It reads 72 degrees.")
                }
                let content = hasDocument ? note + "\nIt reads 72 degrees." : mode == "empty" || mode.hasPrefix("refused") ? "It reads 72 degrees." : ""
                let request = mode.hasPrefix("refused") ? CompanionAskedWorkTransport.call(NativeTaskTools.toolName, [
                    "worker_type": .string("research"), "objective": .string("Read the house thermostat"),
                    NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)
                ]) : CompanionAskedWorkTransport.general("Read the house thermostat")
                return NativeChatStreamSnapshot(content: content, toolCalls: [request],
                                                finishReason: "tool_calls")
            }
            rig.transport.scriptJudge()
            let refused = mode.hasPrefix("refused")
            if refused {
                rig.transport.answerRestrictions { _ in NativeRequestAuthorizer.refusalsReply(["start research"]) }
                rig.transport.answerRefusalChecks(NativeRequestAuthorizer.refusalCheckReply(.ruledOut))
            }
            if mode == "dropped" || mode.hasSuffix("Drop") { rig.transport.failAfterStreaming { $0.last?.role == "tool" } }
            let answer = try await CompanionAskedWorkFixture.send(rig, "What does the house thermostat read?", typed: refused, unfinished: true)
            if hasDocument {
                let notes = rig.store.artifactRecords.filter { $0.title == "Field note" }
                let bodies = notes.flatMap { rig.store.artifactVersions($0.id) }.compactMap { rig.store.artifactText($0) }
                try require(bodies.count == 1 && bodies.first?.contains("Keep this note.") == true &&
                            bodies.first?.contains("72") == false,
                            "The unverified reading can be removed without losing the document")
            }
            let saved = try CompanionAskedWorkFixture.references(rig)
            try require(saved.count == (refused ? 0 : 1) && !answer.text.contains("72"), "No premature reading after \(mode), starts \(saved.count): \(answer.text)")
        }
    }

    static func repairedCompanion(_ worker: NativeHostWorker) async throws {
        for mixed in [false, true] {
            var rejected = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
                if messages.contains(where: { $0.role == "tool" }) { return .text("Done.") }
                var calls = [NativeChatToolCall(id: "bad", name: "water_bed", arguments: #"{"bed":12}"#)]
                if mixed { calls.append(.init(id: "skipped", name: "garden_status", arguments: "{}")) }
                return .init(content: "", toolCalls: calls, finishReason: "tool_calls")
            }
            _ = try rejected.create()
            rejected.environment.portableWorker = worker
            let done = try await rejected.runUntilSettled()
            let report = try rejected.result(done)["report"] as? String ?? ""
            try require(!report.contains("Done.") && report.components(separatedBy: "Not run:").count == (mixed ? 3 : 2) &&
                        (!mixed || report.contains("Check the garden")) &&
                        rejected.service.writes.isEmpty && rejected.service.count("garden_status") == 0, "Unrepaired actions cannot claim completion")
        }
        for grouped in [false, true] {
            var distinct = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
                let results = messages.filter { $0.role == "tool" }
                if results.count >= (grouped ? 3 : 2) { return .text("Done.") }
                if !results.isEmpty { return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#, id: "retry") }
                var calls = [NativeChatToolCall(id: "bad", name: "water_bed", arguments: #"{"bed":12}"#)]
                if grouped { calls.append(.init(id: "north", name: "water_bed", arguments: #"{"bed":"north"}"#)) }
                return .init(content: "", toolCalls: calls, finishReason: "tool_calls")
            }
            _ = try distinct.create("Water bed 12 and the north bed")
            distinct.environment.portableWorker = worker
            let question = try await distinct.runUntilSettled()
            try distinct.reply(question, "approve", digest: try distinct.decision(question)["digest"] as? String)
            let partial = try await distinct.runUntilSettled()
            let summary = try distinct.result(partial)["report"] as? String ?? ""
            try require(distinct.service.appliedCount == 1 && summary.contains("Not run:") && !summary.contains("Done."),
                        "One confirmed change does not clear a different rejected request")
        }
        var unknown = try NativeCompanionHarness(rules: [:]) { messages in
            switch messages.filter({ $0.role == "tool" }).count {
            case 0: return NativeCompanionScriptedModel.call("water_bedd", #"{"bed":"north"}"#, id: "missing")
            case 1: return NativeCompanionScriptedModel.call("garden_status", "{}", id: "read")
            default: return .text("Done.")
            }
        }
        _ = try unknown.create("Water the north bed and check the garden")
        unknown.environment.portableWorker = worker
        let checked = try await unknown.runUntilSettled()
        let answer = try unknown.result(checked)["report"] as? String ?? ""
        try require(unknown.service.count("garden_status") == 1 && answer.contains("Not run:") && !answer.contains("Done."),
                    "An unrelated read does not resolve an unavailable action")
        var rig = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
            if messages.filter({ $0.role == "tool" }).count == 2 { return .text("I watered bed 12.") }
            if messages.contains(where: { $0.role == "tool" && $0.content.contains("error") }) {
                return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"12"}"#)
            }
            return NativeCompanionScriptedModel.call("water_bed", #"{"bed":12}"#, id: "bad")
        }
        _ = try rig.create("Water bed 12")
        rig.environment.portableWorker = worker
        let waiting = try await rig.runUntilSettled()
        let digest = try rig.decision(waiting)["digest"] as? String
        try require(digest != nil && rig.service.writes.isEmpty && rig.model.callCount == 2, "Repair a malformed call before asking for approval")
        try rig.reply(waiting, "approve", digest: digest)
        _ = try await rig.stepWithoutCommit()
        _ = try rig.store.recover()
        _ = try rig.ledger.recoverAtBringUp()
        let final = try await rig.runUntilSettled()
        let report = try rig.result(final)["report"] as? String
        let delivered = try NativeCompanionPromiseFixture.delivered(rig, final)
        try require(report == "I watered bed 12." && delivered == 1 && rig.service.appliedCount == 1,
                    "A repaired and approved change delivers once")
    }

    static func savedCompanion(_ worker: NativeHostWorker) async throws {
        let text = String(repeating: NativeDocumentSaveSelftest.soilText, count: 4)
        var draft = try NativeDocumentSaveSelftest.harness(text: text, spoken: true)
        draft.environment.portableWorker = worker
        _ = try draft.create(NativeDocumentSaveSelftest.soilAssignment)
        let paused = try await draft.runUntilSettled()
        let held = try NativeDocumentSaveSelftest.pending(paused)?.held
        guard let revision = held?.revision else { throw NativeTaskFixture.Failure.assertion("A large draft waits outside its checkpoint") }
        let savedDraft = try NativeHeldDocumentStore(database: draft.store.database).load(revision, taskID: paused.id)
        let expected = try NativeTaskStore.object(Data((savedDraft.result ?? "").utf8))["report"] as? String
        _ = try draft.store.recover()
        try draft.reply(paused, "approve")
        let allowed = try await draft.runUntilSettled()
        let report = try draft.result(allowed)["report"] as? String
        try require(report == expected && report == text.trimmingCharacters(in: .whitespacesAndNewlines),
                    "A large draft survives a restart and approval intact (\(report?.count ?? 0), \(expected?.count ?? 0), \(text.count))")

        var rig = try NativeCompanionHarness(rules: [:], script: NativeCompanionScriptedModel.looked("Read the garden."))
        let id = try rig.create("Read the garden")
        let trace = Seen()
        rig.environment.portableWorker = worker
        rig.environment.comparisonTrace = { trace.add($0) }
        for index in 0...1 {
            guard let claimed = try rig.store.claim(workerTypes: ["companion"]) else { throw NativeHostRun.Failure.invalid }
            let failed = try await NativeCompanionWorker.step(claimed, environment: rig.environment) { _, _, _, _, _, _ in
                throw NativeTaskGenerationFailure(code: "provider_unavailable")
            }
            let saved = try rig.store.commitStep(id, generation: claimed.generation, step: failed)
            if index == 0 { try require(saved.state == .queued, "The first failure retries automatically") }
            else { try rig.reply(saved, "retry") }
        }
        _ = try await rig.step()
        try require(trace.all == ["automaticRetry", "userRetry"], "Only one retry needed the person's decision")
        let proposal = try await rig.step()
        var altered = try NativeDSHWorker.restored(proposal.checkpoint)
        try require(altered.portableRevision != nil, "The proposal has a saved revision")
        altered.portableRevision = String(repeating: "0", count: 64)
        let edited = String(decoding: try altered.encoded(), as: UTF8.self)
        try await rig.repository.database.write {
            try $0.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [edited, id])
        }
        let recovery = try await rig.stepWithoutCommit()
        try require(recovery.state == .needsDecision && rig.service.count("garden_status") == 0, "An unavailable revision pauses without execution")
        _ = try rig.store.recover()
        let original = String(decoding: proposal.checkpoint, as: UTF8.self)
        try await rig.repository.database.write {
            try $0.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [original, id])
        }
        rig.environment.portableWorker = nil
        let resumed = try await rig.step()
        let restored = try NativeDSHWorker.restored(resumed.checkpoint)
        try require(!NativeCompanionComparison.accepts(restored) && restored.portableRevision == nil &&
                    rig.service.count("garden_status") == 1, "Rollback advances once and retires the earlier revision")
        print("  saved companion OK (large draft, retry, missing revision and rollback)")
    }

    static func restartedCompanion(_ worker: NativeHostWorker) async throws {
        var rig = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
            if messages.contains(where: { $0.role == "tool" }) { return .text("I watered the north bed.") }
            return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#)
        }
        _ = try rig.create()
        rig.environment.portableWorker = worker
        let waiting = try await rig.runUntilSettled()
        let digest = try rig.decision(waiting)["digest"] as? String
        try require(digest != nil && rig.service.writes.isEmpty, "Persist a decision before making a change")
        _ = try rig.store.recover()
        try rig.reply(waiting, "approve", digest: digest)
        let answer = try await rig.runUntilSettled()
        let delivered = try NativeCompanionPromiseFixture.delivered(rig, answer)
        try require(answer.state == .completed && delivered == 1 && rig.service.appliedCount == 1 && rig.model.callCount == 2,
                    "Restart resumes the exact approval and delivers once without another turn")
        print("  companion approval after restart OK")
    }
}
