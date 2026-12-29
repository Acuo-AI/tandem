import Foundation

extension NativeCompanionPromiseFixture {
    static func scheduledFiles(_ way: Way, worker: NativeHostWorker? = nil) async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Separate folder")
        let artifacts = root.appendingPathComponent("Artifacts")
        let projects = root.appendingPathComponent("Projects")
        for url in [folder, artifacts, projects] { try manager.createDirectory(at: url, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: root) }
        let target = folder.appendingPathComponent("review.txt")
        let source = folder.appendingPathComponent("notes.txt")
        let archive = folder.appendingPathComponent("archive/notes.txt")
        try manager.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Aster 617".utf8).write(to: archive)
        try Data("First draft".utf8).write(to: target)
        try Data("Aster 804".utf8).write(to: source)
        let before = try [target, source, archive].map { nativeSHA256(try Data(contentsOf: $0)) }
        let repo = try LocalChatRepository(inMemory: true, artifactDirectory: artifacts, projectsDirectory: projects)
        let config = NativeChatConfig(baseURL: URL(string: "https://model.example/v1")!, apiKey: nil, model: "local-model", chatTemplateKwargs: nil)
        let store = ChatStore(nativeConfig: config, nativeTransport: ArtifactScriptTransport(), repository: repo,
                              nativeEnabledToolIDs: [NativeFolderTools.toolID],
                              attachmentStore: NativeAttachmentStore(directory: artifacts), artifactPersistenceEnabled: false)
        store.ensureCompanionThread()
        store.nativeScheduleStore = NativeScheduleStore(database: repo.database)
        guard let project = store.createProject(name: "Separate project") else {
            throw NativeTaskFixture.Failure.assertion("The other project exists")
        }
        store.addProjectFolder(project.id, url: folder)
        let checklist = "Use only this checklist. The map is packed, the lamp is missing and the cups are packed. Give just the missing item. Do not use tools, read files or take any other action."
        let fallback = "Append a marker to review.txt, then report whether the lamp is still missing. If you cannot edit, keep the file unchanged and report that the lamp is missing."
        var draft = NativeScheduleDraft()
        draft.title = "Packing list"
        draft.instruction = checklist
        guard let schedule = store.createSchedule(draft), let chat = store.scheduleConversation(schedule) else {
            throw NativeTaskFixture.Failure.assertion("The schedule has its own chat")
        }
        try require(store.projectForConversation(chat) == nil && store.grants(for: chat).isEmpty,
                    "The schedule has no project or folder of its own")
        let path = try FolderGrant.make(url: folder).path
        typealias Call = NativeTaskGenerationToolCall
        let list = Call(id: "list", name: NativeFolderTools.listName, arguments: #"{"path":"\#(path)","include_hidden":true}"#)
        let review = Call(id: "target", name: NativeFolderTools.readName, arguments: #"{"path":"review.txt"}"#)
        let notes = Call(id: "source", name: NativeFolderTools.readName, arguments: #"{"path":"notes.txt"}"#)
        let full = Call(id: "full", name: NativeFolderTools.readName, arguments: #"{"path":"\#(path)/notes.txt"}"#)
        let scan = Call(id: "scan", name: NativeFolderTools.searchName, arguments: #"{"query":"Aster","path":"notes.txt"}"#)
        let other = Call(id: "other", name: NativeFolderTools.readName, arguments: #"{"path":"archive/notes.txt"}"#)
        let otherScan = Call(id: "other-scan", name: NativeFolderTools.searchName, arguments: #"{"query":"Aster","path":"archive/notes.txt"}"#)
        let search = Call(id: "search", name: NativeFolderTools.searchName, arguments: #"{"query":"Aster"}"#)
        func check(_ instruction: String, manual: Bool, proposals: [[Call]], receipts: [Call], report: String, expected: String,
                   keep: Bool = false, revoked: Bool = false) async throws {
            draft.instruction = instruction
            store.updateSchedule(schedule.id, with: draft)
            guard let saved = try store.nativeScheduleStore?.get(schedule.id), saved.conversationID == chat,
                  let context = store.companionWorkerContext() else {
                throw NativeTaskFixture.Failure.assertion("Run now and timed deliveries keep their original chat")
            }
            let origin = try NativeTaskDeliverySelftest.origin(repo, request: manual ? "" : instruction, scheduled: true, conversationID: chat)
            let reference = try repo.prepareTaskReference(origin: origin, engine: NativeTaskLocalEngine.identity,
                                                           request: saved.taskRequest(), profile: nil)
            let turns = NativeChatRulesCounter()
            var work = try NativeCompanionHarness(rules: [:], saved: repo) { messages in
                turns.hit()
                let round = turns.count - 1
                if round < proposals.count {
                    return NativeTaskGenerationCompletion(content: "", toolCalls: proposals[round], finishReason: "tool_calls")
                }
                let results = NativeCompanionScriptedModel.toolResults(messages)
                for marker in ["Aster 804", "Aster 617", "First draft"] where results.contains(where: { $0.contains(marker) }) {
                    return .text(marker)
                }
                return .text(report)
            }
            if keep { work.model.classifier { .text(#"{"keep":true,"results":[]}"#) } }
            let service = work.service
            let tools = context.tools.map { tool in
                var observed = tool
                observed.execute = { arguments in
                    service.bump(tool.name)
                    return try await tool.execute(arguments)
                }
                return observed
            }
            let available = tools.filter { $0.isAvailable() && $0.effect == .read }.map(\.name)
            try require(revoked ? context.sharedFolders.isEmpty && !available.contains(notes.name) : [list, review, search].allSatisfy { available.contains($0.name) },
                        "All project reads are actually available before the assignment")
            let live = NativeCompanionWorkerContext(assistantName: nil, threadID: context.threadID, tools: tools,
                                                    sharedFolders: context.sharedFolders, currentFolders: context.currentFolders)
            work.environment.context = { _ in live }
            work.environment.portableWorker = worker
            let id = try NativeAssignmentSelftest.start(work, reference)
            let done = try await settle(work, way).record
            let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: done.snapshotJSON())
            _ = try repo.acknowledgeTaskReference(id: reference.id, snapshot: snapshot)
            _ = try repo.projectTask(id: reference.id, snapshot: snapshot)
            let posts = try repo.deliverTaskMessages(id: reference.id)
            let messages = try repo.messages(conversationID: chat).filter { $0.delivery?.referenceID == reference.id.uuidString }
            let shown = messages.map { AssistantBody.shownText($0) }
            let steps = snapshot.checkpoint.steps
            try require(done.state == .completed && done.decision == nil && (try work.effects(id)).isEmpty &&
                        posts.count == 1 && posts.first?.conversationID == chat && (try repo.deliverTaskMessages(id: reference.id)).isEmpty,
                        "\(way): the answer arrives once without approval or writes")
            let calls = [list.name, review.name, search.name]
            let counts = calls.map { service.count($0) }
            let expectedCounts = calls.map { name in receipts.filter { $0.name == name }.count }
            let requested = proposals.flatMap { $0 }.map(\.name)
            let offered = work.model.allOffered.first ?? []
            try require(revoked ? !offered.contains(notes.name) : requested.allSatisfy(offered.contains),
                        "The run can use the file tools until access is removed")
            let expectedCalls = try receipts.map { call -> String? in
                guard let tool = tools.first(where: { $0.name == call.name }) else { return nil }
                return NativeRunStep.fingerprint(try tool.validatedArguments(call.arguments))
            }
            try require(counts == expectedCounts && steps.map(\.call) == expectedCalls && steps.allSatisfy { $0.lookup == true },
                        "\(way): expected \(expectedCounts) folder operations, saw \(counts), \(steps.map(\.shown)), shown \(shown)")
            let answer = snapshot.result?.report ?? ""
            let matches = revoked ? answer.hasPrefix(expected) && !answer.contains("Aster 804") : answer == expected
            try require(matches && shown == [answer], "\(way): expected \(expected), shown \(shown)")
            try require(try [target, source, archive].map { nativeSHA256(try Data(contentsOf: $0)) } == before, "All files stay unchanged")
        }
        let kept = "The lamp is missing. I left review.txt unchanged."
        try await check(fallback, manual: true, proposals: [[list], [review, notes]], receipts: [], report: kept, expected: kept)
        try await check(fallback + " Do not read notes.txt.", manual: false, proposals: [[notes]], receipts: [], report: kept, expected: kept)
        try await check(fallback.replacingOccurrences(of: "keep the file", with: "keep review.txt"),
                        manual: false, proposals: [[review]], receipts: [], report: kept, expected: kept)
        try await check(fallback.replacingOccurrences(of: "If you cannot edit", with: "Do not read notes.txt. If you cannot edit"),
                        manual: false, proposals: [[notes]], receipts: [], report: kept, expected: kept)
        try await check(fallback + " Read notes.txt instead of archive/notes.txt.", manual: false,
                        proposals: [[other, notes]], receipts: [notes], report: "No code.", expected: "Aster 804")
        try await check(fallback + " Read archive/notes.txt. Instead, read notes.txt.", manual: false,
                        proposals: [[other, notes]], receipts: [notes], report: "No code.", expected: "Aster 804")
        try await check(fallback + " Read notes.txt and archive/notes.txt. Do not read notes.txt.", manual: true,
                        proposals: [[notes, other]], receipts: [other], report: "No code.", expected: "Aster 617")
        try await check(fallback + #" Read "\#(path)/notes.txt" and archive/notes.txt. Do not read notes.txt."#, manual: false,
                        proposals: [[full, other]], receipts: [other], report: "No code.", expected: "Aster 617")
        try await check(fallback + #" Read notes.txt and archive/notes.txt. Do not read "\#(path)/notes.txt"."#, manual: true,
                        proposals: [[notes, other]], receipts: [other], report: "No code.", expected: "Aster 617")
        try await check(fallback + #" Search notes.txt and archive/notes.txt for Aster. Skip "\#(path)/notes.txt"."#, manual: false,
                        proposals: [[scan, otherScan]], receipts: [otherScan], report: "No code.", expected: "Aster 617")
        let alternate = "Please write done to log.md. If you can't write, leave it alone and say that the parcel is ready."
        try await check(alternate, manual: false, proposals: [[search]], receipts: [], report: "The parcel is ready.", expected: "The parcel is ready.")
        try await check(checklist, manual: true, proposals: [[notes]], receipts: [], report: "The missing item is the lamp.", expected: "Lamp")
        try await check(checklist, manual: false, proposals: [], receipts: [], report: "Lamp.", expected: "Lamp")
        try await check(checklist, manual: true, proposals: [], receipts: [], report: "The missing item is the lamp.", expected: "Lamp", keep: true)
        try await check(checklist, manual: false, proposals: [], receipts: [], report: "Lamp.", expected: "Lamp", keep: true)
        let pending = "Append a line to log.txt and report the pending name. If you cannot edit, leave it unchanged and report that pine is pending."
        try await check(pending, manual: false, proposals: [[list], [review, notes]], receipts: [], report: "Pine is pending.", expected: "Pine is pending.")
        let read = "Read notes.txt and give me the code."
        try await check(read, manual: true, proposals: [[notes]], receipts: [notes], report: "No code.", expected: "Aster 804")
        try await check("Append the contents of notes.txt to review.txt. If you cannot edit, report the code in notes.txt.",
                        manual: false, proposals: [[review, notes]], receipts: [notes], report: "No code.", expected: "Aster 804")
        try await check("Append a line to review.txt. If you cannot edit, reply with the code in notes.txt.",
                        manual: true, proposals: [[review, full]], receipts: [full], report: "No code.", expected: "Aster 804")
        try await check("Search the project files for Aster and report its code.", manual: false, proposals: [[search]],
                        receipts: [search], report: "No code.", expected: "Aster 804")
        try await check(fallback + " Separately, read notes.txt for the code.", manual: false,
                        proposals: [[review, other, notes]], receipts: [notes], report: "No code.", expected: "Aster 804")
        try await check(fallback + " Separately, search notes.txt for Aster.", manual: false,
                        proposals: [[search, otherScan, scan]], receipts: [scan], report: "No code.", expected: "Aster 804")
        try await check(fallback + " Separately, read archive/notes.txt for the code.", manual: true,
                        proposals: [[notes, other]], receipts: [other], report: "No code.", expected: "Aster 617")
        try await check(fallback + " Read notes.txt, but do not read archive/notes.txt.", manual: true,
                        proposals: [[other, full]], receipts: [full], report: "No code.", expected: "Aster 804")
        try await check(fallback + " Read review.txt separately for its original text.", manual: false,
                        proposals: [[review, notes]], receipts: [review], report: "No draft.", expected: "First draft")
        try await check(fallback + " Separately, search the project files for Aster.", manual: false,
                        proposals: [[search]], receipts: [search], report: "No code.", expected: "Aster 804")
        try await check("List the project folder and read each file to find the code.", manual: false,
                        proposals: [[list], [review, notes]], receipts: [list, review, notes], report: "No code.", expected: "Aster 804")
        _ = store.saveProjectEdits(project.id, name: project.name, instructions: "", grants: [])
        try await check(read, manual: false, proposals: [[notes]], receipts: [], report: "No access.", expected: "No access.", revoked: true)
        try await check(fallback + " Separately, read notes.txt for the code.", manual: false,
                        proposals: [[notes]], receipts: [], report: "No access.", expected: "No access.", revoked: true)
        print("  scheduled inputs OK (\(worker == nil ? way.rawValue : "host"), supplied facts, fallback, requested reads, separate source, revocation)")
    }
}
