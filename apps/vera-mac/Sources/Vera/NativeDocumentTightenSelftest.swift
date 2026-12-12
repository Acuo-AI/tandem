import Foundation
import GRDB

enum DocumentTightenFixture {
    static let title = "Bench guide"
    static let length = "one page"
    static let untightened = "# Bench guide\n\n## Layout\n\nRevised revise-0.\n\n## Tools\n\nRevised revise-1.\n"
    static let tightened = "# Bench guide\n\n## Layout\n\nShort.\n\n## Tools\n\nShorter.\n"
    static let reworded = "# Bench guide\n\n## Bench layout\n\nShort.\n\n## Tools\n\nShorter.\n"
    static let scenarios: [String] = ["usable", "reworded", "unchanged", "empty", "wire-empty", "cut", "dropped", "reordered", "doubled", "repeated", "longer", "chatty", "failed"]

    static func tightenReply(_ scenario: String, job: NativeTaskGenerationJob) async throws -> NativeTaskGenerationCompletion {
        switch scenario {
        case "usable": return .text("# Bench guide\n\n## Layout\n\nShort.\n\n## Tools\n\nShorter.")
        case "reworded": return .text("# Bench guide\n\n## Bench layout\n\nShort.\n\n## Tools\n\nShorter.")
        case "unchanged": return .text(untightened)
        case "empty": return .text("   ")
        case "wire-empty": return try await TaskReplyCauseWire.complete("empty", job: job)
        case "cut": return try await TaskReplyCauseWire.complete("length", job: job)
        case "dropped": return .text("# Bench guide\n\n## Layout\n\nShort.")
        case "reordered": return .text("## Tools\n\nShorter.\n\n## Layout\n\nShort.")
        case "doubled": return .text("## Layout\n\nShort.\n\n## Layout\n\nShort.\n\n## Tools\n\nShorter.")
        case "repeated": return .text("## Bench layout\n\nShort.\n\n## Bench layout\n\nShort.")
        case "longer": return .text("## Layout\n\nRevised revise-0, now with a good many more words than it had.\n\n## Tools\n\nRevised revise-1.")
        case "chatty": return .text("Here it is, shorter.\n\n## Layout\n\nShort.\n\n## Tools\n\nShorter.")
        default: throw NativeTaskGenerationFailure(code: "provider_unavailable")
        }
    }

    static func reply(_ job: NativeTaskGenerationJob, scenario: String) async throws -> NativeTaskGenerationCompletion {
        if job.phase.hasPrefix("tighten") { return try await tightenReply(scenario, job: job) }
        return DocumentLengthFixture.reply(job, name: nil)
    }

    static func used(_ scenario: String) -> Bool {
        ["usable", "reworded", "unchanged"].contains(scenario)
    }

    static func document(_ job: NativeTaskGenerationJob) -> String? {
        guard let data = job.messages.last?.content.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["document"] as? String
    }
}

@MainActor
extension SelfTest {
    static func runDocumentTighten() async throws {
        try tightenSavedShape()
        try tightenPinnedWithoutLength()
        try await tightenOnePass()
        try await tightenWithoutLength()
        try await tightenReplies()
        try await tightenStopped()
        try await tightenRelaunch()
        try await tightenOldCheckpoint()
        try await tightenEndedEarly()
        try await tightenBulletList()
        try tightenLengthRead()
        try await tightenLengthFromMessage()
        try await tightenRepeats()
        try await tightenStoppedOnRepeat()
        print("  document tighten OK (saved shape, requests unchanged without a length, one measured pass, usable and unusable replies, stop during the pass, relaunch during the pass, old progress, ended early, exact bullets, lengths read in code, length from the person's message, measured and tightened up to three times, stop on a later try)")
    }

    private static func tightenHarness(_ repository: LocalChatRepository, _ counter: NativeTaskEngineCounter, _ recorder: NativeTaskJobRecorder,
                                       reply: @escaping @Sendable (NativeTaskGenerationJob) async throws -> NativeTaskGenerationCompletion) throws -> NativeTaskEngineHarness {
        try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter, identity: { _ in DocumentLengthFixture.identity }) { job in
            await recorder.record(job)
            return try await reply(job)
        }
    }

    private static func tightenSubmit(_ harness: NativeTaskEngineHarness, brief: String = DocumentLengthFixture.brief, title: String? = DocumentTightenFixture.title,
                                      length: String?) async throws -> NativeTaskReference {
        let request = try NativeResearchTaskRequest(objective: brief, deliverables: DocumentLengthFixture.inputs, workerType: "document", title: title, length: length)
        return try await harness.service.submit(origin: try NativeTaskFixture.origin(harness.repository), request: request, profile: harness.profile)
    }

    private static func tightenCheckpoint(_ harness: NativeTaskEngineHarness, _ reference: NativeTaskReference) throws -> NativeDocumentCheckpoint {
        try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: try harness.engine.store.get(reference.remoteTaskID!).checkpoint)
    }

    private static func tightenReport(_ repository: LocalChatRepository, _ reference: NativeTaskReference) throws -> String {
        try repository.taskProjection(id: reference.id)?.snapshot?.result?.report ?? ""
    }

    private static func tightenCard(_ repository: LocalChatRepository, _ reference: NativeTaskReference) throws -> NativeTaskCardPresentation? {
        guard let saved = try repository.taskReference(id: reference.id), let snapshot = try repository.taskProjection(id: reference.id)?.snapshot else { return nil }
        return try NativeTaskProjection.display(reference: saved, snapshot: snapshot).card
    }

    private static func tightenNeverAsked(_ harness: NativeTaskEngineHarness, _ reference: NativeTaskReference) throws -> Bool {
        let checkpoint = try tightenCheckpoint(harness, reference)
        let answered = try harness.engine.store.events(taskID: reference.remoteTaskID!).contains { $0.kind == "decision_received" }
        return !answered && !checkpoint.retry && checkpoint.pauseCause == nil && checkpoint.failureReason == nil
    }

    private static func tightenSavedShape() throws {
        let require = NativeTaskFixture.require
        let fresh = String(decoding: try NativeDocumentCheckpoint().encoded(), as: UTF8.self)
        try require(!fresh.contains("tighten") && !fresh.contains("stop_delivers"), "A checkpoint with nothing to tighten saves no new fields: \(fresh)")
        let old = "{\"attempt\":\"oldattempt\",\"drafts\":[\"\",\"\"],\"errors\":[],\"outline\":[{\"heading\":\"Layout\",\"instructions\":\"Cover Layout\"},{\"heading\":\"Tools\",\"instructions\":\"Cover Tools\"}],\"phase\":\"assemble\",\"retry\":false,\"revisions\":[\"Kept layout.\",\"Kept tools.\"]}"
        let decoded = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: Data(old.utf8))
        try require(decoded.tightened == nil && decoded.tightenUsed == nil && decoded.tightenPages == nil && decoded.tightenWords == nil && decoded.stopDelivers == nil,
                    "Progress saved before this change reads back with no tightening")
        var sized = try DocumentLengthFixture.payload(title: DocumentTightenFixture.title)
        sized.length = DocumentTightenFixture.length
        try require(!NativeDocumentWorker.tightens(sized, decoded), "Progress saved before this change is not tightened")
        var pending = decoded
        pending.tightened = false
        try require(NativeDocumentWorker.tightens(sized, pending), "A document started with a length waits for its pass")
        try require(!NativeDocumentWorker.tightens(try DocumentLengthFixture.payload(title: DocumentTightenFixture.title), pending), "No stated length, no pass")
        pending.bulletCount = 3
        try require(!NativeDocumentWorker.tightens(sized, pending), "An exact list is never tightened")
        var done = decoded
        done.tightened = true
        done.tightenUsed = true
        done.tightenPages = 2
        done.tightenWords = 640
        let round = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: try done.encoded())
        try require(round == done, "The pass and its measurements save and read back")
    }

    private static func tightenPinnedWithoutLength() throws {
        let require = NativeTaskFixture.require
        let plain = try DocumentLengthFixture.payload(title: DocumentTightenFixture.title)
        var compared = 0
        for (name, checkpoint) in DocumentLengthFixture.checkpoints() {
            let built = NativeDocumentWorker.messages(payload: plain, checkpoint: checkpoint, identity: DocumentLengthFixture.identity)
            let pinned = DocumentLengthFixture.today["titled \(name)"]
            try require(pinned != nil && DocumentLengthFixture.digest(built) == pinned, "With no length the \(name) request is byte for byte what it was before")
            compared += 1
        }
        try require(compared == DocumentLengthFixture.checkpoints().count, "Every pinned request was compared: \(compared)")
    }

    private static func tightenOnePass() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try tightenHarness(repository, counter, recorder) { try await DocumentTightenFixture.reply($0, scenario: "usable") }
        try await harness.start()
        let reference = try await tightenSubmit(harness, length: DocumentTightenFixture.length)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A document with a length finishes")
        let jobs = await recorder.all()
        let phases = jobs.map(\.phase)
        try require(phases == ["outline", "draft-0", "draft-1", "revise-0", "revise-1", "tighten"],
                    "Exactly one tightening request, after the last revision: \(phases)")
        let job = jobs[jobs.count - 1]
        let content = DocumentDownloadContent(title: DocumentTightenFixture.title, text: DocumentTightenFixture.untightened, sources: [])
        let data = try DocumentDownload.pdf(content, paper: DocumentDownload.paper())
        let pages = NativeToolEvalDocumentPages.pages(data)
        let words = DocumentTightenFixture.untightened.split(whereSeparator: \.isWhitespace).count
        try require(pages != nil && pages! >= 1, "The document makes a PDF to count")
        let system = DocumentLengthFixture.system(job)
        let sentence = NativeDocumentWorker.tightenRequest(DocumentTightenFixture.length, pages: pages, words: words)
        try require(system.contains(sentence) && system.contains("\"one page\""), "The request quotes the person's words and says what was measured: \(system)")
        try require(system.contains("It came to \(pages!) \(pages == 1 ? "page" : "pages") as it prints and \(words) words."), "The measured pages and words are in the request")
        try require(DocumentTightenFixture.document(job) == DocumentTightenFixture.untightened, "The whole document goes with the request")
        let numbers = ResourcePolicyFixture.found("[0-9]+", in: system)
        try require(numbers == [String(pages!), String(words)], "The only numbers in the request are the measured ones: \(numbers)")
        let patterns: [String] = ["at most \\d", "under \\d", "no more than \\d", "up to \\d", "\\d+ sections", "\\d+ characters"]
        let everything = job.messages.map(\.content).joined(separator: "\n")
        for pattern in patterns {
            let found = ResourcePolicyFixture.found("(?i)" + pattern, in: everything)
            try require(found.isEmpty, "No made-up size reaches the writer: \(found)")
        }
        let checkpoint = try tightenCheckpoint(harness, reference)
        try require(checkpoint.tightened == true && checkpoint.tightenUsed == true && checkpoint.tightenPages == pages && checkpoint.tightenWords == words,
                    "The pass and what it measured are saved")
        try require(try tightenReport(repository, reference) == DocumentTightenFixture.tightened, "A usable tightened reply replaces the document")
        let card = try tightenCard(repository, reference)
        try require(card?.status == .completed && card?.milestone.isEmpty == true, "The card just says the document is ready")
        await harness.stop()
    }

    private static func tightenWithoutLength() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try tightenHarness(repository, counter, recorder) { try await DocumentTightenFixture.reply($0, scenario: "usable") }
        try await harness.start()
        let reference = try await tightenSubmit(harness, length: nil)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "A document with no length finishes")
        let jobs = await recorder.all()
        try require(jobs.map(\.phase) == ["outline", "draft-0", "draft-1", "revise-0", "revise-1"], "No tightening request without a length: \(jobs.map(\.phase))")
        try require(DocumentLengthFixture.digest(jobs[0].messages) == DocumentLengthFixture.today["titled outline first"], "The plan request is what it was before")
        let raw = String(decoding: try harness.engine.store.get(reference.remoteTaskID!).checkpoint, as: UTF8.self)
        try require(!raw.contains("tighten") && !raw.contains("stop_delivers"), "Nothing about tightening is saved without a length")
        try require(try tightenReport(repository, reference) == DocumentTightenFixture.untightened, "The document is delivered as written")
        await harness.stop()
    }

    private static func tightenReplies() async throws {
        let require = NativeTaskFixture.require
        for scenario in DocumentTightenFixture.scenarios {
            let repository = try LocalChatRepository(inMemory: true)
            let counter = NativeTaskEngineCounter()
            let recorder = NativeTaskJobRecorder()
            let harness = try tightenHarness(repository, counter, recorder) { try await DocumentTightenFixture.reply($0, scenario: scenario) }
            try await harness.start()
            let reference = try await tightenSubmit(harness, length: DocumentTightenFixture.length)
            try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "The \(scenario) reply still finishes the document")
            let tightens = await recorder.all().filter { $0.phase == "tighten" }.count
            try require(tightens == 1, "One tightening request for the \(scenario) reply, never a second: \(tightens)")
            let report = try tightenReport(repository, reference)
            let expected = scenario == "usable" ? DocumentTightenFixture.tightened : scenario == "reworded" ? DocumentTightenFixture.reworded : DocumentTightenFixture.untightened
            try require(report == expected, "The \(scenario) reply delivers the right document: \(report)")
            let checkpoint = try tightenCheckpoint(harness, reference)
            try require(checkpoint.tightened == true && checkpoint.tightenUsed == DocumentTightenFixture.used(scenario) && checkpoint.stopDelivers == nil,
                        "The \(scenario) pass is marked done")
            try require(try tightenNeverAsked(harness, reference), "The \(scenario) reply never pauses or shows an error")
            let card = try tightenCard(repository, reference)
            try require(card?.status == .completed && card?.milestone.isEmpty == true, "The \(scenario) card is an ordinary finished document: \(card?.milestone ?? "")")
            await harness.stop()
        }
    }

    private static func tightenStopped() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try tightenHarness(repository, counter, recorder) { job in
            if job.phase == "tighten" {
                try await Task.sleep(for: .seconds(60))
                return .text(DocumentTightenFixture.tightened)
            }
            return DocumentLengthFixture.reply(job, name: nil)
        }
        try await harness.start()
        let reference = try await tightenSubmit(harness, length: DocumentTightenFixture.length)
        try require(try await harness.waitAsync(seconds: 120) { await counter.count("generate:tighten") >= 1 }, "The pass starts")
        let shown = try await harness.wait(seconds: 30) {
            let card = try tightenCard(repository, reference)
            return card?.milestone == NativeTaskProjection.tighteningLine && card?.status == .working
        }
        let line = try tightenCard(repository, reference)?.milestone ?? ""
        try require(shown && line == "Tightening it to the length you asked for.", "The working card reads the tightening line during the pass: \(line)")
        try require(ResourcePolicyFixture.found("[0-9]", in: line).isEmpty, "No measurement is shown to the person")
        await harness.tracker.cancel(reference.id)
        try require(try await harness.wait(seconds: 30) { try harness.state(reference) == .completed }, "Stopping during the pass delivers the document")
        try require(try tightenReport(repository, reference) == DocumentTightenFixture.untightened, "The stopped pass delivers the document as written")
        let checkpoint = try tightenCheckpoint(harness, reference)
        try require(checkpoint.tightened == true && checkpoint.tightenUsed == false, "The stopped pass is marked done")
        let card = try tightenCard(repository, reference)
        try require(card?.status == .completed && card?.milestone.isEmpty == true, "The stopped pass ends as an ordinary finished document")
        _ = try repository.deliverTaskMessages(id: reference.id)
        let arrived = try repository.messages(conversationID: reference.origin.conversationID).contains { message in
            message.displayBlocks.contains { block in
                if case .artifact(let value) = block { return value.report == DocumentTightenFixture.untightened }
                return false
            }
        }
        try require(arrived, "The finished document arrives in the conversation")
        await harness.stop()
    }

    private static func tightenRelaunch() async throws {
        let require = NativeTaskFixture.require
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = directory.appendingPathComponent("chat.sqlite")
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let firstRun = try tightenHarness(try LocalChatRepository(url: url), counter, recorder) { job in
            if job.phase == "tighten" {
                try await Task.sleep(for: .seconds(60))
                return .text(DocumentTightenFixture.tightened)
            }
            return DocumentLengthFixture.reply(job, name: nil)
        }
        try await firstRun.start()
        let reference = try await tightenSubmit(firstRun, length: DocumentTightenFixture.length)
        try require(try await firstRun.waitAsync(seconds: 120) { await counter.count("generate:tighten") >= 1 }, "The first run reaches the pass")
        await firstRun.crash()
        let saved = try firstRun.engine.store.get(reference.remoteTaskID!)
        let before = try JSONDecoder().decode(NativeDocumentCheckpoint.self, from: saved.checkpoint)
        try require(saved.state == .running && before.phase == "tighten" && before.revisions.count == 2 && before.tightened == false,
                    "Quitting during the pass leaves it in the pass with every section saved")
        let written = await counter.count(prefix: "generate:draft") + counter.count(prefix: "generate:revise")
        let secondRun = try tightenHarness(try LocalChatRepository(url: url), counter, recorder) { try await DocumentTightenFixture.reply($0, scenario: "usable") }
        try await secondRun.start()
        try require(try await secondRun.wait(seconds: 120) { try secondRun.state(reference) == .completed }, "The reopened app finishes the document")
        let rewritten = await counter.count(prefix: "generate:draft") + counter.count(prefix: "generate:revise")
        try require(written == 4 && rewritten == 4, "No section is written again after reopening: \(written) \(rewritten)")
        let tightens = await counter.count("generate:tighten")
        try require(tightens == 2, "The interrupted request is sent once more and answered: \(tightens)")
        let checkpoint = try tightenCheckpoint(secondRun, reference)
        try require(checkpoint.tightened == true && checkpoint.tightenUsed == true, "One judged reply ends the pass")
        try require(try tightenReport(secondRun.repository, reference) == DocumentTightenFixture.tightened, "The reply after reopening is used")
        try require(try tightenNeverAsked(secondRun, reference), "Reopening during the pass never asks to retry")
        await secondRun.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    private static func tightenOldCheckpoint() async throws {
        let require = NativeTaskFixture.require
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = directory.appendingPathComponent("chat.sqlite")
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let firstRun = try tightenHarness(try LocalChatRepository(url: url), counter, recorder) { job in
            if job.phase == "revise-1" {
                try await Task.sleep(for: .seconds(60))
                return ResourcePolicyFixture.text("Revised revise-1.")
            }
            return DocumentLengthFixture.reply(job, name: nil)
        }
        try await firstRun.start()
        let reference = try await tightenSubmit(firstRun, length: DocumentTightenFixture.length)
        try require(try await firstRun.waitAsync(seconds: 120) { await counter.count("generate:revise-1") >= 1 }, "The first run reaches the last revision")
        await firstRun.crash()
        let old = "{\"attempt\":\"oldattempt\",\"drafts\":[\"\",\"\"],\"errors\":[],\"outline\":[{\"heading\":\"Layout\",\"instructions\":\"Cover Layout\"},{\"heading\":\"Tools\",\"instructions\":\"Cover Tools\"}],\"phase\":\"assemble\",\"retry\":false,\"revisions\":[\"Kept layout.\",\"Kept tools.\"]}"
        let remote: String = reference.remoteTaskID!
        let relaunched = try LocalChatRepository(url: url)
        try await relaunched.database.write { db in
            try db.execute(sql: "UPDATE native_engine_tasks SET checkpoint = ? WHERE id = ?", arguments: [old, remote])
        }
        let secondRun = try tightenHarness(relaunched, counter, recorder) { try await DocumentTightenFixture.reply($0, scenario: "usable") }
        try await secondRun.start()
        try require(try await secondRun.wait(seconds: 120) { try secondRun.state(reference) == .completed }, "Progress saved at assembly before this change finishes")
        let tightens = await counter.count("generate:tighten")
        try require(tightens == 0, "Progress saved at assembly before this change is not tightened: \(tightens)")
        try require(try tightenReport(relaunched, reference) == "# Bench guide\n\n## Layout\n\nKept layout.\n\n## Tools\n\nKept tools.\n", "It is delivered as saved")
        await secondRun.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    private static func tightenEndedEarly() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try tightenHarness(repository, counter, recorder) { job in
            if job.phase == "draft-1" {
                try await Task.sleep(for: .seconds(60))
                return ResourcePolicyFixture.text("Draft for draft-1.")
            }
            return try await DocumentTightenFixture.reply(job, scenario: "usable")
        }
        try await harness.start()
        let reference = try await tightenSubmit(harness, length: DocumentTightenFixture.length)
        try require(try await harness.waitAsync(seconds: 120) { await counter.count("generate:draft-1") >= 1 }, "The second section starts")
        await harness.tracker.cancel(reference.id)
        try require(try await harness.wait(seconds: 30) { try harness.state(reference) == .canceled }, "A document stopped partway ends stopped")
        let tightens = await recorder.all().filter { $0.phase == "tighten" }.count
        let checkpoint = try tightenCheckpoint(harness, reference)
        try require(tightens == 0 && checkpoint.tightened != true && checkpoint.tightenPages == nil && checkpoint.tightenWords == nil,
                    "A document that ended early is not measured or tightened")
        await harness.stop()
    }

    private static func tightenBulletList() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try tightenHarness(repository, counter, recorder) { job in
            if job.phase == "tighten" { return .text("- One") }
            return ResourcePolicyFixture.text("- Clamp the work\n- Sweep the bench\n- Oil the vise")
        }
        try await harness.start()
        let reference = try await tightenSubmit(harness, brief: "Give me exactly 3 bullets about the workshop bench", title: "Bench list", length: DocumentTightenFixture.length)
        try require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "An exact list with a length finishes")
        let phases = await recorder.all().map(\.phase)
        try require(!phases.contains("tighten"), "An exact list is not tightened: \(phases)")
        try require(try tightenReport(repository, reference) == "# Bench list\n\n- Clamp the work\n- Sweep the bench\n- Oil the vise\n", "The list is delivered as written")
        let checkpoint = try tightenCheckpoint(harness, reference)
        try require(checkpoint.tightened != true && checkpoint.tightenPages == nil, "Nothing about the list is measured")
        await harness.stop()
    }
}

enum DocumentRepeatFixture {
    static let marks = ["tighten": "first", "tighten-2": "second", "tighten-3": "third", "tighten-4": "fourth"]

    static func words(_ count: Int, _ mark: String) -> String {
        (0..<count).map { "\(mark)\($0)" }.joined(separator: " ")
    }

    static func document(_ count: Int, _ mark: String) -> String {
        "# Bench guide\n\n## Layout\n\n\(words(count, mark))\n\n## Tools\n\n\(words(count, mark))"
    }

    static func reply(_ job: NativeTaskGenerationJob, tries: [String: Int]) -> NativeTaskGenerationCompletion {
        if let count = tries[job.phase] { return .text(document(count, marks[job.phase] ?? "other")) }
        if job.phase.hasPrefix("revise") { return ResourcePolicyFixture.text(words(700, "long")) }
        return DocumentLengthFixture.reply(job, name: nil)
    }
}

@MainActor
extension SelfTest {
    private static func tightenLengthRead() throws {
        let require = NativeTaskFixture.require
        let stated: [(String, String?)] = [
            ("Write a one-page guide to repotting a houseplant, as a document.", "one-page"),
            ("Write me a guide to pothos care, one page please.", "one page"),
            ("Make it 2 pages long, a planting plan.", "2 pages long"),
            ("A half a page note on watering.", "half a page"),
            ("Write about 500 words on compost.", "about 500 words"),
            ("Give me a 1,200-word essay on soil.", "1,200-word"),
            ("Write a short guide to the bench.", nil),
            ("Turn to page one of the manual.", nil),
            ("Write a guide to the homepage layout.", nil),
            ("Write a report based on the 2 pages of notes I attached.", nil),
            ("Based on a 2-page memo, write a 300-word summary.", "300-word"),
            ("Summarize a 10-page report for me.", nil),
            ("Write a document using 500 words.", "500 words"),
            ("Condense to 300 words. Save it as a document.", "300 words"),
            ("Write a document of about one hundred twenty-five words.", "about one hundred twenty-five words"),
            ("Answer in two words.", nil),
            ("Summarize this one-page memo into a 300-word note.", "300-word"),
            ("Write a 1.5-page overview.", "1.5-page"),
            ("Write a document of about five hundred words.", "about five hundred words"),
            ("Give me a thousand-word essay.", "a thousand-word"),
        ]
        for (text, expected) in stated {
            try require(NativeDocumentLength.stated(in: text) == expected, "The length in \"\(text)\" reads as \(String(describing: expected)): \(String(describing: NativeDocumentLength.stated(in: text)))")
        }
        let pages: [(String, Double?)] = [("one page", 1), ("one-page", 1), ("2 pages long", 2), ("half a page", 0.5), ("three pages", 3), ("1.5-page", 1.5), ("short", nil), ("about 500 words", nil)]
        for (length, expected) in pages {
            try require(NativeDocumentLength.pages(length) == expected, "\(length) is \(String(describing: expected)) pages")
        }
        let words: [(String, Int?)] = [("about 500 words", 500), ("1,200-word", 1200), ("about five hundred words", 500),
                                       ("a thousand-word", 1000), ("two thousand five hundred words", 2500), ("about one hundred twenty-five words", 125), ("one page", nil), ("short", nil)]
        for (length, expected) in words {
            try require(NativeDocumentLength.words(length) == expected, "\(length) is \(String(describing: expected)) words")
        }
        try require(NativeDocumentLength.over("one page", pages: 2, words: 400) == true && NativeDocumentLength.over("one page", pages: 1, words: 900) == false,
                    "A one-page length is over at two printed pages and not at one")
        try require(NativeDocumentLength.over("half a page", pages: 1, words: 300) == false, "Half a page is not over while it prints on one page")
        try require(NativeDocumentLength.over("about 500 words", pages: 3, words: 501) == true && NativeDocumentLength.over("about 500 words", pages: 3, words: 500) == false,
                    "A word length is over only past its words")
        try require(NativeDocumentLength.over("1.5-page", pages: 2, words: 700) == false && NativeDocumentLength.over("1.5-page", pages: 3, words: 1100) == true,
                    "A page and a half is over only past two printed pages")
        try require(NativeDocumentLength.readable("about five hundred words") && NativeDocumentLength.over("about five hundred words", pages: 2, words: 640) == true,
                    "A word length written out in words is read and judged")
        try require(NativeDocumentLength.over("short", pages: 4, words: 2000) == nil && !NativeDocumentLength.readable("short"), "A length the code can't read is never judged")
    }

    private static func tightenLengthFromMessage() async throws {
        let require = NativeTaskFixture.require
        func started(said: String?, length: String?, workerType: String = "document") async throws -> NativeResearchTaskRequest? {
            let repository = try LocalChatRepository(inMemory: true)
            let engine = NativeTaskLocalEngine(database: repository.database, pollSeconds: 0.05, workers: { _ in
                ["document": NativeTaskWorker(timeoutSeconds: 60) { task in NativeTaskStepResult(checkpoint: task.checkpoint) }]
            })
            let service = NativeTaskHandoffService(repository: repository, client: engine.client, configuredBase: { NativeTaskLocalEngine.identity.base })
            let tool = NativeTaskTools.definition(service: service, origin: try NativeTaskFixture.origin(repository), profile: nil,
                                                  searchAvailable: { false }, said: said, didSave: { _ in })
            var arguments: [String: NativeJSONValue] = ["worker_type": .string(workerType), "objective": .string("Write a guide to pothos care."),
                                                        "title": .string("One-page pothos guide"), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
            if let length { arguments["length"] = .string(length) }
            _ = try? await tool.execute(arguments)
            return try repository.taskReferences().first?.request
        }
        let fromMessage = try await started(said: "Can you write me a one-page guide to pothos care?", length: nil)
        try require(fromMessage?.length == "one-page", "A length left out of the start is taken from the person's message, in their words: \(String(describing: fromMessage?.length))")
        let blank = try await started(said: "Write me about 300 words on pothos.", length: "  ")
        try require(blank?.length == "about 300 words", "A blank length counts as left out: \(String(describing: blank?.length))")
        let given = try await started(said: "Write me a one-page guide to pothos care.", length: "two pages")
        try require(given?.length == "two pages", "A length the start gave is kept as given")
        let none = try await started(said: "Write me a guide to pothos care.", length: nil)
        try require(none != nil && none?.length == nil, "With no length in the message there is still none")
        let unknown = try await started(said: nil, length: nil)
        try require(unknown != nil && unknown?.length == nil, "Without the person's message nothing is added")
        let research = try await started(said: "Research one page of pothos facts.", length: nil, workerType: "research")
        try require(research == nil || research?.length == nil, "Research never takes a length")
    }

    private static func repeatRun(length: String, tries: [String: Int]) async throws -> (phases: [String], report: String, checkpoint: NativeDocumentCheckpoint) {
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try tightenHarness(repository, counter, recorder) { DocumentRepeatFixture.reply($0, tries: tries) }
        try await harness.start()
        let reference = try await tightenSubmit(harness, length: length)
        try NativeTaskFixture.require(try await harness.wait(seconds: 120) { try harness.state(reference) == .completed }, "The \(length) document finishes")
        let phases = await recorder.all().map(\.phase).filter { $0.hasPrefix("tighten") }
        let result = (phases, try tightenReport(repository, reference), try tightenCheckpoint(harness, reference))
        try NativeTaskFixture.require(try tightenNeverAsked(harness, reference), "The \(length) document never pauses or shows an error")
        await harness.stop()
        return result
    }

    private static func tightenRepeats() async throws {
        let require = NativeTaskFixture.require
        let second = try await repeatRun(length: "one page", tries: ["tighten": 400, "tighten-2": 20, "tighten-3": 10])
        try require(second.phases == ["tighten", "tighten-2"], "Still over after the first try, it is measured and tightened again, then stops once it fits: \(second.phases)")
        try require(second.report.contains("second19") && !second.report.contains("first"), "The version that fits is delivered")
        try require(second.checkpoint.tightened == true && second.checkpoint.tightenUsed == true && second.checkpoint.tightenPasses == 2, "Two tries are saved")
        let never = try await repeatRun(length: "one page", tries: ["tighten": 600, "tighten-2": 500, "tighten-3": 450, "tighten-4": 10])
        try require(never.phases == ["tighten", "tighten-2", "tighten-3"], "Never more than three tries: \(never.phases)")
        try require(never.report.contains("third449") && !never.report.contains("second"), "The shortest version is delivered when none fits")
        let longer = try await repeatRun(length: "one page", tries: ["tighten": 400, "tighten-2": 2000, "tighten-3": 300])
        try require(longer.phases == ["tighten", "tighten-2", "tighten-3"], "A longer reply still counts as a try: \(longer.phases)")
        try require(longer.report.contains("third299") && !longer.report.contains("second") && !longer.report.contains("first"), "A longer reply never replaces a shorter version")
        let unread = try await repeatRun(length: "short", tries: ["tighten": 600, "tighten-2": 10])
        try require(unread.phases == ["tighten"], "A length the code can't read gets one try: \(unread.phases)")
        let worded = try await repeatRun(length: "about 100 words", tries: ["tighten": 80, "tighten-2": 20])
        try require(worded.phases == ["tighten", "tighten-2"] && worded.report.contains("second19"), "A word length is measured in words: \(worded.phases)")
        let fits = try await repeatRun(length: "one page", tries: ["tighten": 20, "tighten-2": 10])
        try require(fits.phases == ["tighten"] && fits.report.contains("first19"), "A first try that fits is the last: \(fits.phases)")
    }

    private static func tightenStoppedOnRepeat() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let harness = try tightenHarness(repository, counter, recorder) { job in
            if job.phase == "tighten-2" {
                try await Task.sleep(for: .seconds(60))
                return .text(DocumentRepeatFixture.document(10, "late"))
            }
            return DocumentRepeatFixture.reply(job, tries: ["tighten": 400])
        }
        try await harness.start()
        let reference = try await tightenSubmit(harness, length: "one page")
        try require(try await harness.waitAsync(seconds: 120) { await counter.count("generate:tighten-2") >= 1 }, "The second try starts")
        let shown = try await harness.wait(seconds: 30) {
            let card = try tightenCard(repository, reference)
            return card?.milestone == NativeTaskProjection.tighteningLine && card?.status == .working
        }
        let line = try tightenCard(repository, reference)?.milestone ?? ""
        try require(shown && line == NativeTaskProjection.tighteningLine, "The card keeps the tightening line on a later try: \(line)")
        await harness.tracker.cancel(reference.id)
        try require(try await harness.wait(seconds: 30) { try harness.state(reference) == .completed }, "Stopping a later try delivers the document")
        let report = try tightenReport(repository, reference)
        try require(report.contains("first399") && !report.contains("late"), "The stopped try delivers the shortest version so far")
        await harness.stop()
    }
}
