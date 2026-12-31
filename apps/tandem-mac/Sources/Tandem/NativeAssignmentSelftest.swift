import Foundation
import GRDB

@MainActor
enum NativeAssignmentSelftest {
    static func require(_ value: Bool, _ detail: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Assignment retention: " + detail) }
    }

    static func run() async throws {
        let words = "A🌱e\u{301}文☕️ \(String(repeating: "é", count: 19))"
        for room in 1...13 {
            let pages = NativeAssignmentPage.split(words, section: "request", room: room)
            try require(pages.map(\.text).joined().utf8.elementsEqual(words.utf8)
                && zip(pages, pages.dropFirst()).allSatisfy { $0.end == $1.start }, "UTF-8 ranges cover each byte once")
        }
        try await versions()
        try await scheduledChange()
        try await receiptAfterChange()
        try await legacy(available: true)
        try await legacy(available: false)
        try await recoveryAfterChange()
        try await revokedTitles()
        try await commandReceipt(revoke: false)
        try await commandReceipt(revoke: false, fromOtherFolder: true)
        try await commandReceipt(revoke: true)
        try await commandReceipt(revoke: true, fromOtherFolder: true)
        for theseus in [true, false] {
            for revision in FileRevision.allCases { try await restoreFile(revision, theseus: theseus) }
            try await checkAfterEdit(theseus: theseus)
            for prefix in ["git diff", "git diff HEAD", "git diff HEAD~0", "git diff HEAD --", "git diff main", "git diff main --"] {
                try await checkAfterEdit(theseus: theseus, command: prefix + " Notes.md", recheck: false)
                try await checkAfterEdit(theseus: theseus, command: prefix + " README.md")
                try await checkAfterEdit(theseus: theseus, command: prefix)
            }
            try await checkAfterEdit(theseus: theseus, command: "touch marker.txt", recheck: false)
            try await workingDirectory(replace: true, theseus: theseus)
            try await workingDirectory(replace: false, theseus: theseus)
            for correction in FileCorrection.allCases { try await fileReceipt(correction, theseus: theseus) }
            try await partitioned(theseus: theseus)
            try await correctedPlan(theseus: theseus)
            try await replaced(theseus: theseus)
            try await changedRules(theseus: theseus)
            try await correctedExclusion(theseus: theseus, lifted: false)
            try await correctedExclusion(theseus: theseus, lifted: true)
            try await correctedExclusion(theseus: theseus, lifted: false, unread: true)
        }
        print("  assignment retention OK (Unicode, source recovery, corrections, small contexts and replacement during a model call)")
    }

    static func reference(_ harness: NativeCompanionHarness, words: String, assignment: String,
                          eligible: Bool = true) throws -> NativeTaskReference {
        let origin = try NativeAskedRequestSelftest.origin(harness.repository, words, eligible: eligible)
        let request = try ChatStore.companionRequest(assignment, said: "", readsMessage: true)
        return try harness.repository.prepareTaskReference(origin: origin, engine: NativeTaskLocalEngine.identity, request: request, profile: nil)
    }

    @discardableResult
    static func start(_ harness: NativeCompanionHarness, _ ref: NativeTaskReference) throws -> String {
        try harness.store.create(workerType: "companion", payload: nativeTaskEncoded(ref.createRequest.payload),
                                 idempotencyKey: ref.id.uuidString).id
    }

    static func change(_ harness: NativeCompanionHarness, _ old: NativeTaskReference, _ change: String,
                       restates: Bool? = nil, refusals: NativeCarriedRefusals? = nil, profile: NativeTaskProfileBinding? = nil,
                       carried: NativeCompanionCarried = NativeCompanionCarried(request: "First lines only")) throws -> NativeTaskReference {
        let origin = try NativeAskedRequestSelftest.origin(harness.repository, change)
        let pending = NativeTaskPendingChange(work: change, said: change, origin: origin, refusals: refusals, restatesRequest: restates)
        _ = try harness.repository.saveTaskChange(id: old.id, change: pending)
        let work = try ChatStore.companionRequest(change, said: change, carried: carried, refusals: refusals, readsMessage: true)
        guard let next = try harness.repository.prepareTaskChange(id: old.id, change: pending, engine: NativeTaskLocalEngine.identity,
                                                                  request: work, profile: profile, options: .standard) else {
            throw NativeTaskFixture.Failure.assertion("A correction replaces the selected request")
        }
        return next
    }

    static func beforeUpgrade(_ harness: NativeCompanionHarness) async throws {
        try await harness.repository.database.write { db in
            try db.execute(sql: "UPDATE native_task_outbox SET assignment_source = NULL, assignment_digest = NULL")
        }
    }

    static func scheduledChange() async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("The seeds are sorted.") }
        let origin = try NativeAskedRequestSelftest.origin(harness.repository, "Automatic run", eligible: false)
        let dot = try NativeCompanionTaskPayload(assignment: "List the seeds.", mode: "scheduled", scheduleID: UUID().uuidString)
        let ref = try harness.repository.prepareTaskReference(origin: origin, engine: NativeTaskLocalEngine.identity,
                                                              request: NativeResearchTaskRequest(dot: dot), profile: nil)
        let original = try start(harness, ref)
        let next = try change(harness, ref, "Sort the seeds by name.")
        try require(try harness.store.get(original).state == .canceled && next.assignmentGeneration == 1
            && harness.repository.taskReference(id: ref.id)?.replacedBy == next.id,
            "changing queued scheduled work stops the earlier run and links one replacement")
        let taskID = try start(harness, next)
        let records = try await harness.repository.database.read { db in
            try NativeAssignmentSource.history(db, taskID: taskID, dot: next.request.dot!)
        }
        try require(records.map(\.referenceID) == [next.id, ref.id] && records.first?.words == "Sort the seeds by name."
                    && records.last?.words == nil && records.last?.assignment == dot.assignment,
                    "a manual correction keeps the scheduled assignment separate from the person's words")
        let finished = try await harness.runUntilSettled()
        try require(finished.state == .completed, "the replacement can run")
    }

    static func versions() async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Done.") }
        let words = "First. " + String(repeating: "🌱", count: 67_000) + " Keep the originals."
        let first = try reference(harness, words: words, assignment: "Sort the seeds on Monday.")
        let other = try reference(harness, words: "List pots.", assignment: "List pots.")
        let firstID = try start(harness, first)
        let otherID = try start(harness, other)
        let updated = try change(harness, first, "Use Tuesday instead.")
        try await beforeUpgrade(harness)
        let final = try change(harness, updated, "Use Friday instead. Don't send the list.")
        let lastID = try start(harness, final)
        let records = try await harness.repository.database.read { db in
            try NativeAssignmentSource.history(db, taskID: lastID, dot: final.request.dot!)
        }
        try require(records.map(\.revision) == [3, 2, 1] && records.first?.words == final.request.objective
            && records.last?.words == words, "only the intended request has two amendments and the full original")
        let separate = try await harness.repository.database.write { db in
            try NativeAssignmentSource.history(db, taskID: otherID, dot: other.request.dot!)
        }
        try require(separate.count == 1 && separate.first?.words == "List pots.", "another request is unchanged")
        do {
            _ = try await harness.repository.database.read { db in try NativeAssignmentSource.current(db, taskID: firstID) }
            throw NativeTaskFixture.Failure.assertion("The replaced request cannot come back")
        } catch is CancellationError {}
    }

    static func correctedExclusion(theseus: Bool, lifted: Bool, unread: Bool = false) async throws {
        let original = NativeHandedOffFixture.said
        let sort = "Sort the seed list by name."
        let lift = "You can water the north bed now."
        let harness = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
            if messages.first?.content == NativeRequestAuthorizer.restrictionPrompt {
                let exclusions = messages.last?.content.contains("water any bed") == true ? NativeHandedOffFixture.refused : []
                return .text(NativeRequestAuthorizer.refusalsReply(exclusions))
            }
            if messages.first?.content == NativeRequestAuthorizer.refusalCheckPrompt {
                let allowed = messages.last?.content.contains(lift) == true
                return .text(NativeRequestAuthorizer.refusalCheckReply(allowed ? .notRuledOut : .ruledOut))
            }
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}")
            }
            return .text("Finished.")
        }
        let origin = try NativeAskedRequestSelftest.origin(harness.repository, original)
        let exclusions = unread ? NativeCarriedRefusals.unread : NativeCarriedRefusals(items: NativeHandedOffFixture.refused)
        let request = try ChatStore.companionRequest("List the seeds", said: original, refusals: exclusions, readsMessage: true)
        let first = try harness.repository.prepareTaskReference(origin: origin, engine: NativeTaskLocalEngine.identity, request: request, profile: nil)
        let sorted = try change(harness, first, sort, refusals: .init(items: []))
        let current = try lifted ? change(harness, sorted, lift, refusals: .init(items: [])) : sorted
        try start(harness, current)
        let done = try await theseus ? NativeTheseusSelftest.settle(harness) : harness.runUntilSettled()
        let checks = harness.model.allRequests.filter { $0.first?.content == NativeRequestAuthorizer.refusalCheckPrompt }
        let check = checks.first?.last?.content ?? ""
        try require(done.state == .completed && check.contains("water any bed") && check.contains(sort)
                    && check.contains(lift) == lifted && harness.service.count("water_bed") == (lifted ? 1 : 0),
                    "an unrelated correction keeps the exclusion and an explicit change lifts it (Theseus \(theseus), lifted \(lifted), unread \(unread))")
    }

    static func receiptAfterChange() async throws {
        let harness = try NativeCompanionHarness(rules: [.networkSends: .ask]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}")
            }
            return .text("The north bed is watered.")
        }
        let original = try reference(harness, words: "Water the north bed.", assignment: "Water the north bed.")
        try start(harness, original)
        let waiting = try await NativeTheseusSelftest.settle(harness)
        let digest = try harness.decision(waiting)["digest"] as? String
        try harness.reply(waiting, "approve", digest: digest)
        let applied = try await NativeTheseusSelftest.step(harness)
        try require(applied.state == .queued && harness.service.appliedCount == 1, "one approved action happened before the reply")
        let replacement = try change(harness, original, "Also tell me which bed you watered.")
        try require(try harness.store.get(applied.id).state == .canceled, "the correction stops the approved work before it can reply")
        let late = NativeTaskDeliverySelftest.Work(reference: original, remote: applied.id)
        let stale = try NativeTaskDeliverySelftest.companionResult(late, report: "The old request finished.", keep: false)
        _ = try NativeTaskDeliverySelftest.save(harness.repository, late, stale)
        _ = try harness.repository.deliverTaskMessages(id: original.id)
        let replacementID = try start(harness, replacement)
        try await beforeUpgrade(harness)
        let result = try await NativeTheseusSelftest.settle(harness)
        let history = try await harness.repository.database.write { db in
            try NativeAssignmentSource.history(db, taskID: replacementID, dot: replacement.request.dot!)
        }
        try require(history.map(\.referenceID) == [replacement.id, original.id] && history.last?.words == "Water the north bed.",
                    "an existing correction retains the complete request after upgrading")
        try require(result.state == .completed && harness.service.appliedCount == 1
                    && harness.service.count("water_bed") == 1, "the next run recognized a completed action without spending an old approval")
        try RuntimeBehaviorFixture.project(harness.repository, replacement, result)
        _ = try harness.repository.deliverTaskMessages(id: original.id)
        _ = try harness.repository.deliverTaskMessages(id: replacement.id)
        try RuntimeBehaviorSelftest.correction(previous: RuntimeBehaviorFixture.results(harness.repository, original).map(\.text),
                                               replacement: RuntimeBehaviorFixture.results(harness.repository, replacement).map(\.text),
                                               attempts: harness.service.count("water_bed"), writes: harness.service.writes)
        print("  companion edit OK (late answer suppressed, one result and one write)")
    }

    static func folder(_ root: URL, _ name: String) throws -> FolderGrant {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return try FolderGrant.make(url: url)
    }

    enum FileRevision: CaseIterable {
        case rewrite, edit, sameRound, unrelated, undoEdit, keepEdit, undoLine, undoWord, keepLine, undoOverlap, meeting, keepAddition
    }

    static func restoreFile(_ revision: FileRevision, theseus: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let grant = try folder(root, "schedule")
        let path = grant.path + "/day.txt"
        let monday: NativeTaskGenerationToolCall
        let edits = [.undoEdit, .keepEdit, .undoLine, .undoWord, .keepLine, .undoOverlap, .meeting, .keepAddition].contains(revision)
        let prefix = revision == .undoOverlap ? "Date: " : ""
        let day = revision == .keepAddition ? "Monday (was Friday)" : "Monday"
        if edits {
            let original = revision == .meeting ? "10am Friday meeting" : prefix + "Friday Seeds"
            try original.write(toFile: path, atomically: true, encoding: .utf8)
            let context = revision == .meeting ? " meeting" : (revision == .undoWord ? " Seeds" : "")
            let change = NativeEffectProposal.canonicalArguments(.object(["path": .string("day.txt"),
                "old_text": .string(prefix + "Friday" + context), "new_text": .string(prefix + day + context)]))
            monday = .init(id: "monday", name: NativeFolderTools.editName, arguments: change)
        } else {
            monday = .init(id: "monday", name: NativeFolderTools.writeName, arguments: #"{"path":"day.txt","content":"Monday"}"#)
        }
        let friday: NativeTaskGenerationToolCall
        switch revision {
        case .rewrite, .sameRound:
            friday = .init(id: "friday", name: NativeFolderTools.writeName, arguments: #"{"path":"day.txt","content":"Friday"}"#)
        case .meeting:
            friday = .init(id: "friday", name: NativeFolderTools.editName, arguments: #"{"path":"day.txt","old_text":"10am Monday","new_text":"11am Friday"}"#)
        case .keepEdit, .keepAddition:
            friday = .init(id: "friday", name: NativeFolderTools.editName, arguments: #"{"path":"day.txt","old_text":"Seeds","new_text":"Plants"}"#)
        case .undoLine, .undoOverlap:
            friday = .init(id: "friday", name: NativeFolderTools.editName, arguments: #"{"path":"day.txt","old_text":"Monday Seeds","new_text":"Friday Seeds"}"#)
        case .keepLine:
            friday = .init(id: "friday", name: NativeFolderTools.editName, arguments: #"{"path":"day.txt","old_text":"Monday Seeds","new_text":"Monday Plants"}"#)
        case .edit, .undoEdit, .undoWord:
            friday = .init(id: "friday", name: NativeFolderTools.editName, arguments: #"{"path":"day.txt","old_text":"Monday","new_text":"Friday"}"#)
        case .unrelated:
            friday = .init(id: "friday", name: NativeFolderTools.writeName, arguments: #"{"path":"other.txt","content":"Friday"}"#)
        }
        var harness = try NativeCompanionHarness(rules: [.fileEdits: .act]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty { return .init(content: "", toolCalls: [monday], finishReason: "tool_calls") }
            return .text("Finished.")
        }
        let thread = harness.thread.current
        let files = NativeFileChangeLedger()
        harness.grants.set([grant], for: thread)
        let tools = NativeFolderTools.definitions(grants: { [grant] }, ledger: files)
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: thread, tools: tools, sharedFolders: [grant]) }
        func apply(_ reference: NativeTaskReference, _ calls: [NativeTaskGenerationToolCall]) async throws {
            let id = try start(harness, reference)
            let model = NativeCompanionScriptedModel { _ in .init(content: "", toolCalls: calls, finishReason: "tool_calls") }
            _ = try await NativeDocumentSaveSelftest.step(harness.store, harness.environment, model)
            try require(try harness.effects(id).filter { $0.state == .completed }.count == calls.count, "all original writes have receipts")
        }
        var ref = try reference(harness, words: "Save Monday in day.txt.", assignment: "Save Monday in day.txt.")
        let plants = revision == .keepEdit || revision == .keepLine || revision == .keepAddition
        if revision == .sameRound {
            try await apply(ref, [monday, friday])
        } else {
            try await apply(ref, [monday])
            let words = revision == .meeting ? "Move it to 11am Friday." : (plants ? "Change Seeds to Plants." : "Change day.txt to Friday.")
            ref = try change(harness, ref, revision == .unrelated ? "Save Friday in other.txt." : words)
            try await apply(ref, [friday])
        }
        let unchanged = revision == .unrelated || plants
        let startOfLine = revision == .meeting ? "11am " : prefix
        let suffix = revision == .meeting ? " meeting" : (plants ? " Plants" : (edits ? " Seeds" : ""))
        try require(try String(contentsOfFile: path, encoding: .utf8) == startOfLine + (unchanged ? day : "Friday") + suffix, "the later work reached disk")
        harness.rules.setGlobal(NativeRules(choices: [.fileEdits: .ask]))
        let updated = try change(harness, ref, revision == .meeting ? "Put the meeting back on Monday, keeping 11am." : "Put day.txt back to Monday.")
        let updatedID = try start(harness, updated)
        let originals = try harness.ledger.earlierAssignments(taskID: updatedID)
        if revision == .meeting {
            try require(originals.count == 2 && originals[0].supersededEdits == [originals[1].digest],
                        "the second edit records the restored precondition without changing the first receipt")
            guard case .object(let result)? = originals[0].receipt else { throw NativeTaskFixture.Failure.assertion("Missing edit receipt") }
            try require(Set(result.keys) == ["path", "replacements", "bytes"], "only the file tool result is replayed")
        }
        func settle() async throws -> NativeTaskRecord {
            try await theseus ? NativeTheseusSelftest.settle(harness) : harness.runUntilSettled()
        }
        var done = try await settle()
        if !unchanged {
            try require(done.state == .needsDecision && files.recorded().count == 2, "restoring the superseded write needs current permission (\(revision), Theseus \(theseus))")
            try harness.reply(done, "approve", digest: try harness.decision(done)["digest"] as? String)
            done = try await settle()
        }
        try require(try done.state == .completed && String(contentsOfFile: path, encoding: .utf8) == startOfLine + day + suffix
                    && files.recorded().count == (unchanged ? 2 : 3), "only a changed file needs another write (\(revision), Theseus \(theseus))")
        try require(try harness.ledger.earlierAssignments(taskID: updatedID) == originals, "earlier receipts stay intact after a correction")
        if revision == .meeting {
            let latest = try harness.effects(updatedID)
            let retained = try NativeAssignmentBrief.relevantReceipts(harness.ledger, taskID: updatedID)
            try require(latest.count == 1 && retained.first == latest.first && !retained.contains(originals[1]),
                        "the latest approved edit is the active receipt")
        }
    }

    static func checkAfterEdit(theseus: Bool, command: String = "git status", recheck: Bool = true) async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let grant = try folder(root, "project")
        let file = grant.path + "/README.md"
        try "# Draft\n".write(toFile: file, atomically: true, encoding: .utf8)
        let environment = NativeCommandRunner.environment(from: ["HOME": root.path, "LC_ALL": "C"])
        try "Notes\n".write(toFile: grant.path + "/Notes.md", atomically: true, encoding: .utf8)
        let baseline = "git init --quiet -b main && git add -- README.md Notes.md && git -c user.name=Fixture -c user.email=fixture@example.org -c commit.gpgSign=false commit --quiet -m Initial"
        let setup = try await NativeCommandRunner.run(command: baseline,
                                                       directory: NativeFolderIO.openRoot(grant), timeout: .seconds(10), environment: environment)
        try require(setup.exitCode == 0, "the isolated repository contains the original heading")
        let implicit = NativeEffectProposal.canonicalArguments(.object(["command": .string(command)]))
        let explicit = NativeEffectProposal.canonicalArguments(.object(["command": .string(command), "directory": .string(grant.path)]))
        let runs = NativeCommandRunRecorder()
        let changes = NativeFileChangeLedger()
        var harness = try NativeCompanionHarness(rules: [.commands: .act, .fileEdits: .act]) { messages in
            let results = NativeCompanionScriptedModel.toolResults(messages)
            if results.isEmpty {
                return NativeCompanionScriptedModel.call(NativeFolderTools.editName,
                    ##"{"path":"README.md","old_text":"# Draft","new_text":"# Ready"}"##, id: "heading")
            }
            if results.count == 1 { return NativeCompanionScriptedModel.call(NativeCommandTools.runName, explicit, id: "again") }
            return .text("The heading is updated.")
        }
        let thread = harness.thread.current
        harness.grants.set([grant], for: thread)
        let commands = NativeCommandTools.definitions(grants: { [grant] }, decision: .act(.rule), reason: { _ in nil },
                                                       record: { runs.add($0) }, environment: { environment })
        let files = NativeFolderTools.definitions(grants: { [grant] }, ledger: changes)
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: thread,
                                                                         tools: commands + files, sharedFolders: [grant]) }
        let first = try reference(harness, words: command, assignment: command)
        let id = try start(harness, first)
        let model = NativeCompanionScriptedModel { _ in NativeCompanionScriptedModel.call(NativeCommandTools.runName, implicit) }
        _ = try await NativeDocumentSaveSelftest.step(harness.store, harness.environment, model)
        let earlier = try harness.effects(id)
        try require(earlier.count == 1 && earlier.first?.state == .completed && runs.recorded.first?.exitCode == 0, "the first command ran")
        harness.rules.setGlobal(NativeRules(choices: [.commands: .ask, .fileEdits: .act]))
        let correction = recheck ? "Fix the heading in README.md and run " + command + " again after the edit." : "Fix the heading in README.md."
        let updated = try change(harness, first, correction)
        let next = try start(harness, updated)
        func settle() async throws -> NativeTaskRecord {
            try await theseus ? NativeTheseusSelftest.settle(harness) : harness.runUntilSettled()
        }
        var done = try await settle()
        try require(try changes.recorded().count == 1 && String(contentsOfFile: file, encoding: .utf8) == "# Ready\n",
                    "the edit finished before the second command")
        let latest = harness.model.allRequests.first { NativeCompanionScriptedModel.toolResults($0).count == 1 }
        let instructions = latest?.first(where: { $0.role == "system" })?.content ?? ""
        try require(!instructions.isEmpty && instructions.contains("Run a command: " + command) == !recheck,
                    "the model sees only the command result that still applies for " + command)
        if recheck {
            try require(done.state == .needsDecision && runs.recorded.count == 1, "the earlier status predates the edit and current permission applies (Theseus \(theseus))")
            try harness.reply(done, "approve", digest: try harness.decision(done)["digest"] as? String)
            done = try await settle()
            let expected = command == "git status" ? "modified:" : "+# Ready"
            try require(runs.recorded.first?.stdout.contains(expected) == false && runs.recorded.last?.stdout.contains(expected) == true,
                        "the new check sees the modified heading")
        }
        try require(try done.state == .completed && runs.recorded.count == (recheck ? 2 : 1) && harness.effects(id) == earlier
            && harness.effects(next).count == (recheck ? 2 : 1), "the first receipt stays intact and only a stale check runs again")
    }

    static func workingDirectory(replace: Bool, theseus: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try folder(root, "first")
        let second = try folder(root, "second")
        let command = #"{"command":"pwd"}"#
        let explicit = NativeEffectProposal.canonicalArguments(.object(["command": .string("pwd"), "directory": .string(first.path),
                                                                      "timeout_seconds": .number(Double(NativeCommandLimits.defaultTimeout.components.seconds))]))
        var harness = try NativeCompanionHarness(rules: [.commands: .act]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call(NativeCommandTools.runName, replace ? command : explicit)
            }
            return .text("Finished.")
        }
        let runs = NativeCommandRunRecorder()
        let thread = harness.thread.current
        let grants = harness.grants
        grants.set([first], for: thread)
        harness.environment.context = { _ in
            let folders = grants.grants(for: thread)
            let tools = NativeCommandTools.definitions(grants: { folders }, decision: .act(.rule), reason: { _ in nil }, record: { runs.add($0) })
            return NativeCompanionWorkerContext(assistantName: nil, threadID: thread, tools: tools, sharedFolders: folders)
        }
        let ref = try reference(harness, words: "Check the working folder.", assignment: "Check the working folder.")
        let id = try start(harness, ref)
        let model = NativeCompanionScriptedModel { _ in NativeCompanionScriptedModel.call(NativeCommandTools.runName, command) }
        _ = try await NativeDocumentSaveSelftest.step(harness.store, harness.environment, model)
        let earlier = try harness.effects(id)
        try require(earlier.count == 1 && earlier.first?.state == .completed && runs.recorded.map(\.directory) == [first.path],
                    "the first command ran in the only shared folder")
        if replace { grants.set([second], for: thread) }
        harness.rules.setGlobal(NativeRules(choices: [.commands: .ask]))
        let updated = try change(harness, ref, replace ? "Check the newly shared folder." : "Also tell me which folder you checked.")
        let next = try start(harness, updated)
        func settle() async throws -> NativeTaskRecord {
            try await theseus ? NativeTheseusSelftest.settle(harness) : harness.runUntilSettled()
        }
        var done = try await settle()
        if replace {
            try require(done.state == .needsDecision && runs.recorded.count == 1, "the new working folder needs current permission (Theseus \(theseus))")
            try require(!harness.model.allRequests.flatMap { $0 }.contains { $0.content.contains(first.path) }, "the previous working directory stays private")
            try harness.reply(done, "approve", digest: try harness.decision(done)["digest"] as? String)
            done = try await settle()
        }
        let paths = replace ? [first.path, second.path] : [first.path]
        let state = "changed \(replace), Theseus \(theseus)"
        try require(done.state == .completed, "the command finished (\(state), \(done.state))")
        try require(try harness.effects(id) == earlier, "the original command receipt is unchanged (\(state))")
        let effects = try harness.effects(next)
        try require(effects.count == paths.count - 1, "one receipt per command destination (\(state), \(effects.count))")
        try require(runs.recorded.map(\.directory) == paths, "the command ran once per working folder (\(state))")
        let actual = runs.recorded.compactMap { NativeFolderIdentity.of(path: $0.stdout.trimmingCharacters(in: .newlines)) }
        try require(runs.recorded.allSatisfy { $0.exitCode == 0 } && actual == paths.compactMap(NativeFolderIdentity.of(path:)),
                    "the actual working folders match the receipts (\(state))")
    }

    enum FileCorrection: CaseIterable {
        case differentFolder, explicitDefault, samePath, differentEdit
    }

    static func fileReceipt(_ correction: FileCorrection, theseus: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try folder(root, "first")
        let second = try folder(root, "second")
        let name = "seeds.csv"
        let oldPath = first.path + "/" + name
        let newPath = second.path + "/" + name
        let writing = correction == .differentFolder
        let tool = writing ? NativeFolderTools.writeName : NativeFolderTools.editName
        if !writing { try "Seeds\n".write(toFile: oldPath, atomically: true, encoding: .utf8) }
        let original: [String: NativeJSONValue] = writing
            ? ["path": .string(name), "content": .string("Seeds\n")]
            : ["path": .string(name), "old_text": .string("Seeds"), "new_text": .string("Spring Seeds")]
        var changed = original
        switch correction {
        case .explicitDefault: changed["replace_all"] = .bool(false)
        case .samePath: changed["path"] = .string(oldPath)
        case .differentFolder: break
        case .differentEdit: changed["replace_all"] = .bool(true)
        }
        let next = NativeEffectProposal.canonicalArguments(.object(changed))
        var harness = try NativeCompanionHarness(rules: [.fileEdits: .act]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty { return NativeCompanionScriptedModel.call(tool, next) }
            return .text("Finished.")
        }
        let grants = harness.grants
        let thread = harness.thread.current
        let files = NativeFileChangeLedger()
        grants.set([first], for: thread)
        harness.environment.context = { _ in
            let folders = grants.grants(for: thread)
            let tools = NativeFolderTools.definitions(grants: { folders }, ledger: files)
            return NativeCompanionWorkerContext(assistantName: nil, threadID: thread, tools: tools, sharedFolders: folders)
        }
        let words = writing ? "Save the seed list." : "Update the heading."
        let ref = try reference(harness, words: words, assignment: words)
        let oldID = try start(harness, ref)
        let model = NativeCompanionScriptedModel { _ in
            NativeCompanionScriptedModel.call(tool, NativeEffectProposal.canonicalArguments(.object(original)))
        }
        _ = try await NativeDocumentSaveSelftest.step(harness.store, harness.environment, model)
        let receipts = try harness.effects(oldID)
        try require(receipts.count == 1 && receipts.first?.state == .completed && files.recorded().map(\.path) == [oldPath],
                    "the original file action completed once")
        if writing { grants.set([second], for: thread) }
        let ask = writing || correction == .differentEdit
        if ask { harness.rules.setGlobal(NativeRules(choices: [.fileEdits: .ask])) }
        let update = writing ? "Save the same file in the newly shared folder." : (ask ? "Replace every match." : "Also tell me what changed.")
        let replacement = try change(harness, ref, update)
        let id = try start(harness, replacement)
        func settle() async throws -> NativeTaskRecord {
            try await theseus ? NativeTheseusSelftest.settle(harness) : harness.runUntilSettled()
        }
        var done = try await settle()
        if ask {
            try require(done.state == .needsDecision && files.recorded().count == 1, "a changed file action needs current permission (\(correction), Theseus \(theseus))")
            let prompt = harness.model.allRequests.first?.map(\.content).joined() ?? ""
            if writing {
                try require(!prompt.contains(first.path) && !prompt.contains("Write a file: " + name),
                            "the old receipt cannot describe the new folder as already written")
            }
            let digest = try harness.decision(done)["digest"] as? String
            try harness.reply(done, writing ? "approve" : "decline", digest: digest)
            done = try await settle()
        }
        try require(done.state == .completed && (try harness.effects(oldID)) == receipts, "the original receipt survives correction")
        if writing {
            try require(try String(contentsOfFile: newPath, encoding: .utf8) == "Seeds\n" && files.recorded().map(\.path) == [oldPath, newPath],
                        "the newly approved destination is written exactly once")
        } else {
            try require(try String(contentsOfFile: oldPath, encoding: .utf8) == "Spring Seeds\n" && files.recorded().count == 1,
                        "a completed edit is not repeated (\(correction), Theseus \(theseus))")
            if !ask { try require(try harness.effects(id).isEmpty, "a duplicate file edit does not spend another approval") }
        }
    }

    static func legacy(available: Bool) async throws {
        let recorded = NativeRulePromptRecorder()
        let harness = try NativeCompanionHarness(rules: [:]) { messages in recorded.note(messages); return .text("Finished.") }
        let ref = try reference(harness, words: "Preserve the last column.", assignment: "Sort the table.", eligible: available)
        try await harness.repository.database.write { db in
            try db.execute(sql: "UPDATE native_task_outbox SET assignment_source = NULL, assignment_digest = NULL WHERE id = ?",
                           arguments: [ref.id.uuidString])
        }
        _ = try start(harness, ref)
        let step = try await harness.step()
        if available {
            try require(recorded.requests.first?.first?.content.contains("Preserve the last column.") == true, "recovery reads the original turn")
        } else {
            try require(recorded.requests.isEmpty && step.state == .needsDecision && step.checkpoint == NativeTaskStore.emptyObject
                && (try NativeTaskStore.object(step.decision ?? Data()))["prompt"] as? String == NativeAssignmentSource.missing,
                        "a missing original asks for the wording with the checkpoint intact")
        }
    }

    static func recoveryAfterChange() async throws {
        let seen = NativeRulePromptRecorder()
        let harness = try NativeCompanionHarness(rules: [:]) { messages in seen.note(messages); return .text("The table is sorted.") }
        let first = try reference(harness, words: "Unrecoverable text", assignment: "Earlier assignment", eligible: false)
        try await beforeUpgrade(harness)
        let check = CompanionTalkVeto()
        let authorizer = NativeRequestAuthorizer(transport: check.transport)
        check.mode = .no
        let fragment = "Use Friday instead."
        let replacement = "Sort the table by planting date and keep the totals."
        let incomplete = await CompanionHoldTools.restatesRequest(said: fragment, work: replacement, authorizer: authorizer)
        try require(!incomplete && check.calls.first?.said == fragment, "a proposed assignment does not fill in a partial correction")
        let partial = try change(harness, first, fragment)
        try start(harness, partial)
        let stopped = try await harness.step()
        try require(stopped.state == .needsDecision && seen.requests.isEmpty, "a partial change still needs the missing words")
        check.mode = .yes
        let restates = await CompanionHoldTools.restatesRequest(said: replacement, work: replacement, authorizer: authorizer)
        try require(restates && check.calls.last?.said == replacement, "a full replacement is checked against the current typed request")
        let full = try change(harness, partial, replacement, restates: restates)
        let fullID = try start(harness, full)
        let finished = try await NativeTheseusSelftest.settle(harness)
        let prompt = seen.requests.first?.map(\.content).joined() ?? ""
        let history = try await harness.repository.database.read { db in
            try NativeAssignmentSource.history(db, taskID: fullID, dot: full.request.dot!)
        }
        try require(finished.state == .completed && prompt.contains("keep the totals.") && !prompt.contains("Use Friday")
                    && !prompt.contains("First lines only") && history.count == 3 && history.first?.restatesRequest == true,
                    "a complete restatement keeps the new wording and links to the earlier requests")
    }

    static func revokedTitles() async throws {
        let seen = NativeRulePromptRecorder()
        let harness = try NativeCompanionHarness(rules: [:]) { messages in seen.note(messages); return .text("Finished.") }
        let first = try reference(harness, words: "Check the file.", assignment: "Check the file.")
        let location = "/removed-folder/seed-list.csv"
        let carried = NativeCompanionCarried(request: "Check the file.", note: "Checked \(location). Two rows are missing.",
                                              done: ["Save: " + location], unsure: ["Copy: " + location])
        let changed = try change(harness, first, "Tell me what was done.", carried: carried)
        try start(harness, changed)
        let finished = try await harness.runUntilSettled()
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: finished.snapshotJSON())
        let context = await harness.environment.context("manual")
        let update = snapshot.progress(context: context)
        let progress = update?.text ?? ""
        let checked = update?.confirmed ?? []
        try require(progress.contains("Confirmed: Save") && progress.contains("Unconfirmed: Copy")
                    && !progress.contains(location) && checked.count == 1 && checked[0].contains("Save") && !checked[0].contains(location),
                    "progress and its reply check keep the confirmed save separate from the uncertain copy without the revoked path")
        let messages = seen.requests.first?.map(\.content).joined() ?? ""
        try require(!messages.contains(location) && messages.contains("Two rows are missing.")
                    && messages.contains("Earlier work was completed") && messages.contains("unconfirmed"),
                    "a correction does not copy an old path into any part of the next request")
    }

    static func commandReceipt(revoke: Bool, fromOtherFolder: Bool = false) async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try folder(root, fromOtherFolder ? "old account" : "old")
        let other = try folder(root, "other account")
        let command = "git -C '\(old.path)' status"
        let directory = fromOtherFolder ? other.path : old.path
        let arguments = NativeEffectProposal.canonicalArguments(.object(["command": .string(command), "directory": .string(directory)]))
        let correction = "Tell me what was done."
        var harness = try NativeCompanionHarness(rules: [.commands: .act, .riskyCommands: .act]) { _ in .text("Finished.") }
        let note = "I checked \(old.path) for changes. Two files changed. Next is \(other.path)."
        let original = NativeCompanionScriptedModel { _ in
            let call = NativeCompanionScriptedModel.call(NativeCommandTools.runName, arguments)
            return .init(content: note, toolCalls: call.toolCalls, finishReason: call.finishReason)
        }
        let grants = harness.grants
        let thread = harness.thread.current
        grants.set([old, other], for: thread)
        harness.environment.context = { _ in
            let folders = grants.grants(for: thread)
            var tools = NativeCommandTools.definitions(grants: { folders }, decision: .act(.rule), reason: { _ in nil }, record: { _ in })
            tools[0].execute = { _ in .object(["command": .string(command), "directory": .string(directory), "exit_code": .number(0)]) }
            return NativeCompanionWorkerContext(assistantName: nil, threadID: thread, tools: tools, sharedFolders: folders)
        }
        let first = try reference(harness, words: "Check the repository.", assignment: "Check the repository.")
        let id = try start(harness, first)
        let progress = try await NativeDocumentSaveSelftest.step(harness.store, harness.environment, original)
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: progress.snapshotJSON())
        let receipts = try harness.effects(id)
        try require(receipts.count == 1 && receipts.first?.state == .completed, "the first command has a receipt")
        var linked = first
        linked.remoteTaskID = id
        guard let mode = first.request.dot?.mode, let context = await harness.environment.context(mode) else {
            throw NativeTaskFixture.Failure.assertion("The running command has a conversation")
        }
        var carried = CompanionHoldTools.carried(reference: linked, firstAsked: "Check the repository.", snapshots: [snapshot],
                                                 done: ["Run a command: " + command], unsure: [], context: context, correction: correction)
        try require(carried.note == note, "the previous command left a progress note")
        if revoke { grants.set([other], for: thread) }
        carried.sources = [.init(n: 1, title: "Guide for \(old.path)", url: "https://example.org/guide"),
                           .init(n: 2, title: "Local report", url: URL(fileURLWithPath: old.path).absoluteString)]
        let changed = try change(harness, first, correction, carried: carried)
        try start(harness, changed)
        let finished = try await fromOtherFolder ? NativeTheseusSelftest.settle(harness) : harness.runUntilSettled()
        let amended = try JSONDecoder().decode(NativeTaskSnapshot.self, from: finished.snapshotJSON())
        guard let update = amended.progress(context: await harness.environment.context(mode)) else {
            throw NativeTaskFixture.Failure.assertion("The command outcome remains available after the correction")
        }
        let evidence = update.confirmed.joined()
        try require(update.text.contains("Confirmed: Run a command") && evidence.contains("Run a command")
                    && update.text.contains(command) == !revoke && evidence.contains(command) == !revoke,
                    "both progress inputs keep command details only while the folder is shared")
        if revoke {
            try require(![update.text, evidence].contains { $0.contains("git -C ") || $0.contains("account' status") || $0.contains(old.path) },
                        "a revoked command argument leaves no partial folder name in progress")
        }
        let messages = harness.model.allRequests.flatMap { $0 }.map(\.content).joined()
        try require(messages.contains("Two files changed.") && messages.contains("Next is \(other.path)")
                    && messages.contains("https://example.org/guide"), "useful progress, current folders and web sources survive")
        try require(try harness.effects(id) == receipts, "the original command retains its completion and receipt")
        if revoke {
            try require(!messages.contains(old.path) && !messages.contains("git -C ") && !messages.contains("Local report")
                        && !messages.contains("account for changes") && messages.contains("Earlier work was completed"),
                        "another shared folder cannot expose a revoked working directory or command argument")
        } else {
            try require(messages.contains("git -C ") && messages.contains(note), "a still-shared command and its note remain after correction")
        }
    }

    static func partitioned(theseus: Bool) async throws {
        let seen = NativeRulePromptRecorder()
        let planning = NativeRulePromptRecorder()
        let advice = "Check source totals before sorting."
        let harness = try NativeCompanionHarness(rules: [:]) { messages in
            seen.note(messages)
            if messages.last?.content.hasPrefix("Read part") == true { return .text("Review the request before sorting.") }
            if messages.first?.content.contains("Propose a short plan") == true {
                planning.note(messages)
                return .text(advice)
            }
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call(NativeAssignmentBrief.readName, "{\"page\":2}")
            }
            return .text("The original totals are retained.")
        }
        let text = "Keep totals. " + String(repeating: "花", count: 6_000) + " Sort the second page. "
            + String(repeating: "🌱", count: 6_000) + " Leave column F alone."
        let restrictions = theseus ? NativeCarriedRefusals.unread : NativeCarriedRefusals(items: ["Do not email anyone."])
        let dot = try NativeCompanionTaskPayload(assignment: "Sort the table.", mode: "manual", said: text,
                                                  refusals: restrictions, readsMessage: true)
        let planner = NativePlannerBinding(base: URL(string: "https://planner.example/v1")!, contextTokens: theseus ? 32768 : 8192,
                                            outputTokens: 2048, requiresCredential: false)
        let binding = NativeTaskAdmissionBinding(id: "sort", admissionBase: URL(string: "https://provider.test/v1")!,
                                                 enrollmentDigest: "sort", outputTokens: 2048, contextTokens: 8192, planner: planner)
        let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: binding)
        _ = try harness.store.create(workerType: "companion", payload: nativeTaskEncoded(payload), idempotencyKey: UUID().uuidString)
        var next = try await theseus ? NativeTheseusSelftest.step(harness) : harness.step()
        try require(next.state == .queued && seen.requests.count == 1, "a small profile checks one source range at a time")
        let before = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: next.checkpoint)
        try require(before.assignmentProgress?.reviewed == 1 && before.rounds == 0, "a range is durable before work begins")
        _ = try harness.store.claim(workerTypes: ["companion"])
        _ = try harness.store.recover()
        for _ in 0..<20 where next.state == .queued {
            next = try await theseus ? NativeTheseusSelftest.step(harness) : harness.step()
        }
        let read = seen.requests.compactMap { $0.last?.content }.filter { $0.hasPrefix("Read part") }
        try require(read.count > 2, "the request spans multiple pages")
        var restored = Data()
        for (index, part) in read.enumerated() {
            let fields = part.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
            try require(fields.count == 3 && fields[0].hasPrefix("Read part \(index + 1) of \(read.count) "),
                        "the first page and every resumed page were read once in order")
            let page = try JSONDecoder().decode(String.self, from: Data(fields[2].utf8))
            let section = index == 0 ? "Current assignment" : NativeAskedRequest.wordsLead
            let start = restored.count
            try require(!page.isEmpty && fields[1] == "\(section), bytes \(start)..<\(start + page.utf8.count):",
                        "the reported byte ranges cover each section without gaps or overlaps")
            if index == 0 {
                try require(page.utf8.elementsEqual(dot.assignment.utf8), "the first page contains the assignment")
            } else {
                restored.append(contentsOf: page.utf8)
            }
        }
        try require(restored.elementsEqual(text.utf8), "every part was read across restart")
        let plan = planning.requests.first?.last?.content ?? ""
        try require(planning.requests.count == 1 && plan.contains(theseus ? text : "Review the request before sorting.")
                    && !plan.contains(NativeAssignmentBrief.readName) && seen.requests.last?.first?.content.contains(advice) == true,
                    "the tool-free planner gets the complete request when it fits and checked notes when it does not")
        try require(seen.requests.last?.contains { $0.role == "tool" && $0.content.contains("Keep totals.") } == true,
                    "exact text missing from the notes can still be read")
        try require(next.state == .completed && seen.requests.last?.first?.content.contains(NativeAssignmentBrief.readName) == true,
                    "the current checklist and exact page access survive the handoff")
    }

    static func correctedPlan(theseus: Bool) async throws {
        let fixture = NativeModelRolesSelftest.Fixture()
        fixture.settings.modelRoles.planner = NativeModelChoice(fixture.planner, model: "planner")
        let profile = try NativeTaskConfiguration(settings: { fixture.settings }).enroll(config: fixture.chatConfig)
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Unused.") }
        let original = "Check the north bed on Monday. Leave the watering schedule alone."
        let firstChange = "Include the south bed as well."
        let lastChange = "Use Friday instead."
        let old = try reference(harness, words: original, assignment: "Check the beds.")
        let expanded = try change(harness, old, firstChange)
        let revoked = "/old-location/report.txt"
        let carried = NativeCompanionCarried(request: "Check the beds.", note: "Read \(revoked).")
        let current = try change(harness, expanded, lastChange, profile: profile, carried: carried)
        let id = try start(harness, current)
        let rules = harness.rules
        let plans = NativeRulePromptRecorder()
        let report = "Check each bed and report the readings."
        let model: NativeCompanionWorker.Model = { phase, _, _, messages, tools, choice in
            if phase == "plan" {
                let prompt = try NativeTaskRequestPreparation.prepare?(messages) ?? messages
                plans.note(prompt)
                let text = prompt.map(\.content).joined()
                try NativeTaskFixture.require(tools == nil && choice == "none" && text.contains(original)
                    && text.contains(firstChange) && text.contains(lastChange) && !text.contains(revoked),
                    "The planner gets the complete revised request without old folder details or tools")
                if plans.requests.count == 1 {
                    rules.setRecords([NativeRulePromptSelftest.record("Report the results privately.")])
                    return .text("Publish the report.")
                }
                try NativeTaskFixture.require(text.contains("Report the results privately."), "A fresh plan uses current rules")
                return .text(report)
            }
            if phase.hasPrefix("work-"), tools != nil {
                let text = messages.map(\.content).joined()
                try NativeTaskFixture.require(text.contains(report) && text.contains(original) && text.contains(firstChange)
                    && text.contains(lastChange) && !text.contains(revoked) && !text.contains("Publish the report."),
                    "Only current advice and the checked assignment reach the acting model")
                if NativeCompanionScriptedModel.toolResults(messages).isEmpty { return NativeCompanionScriptedModel.call("garden_status", "{}") }
                return .text("The garden has three beds.")
            }
            return .text("answer")
        }
        for index in 0..<10 {
            guard let task = try harness.store.claim(workerTypes: ["companion"]) else { break }
            let step = try await theseus ? NativeTheseusWorker.step(task, environment: harness.environment, model: model)
                                     : NativeCompanionWorker.step(task, environment: harness.environment, model: model)
            let saved = try harness.store.commitStep(id, generation: task.generation, step: step)
            if index < 2 {
                let checkpoint = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: saved.checkpoint)
                try require(saved.state == .queued && checkpoint.workPlan == (index == 0 ? nil : report) && checkpoint.rounds == 0,
                            "A changed rule discards the stale plan before any work starts")
                if index == 1 {
                    _ = try harness.store.claim(workerTypes: ["companion"])
                    _ = try harness.store.recover()
                }
            }
            if saved.state != .queued { break }
        }
        try require(try harness.store.get(id).state == .completed && current.assignmentGeneration == 2
            && plans.requests.count == 2 && harness.service.count("garden_status") == 1,
            "The corrected assignment reuses the current plan after recovery and acts once")
    }

    static func changedRules(theseus: Bool) async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Unused.") }
        let id = try harness.create("List the seeds.")
        guard let task = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskStoreError.notFound }
        let rules = harness.rules
        let model: NativeCompanionWorker.Model = { _, _, _, _, _, _ in
            rules.setRecords([NativeRulePromptSelftest.record("Keep all lists private.")])
            return .text("I posted the list.")
        }
        let result = try await theseus
            ? NativeTheseusWorker.step(task, environment: harness.environment, model: model)
            : NativeCompanionWorker.step(task, environment: harness.environment, model: model)
        try require(result.state != .completed && result.result == nil && (try harness.effects(id)).isEmpty,
                    "a late answer cannot settle the assignment under superseded rules")
    }

    static func replaced(theseus: Bool) async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Unused.") }
        let reference = try reference(harness, words: "List the seeds.", assignment: "List the seeds.")
        _ = try start(harness, reference)
        guard let task = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskStoreError.notFound }
        let repository = harness.repository
        let model: NativeCompanionWorker.Model = { _, _, _, _, _, _ in
            _ = try repository.requestTaskCancellation(id: reference.id)
            return NativeCompanionScriptedModel.call("water_bed", "{\"bed\":\"north\"}", id: "late")
        }
        do {
            if theseus { _ = try await NativeTheseusWorker.step(task, environment: harness.environment, model: model) }
            else { _ = try await NativeCompanionWorker.step(task, environment: harness.environment, model: model) }
            throw NativeTaskFixture.Failure.assertion("A stale reply cannot submit a call or deliver a result")
        } catch is CancellationError {}
        try require(harness.service.appliedCount == 0, "late work did not run")
    }
}
