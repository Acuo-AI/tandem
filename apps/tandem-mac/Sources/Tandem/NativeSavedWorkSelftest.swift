import Foundation
import GRDB

@MainActor
enum NativeSavedWorkSelftest {
    struct Fixture {
        let request: NativeTaskReference
        let running: String
        let queued: String
        let canceled: String
        let done: String
        let approval: String
        let scope: Data
        let document: String
        let revision: String
    }

    static let body = String(repeating: "A section of the guide.\n", count: 40000)

    static func open(_ url: URL) throws -> NativeCompanionHarness {
        try NativeCompanionHarness(rules: [.networkSends: .act], saved: NativeTaskFixture.repository(url)) { messages in
            if messages.contains(where: { $0.role == "tool" }) {
                return .text("The north bed was watered. You confirmed the south bed was watered.")
            }
            return .init(content: "", toolCalls: [
                .init(id: "north", name: "water_bed", arguments: #"{"bed":"north"}"#),
                .init(id: "south", name: "water_bed", arguments: #"{"bed":"south"}"#)
            ], finishReason: "tool_calls")
        }
    }

    static func seed(_ url: URL) async throws -> Fixture {
        let harness = try open(url)
        let store = harness.store
        func create() throws -> NativeTaskRecord {
            try store.create(workerType: "document", payload: NativeTaskStore.emptyObject, idempotencyKey: UUID().uuidString)
        }
        let canceled = try store.cancel(create().id)
        let done = try create()
        guard let started = try store.claim(workerTypes: ["document"]) else { throw NativeTaskStoreError.notFound }
        _ = try store.commitStep(done.id, generation: started.generation,
                                 step: .init(state: .completed, result: NativeTaskStore.emptyObject))
        let queued = try create()
        let document = try harness.create("Write a guide")
        guard let active = try store.claim(workerTypes: ["companion"]) else { throw NativeTaskStoreError.notFound }
        let blobs = NativeHeldDocumentStore(database: store.database)
        let revision = try blobs.save(NativeCompanionHeld(result: body), task: active)
        var pending = NativeCompanionCheckpoint()
        let events = [
            NativeTheseusHistorySelftest.event(0, type: "message", data: ["text": .string("Original notes")]),
            NativeTheseusHistorySelftest.event(1, type: "message", data: ["text": .string("Short summary")])
        ]
        let history = NativeTheseusHistory(version: 2, sessionId: UUID().uuidString, position: 2, active: [1],
                                       pending: nil, events: events)
        let snapshot = try JSONDecoder().decode(NativeTaskPlainJSON.self, from: nativeTaskEncoded(history))
        pending.usesHistory = true
        pending.historyRevision = try NativeTheseusStateStore(database: store.database)
            .append(snapshot, task: active, previous: nil, calls: [], results: [])
        pending.pending = .init(kind: NativeCompanionWorker.documentKind, held: .init(revision: revision))
        _ = try store.commitStep(document, generation: active.generation,
            step: NativeCompanionWorker.decide(pending, "Save this guide?", ["approve", "decline"]))

        let asks = try NativeCompanionHarness(rules: [.networkSends: .ask], saved: harness.repository,
                                              script: NativeTheseusSelftest.garden)
        let approval = try asks.create("Check the garden and water the north bed")
        let question = try await NativeTheseusSelftest.settle(asks)
        guard let scope = question.decision, question.state == .needsDecision,
              try asks.decision(question)["digest"] != nil else { throw NativeTaskStoreError.notFound }

        let words = "Water the north and south beds"
        let request = try NativeAssignmentSelftest.reference(harness, words: words, assignment: words)
        let id = try NativeAssignmentSelftest.start(harness, request)
        let first = try await NativeTheseusSelftest.step(harness)
        var untagged = try NativeTheseusWorker.restored(first.checkpoint)
        untagged.workerReader = nil
        let legacy = String(decoding: try untagged.encoded(), as: UTF8.self)
        try await store.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [legacy, id])
        }
        _ = try await NativeTheseusSelftest.step(harness, commit: false)
        guard let south = try harness.effects(id).first(where: { $0.proposal.argumentsJSON.contains("south") }) else {
            throw NativeTaskStoreError.notFound
        }
        try NativeTaskFixture.require(harness.service.appliedCount == 2, "Both writes finished before the interruption")
        try await store.database.write { db in
            try db.execute(sql: "UPDATE native_effect_ledger SET state = 'admitted', receipt_json = NULL WHERE digest = ?", arguments: [south.digest])
        }
        return Fixture(request: request, running: id, queued: queued.id, canceled: canceled.id, done: done.id,
                       approval: approval, scope: scope, document: document, revision: revision)
    }

    static func verify(_ url: URL, _ fixture: Fixture, finish: Bool) async throws {
        let harness = try open(url)
        let store = harness.store
        _ = try store.recover()
        _ = try harness.ledger.recoverAtBringUp()
        try NativeTheseusSelftest.require(try store.get(fixture.queued).state == .queued &&
            store.get(fixture.canceled).state == .canceled && store.get(fixture.done).state == .completed &&
            store.get(fixture.approval).decision == fixture.scope, "Existing jobs and approval scope survive reopening")
        let draft = try NativeTheseusWorker.restored(store.get(fixture.document).checkpoint)
        let saved = try NativeHeldDocumentStore(database: store.database).load(fixture.revision, taskID: fixture.document)
        try NativeTheseusSelftest.require(draft.pending?.held?.revision == fixture.revision &&
            saved.result == body, "The same guide remains linked")
        guard let revision = draft.historyRevision else { throw NativeTaskStoreError.notFound }
        let history = NativeTheseusStateStore(database: store.database)
        let restored = try JSONDecoder().decode(NativeTheseusHistory.self, from: history.load(revision, taskID: fixture.document))
        let earlier = try history.evidence(taskID: fixture.document, revision: revision, range: 0..<1)
        try NativeTaskFixture.require(restored.events.count == 1 && earlier.count == 1 &&
            earlier.first?.value != restored.events.first?.value, "Compaction keeps the original evidence outside the active summary")
        var record = try store.get(fixture.running)
        if record.state == .queued { record = try await NativeTheseusSelftest.settle(harness) }
        if record.state == .needsDecision {
            let checkpoint = try NativeTheseusWorker.restored(record.checkpoint)
            try NativeTaskFixture.require(checkpoint.workerReader == .delegated, "Untagged work keeps its original reader")
            let receipts = try harness.effects(record.id)
            try RuntimeBehaviorFixture.project(harness.repository, fixture.request, record)
            guard let card = try RuntimeBehaviorFixture.card(harness.repository, fixture.request) else {
                throw NativeTaskStoreError.notFound
            }
            try RuntimeBehaviorSelftest.confirmation(question: card.milestoneLine.plain(name: "Ada"),
                details: card.details.map { CompanionPermissionText.savedDetails($0, service: card.service?.service) })
            try NativeTheseusSelftest.require(receipts.count == 2 &&
                receipts.contains { $0.state == .completed && $0.proposal.argumentsJSON.contains("north") } &&
                receipts.contains { $0.state == .uncertain && $0.digest == checkpoint.pending?.digest } &&
                checkpoint.pending?.callID == "south", "Only south needs a decision")
            if finish {
                try harness.reply(record, "it_happened")
                let resumed = try await NativeTheseusSelftest.step(harness)
                let responses = try NativeTheseusWorker.restored(resumed.checkpoint).transcript.compactMap(\.toolCallID)
                try NativeTaskFixture.require(responses == ["north", "south"], "Restored replies keep call order")
                record = try await NativeTheseusSelftest.settle(harness)
            }
        }
        if finish {
            try RuntimeBehaviorFixture.project(harness.repository, fixture.request, record)
            let results = try RuntimeBehaviorFixture.results(harness.repository, fixture.request)
            try NativeTaskFixture.require(record.state == .completed && results.count == 1 &&
                results[0].text.contains("confirmed"), "A single delivery records assisted recovery")
        } else {
            try NativeTaskFixture.require(record.state == .needsDecision, "The unresolved write stays pending")
        }
        try NativeTaskFixture.require(harness.service.appliedCount == 0, "Reopening never repeats either action")
    }

    static func unreadable() async throws {
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text("Unexpected") }
        let id = try harness.create()
        var legacy = NativeCompanionCheckpoint()
        legacy.rounds = 1
        legacy.pending = .init(kind: "approval", digest: "saved")
        try NativeTaskFixture.require(NativeWorkerSnapshot.reader(for: legacy) == .companion, "Older work stays on its original reader")
        var object = try NativeTaskStore.object(legacy.encoded())
        object["workerReader"] = "future/2"
        let data = try NativeTaskStore.canonical(object)
        guard let initial = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskStoreError.notFound }
        _ = try harness.store.commitStep(id, generation: initial.generation,
            step: .init(state: .needsDecision, checkpoint: data, decision: NativeTaskStore.canonical(["choices": ["approve"]])))
        let approval = try harness.store.get(id)
        try harness.reply(approval, "approve")
        guard let claimed = try harness.store.claim(workerTypes: ["companion"]) else { throw NativeTaskStoreError.notFound }
        let worker = NativeTaskWorker(timeoutSeconds: 5) { task in
            _ = try NativeWorkerSnapshot.companion(task.checkpoint)
            return .failed(checkpoint: task.checkpoint, reason: "unexpected")
        }
        let dispatcher = NativeTaskDispatcher(store: harness.store, workers: ["companion": worker])
        await dispatcher.runStep(claimed)
        _ = try harness.store.recover()
        let held = try harness.store.get(id)
        let card = try NativeTheseusSelftest.shown(harness, held).card
        try NativeTaskFixture.require(held.state == .paused && held.checkpoint == data && claimed.decisionReply != nil &&
            held.decisionReply == claimed.decisionReply && card.milestone.contains("couldn’t be read"),
            "An unknown reader leaves the saved decision and bytes intact and explains the pause")
    }

    static func damagedDocument() async throws {
        let harness = try NativeDocumentSaveSelftest.harness(spoken: true)
        let id = try harness.create(NativeDocumentSaveSelftest.assignment)
        let question = try await NativeTheseusSelftest.settle(harness)
        let saved = try NativeTheseusWorker.restored(question.checkpoint)
        guard let key = saved.historyRevision, let original = saved.pending?.held?.result else {
            throw NativeTaskFixture.Failure.assertion("The completed guide awaits approval")
        }
        let db = harness.store.database
        let manifest = try await db.write { db -> Data in
            guard let bytes = try Data.fetchOne(db, sql: "SELECT manifest FROM native_dsh_segments WHERE task_id = ? AND revision = ?",
                                                arguments: [id, key]) else { throw NativeTaskStoreError.notFound }
            try db.execute(sql: "UPDATE native_dsh_segments SET manifest = X'00' WHERE task_id = ? AND revision = ?", arguments: [id, key])
            return bytes
        }
        try harness.reply(question, "approve")
        let retry = try await NativeTheseusSelftest.step(harness)
        try NativeTaskFixture.require(retry.state == .needsDecision && retry.result == nil, "Unreadable history pauses delivery")
        try await db.write { db in
            try db.execute(sql: "UPDATE native_dsh_segments SET manifest = ? WHERE task_id = ? AND revision = ?", arguments: [manifest, id, key])
        }
        try harness.reply(retry, "retry")
        let restored = try await NativeTheseusSelftest.settle(harness)
        try NativeTheseusSelftest.require(restored.state == .needsDecision && restored.result == nil &&
            (try NativeTheseusWorker.restored(restored.checkpoint)).pending == saved.pending &&
            (try harness.decision(restored))["choices"] as? [String] == ["decline", "approve"],
            "Retry restores the original document decision without approving or declining it")
        try harness.reply(restored, "approve")
        let delivered = try await NativeTheseusSelftest.settle(harness)
        try NativeTheseusSelftest.require(delivered.state == .completed && delivered.result == Data(original.utf8) &&
            (try NativeDocumentSaveSelftest.shown(harness.result(delivered))).artifact != nil &&
            harness.model.callCount == 1, "Approval delivers the same full guide without regenerating it")
    }

    static func run() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("previous.sqlite")
        let fixture = try await seed(original)
        let upgraded = directory.appendingPathComponent("upgrade.sqlite")
        try FileManager.default.copyItem(at: original, to: upgraded)
        try await verify(upgraded, fixture, finish: false)
        try await verify(upgraded, fixture, finish: false)
        let rollback = directory.appendingPathComponent("rollback.sqlite")
        try FileManager.default.copyItem(at: upgraded, to: rollback)
        let before = try NativeTaskFixture.repository(rollback)
        let task = try NativeTaskStore(database: before.database).get(fixture.running)
        let legacy = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: task.checkpoint)
        try NativeTaskFixture.require(legacy.usesHistory == true && legacy.pending?.callID == "south",
                                      "The earlier reader can find the unresolved write")
        try await verify(rollback, fixture, finish: true)
        try await verify(rollback, fixture, finish: true)
        try await verify(upgraded, fixture, finish: true)
        let reopened = try open(upgraded)
        try reopened.reply(reopened.store.get(fixture.document), "approve")
        guard let claimed = try reopened.store.claim(workerTypes: ["companion"]), claimed.id == fixture.document else {
            throw NativeTaskStoreError.notFound
        }
        let blobs = NativeHeldDocumentStore(database: reopened.store.database)
        _ = try blobs.save(NativeCompanionHeld(result: "New draft"), task: claimed)
        _ = try reopened.store.recover()
        try NativeTaskFixture.require(try blobs.load(fixture.revision, taskID: claimed.id).result == body,
            "A crash before saving the replacement pointer keeps the approved guide")
        try await unreadable()
        try await damagedDocument()
        print("Saved work OK: upgrade, restart, approval, draft, delivery and interrupted writes")
    }
}
