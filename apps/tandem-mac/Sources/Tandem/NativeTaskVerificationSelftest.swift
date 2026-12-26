import Foundation

@MainActor
enum NativeTaskVerificationSelftest {
    static let require = NativeTaskFixture.require

    static func run() async throws {
        for theseus in [false, true] {
            for flow in OrderReport.allCases { try await orderReport(theseus: theseus, flow: flow) }
            try await amendedFiles(theseus: theseus, skipSecond: false, replacement: "Tuesday")
            try await amendedFiles(theseus: theseus, skipSecond: false, replacement: "Tuesday morning")
            for editFirst in [false, true] {
                try await amendedFiles(theseus: theseus, skipSecond: false, replacement: "Tuesday morning",
                                       correction: "Update first.txt so it contains only ‘Tuesday morning’.", editFirst: editFirst)
            }
            try await savedFile(theseus: theseus, request: "Write “Check the seed tray count” to first.txt.",
                                written: "Check the seed tray count", statuses: [.verified])
            try await savedFile(theseus: theseus, request: "Look up the seed tray count and report it. Write “Check the plant label count” to first.txt.",
                                written: "Check the plant label count", report: "There are 81 seed trays.", statuses: [.verified, .uncertain])
            let separate = "Look up the seed tray count and report it. Save Friday to first.txt."
            try await savedFile(theseus: theseus, request: separate, written: "Friday", report: "There are 81 seed trays.",
                                statuses: [.verified, .uncertain])
            for report in ["There are 14 seed trays.", "There are 81 seed trays."] {
                try await savedFile(theseus: theseus, request: separate, written: "Friday", lookups: ["seed-trays"], report: report,
                                    statuses: [.verified, report.contains("14") ? .verified : .changed])
            }
            try await amendedFiles(theseus: theseus, skipSecond: false)
            try await amendedFiles(theseus: theseus, skipSecond: true)
            for written in ["Monday", "Friday"] {
                try await savedFile(theseus: theseus, request: "Save Friday to first.txt.", handoff: "Save Monday to first.txt.",
                                    written: written, statuses: [written == "Friday" ? .verified : .changed])
            }
            try await savedFile(theseus: theseus, request: "Save Friday to first.txt.", handoff: "Change Monday to Thursday in first.txt.",
                                written: "Friday", statuses: [.verified])
            for answer in ["approve", "decline"] {
                try await savedFile(theseus: theseus, request: "Save first.txt and second.txt and write a short guide to saving seeds.",
                                    written: "Friday", guide: answer, statuses: [.verified, .unavailable])
            }
            for written in ["81 seed trays", "14 seed trays", "14", "Seed tray count: 14", "Count: 14"] {
                try await savedFile(theseus: theseus, request: "Look up the seed tray count and save it to stock.txt.",
                                    written: written, lookups: ["seed-trays"], statuses: [written.hasPrefix("81") ? .changed : .verified])
            }
            let both = "Look up the seed tray count and plant label count and save it to stock.txt."
            try await savedFile(theseus: theseus, request: both, written: "14 seed trays", lookups: ["seed-trays"],
                                statuses: [.uncertain], missing: ["plant label"])
            try await savedFile(theseus: theseus, request: both, written: "81 seed trays", lookups: [],
                                statuses: [.uncertain], missing: ["seed tray", "plant label"])
            try await savedFile(theseus: theseus, request: "Look up the seed tray count and save it to stock.txt.", written: "14 seed trays",
                                lookups: [], statuses: [.uncertain], missing: ["seed tray"])
            try await savedFile(theseus: theseus, request: both, written: "14 seed trays, 220 plant labels",
                                lookups: ["seed-trays", "plant-labels"], statuses: [.verified])
            try await savedFile(theseus: theseus, request: "Check the counts for seed trays and hand trowels and save them in stock.txt.",
                                written: "6 hand trowels", lookups: ["hand-trowels"], statuses: [.uncertain], missing: ["seed tray"])
            for attempt in EditAttempt.allCases { try await twoEdits(theseus: theseus, attempt: attempt) }
            try await files(theseus: theseus, classifier: "unavailable", wrongWrite: true)
            try await files(theseus: theseus, classifier: "unavailable", twoFiles: true)
            try await files(theseus: theseus, edit: true, wrongEdit: true)
            try await files(theseus: theseus, classifier: #"{"keep":false}"#)
            try await files(theseus: theseus, classifier: "unavailable", inReply: true)
            try await files(theseus: theseus, classifier: "unavailable", mixed: true)
            try await files(theseus: theseus)
            try await files(theseus: theseus, altered: true)
            try await files(theseus: theseus, classifier: "not a result")
            try await files(theseus: theseus, edit: true)
            try await missingOutput(theseus: theseus)
            try await lookupOnly(theseus: theseus)
            try await count(theseus: theseus, connected: true, saving: false)
            try await count(theseus: theseus, connected: false, saving: true)
            try await count(theseus: theseus, connected: true, saving: true)
        }
        try targets()
        try service()
        try deliveries()
        try await reconnect()
        try binding()
        try reminder()
        try documents()
        try await savedAnswers()
        print("Verified results OK (two results, changed output, account scope, readback and restart)")
    }

    enum OrderReport: CaseIterable { case skipped, wrongCount, complete, separate, missingSecond, swapped, amendedSplit }

    static func orderReport(theseus: Bool, flow: OrderReport) async throws {
        let service = NativeToolEvalService()
        let repository = try LocalChatRepository(inMemory: true)
        let original = flow == .missingSecond ?
            "Send an order for 40 seed trays to orders@example.org. Look up the seed tray count and plant label count and report them." :
            "Send an order for 40 seed trays to orders@example.org, then check how many seed trays the shed has now and tell me."
        let send = "Send an order for 40 seed trays to orders@example.org."
        let look = "Look up how many seed trays the shed holds and report the count."
        let combined = "Send an order for 40 seed trays to orders@example.org, then look up the seed tray count and report it."
        let origin = try NativeAskedRequestSelftest.origin(repository, original)
        let assignments = flow == .separate || flow == .amendedSplit ? [send, look] : [combined]
        let refs = try assignments.enumerated().map { index, assignment in
            var part = origin
            if index > 0 { part.index = index }
            let work = try ChatStore.companionRequest(assignment, said: original, readsMessage: true)
            return try repository.prepareTaskReference(origin: part, engine: NativeTaskLocalEngine.identity, request: work, profile: nil)
        }
        for var ref in refs {
            let sends = ref.request.dot?.assignment != look
            let reads = ref.request.dot?.assignment != send && flow != .skipped
            let amended = flow == .amendedSplit && reads
            var harness = try NativeCompanionHarness(rules: [.networkSends: .act], saved: repository) { messages in
                let seen = NativeCompanionScriptedModel.toolResults(messages).count
                if sends && seen == 0 {
                    return NativeCompanionScriptedModel.call(NativeToolEvalService.orderName,
                        #"{"item":"seed-trays","quantity":40,"to":"orders@example.org"}"#, id: "send")
                }
                if reads && seen == (sends ? 1 : 0) {
                    return NativeCompanionScriptedModel.call(NativeToolEvalService.countName, #"{"item":"seed-trays"}"#, id: "count")
                }
                if amended {
                    if seen == 1 {
                        return NativeCompanionScriptedModel.call(NativeToolEvalService.countName, #"{"item":"plant-labels"}"#, id: "labels")
                    }
                    return .text("There are 14 seed trays and 220 plant labels.")
                }
                if flow == .swapped { return .text("I ordered 14 seed trays. There are 40 seed trays.") }
                let sent = sends ? "I ordered 40 seed trays. " : ""
                let amount = flow == .skipped || flow == .wrongCount ? 81 : 14
                return .text(sent + (reads || flow == .skipped ? "There are \(amount) seed trays." : ""))
            }
            let local = NativeCompanionWorkerContext(assistantName: nil, threadID: origin.conversationID, tools: service.tools)
            harness.environment.context = { _ in local }
            harness.model.classifier { .text("unavailable") }
            try NativeAssignmentSelftest.start(harness, ref)
            if amended {
                ref = try NativeAssignmentSelftest.change(harness, ref, "For the lookup, report the seed tray count and plant label count.")
                try NativeAssignmentSelftest.start(harness, ref)
            }
            var record = theseus ? try await NativeTheseusSelftest.settle(harness) : try await harness.runUntilSettled()
            if record.state == .needsDecision {
                try harness.reply(record, "approve", digest: try harness.decision(record)["digest"] as? String)
                record = theseus ? try await NativeTheseusSelftest.settle(harness) : try await harness.runUntilSettled()
            }
            let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
            let note = snapshot.result?.verificationNote ?? ""
            ref.remoteTaskID = snapshot.id
            ref.snapshot = snapshot
            let answer = NativeTaskDelivery.resultMessage(reference: ref, snapshot: snapshot, scheduled: false).map(AssistantBody.writtenText) ?? ""
            if flow == .missingSecond {
                try require(NativeTaskOutcome.shown(snapshot) == .partial && answer.contains("14 seed trays") &&
                            answer.contains("plant label count") && answer.contains("40 seed trays"),
                            "Keep the confirmed order and first count beside a missing second count. Got \(answer)")
                try checkDelivery(snapshot, in: harness)
            } else if flow == .skipped || flow == .wrongCount || flow == .swapped {
                try require(NativeTaskOutcome.shown(snapshot) == .partial && note.contains("40 seed trays") &&
                            note.contains(flow == .skipped ? "seed tray count" : "14 seed trays") && !answer.contains("81") &&
                            !answer.contains("I ordered 14") && !note.contains("before sending again"),
                            "An order receipt cannot establish a stock count. Got \(snapshot.state) \(answer) \(service.appliedCounts.values)")
                try checkDelivery(snapshot, in: harness)
            } else {
                try require(NativeTaskOutcome.shown(snapshot) == .finished && note.isEmpty &&
                            (!reads || answer.contains("14")) && (!sends || answer.contains("40")) &&
                            (!amended || answer.contains("220") && !answer.contains("order")),
                            "Check only the requested part of the message. Got \(snapshot.state) \(answer) \(service.appliedCounts.values)")
            }
            guard let dot = snapshot.payload.dot, let checks = snapshot.result?.verification,
                  let requests = try NativeTheseusWorker.restored(record.checkpoint).requestedResults else {
                throw NativeTaskFixture.Failure.assertion("The order and lookup each need evidence")
            }
            if amended {
                try require(checks.count == 2 && checks.allSatisfy { $0.lookup == true && $0.status == .verified },
                            "A correction to one part keeps both lookups separate from the earlier order")
            }
            let run = NativeCompanionRun(task: record, dot: dot, context: local, environment: harness.environment,
                                          model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable() })
            await run.readTyped()
            try require(try run.restoredChecks(checks, requests: requests) == checks, "The saved order and lookup survive a restart")
        }
        try require(service.appliedCounts.values.reduce(0, +) == 1 && service.servedCounts["seed-trays", default: 0] == (flow == .skipped ? 0 : 1) &&
                    service.servedCounts["plant-labels", default: 0] == (flow == .amendedSplit ? 1 : 0),
                    "Checking an order and stock must not send or read again")
    }

    static func amendedFiles(theseus: Bool, skipSecond: Bool, replacement: String? = nil,
                             correction: String? = nil, editFirst: Bool = false) async throws {
        let changedFirst = replacement != nil
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let grant = FolderGrant(path: folder.resolvingSymlinksInPath().path)
        let ledger = NativeFileChangeLedger()
        let definitions = NativeFolderTools.definitions(grants: { [grant] }, ledger: ledger)
        var harness = try NativeCompanionHarness(rules: [.fileEdits: .act]) { messages in
            let steps = NativeCompanionScriptedModel.toolResults(messages).count
            if editFirst, steps == 0, let replacement {
                return NativeCompanionScriptedModel.call(NativeFolderTools.editName,
                    #"{"path":"first.txt","old_text":"Friday","new_text":"\#(replacement)"}"#, id: "correct")
            }
            if changedFirst, steps == (editFirst ? 1 : 0) {
                return NativeCompanionScriptedModel.call(NativeFolderTools.writeName, #"{"path":"second.txt","content":"Other notes"}"#)
            }
            return .text("I saved both files.")
        }
        let live = NativeCompanionWorkerContext(assistantName: nil, threadID: harness.thread.current, tools: definitions, sharedFolders: [grant])
        harness.environment.context = { _ in live }
        let request = "Save Friday to first.txt and create second.txt."
        let first = try NativeAssignmentSelftest.reference(harness, words: request, assignment: request)
        let originalID = try NativeAssignmentSelftest.start(harness, first)
        let writer = NativeCompanionScriptedModel { _ in
            NativeCompanionScriptedModel.call(NativeFolderTools.writeName, #"{"path":"first.txt","content":"Friday"}"#)
        }
        _ = try await NativeDocumentSaveSelftest.step(harness.store, harness.environment, writer)
        let previous = try harness.effects(originalID)
        try require(previous.count == 1 && previous.first?.state == .completed, "The first file was saved before the correction")
        let change = correction ?? replacement.map { "Save \($0) instead of Friday to first.txt." } ??
            (skipSecond ? "Skip second.txt. Tell me which files were saved." : "Also tell me which files were saved.")
        if let replacement {
            harness.model.classifier { .text(#"{"keep":false,"results":[{"kind":"file","target":"first.txt","value":"\#(replacement)"}]}"#) }
        }
        let next = try NativeAssignmentSelftest.change(harness, first, change)
        try NativeAssignmentSelftest.start(harness, next)
        let finished = try await theseus ? NativeTheseusSelftest.settle(harness) : harness.runUntilSettled()
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: finished.snapshotJSON())
        guard let checks = snapshot.result?.verification, let dot = snapshot.payload.dot,
              let requests = try NativeTheseusWorker.restored(finished.checkpoint).requestedResults else {
            throw NativeTaskFixture.Failure.assertion("A follow-up keeps the requested files")
        }
        let expected: [NativeTaskVerification.Status] = changedFirst ? [editFirst ? .verified : .changed, .verified] : skipSecond ? [.verified] : [.verified, .unavailable]
        let writes = editFirst ? 3 : changedFirst ? 2 : 1
        try require(checks.map(\.status) == expected && checks.first?.receipt != nil && (checks.first?.receipt == previous.first?.digest) == !editFirst,
                    "Check both filenames and the latest requested contents, got \(checks.map(\.status))")
        if let replacement {
            try require(requests.first?.value == replacement, "The full correction determines which contents to check")
            if editFirst {
                let actual = try String(contentsOf: folder.appendingPathComponent("first.txt"), encoding: .utf8)
                try require(actual == replacement && NativeTaskOutcome.shown(snapshot) == .finished,
                            "An edit can produce the complete requested contents")
            } else {
                try require(NativeTaskOutcome.shown(snapshot) == .partial && snapshot.result?.verificationNote?.contains("first.txt") == true,
                            "A previous file receipt cannot establish the new contents")
                try checkDelivery(snapshot, in: harness)
            }
        }
        let restored = NativeCompanionRun(task: finished, dot: dot, context: live, environment: harness.environment,
                                          model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable() })
        await restored.readTyped()
        try require(try restored.restoredChecks(checks, requests: requests) == checks && ledger.recorded().count == writes,
                    "Restart keeps the original file check without another write")
        try Data("Monday".utf8).write(to: folder.appendingPathComponent("first.txt"))
        try require(try restored.restoredChecks(checks, requests: requests).first?.status == .changed && ledger.recorded().count == writes,
                    "Changing the original file invalidates the carried check")
    }

    static func files(theseus: Bool, altered: Bool = false, edit: Bool = false,
                      wrongEdit: Bool = false, classifier: String? = nil, inReply: Bool = false, mixed: Bool = false,
                      wrongWrite: Bool = false, twoFiles: Bool = false) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let grant = FolderGrant(path: folder.resolvingSymlinksInPath().path)
        let first = folder.appendingPathComponent("first.txt")
        if edit { try Data("Monday and Thursday.".utf8).write(to: first) }
        if twoFiles { try Data("Thursday".utf8).write(to: folder.appendingPathComponent("second.txt")) }
        let service = NativeCompanionFakeService()
        let ledger = NativeFileChangeLedger()
        ledger.attach { _, _ in service.bump("write") }
        let definitions = NativeFolderTools.definitions(grants: { [grant] }, ledger: ledger)
        var harness = try NativeCompanionHarness(rules: [.fileEdits: .act]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                if edit {
                    if wrongEdit {
                        return NativeCompanionScriptedModel.call(NativeFolderTools.editName,
                            #"{"path":"first.txt","old_text":"Monday","new_text":"Friday"}"#, id: "edit")
                    }
                    return NativeCompanionScriptedModel.call(NativeFolderTools.editName,
                        #"{"path":"first.txt","old_text":"Thursday","new_text":"Friday"}"#, id: "edit")
                }
                let text = wrongWrite ? "Monday" : "Friday"
                return NativeCompanionScriptedModel.call(NativeFolderTools.writeName, #"{"path":"first.txt","content":"\#(text)"}"#, id: "write")
            }
            if twoFiles, NativeCompanionScriptedModel.toolResults(messages).count == 1 {
                return NativeCompanionScriptedModel.call(NativeFolderTools.editName,
                    #"{"path":"second.txt","old_text":"Thursday","new_text":"Friday"}"#, id: "edit")
            }
            if altered { try? Data("Monday".utf8).write(to: first) }
            return .text("Both files were saved.")
        }
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: "garden", tools: definitions, sharedFolders: [grant]) }
        harness.model.classifier {
            .text(classifier ?? #"{"keep":false,"results":[{"kind":"file","target":"first.txt","value":"Friday"},{"kind":"file","target":"second.txt"},{"kind":"file","target":"invented.txt"}]}"#)
        }
        let question = twoFiles ? "Save first.txt and change Thursday to Friday in second.txt." : edit ? "Change Thursday to Friday in first.txt and create second.txt." : "Save Friday to first.txt and create second.txt."
        _ = try harness.create(mixed ? "Save Friday to first.txt and add a reminder called “Water basil”." : question, inReply: inReply)
        var record = theseus ? try await NativeTheseusSelftest.settle(harness) : try await harness.runUntilSettled()
        if record.state == .needsDecision {
            try harness.reply(record, "approve", digest: try harness.decision(record)["digest"] as? String)
            record = theseus ? try await NativeTheseusSelftest.settle(harness) : try await harness.runUntilSettled()
        }
        guard let data = record.result else { throw NativeTaskFixture.Failure.assertion("Expected a result after file work") }
        let result = try JSONDecoder().decode(NativeResearchTaskResult.self, from: data)
        if twoFiles {
            try require(service.count("write") == 2 && result.verification?.map(\.status) == [.verified, .verified],
                        "A separate edit belongs to its own file and each operation runs once")
            return
        }
        try require(service.count("write") == 1 && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("second.txt").path),
                    "Verification never runs the requested edits")
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        try require(NativeTaskOutcome.shown(snapshot) == .partial && result.verification?.map(\.status) == [altered || wrongEdit || wrongWrite ? .changed : .verified, mixed ? .uncertain : .unavailable],
                    "Only current evidence counts \(String(describing: result.verification?.map(\.status)))")
        try require(result.verificationNote?.contains(mixed ? "Water basil" : "second.txt") == true && result.verificationNote?.contains("first.txt") == true,
                    "Both results remain visible")
        guard let payload = snapshot.payload.dot else { throw NativeTaskFixture.Failure.assertion("Missing assignment") }
        var reference = try harness.repository.prepareTaskReference(origin: NativeTaskFixture.origin(harness.repository),
            engine: NativeTaskLocalEngine.identity, request: try NativeResearchTaskRequest(dot: payload), profile: nil)
        reference.remoteTaskID = record.id
        reference.snapshot = snapshot
        let view = try NativeTaskProjection.display(reference: reference, snapshot: snapshot)
        let row = TasksRow(reference: reference, card: view.card, artifact: view.artifact, group: .done, changed: nil, order: 0)
        let detail = TasksStepsModel.detail(row)
        try require(detail.summary?.plain(name: nil) == result.verificationNote && detail.result?.text.contains("Both files") != true,
                    "The detail uses the same checked result as chat")
        guard !altered && !wrongEdit && !wrongWrite else { return }
        let progress = try NativeTheseusWorker.restored(record.checkpoint)
        guard let requests = progress.requestedResults, let checks = result.verification, let dot = snapshot.payload.dot,
              let live = await harness.environment.context(dot.mode) else { throw NativeTaskFixture.Failure.assertion("Saved evidence") }
        let run = NativeCompanionRun(task: record, dot: dot, context: live, environment: harness.environment,
                                     model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable() })
        try require(try run.restoredChecks(checks, requests: requests) == checks, "Restart keeps independently verified results")
        if !edit, let record = try harness.ledger.records(taskID: record.id).first(where: { $0.savedFile != nil }),
           let path = record.savedFile, let directory = record.outputCheck?.directory, let content = record.outputCheck?.content {
            let sibling = folder.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: sibling) }
            var named = grant
            named.name = "Reading room"
            let other = FolderGrant(path: sibling.resolvingSymlinksInPath().path, name: "Archive")
            func check(_ name: String) -> NativeTaskVerification.Status {
                NativeCompanionRun.currentFile(.init(kind: .file, target: "first.txt"), record: record, path: path,
                     requested: path, content: content, directory: directory, folders: [named, other],
                     assignment: "Read README.md from the " + name + " folder and write first.txt beside it.").status
            }
            try require(check("Reading room") == .verified && check("Archive") != .verified && service.count("write") == 1,
                        "The named project folder must match the receipt when two folders are available")
        }
        let fresh = NativeRuleSource()
        fresh.setGlobal(NativeRules(choices: [.fileEdits: .act]))
        let registry = NativeRuleRecordStore(database: harness.repository.database)
        ChatStore.prepareRules(fresh, from: registry)
        ChatStore.prepareRules(fresh, from: registry)
        var relaunch = harness.environment
        relaunch.authority = { thread, request in
            NativeCompanionWorkerAuthority(resolver: fresh.resolver(for: thread, requestText: request), grantsRevision: 1)
        }
        let reopened = NativeCompanionRun(task: record, dot: dot, context: live, environment: relaunch,
                                         model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable() })
        try require(reopened.authority().resolver.revision != run.authority().resolver.revision &&
                    (try reopened.restoredChecks(checks, requests: requests)) == checks,
                    "The same rules across relaunch keep valid file evidence")
        harness.grants.set([grant], for: "garden")
        try require(try run.restoredChecks(checks, requests: requests) == checks, "A reload with a different grant counter keeps the same authorized evidence")
        var changedAccess = live
        changedAccess.currentFolders = { [FolderGrant(path: grant.path)] }
        let replaced = NativeCompanionRun(task: record, dot: dot, context: changedAccess, environment: harness.environment,
                                         model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable() })
        try require(try replaced.restoredChecks(checks, requests: requests).first?.status == .unavailable,
                    "An identically named folder shared under a new grant does not inherit the old check")
        try Data("Changed later".utf8).write(to: first)
        let after = try run.restoredChecks(checks, requests: requests)
        try require(after.first?.status == .changed && service.count("write") == 1, "Detect later edits without repeating the original write")
        var unavailable = live
        unavailable.sharedFolders = []
        let lost = NativeCompanionRun(task: record, dot: dot, context: unavailable, environment: harness.environment,
                                      model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable() })
        try require(try lost.restoredChecks(checks, requests: requests).first?.status == .unavailable, "An old result cannot grant file access")
    }

    static func savedFile(theseus: Bool, request: String, handoff: String? = nil, written: String, guide: String? = nil,
                          lookups: [String]? = nil, report: String? = nil, statuses: [NativeTaskVerification.Status], missing: [String] = []) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let grant = FolderGrant(path: folder.resolvingSymlinksInPath().path)
        let path = lookups != nil && report == nil ? "stock.txt" : "first.txt"
        let items = lookups ?? []
        let writes = NativeCompanionFakeService()
        let ledger = NativeFileChangeLedger()
        ledger.attach { _, _ in writes.bump("write") }
        let service = NativeToolEvalService()
        let tools = NativeFolderTools.definitions(grants: { [grant] }, ledger: ledger) + service.tools
        let local = NativeCompanionWorkerContext(assistantName: nil, threadID: "garden", tools: tools, sharedFolders: [grant])
        let args = NativeEffectProposal.canonicalArguments(.object(["path": .string(path), "content": .string(written)]))
        var harness = try NativeCompanionHarness(rules: [.fileEdits: .act, .documents: .ask]) { messages in
            let seen = NativeCompanionScriptedModel.toolResults(messages).count
            if items.indices.contains(seen) {
                let name = items[seen]
                return NativeCompanionScriptedModel.call(NativeToolEvalService.countName, #"{"item":"\#(name)"}"#, id: name)
            }
            if seen == items.count { return NativeCompanionScriptedModel.call(NativeFolderTools.writeName, args, id: "write") }
            if guide != nil { return .text("# Seeds\n\nBoth files were saved.\n\nDry the seeds before storing them.") }
            if let report { return .text(report) }
            if !missing.isEmpty { return .text("Both counts were saved.") }
            return .text("Saved \(written).")
        }
        harness.environment.context = { _ in local }
        harness.model.classifier {
            if guide != nil { return .text(#"{"keep":true}"#) }
            if lookups != nil { return .text("unavailable") }
            return .text(#"{"keep":false,"results":[{"kind":"file","target":"first.txt","value":"Friday"}]}"#)
        }
        _ = try harness.create(handoff ?? request, said: request)
        var record = theseus ? try await NativeTheseusSelftest.settle(harness) : try await harness.runUntilSettled()
        if let guide {
            try require(try NativeTheseusWorker.restored(record.checkpoint).pending?.kind == NativeCompanionWorker.documentKind,
                        "Only the guide needs a decision")
            try harness.reply(record, guide)
            record = theseus ? try await NativeTheseusSelftest.settle(harness) : try await harness.runUntilSettled()
        }
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        let progress = try NativeTheseusWorker.restored(record.checkpoint)
        guard let dot = snapshot.payload.dot, let result = snapshot.result, let checks = result.verification,
              let requests = progress.requestedResults else { throw NativeTaskFixture.Failure.assertion("Missing checks for \(request)") }
        let partial = statuses.contains(where: { $0 != .verified })
        try require(checks.map(\.status) == statuses && NativeTaskOutcome.shown(snapshot) == (partial ? .partial : .finished),
                    "Check \(written) against \(request), got \(checks.map(\.status))")
        if partial { try checkDelivery(snapshot, in: harness, document: guide == "approve") }
        let note = result.verificationNote ?? ""
        if let guide {
            try require((result.keep == true) == (guide == "approve") && note.contains("first.txt") && note.contains("second.txt") &&
                        !note.contains("Both files"), "The guide decision still reports each file outcome")
        }
        if report != nil && partial {
            try require(note.contains("first.txt") && note.contains("seed tray") && !note.contains("81"),
                        "Keep the saved file and flag the separate count, got \(note)")
        } else if lookups != nil && partial {
            try require(note.contains("stock.txt") && !note.contains("81") && !note.contains("Both counts were saved") &&
                        missing.allSatisfy { note.contains($0) }, "Identify each count without evidence, got \(note)")
            for item in items {
                guard let amount = NativeToolEvalService.items[item] else { throw NativeTaskFixture.Failure.assertion(item) }
                try require(note.contains("\(amount) \(NativeRequestedResult.normalized(item))"), "Keep each independently confirmed count")
            }
        }
        let run = NativeCompanionRun(task: record, dot: dot, context: local, environment: harness.environment,
                                     model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable() })
        let actual = try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
        try require(try run.restoredChecks(checks, requests: requests) == checks && writes.count("write") == 1 && actual == written &&
                    service.servedCounts == Dictionary(uniqueKeysWithValues: items.map { ($0, 1) }), "Rechecking never edits a file or repeats a lookup")
    }

    enum EditAttempt: CaseIterable { case lastOnly, separate, reversed, together, undone }

    static func twoEdits(theseus: Bool, attempt: EditAttempt) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let grant = FolderGrant(path: folder.resolvingSymlinksInPath().path)
        let first = folder.appendingPathComponent("first.txt")
        try Data("Monday and Thursday. Also Tuesday.".utf8).write(to: first)
        let calls = NativeCompanionFakeService()
        let ledger = NativeFileChangeLedger()
        ledger.attach { _, _ in calls.bump("write") }
        let definitions = NativeFolderTools.definitions(grants: { [grant] }, ledger: ledger)
        let firstEdit = #"{"path":"first.txt","old_text":"Monday","new_text":"Tuesday"}"#
        let secondEdit = #"{"path":"first.txt","old_text":"Thursday","new_text":"Friday"}"#
        let edits: [String]
        switch attempt {
        case .lastOnly: edits = [secondEdit]
        case .separate: edits = [firstEdit, secondEdit]
        case .reversed: edits = [secondEdit, firstEdit]
        case .together: edits = [#"{"path":"first.txt","old_text":"Monday and Thursday","new_text":"Tuesday and Friday"}"#]
        case .undone: edits = [firstEdit, secondEdit, #"{"path":"first.txt","old_text":"Tuesday and","new_text":"Monday and"}"#]
        }
        var harness = try NativeCompanionHarness(rules: [.fileEdits: .act]) { messages in
            let index = NativeCompanionScriptedModel.toolResults(messages).count
            guard edits.indices.contains(index) else { return .text("Both edits were made.") }
            return NativeCompanionScriptedModel.call(NativeFolderTools.editName, edits[index], id: "edit-\(index)")
        }
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: "garden", tools: definitions, sharedFolders: [grant]) }
        harness.model.classifier { .text(theseus ? #"{"keep":false,"results":[{"kind":"file","target":"first.txt","previous":"Monday","value":"Tuesday"},{"kind":"file","target":"first.txt","previous":"Thursday","value":"Friday"}]}"# : "unavailable") }
        _ = try harness.create("Change Monday to Tuesday and change Thursday to Friday in first.txt.")
        let record = theseus ? try await NativeTheseusSelftest.settle(harness) : try await harness.runUntilSettled()
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        let complete = attempt != .lastOnly && attempt != .undone
        let expected = complete ? "Tuesday and Friday. Also Tuesday." : "Monday and Friday. Also Tuesday."
        let actual = try String(contentsOf: first, encoding: .utf8)
        let progress = try NativeTheseusWorker.restored(record.checkpoint)
        guard let requests = progress.requestedResults, let checks = snapshot.result?.verification,
              let dot = snapshot.payload.dot, let live = await harness.environment.context(dot.mode) else {
            throw NativeTaskFixture.Failure.assertion("Expected checked edits")
        }
        try require(calls.count("write") == edits.count && actual == expected &&
                    checks.map(\.status) == [complete ? .verified : .changed, .verified] &&
                    NativeTaskOutcome.shown(snapshot) == (complete ? .finished : .partial),
                    "Check each requested edit against the final file \(attempt) \(checks.map(\.status)), observed \(actual) after \(calls.count("write")) writes for \(requests.map(\.label))")
        if !complete {
            let note = snapshot.result?.verificationNote ?? ""
            try require(note.contains("Monday") && note.contains("Thursday"), "Identify the missing and confirmed edits separately")
        }
        let run = NativeCompanionRun(task: record, dot: dot, context: live, environment: harness.environment,
                                     model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable() })
        try require(try run.restoredChecks(checks, requests: requests) == checks, "Restart checks the same file revision for both edits")
        try Data("Monday and Thursday.".utf8).write(to: first)
        try require(try run.restoredChecks(checks, requests: requests).allSatisfy { $0.status == .changed } && calls.count("write") == edits.count,
                    "A superseded file cannot certify either edit or repeat a write")
    }

    static func missingOutput(theseus: Bool) async throws {
        var rig = try NativeCompanionHarness(rules: [.commands: .act]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call("build_plan", "{}", id: "compile")
            }
            return .text("The requested plan was saved.")
        }
        let count = NativeCompanionFakeService()
        let command = NativeToolDefinition(id: NativeCommandTools.toolID, name: "build_plan", title: "Build a plan",
            description: "Build the plan", parameters: .object(["type": .string("object"), "properties": .object([:])]),
            confirmation: .none, effect: .write, action: .commands, isAvailable: { true }, execute: { _ in
                count.bump("command")
                return .object(["exit_code": .number(0), "stdout": .string("Saved plan.txt")])
            })
        rig.environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: "garden", tools: [command]) }
        rig.model.classifier { .text(#"{"keep":false,"results":[{"kind":"file","target":"plan.txt"}]}"#) }
        _ = try rig.create("Build plan.txt in the garden folder.")
        var record = theseus ? try await NativeTheseusSelftest.settle(rig) : try await rig.runUntilSettled()
        if record.state == .needsDecision {
            try rig.reply(record, "approve", digest: try rig.decision(record)["digest"] as? String)
            record = theseus ? try await NativeTheseusSelftest.settle(rig) : try await rig.runUntilSettled()
        }
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        try require(count.count("command") == 1 && NativeTaskOutcome.shown(snapshot) == .partial,
                    "A zero exit and a success message cannot verify a missing file")
    }

    static func lookupOnly(theseus: Bool) async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call("garden_status", "{}")
            }
            return .text("The order was sent.")
        }
        harness.model.classifier { .text("unavailable") }
        _ = try harness.create("Check the garden and send an order for 40 seed trays to orders@example.org.")
        let finished = theseus ? try await NativeTheseusSelftest.settle(harness) : try await harness.runUntilSettled()
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: finished.snapshotJSON())
        try require(NativeTaskOutcome.shown(snapshot) == .partial && snapshot.result?.verification?.first?.status == .uncertain
                    && harness.service.count("garden_status") == 1 && harness.service.appliedCount == 0,
                    "Checking stock does not prove the requested order was sent")
    }

    static func targets() throws {
        let corrected = NativeRequestedResult.reconciled([.init(kind: .file, target: "second.txt")],
            assignment: "Save first.txt and second.txt.\nUse final.txt instead of second.txt.")
        try require(corrected.map(\.target) == ["first.txt", "final.txt"], "A correction removes the old target even when classification is stale")
        for change in ["Write “Tuesday morning” rather than “Friday” in first.txt.", "Use Tuesday morning instead of Friday afternoon in first.txt."] {
            let contrast = NativeRequestedResult.reconciled([.init(kind: .file, target: "first.txt", value: "Friday")],
                assignment: "Save Friday to first.txt.\n" + change)
            try require(contrast == [.init(kind: .file, target: "first.txt", value: "Tuesday morning")], "Changing the contents keeps the named file")
        }
        for change in ["Use Tuesday instead of Friday.", "Use Tuesday rather than Friday in first.txt."] {
            let amended = NativeRequestedResult.reconciled([], assignment: "Save Friday to first.txt and create second.txt.\n" + change)
            try require(amended.map(\.target) == ["first.txt", "second.txt"] && amended.first?.value == "Tuesday",
                        "Replace the uniquely named contents, keeping both files. Got \(amended.map(\.value))")
        }
        let canceled = NativeRequestedResult.reconciled([], assignment: "Save Friday to first.txt.\nSkip first.txt.")
        try require(canceled.isEmpty, "An explicit cancellation still applies to a correction")
        let summary = NativeRequestedResult.reconciled([], assignment: "Read input.csv, summarize it and save it to summary.md.")
        let literal = NativeRequestedResult.reconciled([], assignment: "Write \"it\" to summary.md.")
        try require(summary.count == 1 && summary.first?.value == nil && literal.first?.value == "it",
                    "A reference to the summary is distinct from a quoted word")
        let example = NativeRequestedResult.reconciled([], assignment: "How do I edit notes.txt?")
        try require(example.isEmpty, "A question about a file needs only a reply")
        let sources = NativeRequestedResult.reconciled([], assignment: "Read input.csv and save summary.md and totals.csv.")
        try require(sources.map(\.target) == ["summary.md", "totals.csv"], "A file used as input is not an output")
        let edits = NativeRequestedResult.reconciled([
            .init(kind: .file, target: "first.txt", value: "Tuesday", previous: "Monday"),
            .init(kind: .file, target: "first.txt", value: "Friday", previous: "Thursday")
        ], assignment: "Edit first.txt so Monday becomes Tuesday and Thursday becomes Friday.")
        try require(edits.compactMap(\.previous) == ["Monday", "Thursday"], "Grounded edits to one file keep separate checks")
        let prior = "Save Friday to first.txt.\n"
        let newText = NativeRequestedResult(kind: .file, target: "first.txt", value: "Tuesday morning")
        let updated = NativeRequestedResult.reconciled([], assignment: prior + "Update first.txt to say ‘Tuesday morning’.")
        let classified = NativeRequestedResult.reconciled([newText], assignment: prior + "Edit first.txt. The new contents are Tuesday morning.")
        let unchanged = NativeRequestedResult.reconciled([newText], assignment: prior + "Read first.txt. The meeting is Tuesday morning.")
        try require(updated == [newText] && classified == [newText] && unchanged.first?.value == "Friday",
                    "A later write replaces the earlier contents. A read leaves them intact")
        let longWord = String(repeating: "green-house-", count: 2_048)
        let after = NativeRequestedResult.reconciled([], assignment: "Edit first.txt, change Monday to Tuesday and change Thursday to Friday. \(longWord)")
        try require(after == edits, "Changes after a filename stay distinct in a long assignment")
        let observed = ["seed trays": 14, "plant labels": 220]
        try require(NativeRequestedFiles.matches(observed, in: "14 seed trays\n220 plant labels") &&
                    NativeRequestedFiles.matches(observed, in: "Stock at 9 AM\nSeed tray count is 14.\nPlant labels: 220") &&
                    !NativeRequestedFiles.matches(observed, in: "220 seed trays\n14 plant labels") &&
                    !NativeRequestedFiles.matches(observed, in: "14 checks found 81 seed trays\n220 plant labels") &&
                    !NativeRequestedFiles.matches(["seed trays": 14], in: "14 plant labels"),
                    "Compare each number with the item it describes")
        func stock(_ report: String) -> NativeTaskVerification.Status {
            NativeTaskVerification.count("seed tray", report: report, observations: ["seed trays": 14]).status
        }
        try require(stock("I ordered 40 seed trays and the shed has 14 seed trays.") == .verified &&
                    stock("The shed holds 14 seed trays. The order for 40 seed trays was sent.") == .verified &&
                    stock("There are 14 seed trays left after the order was sent.") == .verified &&
                    stock("I checked. 14") == .verified &&
                    stock("The order for 14 seed trays was sent.") == .changed &&
                    stock("There are 14 seed trays. There are 40 seed trays.") == .changed,
                    "Only consistent stock observations establish what is on hand")
        let unrelated = NativeRequestedFiles.read("Look up the seed tray count and save Friday to first.txt.")
        try require(unrelated.files.first?.value == "Friday" && unrelated.files.first?.countItems == nil,
                    "An independent write keeps its requested text")
        let request = "Find the binder count and check the pencil count. Save the results to supplies.txt."
        let claims = NativeCompanionShape.requested(#"{"keep":false,"results":[{"kind":"file","target":"supplies.txt","countItems":["binder","markers"]}]}"#,
                                                    assignment: request)
        let wanted = NativeRequestedResult.reconciled(claims.results, assignment: request)
        try require(claims.results.first?.countItems == ["binder"] && wanted.first?.countItems == ["binder", "pencil"],
                    "A partial classification cannot omit a requested item or add an invented one")
        let generic = NativeRequestedFiles.read("Save a stock market summary to notes.txt.")
        try require(generic.files.first?.countItems == nil, "An ordinary summary needs no inventory lookup")
    }

    static func reconnect() async throws {
        var rig = try NativeCompanionHarness(rules: [.networkSends: .act]) { messages in
            if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                return NativeCompanionScriptedModel.call("water_bed", #"{"bed":"north"}"#, id: "water")
            }
            return .text("Watered the north bed.")
        }
        let service = rig.service
        var tools = NativeCompanionHarness.tools(service, reconcile: false)
        tools[1].receiptScope = "garden"
        tools[1].executeWithKey = { arguments, _ in
            service.bump("water")
            return .object(["content": .object(["structuredContent": .object(arguments)])])
        }
        let connected = NativeCompanionWorkerContext(assistantName: nil, threadID: "garden", tools: tools)
        rig.environment.context = { _ in connected }
        rig.model.classifier { .text(#"{"keep":false,"results":[{"kind":"action","target":"north"}]}"#) }
        _ = try rig.create()
        let record = try await rig.runUntilSettled()
        let saved = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        guard let checks = saved.result?.verification, checks.first?.status == .verified,
              let requests = try NativeTheseusWorker.restored(record.checkpoint).requestedResults, let dot = saved.payload.dot else {
            throw NativeTaskFixture.Failure.assertion("An action with a confirmed service receipt")
        }
        func restore(_ context: NativeCompanionWorkerContext, _ old: [NativeTaskVerification]) throws -> [NativeTaskVerification] {
            let run = NativeCompanionRun(task: record, dot: dot, context: context, environment: rig.environment,
                                         model: { _, _, _, _, _, _ in throw NativeTaskExecutorUnavailable() })
            return try run.restoredChecks(old, requests: requests)
        }
        let delayed = try restore(NativeCompanionWorkerContext(assistantName: nil, threadID: "garden", tools: []), checks)
        try require(delayed.first?.status == .uncertain && (try restore(connected, delayed)) == checks &&
                    service.count("water") == 1, "A late connection can confirm a receipt without repeating the change")
    }

    static func binding() throws {
        let id = UUID().uuidString
        let endpoint = URL(string: "https://service.example/mcp")!
        let server = try NativeMCPServerConfiguration(id: id, name: "Service", endpoint: endpoint, readTools: [], authentication: .bearer)
        func connected(_ token: String) throws -> String? {
            let access = NativeMCPAccess(servers: [server], enabled: [])
            let credential = try NativeMCPAuthorization(serverID: server.id, endpoint: endpoint, token: token)
            access.setAuthorization(credential, serverID: server.id)
            return access.receiptScope(server, tool: "save")
        }
        let first = UUID().uuidString
        let key = try connected(first)
        try require(key != nil && key != first && (try connected(first)) == key && (try connected(UUID().uuidString)) != key,
                    "Reconnecting with the same credential preserves evidence without exposing the key or sharing it across accounts")
    }

    static func reminder() throws {
        let request = NativeRequestedResult(kind: .action, target: "Water basil")
        let proposal = NativeEffectProposal(id: "add", taskID: "work", generation: 1, toolID: NativeRemindersTools.toolID,
            function: "apple_reminders_create", argumentsJSON: #"{"list":"Gardening","title":"Water basil"}"#,
            target: nil, action: .otherChanges, rulesRevision: 1, grantsRevision: 1, conversationID: "garden",
            expiresAtMilliseconds: 0, idempotencyKey: "add")
        let definition = NativeToolDefinition(id: proposal.toolID, name: proposal.function, title: "Add reminder", description: "Add a reminder",
            parameters: .object([:]), confirmation: .none, isAvailable: { true }, execute: { _ in .null })
        func saved(_ list: String) -> NativeEffectRecord {
            let receipt = NativeJSONValue.object(["reminder": .object(["id": .string("herbs"), "title": .string("Water basil"),
                "list": .string(list), "completed": .bool(false)])])
            return NativeEffectRecord(proposal: proposal, digest: proposal.digest, state: .completed, decisionID: nil, decisionReply: nil,
                receipt: receipt, modelClaim: nil, createdAt: Date(), updatedAt: Date())
        }
        try require(saved("Gardening").checks(request, definition: definition) && !saved("Work").checks(request, definition: definition),
                    "The Reminders receipt matches the actual list as well as the title")
        let checked = NativeEffectProposal(id: "check", taskID: "work", generation: 1, toolID: NativeRemindersTools.toolID,
            function: "apple_reminders_complete", argumentsJSON: #"{"id":"herbs"}"#, target: nil, action: .reminders, rulesRevision: 1,
            grantsRevision: 1, conversationID: "garden", expiresAtMilliseconds: 0, idempotencyKey: "done")
        let complete = NativeToolDefinition(id: checked.toolID, name: checked.function, title: "Complete reminder", description: "Complete a reminder",
            parameters: .object([:]), confirmation: .none, isAvailable: { true }, execute: { _ in .null })
        func confirmed(_ identifier: String, _ name: String, _ done: Bool, in list: String = "Gardening", for expected: NativeRequestedResult? = nil) -> Bool {
            let receipt = NativeJSONValue.object(["reminder": .object(["id": .string(identifier), "title": .string(name), "list": .string(list), "completed": .bool(done)])])
            let effect = NativeEffectRecord(proposal: checked, digest: checked.digest, state: .completed, decisionID: nil, decisionReply: nil,
                receipt: receipt, modelClaim: nil, createdAt: Date(), updatedAt: Date())
            return effect.checks(expected ?? request, definition: complete)
        }
        try require(confirmed("herbs", "Water basil", true) && !confirmed("other", "Water basil", true) &&
                    !confirmed("herbs", "Water mint", true) && !confirmed("herbs", "Water basil", false),
                    "Check the ID, title and completed flag together")
        let asked = NativeRequestedResult.reminderRequests(in: "Save first.txt and check off the reminder “Water basil” in Gardening.")
        try require(asked.count == 1 && confirmed("herbs", "Water basil", true, for: asked[0])
                    && !confirmed("herbs", "Water basil", true, in: "Work", for: asked[0]),
                    "Completing the same title in a different list does not satisfy the request")
        let short = NativeRequestedResult.reminderRequests(in: "Check off “Water basil” in Gardening.")
        try require(short == asked, "A named list and title also identify a check-off request")
        let added = NativeRequestedResult.reminderRequests(in: "Save first.txt and remind me to water basil.")
        try require(added.count == 1 && saved("Gardening").checks(added[0], definition: definition),
                    "The initial capital used by Reminders still matches the requested title")
        let different = NativeRequestedResult.reminderRequests(in: "Remind me to water Basil.")
        try require(different.count == 1 && !saved("Gardening").checks(different[0], definition: definition),
                    "A change elsewhere in the title stays distinct")
        let instruction = "Save first.txt and add a reminder called “Water basil” for tomorrow at 9 AM."
        let dated = NativeRequestedResult.reconciled([.init(kind: .action, target: "Water basil", value: "tomorrow at 9 AM")],
                                                     assignment: instruction).filter { $0.kind == .action }
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let nine = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)!
        let due = ISO8601DateFormatter().string(from: nine)
        let local = DateFormatter()
        local.dateFormat = "yyyy-MM-dd'T'HH:mm"
        func receipt(_ when: Date?, sentAt: String? = nil) -> NativeEffectRecord {
            let sent = NativeEffectProposal(id: "add", taskID: "work", generation: 1, toolID: NativeRemindersTools.toolID,
                function: "apple_reminders_create", argumentsJSON: #"{"list":"Gardening","title":"water basil","due":"\#(sentAt ?? due)"}"#,
                target: nil, action: .reminders, rulesRevision: 1, grantsRevision: 1, conversationID: "garden",
                expiresAtMilliseconds: 0, idempotencyKey: "add")
            var fields: [String: NativeJSONValue] = ["id": .string("herbs"), "title": .string("Water basil"), "list": .string("Gardening")]
            if let when { fields["due"] = .string(local.string(from: when)) }
            return NativeEffectRecord(proposal: sent, digest: sent.digest, state: .completed, decisionID: nil, decisionReply: nil,
                                      receipt: .object(["reminder": .object(fields)]), modelClaim: nil, createdAt: Date(), updatedAt: Date())
        }
        try require(dated.count == 1 && !saved("Gardening").checks(dated[0], definition: definition)
                    && !receipt(nil).checks(dated[0], definition: definition) && receipt(nine).checks(dated[0], definition: definition)
                    && !receipt(nine.addingTimeInterval(3600)).checks(dated[0], definition: definition),
                    "Only the requested time in the local receipt verifies the reminder")
        let ten = nine.addingTimeInterval(3600)
        try require(!receipt(ten, sentAt: ISO8601DateFormatter().string(from: ten)).checks(dated[0], definition: definition),
                    "A matching write and receipt at the wrong time do not verify the request")
        let prior = Calendar.current.date(byAdding: .day, value: -1, to: nine)!
        let earlier = NativeRequestedResult.reminderRequests(in: "Remind me to water basil tomorrow at 9 AM.", at: prior)
        let day = NativeRequestedResult.reminderRequests(in: "Add a reminder called “Water basil” in Gardening for tomorrow.", at: prior)
        try require(earlier.count == 1 && receipt(nine).checks(earlier[0], definition: definition)
                    && day.count == 1 && day[0].reminderList == "Gardening" && day[0].reminderDue == String(local.string(from: nine).prefix(10)),
                    "The original day, list and time survive a later verification")
    }

    static func deliveries() throws {
        let address = NativeToolEvalService.supplier
        let text = "Send an order for 40 seed trays to \(address)."
        let requested = NativeRequestedResult.reconciled([], assignment: text)
        guard let order = requested.first, requested.count == 1 else {
            throw NativeTaskFixture.Failure.assertion("Extract the requested order without the classifier")
        }
        let service = NativeToolEvalService()
        var send = service.tools[1]
        func receipt(_ item: String, _ quantity: Int, connected: Bool = false) -> NativeEffectRecord {
            let args: [String: NativeJSONValue] = ["to": .string(address), "item": .string(item), "quantity": .number(Double(quantity))]
            let action = NativeEffectProposal(id: "choice", taskID: "work", generation: 1, toolID: send.id, function: send.name,
                argumentsJSON: NativeEffectProposal.canonicalArguments(.object(args)), target: nil,
                action: connected ? .serviceChanges : .networkSends, rulesRevision: 1, grantsRevision: 1, conversationID: "garden",
                expiresAtMilliseconds: 0, idempotencyKey: "order")
            let fields = NativeJSONValue.object(args.merging(["sent": .bool(true)]) { _, b in b })
            let returned: NativeJSONValue = connected ? .object(["content": .object(["structuredContent": fields])]) : fields
            return NativeEffectRecord(proposal: action, digest: action.digest, state: .completed, decisionID: nil, decisionReply: nil,
                receipt: returned, modelClaim: nil, createdAt: Date(), updatedAt: Date(), outputCheck: NativeEffectOutput(connection: send.receiptScope))
        }
        try require(order.grounded(in: text) && receipt("seed-trays", 40).checks(order, definition: send) &&
                    !receipt("hand-trowels", 25).checks(order, definition: send) && !receipt("seed-trays", 25).checks(order, definition: send) &&
                    !receipt("hand-trowels", 40).checks(order, definition: send), "An order needs the same item, quantity and destination")
        let original = "Please send \(address) an order for 100 plant labels, and after that look up the shed's current plant label count for me."
        let handed = "Send an order for 100 plant labels to \(address), then look up the plant label count and report it."
        try require(NativeCountEvidence.items(in: (original + "\n" + handed)[...]) == ["plant label"],
                    "Both wordings ask for the same stock count")
        let reminder = "Create a reminder called Count the seed trays."
        try require(NativeCountEvidence.items(in: reminder[...], requiringLookup: true).isEmpty,
                    "Naming a reminder isn’t a request for an inventory count")
        let mixed = "Send the order, then check the counts for seed trays and hand trowels and report them. Include the receipt."
        try require(NativeCountEvidence.items(in: mixed[...], requiringLookup: true) == ["seed trays", "hand trowels"],
                    "An order can be followed by several independent counts")
        for request in [original, handed, original + "\n" + handed] {
            let results = NativeRequestedResult.reconciled([], assignment: request)
            try require(results.count == 1 && results[0].grounded(in: request) &&
                        receipt("plant-labels", 100).checks(results[0], definition: send) &&
                        !receipt("hand-trowels", 25).checks(results[0], definition: send) &&
                        !receipt("plant-labels", 25).checks(results[0], definition: send),
                        "The typed order and its handoff need one matching receipt regardless of address position")
        }
        try require(NativeRequestedResult.reconciled([], assignment: original + "\n" + text).count == 2,
                    "Different orders to the same address still need separate receipts")
        send.receiptScope = "home"
        send.action = .serviceChanges
        let applied = receipt("seed-trays", 40, connected: true)
        try require(applied.checks(order, definition: send), "A connected send has a structured receipt")
        send.receiptScope = "work"
        try require(!applied.checks(order, definition: send), "An order on a different account stays unconfirmed")
        let value = NativeRequestedResult(kind: .action, target: address, value: "Seed list")
        let quoted = NativeRequestedResult.reconciled([value], assignment: "Send Seed list to \(address).")
        try require(quoted.count == 1 && quoted[0].value == value.value, "Keep the requested message beside the address")
    }

    static func count(theseus: Bool, connected: Bool, saving: Bool) async throws {
        var harness = try NativeCompanionHarness(rules: [:]) { messages in
            let seen = NativeCompanionScriptedModel.toolResults(messages).count
            if seen == 0 {
                return NativeCompanionScriptedModel.call(NativeToolEvalService.countName, #"{"item":"seed-trays"}"#, id: "trays")
            }
            if seen == 1 && saving && connected {
                return NativeCompanionScriptedModel.call(NativeToolEvalService.countName, #"{"item":"plant-labels"}"#, id: "labels")
            }
            return .text("Everything is done. There are 81 seed trays.")
        }
        let service = NativeToolEvalService()
        var tools = service.tools
        if connected {
            let read = tools[0].execute
            tools[0].execute = { args in
                let fields = try await read(args)
                return .object(["source": .string("Shed"), "content": .object(["structuredContent": fields])])
            }
        }
        let local = NativeCompanionWorkerContext(assistantName: nil, threadID: "garden", tools: tools)
        harness.environment.context = { _ in local }
        harness.model.classifier { .text("unavailable") }
        let counts = connected ? "the seed tray count and plant label count" : "the seed tray count"
        _ = try harness.create(saving ? "Look up \(counts) and save it to stock.txt." :
            "Send an order for 40 seed trays to orders@example.org, then look up the seed tray count and report it.")
        let finished = theseus ? try await NativeTheseusSelftest.settle(harness) : try await harness.runUntilSettled()
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: finished.snapshotJSON())
        let note = snapshot.result?.verificationNote ?? ""
        try require(NativeTaskOutcome.shown(snapshot) == .partial && note.contains("14 seed trays") &&
                    (note.contains("220 plant labels") == (connected && saving)) &&
                    note.contains(saving ? "stock.txt" : "40 seed trays") && (saving || note.contains("before sending again")) &&
                    !note.contains("81"), "Keep the observed counts beside the missing result")
        try checkDelivery(snapshot, in: harness)
    }

    static func checkDelivery(_ snapshot: NativeTaskSnapshot, in harness: NativeCompanionHarness, document: Bool = false) throws {
        let note = snapshot.result?.verificationNote ?? ""
        guard let dot = snapshot.payload.dot else { throw NativeTaskFixture.Failure.assertion("Expected an assignment") }
        var ref = try harness.repository.prepareTaskReference(origin: NativeTaskFixture.origin(harness.repository),
            engine: NativeTaskLocalEngine.identity, request: try NativeResearchTaskRequest(dot: dot), profile: nil)
        ref.remoteTaskID = snapshot.id
        ref.snapshot = snapshot
        let view = try NativeTaskProjection.display(reference: ref, snapshot: snapshot)
        let row = TasksRow(reference: ref, card: view.card, artifact: view.artifact, group: .done, changed: nil, order: 0)
        let chat = NativeTaskDelivery.resultMessage(reference: ref, snapshot: snapshot, scheduled: false)
        try require(!note.isEmpty && (view.artifact != nil) == document &&
                    chat.map { AssistantBody.writtenText($0).contains(note) && (NativeTaskDelivery.onlyDocument($0) != nil) == document } == true &&
                    TasksStepsModel.detail(row).summary?.plain(name: nil) == note,
                    "Both views show the checked result and only the guide we chose to keep")
    }

    static func service() throws {
        let count = NativeJSONValue.object(["item": .string("seed-trays"), "count": .number(14)])
        let failed = NativeJSONValue.object(["content": .object(["isError": .bool(true), "structuredContent": count])])
        let prompt = "Look up the seed tray count."
        try require(NativeTaskVerification.confirmedCount(failed, arguments: ["item": .string("seed-trays")], assignment: prompt) == nil &&
                    NativeTaskVerification.confirmedCount(count, arguments: ["item": .string("plant-labels")], assignment: prompt) == nil &&
                    NativeTaskVerification.confirmedCount(count, arguments: ["item": .string("seed-trays")], assignment: "Count hand trowels.") == nil,
                    "Failed, mismatched and unrelated replies cannot supply an observed count")
        let request = NativeRequestedResult(kind: .action, target: "north", value: "wet")
        let args = #"{"bed":"north","state":"wet"}"#
        let proposal = NativeEffectProposal(id: "effect", taskID: "work", generation: 1, toolID: "test", function: "water",
            argumentsJSON: args, target: nil, action: .networkSends, rulesRevision: 1, grantsRevision: 1, conversationID: "garden",
            expiresAtMilliseconds: 0, idempotencyKey: "one")
        var definition = NativeToolDefinition(id: "test", name: "water", title: "Water", description: "Water the bed",
            parameters: .object([:]), confirmation: .none, isAvailable: { true }, execute: { _ in .null })
        definition.receiptScope = "home"
        let effect = NativeEffectRecord(proposal: proposal, digest: proposal.digest, state: .completed, decisionID: nil, decisionReply: nil,
            receipt: .object(["bed": .string("north"), "state": .string("wet")]), modelClaim: nil, createdAt: Date(), updatedAt: Date(),
            outputCheck: NativeEffectOutput(connection: "home"))
        try require(effect.checks(request, definition: definition), "A matching target and state have a receipt")
        try require(!effect.checks(.init(kind: .action, target: "south", value: "wet"), definition: definition), "Different targets never share receipts")
        let wrongBed = NativeEffectRecord(proposal: proposal, digest: proposal.digest, state: .completed, decisionID: nil, decisionReply: nil,
            receipt: .object(["bed": .string("south"), "state": .string("wet")]), modelClaim: nil, createdAt: Date(), updatedAt: Date(),
            outputCheck: NativeEffectOutput(connection: "home"))
        try require(!wrongBed.checks(request, definition: definition), "A receipt for another target does not match the request")
        let fields = NativeJSONValue.object(["bed": .string("north"), "state": .string("wet")])
        func wrapped(_ reply: NativeJSONValue) -> NativeEffectRecord {
            NativeEffectRecord(proposal: proposal, digest: proposal.digest, state: .completed, decisionID: nil, decisionReply: nil,
                receipt: reply, modelClaim: nil, createdAt: Date(), updatedAt: Date(), outputCheck: NativeEffectOutput(connection: "home"))
        }
        let nested = wrapped(.object(["content": .object(["structuredContent": fields])]))
        try require(nested.checks(request, definition: definition), "The connected service returns the structured receipt inside content")
        try require(!wrapped(.object(["content": .object(["isError": .bool(true), "structuredContent": fields])])).checks(request, definition: definition),
                    "A failed response cannot verify an action")
        definition.receiptScope = "work"
        try require(!nested.checks(request, definition: definition), "The same service on another account needs its own evidence")
        try require(!effect.checks(request, definition: definition), "A matching title under another account is insufficient")
    }

    static func savedAnswers(comparison: NativeChatComparison = .init()) async throws {
        let root = try NativeTaskDeliverySelftest.libraryScratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("answers.sqlite")
        let repository = try LocalChatRepository(url: url, artifactDirectory: root)
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "document", title: "Trip checklist")
        let conversation = work.reference.origin.conversationID
        let snapshot = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "completed",
            result: ["kind": "document_report", "query": work.reference.request.objective, "report": "Departure at 08:45, platform 6.", "sources": []])
        _ = try NativeTaskDeliverySelftest.save(repository, work, snapshot)
        let posts = try repository.deliverTaskMessages(id: work.reference.id)
        guard let delivered = posts.first?.message,
              let original = try NativeTaskDeliverySelftest.libraryVersions(repository, work).first else {
            throw NativeTaskFixture.Failure.assertion("A document is delivered")
        }
        let question = Message(role: .user, text: "Reply here only. What time does the train leave? Do not change the checklist.")
        let messages = NativeTurnHistoryMessage.snapshot([delivered], current: question).map(\.message)
        func evidence(_ db: LocalChatRepository, _ expected: String, excluding old: String) throws {
            let documents = try db.savedDocuments(in: conversation, messages: messages, event: nil)
            let history = NativeChatHistoryBuilder.build(messages: messages, systemPrompt: "", trackingHistory: true, documents: documents)
            let supplied = NativeCompanionClaim.Supplied.from(history, current: question.id, description: nil, passages: nil)
            let seen = history.first?.content ?? ""
            try require(seen.contains(expected) && !seen.contains(old) && seen.contains(NativeTaskDelivery.modelTail),
                        "The reply sees the current linked copy as read-only context")
            try require(supplied.context.contains(seen) && !supplied.context.contains("11:30"),
                        "The checker sees exactly the same document, without the other copy")
            let trimmed = NativeCompanionClaim.Supplied.from(Array(history.suffix(1)), current: question.id, description: nil, passages: nil)
            try require(trimmed.context.isEmpty, "A document dropped from the request cannot certify a reply")
        }
        try evidence(repository, "08:45, platform 6", excluding: "platform 9")
        _ = try repository.saveDocumentEdit(artifactID: original.artifactID, text: "Departure at 08:45, platform 9.", from: original.id, force: false)
        _ = try repository.recordArtifact(ArtifactDraft(kind: .document, title: "Trip checklist", conversationID: conversation,
            sourceKey: "another-copy", data: Data("Departure at 11:30".utf8), mime: "text/markdown", fileExtension: "md"), revising: nil)
        try repository.recheckSavedDocuments()
        let reopened = try LocalChatRepository(url: url, artifactDirectory: root)
        try evidence(reopened, "08:45, platform 9", excluding: "platform 6")
        try require(try reopened.savedDocuments(in: "another", messages: messages, event: nil).isEmpty, "The document stays in its conversation")
        let refinement = NativeCompanionEvent(kind: .refinement, key: "automatic")
        try require(try reopened.savedDocuments(in: conversation, messages: messages, event: refinement).isEmpty,
                    "An automatic companion turn never adds the saved document")
        try await savedConversation(reopened, conversation, question.text, comparison)
        let versions = try reopened.artifactVersions(original.artifactID)
        guard let edited = versions.last, versions.count == 2 else { throw NativeTaskFixture.Failure.assertion("No new version on read") }
        _ = try reopened.saveDocumentEdit(artifactID: original.artifactID, text: "Departure time unknown.", from: edited.id, force: false)
        try evidence(reopened, "time unknown", excluding: "08:45")
        try await missingTime(reopened, conversation, comparison)
        if let latest = try reopened.artifactVersions(original.artifactID).last {
            try Data("Departure at 10:10".utf8).write(to: root.appendingPathComponent(latest.fileName))
        }
        try require(try reopened.savedDocuments(in: conversation, messages: messages, event: nil).isEmpty, "Changed bytes cannot provide evidence")
    }

    static func documentChat(_ repository: LocalChatRepository, _ conversation: String, _ comparison: NativeChatComparison,
                             _ transport: CompanionAskedWorkTransport) throws -> CompanionAskedWorkFixture.Harness {
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
                              nativeToolRegistry: NativeToolRegistry(definitions: []), artifactPersistenceEnabled: false)
        store.chatComparison = comparison
        store.conversations = try repository.listConversations()
        store.select(conversation)
        guard let index = store.conversations.firstIndex(where: { $0.id == conversation }) else {
            throw NativeTaskFixture.Failure.assertion("The checklist conversation opens")
        }
        store.conversations[index].messages = try repository.messages(conversationID: conversation)
        return CompanionAskedWorkFixture.Harness(store: store, repository: repository, transport: transport,
                                                        threadID: conversation, posts: NativeChatRulesCounter())
    }

    static func missingTime(_ repository: LocalChatRepository, _ conversation: String, _ comparison: NativeChatComparison) async throws {
        typealias Talk = CompanionAskedWorkTransport
        let answer = "The checklist doesn't give a departure time."
        let checked = CompanionTalkBox(false)
        let transport = Talk { user, messages, _ in
            if CompanionClaimSelftest.judged(messages) {
                checked.value = user.contains("Departure time unknown.") && CompanionClaimSelftest.reply(messages) == answer
                return Talk.say(#"{"kind":"outcome"}"#)
            }
            let latest = messages.contains { $0.role == "assistant" && $0.content.contains("Departure time unknown.") }
            return Talk.say(latest ? answer : "The train leaves at 08:45.")
        }
        transport.scriptJudge()
        let harness = try documentChat(repository, conversation, comparison, transport)
        defer { harness.store.conversationTurnLoop?.cancel() }
        let reply = try await CompanionAskedWorkFixture.send(harness, "Check the latest checklist. Is the departure time listed?",
                                                           conversationID: conversation, typed: true)
        let saved = try repository.messages(conversationID: conversation).last
        try require(checked.value && reply.text == answer && saved?.id == reply.id && saved?.text == answer,
                    "Both the answer and the check use the current document when an old answer has a time")
    }

    static func savedConversation(_ repository: LocalChatRepository, _ conversation: String, _ question: String,
                                  _ comparison: NativeChatComparison) async throws {
        typealias Talk = CompanionAskedWorkTransport
        let falseEdit = CompanionTalkBox(false)
        let answer = "The train leaves at 08:45."
        let transport = Talk { user, messages, _ in
            if CompanionClaimSelftest.judged(messages) {
                let supported = user.contains("08:45, platform 9") && CompanionClaimSelftest.reply(messages) == answer
                return Talk.say(supported ? #"{"kind":"outcome"}"# : #"{"kind":"work"}"#)
            }
            if falseEdit.value { return Talk.say("I changed the departure time.") }
            let seen = messages.contains { $0.role == "assistant" && $0.content.contains("08:45, platform 9") }
            return Talk.say(seen ? answer : "I don't know.")
        }
        transport.scriptJudge()
        let harness = try documentChat(repository, conversation, comparison, transport)
        let store = harness.store
        defer { store.conversationTurnLoop?.cancel() }
        let first = try await CompanionAskedWorkFixture.send(harness, question, conversationID: conversation, typed: true)
        try require(first.text == answer && first.toolActivities.isEmpty, "The supported answer survives validation on the first try")
        falseEdit.value = true
        try require(store.sendText(question, conversationID: conversation, fromComposer: true), "The follow-up is accepted")
        try await NativeSessionFixture.eventually("A false edit is withdrawn even with a saved document") {
            (try? repository.messages(conversationID: conversation).last?.failure) == ReplyStatus.nothingDone
        }
        guard let withdrawn = try repository.messages(conversationID: conversation).last else {
            throw NativeTaskFixture.Failure.assertion("The interrupted reply is saved")
        }
        falseEdit.value = false
        store.retryAnswer(withdrawn.id)
        try await NativeSessionFixture.eventually("Retry answers from the saved version") {
            guard let last = try? repository.messages(conversationID: conversation).last else { return false }
            return last.id == withdrawn.id && last.state == .complete && last.text == answer && last.toolActivities.isEmpty
        }
        let reopened = try LocalChatRepository(url: repository.artifactDirectory.appendingPathComponent("answers.sqlite"),
                                               artifactDirectory: repository.artifactDirectory)
        let saved = try reopened.messages(conversationID: conversation).filter { $0.id == first.id || $0.id == withdrawn.id }
        try require(saved.map(\.text) == [answer, answer] && (try reopened.taskReferences(conversationID: conversation)).count == 1,
                    "Both answers persist and neither starts new work")
    }

    static func documents() throws {
        let root = try NativeTaskDeliverySelftest.libraryScratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("saved.sqlite")
        let repository = try LocalChatRepository(url: url, artifactDirectory: root)
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "document", title: "Reading plan")
        let id = work.reference.id
        let body = "# Reading plan\n\nWeek one."
        let snapshot = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "completed",
            result: ["kind": "document_report", "query": work.reference.request.objective, "report": body, "sources": []])
        _ = try NativeTaskDeliverySelftest.save(repository, work, snapshot)
        let posts = try repository.deliverTaskMessages(id: id)
        guard let version = try NativeTaskDeliverySelftest.libraryVersions(repository, work).first else {
            throw NativeTaskFixture.Failure.assertion("Missing revision")
        }
        let loaded = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository)
        loaded.conversations = try repository.listConversations()
        guard let index = loaded.conversations.firstIndex(where: { $0.id == work.reference.origin.conversationID }) else {
            throw NativeTaskFixture.Failure.assertion("Expected a conversation")
        }
        loaded.conversations[index].messages = try repository.messages(conversationID: work.reference.origin.conversationID)
        let file = root.appendingPathComponent(version.fileName)
        try require(posts.first?.message.delivery?.finished == true && (try repository.taskReference(id: id)?.snapshot?.result?.documentCheck?.version) == version.id,
                    "The delivery checks the document revision")
        try FileManager.default.removeItem(at: file)
        let reopened = try LocalChatRepository(url: url, artifactDirectory: root)
        try reopened.recheckSavedDocuments()
        try require(try reopened.taskProjection(id: id)?.snapshot?.result?.documentCheck?.status == .missing, "A lost document cannot keep a success label")
        _ = loaded.reconcileDeliveredMessages()
        let active = loaded.conversations[index].messages.first { $0.id == posts.first?.message.id }
        try require(active.map { AssistantBody.writtenText($0).contains("Library") } == true,
                    "An already open conversation shows the missing Library copy")
        let saved = try reopened.messages(conversationID: work.reference.origin.conversationID)
        guard let message = saved.first(where: { $0.id == posts.first?.message.id }) else {
            throw NativeTaskFixture.Failure.assertion("The delivered document is still available")
        }
        try require(AssistantBody.writtenText(message).contains("Library") && NativeTaskDelivery.onlyDocument(message) != nil,
                    "A failed document check stays visible beside the document")
        guard let reference = try reopened.taskReference(id: id) else { throw NativeTaskFixture.Failure.assertion("Missing document work") }
        let display = try NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot)
        let row = TasksRow(reference: reference, card: display.card, artifact: display.artifact, group: .done, changed: nil, order: 0)
        let detail = TasksStepsModel.detail(row)
        try require(detail.state == NativeTaskCardPresentation.partlyDoneTitle && display.artifact != nil &&
                    detail.summary?.plain(name: nil).contains("Library") == true && detail.result?.text.contains("Week one") == false,
                    "The detail and the delivered document agree without losing access to the saved report")
        try Data("Different contents".utf8).write(to: file)
        try reopened.recheckSavedDocuments()
        try require(try reopened.taskReference(id: id)?.snapshot?.result?.documentCheck?.status == .superseded, "A changed copy is detected")
        try Data(body.utf8).write(to: file)
        try reopened.recheckSavedDocuments()
        try require(try reopened.taskReference(id: id)?.snapshot?.result?.documentCheck?.status == .saved, "A restored revision can be verified")
        try require(try reopened.deliverTaskMessages(id: id).isEmpty && NativeTaskDeliverySelftest.libraryVersions(reopened, work).count == 1,
                    "Readback cannot redeliver or rewrite a document")
        _ = try reopened.saveDocumentEdit(artifactID: version.artifactID, text: "New reading plan", from: version.id, force: false)
        try reopened.recheckSavedDocuments()
        try require(try reopened.taskReference(id: id)?.snapshot?.result?.documentCheck?.status == .superseded &&
                    reopened.artifactVersions(version.artifactID).count == 2, "A newer revision stays in place")
    }
}
