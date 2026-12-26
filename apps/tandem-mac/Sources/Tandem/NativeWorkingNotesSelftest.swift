import Foundation

enum NativeWorkingNotesSelftest {
    static let finding = "The north bed is dry. I still need the meter reading."

    static func run() async throws {
        let require = NativeTaskFixture.require
        let harness = try NativeCompanionHarness(rules: [:]) { messages in
            if !NativeCompanionScriptedModel.toolResults(messages).isEmpty { return .text("The meter reads 12.") }
            let lookup = NativeCompanionScriptedModel.call("garden_status", "{}")
            return NativeTaskGenerationCompletion(content: finding, toolCalls: lookup.toolCalls, finishReason: lookup.finishReason)
        }
        try references()
        try await amendedLookups()
        let quiet = try NativeCompanionHarness(rules: [:]) { _ in .init(content: "", toolCalls: NativeCompanionScriptedModel.call("garden_status", "{}").toolCalls, finishReason: "tool_calls") }
        _ = try quiet.create("Check the north bed")
        let looked = try await quiet.step()
        let read = try JSONDecoder().decode(NativeTaskSnapshot.self, from: looked.snapshotJSON())
        let live = await quiet.environment.context("manual")
        let lookup = read.progress(context: live)
        try require(lookup?.text.contains("Checked:") == true, "A successful read counts without a model comment")
        let amended = try NativeCompanionHarness(rules: [:]) { _ in NativeCompanionScriptedModel.call("garden_status", "{}") }
        let north = NativeTaskSource(n: 1, title: "North log", url: "https://example.org/north", read: true)
        let south = NativeTaskSource(n: 2, title: "South log", url: "https://example.org/south", read: true)
        let carried = NativeCompanionCarried(request: "Check the north bed", note: finding + "\nNorth record [1].\nSouth record [2].",
                                             sources: [north, south], done: ["Saved the list"], unsure: ["Sent a message"])
        let change = try NativeCompanionTaskPayload(assignment: "Check both beds", mode: "manual", carried: carried)
        let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: change))
        _ = try amended.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(nativeTaskEncoded(payload)),
                                     idempotencyKey: UUID().uuidString)
        let updated = try await amended.step()
        let after = try JSONDecoder().decode(NativeTaskSnapshot.self, from: updated.snapshotJSON())
        let current = await amended.environment.context("manual")
        let update = after.progress(context: current)
        let progress = update?.text ?? ""
        try require(progress.contains(finding) && progress.contains("Checked:"),
                    "The earlier finding and question survive the first lookup after a change")
        let next = after.checkpoint.workingNotes?.carried(sources: [], withdrawn: false)
        try require(next?.contains(finding) == true, "A second change retains the original open question")
        try require(progress.contains("Confirmed: Saved the list") && progress.contains("Unconfirmed: Sent a message")
                    && update?.confirmed.contains("Saved the list") == true && update?.confirmed.contains("Sent a message") == false,
                    "A change retains a confirmed save and keeps the unconfirmed send out of the result check")
        for replacement in ["Discard source 1. Keep source 2.", "Discard \(north.url). Keep source 2 for the south bed.",
                            "Use \(south.url) instead of \(north.url)."] {
            let selected = NativeWorkingNotes.retained([north, south], after: replacement, restrictions: [])
            let kept = after.checkpoint.workingNotes?.carried(sources: selected.sources, withdrawn: selected.withdrawn, correction: replacement) ?? ""
            var checkpoint = NativeCompanionCheckpoint()
            checkpoint.sources = selected.sources
            let cited = checkpoint.cited(kept)
            try require(selected.sources == [south] && kept.contains("South record [2]") && kept.contains("South log")
                        && !kept.contains("North record") && cited.count == 1 && cited[0]["n"] as? Int == 2 && cited[0]["url"] as? String == south.url,
                        "The south finding retains its original citation and URL after: " + replacement)
        }
        let correction = "Discard the finding that the north bed is dry. Keep source 2 for the south bed."
        let filtered = NativeWorkingNotes.retained([north, south], after: correction, restrictions: [])
        let remaining = after.checkpoint.workingNotes?.carried(sources: filtered.sources, withdrawn: filtered.withdrawn, correction: correction) ?? ""
        try require(!remaining.contains(finding) && remaining.contains("South record [2]") && remaining.contains("South log"),
                    "Withdrawing an uncited finding preserves unrelated cited findings")
        let discard = NativeWorkingNotes.retained([], after: "Discard the finding that the north bed is dry. Check it again.", restrictions: [])
        try require(discard.withdrawn && after.checkpoint.workingNotes?.carried(sources: [], withdrawn: discard.withdrawn) == nil,
                    "Withdrawing a finding works without numbered sources")
        try await reopened()
        try await chat()
        try require(lookup?.confirmed == read.checkpoint.steps.map(\.shown) && lookup?.confirmed.isEmpty == false,
                    "The reply check can recognize the completed lookup without treating model prose as evidence")
        let firstID = try harness.create("Check the north bed")
        let secondID = try harness.create("Check the other north bed")
        let first = try await harness.step()
        let second = try await harness.step()
        try require(first.id == firstID && second.id == secondID && first.state == .queued, "Both assignments have a checkpoint")
        let resumed = try await harness.step()
        let requests = harness.model.allRequests
        try require(requests.count == 3 && !requests[1][0].content.contains(finding), "A similar assignment has its own notes")
        try require(resumed.id == firstID && requests[2][0].content.contains(finding), "The next request can use a saved finding without relying on the transcript")
        try require(requests[2][1].content == requests[0][1].content, "Notes leave the assignment unchanged")
        try require(harness.service.count("garden_status") == 2, "Each assignment checks the garden once")
        let before = try JSONDecoder().decode(NativeTaskSnapshot.self, from: first.snapshotJSON())
        let context = await harness.environment.context("manual")
        try require(before.progress(context: context)?.text.contains(finding) == true, "Progress shows the current finding")
        try require(before.progress(context: nil) == nil, "A missing context cannot authorize a saved finding")
        do {
            _ = try harness.store.commitStep(firstID, generation: first.generation, step: NativeTaskStepResult(checkpoint: second.checkpoint))
            throw NativeTaskFixture.Failure.assertion("A stale writer replaced the active notes")
        } catch NativeTaskStoreError.conflict {}
        let unchanged = try harness.store.get(firstID)
        try require(unchanged.checkpoint == resumed.checkpoint, "A stale step cannot replace new evidence")
        let canceled = try harness.store.cancel(secondID)
        try require(canceled.state == .canceled && (try harness.store.get(firstID)) == unchanged, "Stopping one assignment leaves the other intact")
    }

    @MainActor
    static func amendedLookups() async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { _ in
            NativeCompanionScriptedModel.call("garden_status", #"{"bed":"south"}"#)
        }
        let first = try NativeAssignmentSelftest.reference(harness, words: "Check the north and west beds.", assignment: "Check the beds.")
        try NativeAssignmentSelftest.start(harness, first)
        harness.service.readFailures = NativeCompanionWorker.readRetryDelays.count + 1
        let original = NativeCompanionScriptedModel { _ in
            .init(content: #"Checked: Check the garden "east""#, toolCalls: [
                .init(id: "west", name: "garden_status", arguments: #"{"bed":"west"}"#),
                .init(id: "north", name: "garden_status", arguments: #"{"bed":"north"}"#)
            ], finishReason: "tool_calls")
        }
        let step = try await NativeDocumentSaveSelftest.step(harness.store, harness.environment, original)
        let prior = try JSONDecoder().decode(NativeTaskSnapshot.self, from: step.snapshotJSON())
        let linked = try harness.repository.acknowledgeTaskReference(id: first.id, snapshot: prior)
        let context = await harness.environment.context("manual")
        let change = "Check the south bed too."
        let carried = CompanionHoldTools.carried(reference: linked, firstAsked: nil, snapshots: [prior], done: [], unsure: [],
                                                 context: context, correction: change)
        let next = try NativeAssignmentSelftest.change(harness, linked, change, carried: carried)
        let taskID = try NativeAssignmentSelftest.start(harness, next)
        let queued = try JSONDecoder().decode(NativeTaskSnapshot.self, from: harness.store.get(taskID).snapshotJSON())
        let started = try harness.repository.acknowledgeTaskReference(id: next.id, snapshot: queued)
        let initial = try harness.repository.progressSnapshot(started, context: context)?.snapshot?.progress(context: context)
        try NativeTaskFixture.require(initial?.text.contains("north") == true && initial?.confirmed == prior.checkpoint.steps.map(\.shown),
                                      "The earlier lookup is available before the replacement's first checkpoint")
        let updated = try await harness.step()
        let current = try JSONDecoder().decode(NativeTaskSnapshot.self, from: updated.snapshotJSON())
        let replacement = try harness.repository.acknowledgeTaskReference(id: next.id, snapshot: current)
        guard let snapshot = try harness.repository.progressSnapshot(replacement, context: context)?.snapshot else {
            throw NativeTaskFixture.Failure.assertion("The revised assignment has progress")
        }
        let update = snapshot.progress(context: context)
        let progress = update?.text ?? ""
        let checked = update?.confirmed ?? []
        try NativeTaskFixture.require(progress.contains("north") && progress.contains("south") && progress.contains("east"),
                                      "A correction retains the finding and the new lookup in progress")
        try NativeTaskFixture.require(checked.count == 2 && checked.contains(where: { $0.contains("north") })
                                      && checked.contains(where: { $0.contains("south") }),
                                      "The reply check includes both successful reads and excludes the failed read and model prose")
    }

    static func references() throws {
        let require = NativeTaskFixture.require
        var context = NativeCompanionWorkerContext(assistantName: nil, threadID: "one", tools: [])
        let source = NativeTaskSource(n: 2, title: "Moisture log", url: "https://example.org/beds", read: true)
        let changed = NativeTaskSource(n: 2, title: "Archive", url: "https://example.org/archive", read: true)
        var notes = NativeWorkingNotes(id: "one", assignment: "Check the north bed", context: context, revision: 3)
        notes.accept("The reading is low [2]. Check the south bed next.", sources: [source], generation: 3)
        notes.accept("The reading is low [2]. Check the south bed next.", sources: [source], generation: 3)
        notes.accept("An older conclusion.", sources: [source], generation: 2)
        let saved = try JSONDecoder().decode(NativeWorkingNotes.self, from: nativeTaskEncoded(notes))
        let other = NativeTaskSource(n: 3, title: "Forecast", url: "https://example.net/today")
        let replaced = NativeTaskSource(n: 1, title: "Old report", url: "https://example.org/old", read: true)
        let selected = NativeWorkingNotes.retained([replaced, source], after: "Use source 2 instead of source 1.", restrictions: []).sources
        try require(selected == [source] && saved.carried(sources: selected, withdrawn: true)?.contains("Moisture log") == true,
                    "Switching to the second page keeps its number, link and finding")
        let log = NativeTaskSource(n: 4, title: "Daily log", url: "https://example.org/beds?log=May")
        let archive = NativeTaskSource(n: 5, title: "Past log", url: "https://example.org/beds?log=may")
        let pages = [replaced, source, other, log, archive]
        let correction = "Discard https://EXAMPLE.org/beds?log=May and \(replaced.url). Keep source 2."
        try require(NativeWorkingNotes.retained(pages, after: correction, restrictions: []).sources == [source, other, archive],
                    "Removing two pages preserves the base page and a different query on the same site")
        try require(NativeWorkingNotes.retained(pages, after: "Discard example.org.", restrictions: []).sources == [other],
                    "Naming the site itself still removes its pages")
        var checked = saved
        checked.accept(finding, sources: [], generation: 4)
        checked.accept("Checked: Garden log", sources: [], generation: 4)
        let continued = checked.carried(sources: [], withdrawn: false) ?? ""
        try require(continued.contains(finding) && continued.contains("Checked: Garden log"),
                    "A completed lookup keeps the finding and open question together when the assignment grows")
        var afterWithdrawal = NativeCompanionCheckpoint()
        afterWithdrawal.sources = [source]
        let search = NativeToolDefinition(id: NativeWebTools.searchToolID, name: NativeWebTools.searchToolName, title: "Search",
                                          description: "Search", parameters: .object([:]), confirmation: .none,
                                          isAvailable: { true }, execute: { _ in .null })
        _ = afterWithdrawal.numbered(.object(["url": .string(other.url), "title": .string(other.title)]), definition: search)
        let links = afterWithdrawal.sources ?? []
        try require(links.count == 2 && links[0].n == 2 && links[1].n != links[0].n &&
                    links[0].url == source.url && links[1].url == other.url, "After withdrawing a source, each number opens its own page")
        let kept = NativeWorkingNotes.retained([source, other], after: "Discard the moisture log. Use the forecast.", restrictions: []).sources
        try require(kept == [other] && saved.findings[0].resolved(kept) == nil, "A withdrawn source and its finding stay out of a replacement")
        try require(NativeWorkingNotes.retained([source], after: "Discard that mistaken source.", restrictions: []).sources.isEmpty
                    && NativeWorkingNotes.retained([source], after: "Check the other bed too.", restrictions: []).sources == [source],
                    "A source withdrawal differs from adding work")
        try require(saved.findings.count == 1 && saved.findings[0].resolved([source])?.contains("Moisture log") == true, "The reference resolves once on reopen")
        try require(saved.findings[0].resolved([]) == nil && saved.findings[0].resolved([changed]) == nil, "Withdrawing or replacing the source invalidates the finding")
        try require(!saved.matches("one", assignment: "Only check the south bed", context: context, generation: 4)
                    && !saved.matches("two", assignment: "Check the north bed", context: context, generation: 4), "A correction or another assignment supersedes the old note")
        context.sharedFolders = [FolderGrant(path: FileManager.default.temporaryDirectory.path)]
        try require(!saved.matches("one", assignment: "Check the north bed", context: context, generation: 4), "A changed folder grant invalidates previous evidence")
        let done = NativeCompanionEffectNote(title: "Garden log", outcome: "done")
        let failed = NativeCompanionEffectNote(title: "Meter check", outcome: "failed")
        let unsure = NativeCompanionEffectNote(title: "Water the north bed", outcome: "unconfirmed")
        let outcomes = NativeWorkingNotes.outcomes([done, failed, done, unsure], pending: nil)
        try require(outcomes == ["Unconfirmed: Water the north bed", "Confirmed: Garden log", "Attempt failed: Meter check"], "Confirmed, attempted and uncertain changes stay distinct")
        let old = try JSONDecoder().decode(NativeTaskCheckpoint.self, from: Data("{}".utf8))
        try require(old.workingNotes == nil, "An older checkpoint starts with no saved findings")
    }

    @MainActor
    static func chat() throws {
        typealias Delivery = NativeTaskDeliverySelftest
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let one = try Delivery.work(repository)
        let two = try Delivery.work(repository)
        let running = try Delivery.snapshot(one.reference, remote: one.remote, state: "running", checkpoint: [
            "phase": "search", "effects": [["title": "Saved the list", "outcome": "done"], ["title": "Saved the map", "outcome": "failed"]],
            "pending": ["kind": "approve", "title": "Save the hours"], "note": ["text": "The west branch closes at six.", "at": 2.0],
            "sources": [["n": 1, "title": "Branch hours", "url": "https://example.org/hours"]]
        ])
        _ = try Delivery.save(repository, one, running)
        let store = TasksActionsSelftest.makeStore(repository)
        func request(_ work: Delivery.Work) -> NativeConversationTurn {
            let asking = Message(role: .user, text: "Where are we?")
            return NativeConversationTurn(id: UUID(), conversationID: work.reference.origin.conversationID, userMessageID: asking.id,
                assistantMessageID: UUID(), mode: .chat, profile: "", enabledToolIDs: [], persona: "", userScope: "", instructions: "",
                grounding: [], memorySettings: store.nativeMemorySettings, createdAt: Date(), history: [NativeTurnHistoryMessage(asking)])
        }
        let first = request(one)
        let progress = store.chatProgress(first) ?? ""
        try require(progress.contains("west branch") && progress.contains("Branch hours") && store.chatProgress(request(two))?.contains("west branch") != true,
                    "A progress question uses only this conversation's current note and source")
        let actions = store.chatProgressUpdate(first)?.actions ?? []
        try require(actions.count == 1 && actions[0].contains("Saved the list"), "Only confirmed results reach the reply check")
        try require(!progress.contains("Waiting for a decision") && progress.contains("Confirmed: Saved the list"),
                    "An answered decision no longer appears pending")
        try require(try repository.taskReference(id: one.reference.id)?.snapshot?.state == .running, "Reading progress doesn't interrupt work")
        _ = try Delivery.save(repository, one, Delivery.snapshot(one.reference, remote: one.remote, state: "canceled", canceled: true))
        _ = try repository.deleteTask(id: one.reference.id, pressedAt: Date())
        try require(try store.chatProgress(first) == nil && repository.progressSnapshot(one.reference) == nil, "Deleting the work also removes access through a stale reference")
    }

    static func reopened() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("garden.sqlite")
        let id: String
        do {
            let start = try NativeCompanionHarness(rules: [:], saved: LocalChatRepository(url: url)) { _ in
                let lookup = NativeCompanionScriptedModel.call("garden_status", "{}")
                return NativeTaskGenerationCompletion(content: finding, toolCalls: lookup.toolCalls, finishReason: lookup.finishReason)
            }
            id = try start.create("Check both beds")
            _ = try await start.step()
        }
        let next = try NativeCompanionHarness(rules: [:], saved: LocalChatRepository(url: url)) { _ in .text("The reading is low.") }
        let completed = try await next.step()
        try NativeTaskFixture.require(completed.id == id && completed.state == .completed
                                      && next.model.allRequests.first?.first?.content.contains(finding) == true
                                      && next.service.count("garden_status") == 0, "Reopening with memory off keeps useful findings without repeating the read")
    }

    @MainActor
    static func theseus() async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { messages in
            if !NativeCompanionScriptedModel.toolResults(messages).isEmpty { return .text("The meter reads 12.") }
            let lookup = NativeCompanionScriptedModel.call("garden_status", "{}")
            return NativeTaskGenerationCompletion(content: finding, toolCalls: lookup.toolCalls, finishReason: lookup.finishReason)
        }
        try NativeTheseusSelftest.queue(harness, contextTokens: 32768, outputTokens: 4096)
        let done = try await NativeTheseusSelftest.settle(harness)
        try NativeTaskFixture.require(done.state == .completed && harness.service.count("garden_status") == 1
                                      && harness.model.allRequests.dropFirst().contains { $0.first?.content.contains(finding) == true },
                                      "Theseus reads the same progress after its step boundary and runs the lookup once")
    }
}
