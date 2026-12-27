import Foundation
import GRDB

@MainActor
enum NativeDocumentRetrySelftest {
    typealias Rig = NativeWorkStopSelftest.Rig
    static let first = "Week one starts with two short novels."
    static let second = "Week two adds one long history."

    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Document retry: " + message) }
    }

    static func run() async throws {
        try await retryDuringStop(throughTracker: true)
        try await retryDuringStop(throughTracker: false)
        try await stoppedThenRelaunchedThenRetried()
        try await editCrossesTheFinish()
        try gate()
        try storeTransition()
        print("NATIVE DOCUMENT RETRY SELFTEST OK")
    }

    static func versions(_ rig: Rig) throws -> [ArtifactVersion] {
        let records = try rig.repository.listArtifacts()
        guard records.count == 1, let record = records.first else { return [] }
        return try rig.repository.artifactVersions(record.id)
    }

    static func text(_ rig: Rig, _ version: ArtifactVersion?) -> String {
        guard let version, let data = try? Data(contentsOf: rig.repository.artifactDirectory.appendingPathComponent(version.fileName)) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func stopPartway(_ rig: Rig) async throws -> NativeTaskReference {
        rig.gate[NativeWorkStopSelftest.partway] = true
        try await rig.start()
        let reference = try await rig.runningDocument()
        let written = try await rig.harness.wait(seconds: 20) {
            guard let remote = try rig.saved(reference)?.remoteTaskID else { return false }
            let checkpoint = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: try rig.harness.engine.store.get(remote).checkpoint)
            return !checkpoint.drafts.isEmpty
        }
        try require(written, "A section is written before Stop is pressed")
        rig.store.cancelNativeTask(reference.id.uuidString)
        let stopped = try await rig.harness.wait(seconds: 20) {
            try rig.engineState(reference) == "canceled" && rig.card()?.status == .stopped && (try versions(rig)).count == 1
        }
        try require(stopped, "The document stops and its written section is in Library: \(String(describing: rig.card()?.status))")
        return reference
    }

    static func finish(_ rig: Rig, _ reference: NativeTaskReference, stale: NativeTaskSnapshot? = nil, newerEdit: Bool = false) async throws {
        rig.gate[NativeWorkStopSelftest.finish] = true
        rig.store.retryNativeTask(reference.id.uuidString)
        rig.store.retryNativeTask(reference.id.uuidString)
        let reopened = try await rig.harness.wait(seconds: 20) {
            (try rig.repository.taskProjection(id: reference.id))?.snapshot?.state != .canceled
        }
        try require(reopened, "Retry reopens the stopped document")
        if let stale {
            _ = try? rig.repository.acknowledgeTaskReference(id: reference.id, snapshot: stale)
            _ = try? rig.repository.acknowledgeTaskCancellation(id: reference.id, snapshot: stale)
            _ = try? rig.repository.projectTask(id: reference.id, snapshot: stale, cursor: 0, connectionNote: nil, lease: nil, generation: nil)
            try require((try rig.saved(reference))?.snapshot?.state != .canceled
                        && (try rig.repository.taskProjection(id: reference.id))?.snapshot?.state != .canceled,
                        "A stopped snapshot that arrives after Retry never puts the work back to stopped")
        }
        let done = try await rig.harness.wait(seconds: 30) {
            try rig.engineState(reference) == "completed" && (try rig.repository.taskProjection(id: reference.id))?.snapshot?.state == .completed
                && (try versions(rig)).contains { $0.details.unfinished == false }
                && (try rig.repository.taskResultDeliveries())[reference.id] != nil
        }
        try require(done, "Retry finishes the document, posts its result and saves it: \(String(describing: try rig.engineState(reference)))")
        let results = try rig.repository.messages(conversationID: rig.conversationID).filter {
            $0.delivery?.referenceID == reference.id.uuidString && $0.delivery?.isResult == true
        }
        let delivery = results.first?.delivery
        try require(results.count == 1 && delivery?.document == true && delivery?.finished == !newerEdit
                    && (delivery?.needsReview == true) == newerEdit,
                    "The original conversation gets one document, marked for review only when a newer edit exists: \(results.count), \(String(describing: delivery))")
        try require(try rig.eventKinds(reference).filter { $0 == NativeTaskStore.reopenedEvent }.count == 1,
                    "Two Retry presses reopen the work once: \(try rig.eventKinds(reference))")
        guard let ended = try rig.saved(reference) else { throw NativeTaskFixture.Failure.assertion("Document retry: the work is still saved") }
        try require(!NativeTaskProjection.reopens(reference: ended, snapshot: (try rig.repository.taskProjection(id: reference.id))?.snapshot)
                    && !OngoingWork.item(ended).retries && !TasksActions.offered(TasksList.row(ended, order: 0)).contains(.retry),
                    "A finished document offers no Retry, on its card, in the panel or in the work list")
    }

    static func retryDuringStop(throughTracker: Bool) async throws {
        let url = try NativeWorkStopSelftest.savedFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let before = try Rig(saved: url)
        let reference = try await stopPartway(before)
        let partial = try versions(before)
        let confirmed = try await before.harness.wait(seconds: 20) { try before.saved(reference)?.cancelDelivered == true }
        try require(confirmed, "The first Stop finishes before replaying its delivery")
        await before.stop()
        var retried = false
        let rig = try Rig(saved: url, reopening: before) { tracker in
            guard !retried else { return }
            retried = true
            await tracker.retry(reference.id)
            await tracker.retry(reference.id)
        }
        _ = try rig.repository.mutateTaskReference(reference.id) { $0.cancelDelivered = false }
        if throughTracker { await rig.tracker.deliverCancellation(reference.id) }
        else { await rig.service.recoverPending() }
        await rig.tracker.deliverCancellation(reference.id)
        let events = try rig.eventKinds(reference)
        try require(retried && events.last == NativeTaskStore.reopenedEvent && events.filter { $0 == NativeTaskStore.reopenedEvent }.count == 1
                    && (try rig.engineState(reference)) == "queued", "Two retries during a delayed Stop reopen the document once: \(events)")
        try require(try rig.saved(reference)?.cancelRequested == false && rig.saved(reference)?.lastDeliveryError == nil
                    && rig.repository.taskProjection(id: reference.id)?.snapshot?.state == .queued,
                    "The late Stop leaves the reopened card and saved request alone")
        try await rig.start()
        let writing = try await rig.harness.wait(seconds: 20) {
            try rig.gate[NativeWorkStopSelftest.drafting] && rig.engineState(reference) == "running" && rig.card()?.canCancel == true
        }
        try require(writing, "The reopened document continues writing")
        rig.store.cancelNativeTask(reference.id.uuidString)
        let stopped = try await rig.harness.wait(seconds: 20) {
            try rig.engineState(reference) == "canceled" && rig.card()?.status == .stopped && rig.card()?.canRetry == true
        }
        try require(stopped && (try rig.eventKinds(reference)).filter { $0 == "canceled" }.count == 2,
                    "A new Stop still stops the reopened document")
        try require(try versions(rig).first?.id == partial.first?.id && text(rig, partial.first).contains(first)
                    && rig.repository.taskResultDeliveries()[reference.id] == nil,
                    "Stopping again keeps the original partial version without a finished delivery")
        await rig.stop()
    }

    static func stoppedThenRelaunchedThenRetried() async throws {
        let url = try NativeWorkStopSelftest.savedFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let before = try Rig(saved: url)
        let reference = try await stopPartway(before)
        try require(before.card()?.canRetry == true, "A stopped document with a written section offers Retry")
        if let saved = try before.saved(reference) {
            try require(OngoingWork.item(saved).retries, "All work offers Retry for the stopped document")
            try require(TasksActions.offered(TasksList.row(saved, order: 0)).contains(.retry), "The work list offers Retry for the stopped document")
        }
        let partial = try versions(before)
        try require(partial.count == 1 && partial.first?.details.unfinished == true && text(before, partial.first).contains(first),
                    "The stopped document is one unfinished Library entry with its written section")
        let stale = try before.repository.taskProjection(id: reference.id)?.snapshot
        await before.stop()
        let rig = try Rig(saved: url, reopening: before)
        try await rig.start()
        let shown = try await rig.harness.wait(seconds: 20) { rig.card()?.status == .stopped && rig.card()?.canRetry == true }
        try require(shown, "After a relaunch the stopped card still offers Retry: \(String(describing: rig.card()))")
        try await finish(rig, reference, stale: stale)
        let kept = try versions(rig)
        try require(try rig.repository.listArtifacts().count == 1 && kept.count == 2, "Retry finishes into the same Library entry: \(kept.count) versions")
        let finished = text(rig, kept.last)
        try require(finished.contains(first) && finished.contains(second), "The finished version keeps the written section and adds the rest: \(finished)")
        try require(text(rig, kept.first) == text(before, partial.first), "The stopped version is kept one version back")
        if let stale, let current = try rig.repository.taskReference(id: reference.id) {
            try await rig.repository.database.write { db in
                NativeTaskDelivery.saveToLibrary(db, directory: rig.repository.artifactDirectory, reference: current, snapshot: stale,
                                                 conversationID: rig.conversationID, at: Date())
            }
        }
        let replayed = try versions(rig)
        try require(replayed.map(\.id) == kept.map(\.id), "An old stopped delivery replayed after the finish changes nothing")
        _ = try rig.repository.deliverTaskMessages(id: reference.id)
        try require(try versions(rig).map(\.id) == kept.map(\.id), "Delivering the finished work again writes nothing")
        await rig.stop()
    }

    static func editCrossesTheFinish() async throws {
        let rig = try Rig()
        let reference = try await stopPartway(rig)
        guard let record = try rig.repository.listArtifacts().first, let partial = try versions(rig).first else {
            throw NativeTaskFixture.Failure.assertion("Document retry: the stopped document is in Library")
        }
        let own = "# Winter reading plan\n\nMy own notes."
        guard case .saved = try rig.repository.saveDocumentEdit(artifactID: record.id, text: own, from: partial.id, force: false) else {
            throw NativeTaskFixture.Failure.assertion("Document retry: his edit saves")
        }
        try await finish(rig, reference, newerEdit: true)
        let kept = try versions(rig)
        try require(kept.count == 3 && text(rig, kept.last) == own && kept.last?.sourceKey != partial.sourceKey,
                    "His edit stays the current version when the finish lands after it")
        try require(kept.dropLast().last?.details.unfinished == false && text(rig, kept.dropLast().last).contains(second),
                    "The finish is kept one version back, under his edit")
        try require(try rig.repository.listArtifacts().first?.title == record.title, "The entry keeps its name")
        await rig.stop()
    }

    static func reshaped(_ snapshot: NativeTaskSnapshot, state: String, reason: String?, drafts: [String]? = nil) throws -> NativeTaskSnapshot {
        var object = try JSONSerialization.jsonObject(with: try nativeTaskEncoded(snapshot)) as? [String: Any] ?? [:]
        object["state"] = state
        var checkpoint = object["checkpoint"] as? [String: Any] ?? [:]
        checkpoint["failure_reason"] = reason
        if let drafts { checkpoint["drafts"] = drafts }
        object["checkpoint"] = checkpoint
        return try JSONDecoder().decode(NativeTaskSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
    }

    static func gate() throws {
        let repository = try NativeTaskDeliverySelftest.memoryRepository()
        let request = try NativeResearchTaskRequest(objective: "Winter reading notes", deliverables: ["One page"], workerType: "document", title: "Winter reading plan")
        let reference = try repository.prepareTaskReference(origin: try NativeTaskDeliverySelftest.origin(repository, conversationID: UUID().uuidString),
                                                            engine: NativeTaskLocalEngine.identity, request: request, profile: nil)
        let remote = UUID().uuidString.lowercased()
        var bound = reference
        bound.remoteTaskID = remote
        let checkpoint: [String: Any] = ["phase": "draft", "outline": [["heading": "Week one", "instructions": "List the books"],
                                                                      ["heading": "Week two", "instructions": "List the books"]],
                                         "drafts": [first]]
        let object: [String: Any] = ["id": remote, "worker_type": "document", "payload": try NativeTaskStore.object(try nativeTaskEncoded(reference.createRequest.payload)),
                                     "state": "canceled", "checkpoint": checkpoint, "result": NSNull(), "decision": NSNull(), "decision_reply": NSNull(),
                                     "cancel_requested": true, "pause_requested": false, "generation": 3, "created_at": 1.0, "updated_at": 2.0]
        let stopped = try JSONDecoder().decode(NativeTaskSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        try require(NativeTaskProjection.reopens(reference: bound, snapshot: stopped), "A stopped document with a written section can be retried")
        try require(NativeTaskProjection.reopens(reference: bound, snapshot: try reshaped(stopped, state: "failed", reason: "generation_failed")),
                    "A failed document with a written section can be retried")
        for reason in NativeTaskProjection.restartsOnly {
            try require(!NativeTaskProjection.reopens(reference: bound, snapshot: try reshaped(stopped, state: "failed", reason: reason)),
                        "A failure whose card says to start over offers no Retry: \(reason)")
        }
        try require(!NativeTaskProjection.reopens(reference: bound, snapshot: try reshaped(stopped, state: "canceled", reason: nil, drafts: [])),
                    "A document stopped before any section was written offers no Retry")
        for state in ["running", "completed", "queued", "needs_decision"] {
            try require(!NativeTaskProjection.reopens(reference: bound, snapshot: try reshaped(stopped, state: state, reason: nil)),
                        "Only stopped or failed work can be retried: \(state)")
        }
        var replaced = bound
        replaced.replacedBy = UUID()
        try require(!NativeTaskProjection.reopens(reference: replaced, snapshot: stopped), "Work that was replaced offers no Retry")
        var unbound = bound
        unbound.remoteTaskID = UUID().uuidString.lowercased()
        try require(!NativeTaskProjection.reopens(reference: unbound, snapshot: stopped), "A snapshot of other work offers no Retry")
    }

    static func storeTransition() throws {
        let repository = try LocalChatRepository(inMemory: true)
        let store = NativeTaskStore(database: repository.database)
        let checkpoint = try NativeTaskStore.canonical(["phase": "draft", "drafts": [first], "failure_reason": "generation_failed", "retry": true, "attempt": "old"])
        let made = try store.create(workerType: "document", payload: Data("{\"query\":\"Winter reading\"}".utf8), idempotencyKey: UUID().uuidString)
        try repository.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET state = 'failed', cancel_requested = 1, checkpoint = ?, result = '{}' WHERE id = ?",
                           arguments: [String(decoding: checkpoint, as: UTF8.self), made.id])
        }
        let before = try store.get(made.id)
        let reopened = try repository.database.write { db in try NativeTaskStore.reopen(db, made.id) }
        let saved = try NativeTaskStore.object(reopened.checkpoint)
        try require(reopened.state == .queued && !reopened.cancelRequested && reopened.generation == before.generation + 1 && reopened.result == nil,
                    "Reopening queues the work again with a new generation and no old result")
        try require((saved["drafts"] as? [String]) == [first] && saved["failure_reason"] == nil && (saved["retry"] as? Bool) == false
                    && (saved["attempt"] as? String).map { $0 != "old" && !$0.isEmpty } == true,
                    "Reopening keeps the written sections and clears only the failure and the attempt")
        var refused = false
        do { _ = try repository.database.write { db in try NativeTaskStore.reopen(db, made.id) } } catch { refused = true }
        try require(refused && (try store.get(made.id)).generation == reopened.generation, "Queued work is not reopened a second time")
        let research = try store.create(workerType: "research", payload: Data("{\"query\":\"Quiet rooms\"}".utf8), idempotencyKey: UUID().uuidString)
        try repository.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET state = 'canceled' WHERE id = ?", arguments: [research.id])
        }
        var researchRefused = false
        do { _ = try repository.database.write { db in try NativeTaskStore.reopen(db, research.id) } } catch { researchRefused = true }
        try require(researchRefused && (try store.get(research.id)).state == .canceled, "Research is never reopened")
    }
}
