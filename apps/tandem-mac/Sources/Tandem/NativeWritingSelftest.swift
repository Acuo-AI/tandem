import Foundation

@MainActor
enum NativeWritingSelftest {
    static let require = NativeTaskFixture.require

    static func run(_ worker: NativeHostWorker) async throws {
        let seen = NativeHostSelftest.Seen()
        var observed = worker
        observed.observe = { seen.add(String(decoding: $0, as: UTF8.self)) }
        let child = observed
        let portable = NativeWritingComparison.portable { child }
        let research = try await researchRun(.configured(arguments: []))
        let document = try await guide(.configured(arguments: []))
        guard case .portable(let resolve) = NativeWritingComparison.configured(arguments: []) else {
            throw NativeTaskFixture.Failure.assertion("Writing needs the installed harness")
        }
        try require(try resolve().script == worker.script, "A normal launch uses the installed package")
        try require(try await researchRun(portable) == research, "The research report and sources survive interruption on either route")
        try require(try await guide(portable) == document, "Both routes preserve all four revised sections")
        let commands = seen.all.compactMap { raw in (try? NativeTaskStore.object(Data(raw.utf8)))?["command"] as? [String: Any] }
        try require(commands.count == 14 && commands.allSatisfy { ($0["tools"] as? [Any])?.isEmpty == true },
                    "Every generation goes through the host without access to effects")
        try require(try await guide(portable, resume: .configured(arguments: [])) == document, "A normal restart resumes a comparison draft")
        try await changedRule(portable, document: false)
        try await changedRule(portable, document: true)
        try await lostReview(child)
        try await NativeReplyStopSelftest.researchAfterStop(writing: portable)
        try await NativeTaskDeliverySelftest.correctionDuringApproval()
        print("  writing comparison OK (research restart, two sources, interrupted revision, approved correction and one delivery)")
    }

    static func changedRule(_ writing: NativeWritingComparison, document: Bool) async throws {
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let rule = NativeHostSelftest.Seen()
        let phase = document ? "tighten" : "synthesize"
        let updated = "Use short sentences."
        let harness = try NativeTaskEngineHarness.makeTurns(repository: repository, counter: counter, writing: writing,
            identity: { _ in NativeWorkerIdentity(readRules: { rule.all.last }) }) { job in
            if job.phase == phase {
                if rule.all.isEmpty {
                    rule.add(updated)
                    return .text("Stale answer.")
                }
                try NativeTaskFixture.require(job.messages.first?.content.contains(updated) == true, "The retry uses the new rule")
            }
            if document { return try await DocumentTightenFixture.reply(job, scenario: "usable") }
            if job.phase == "plan" { return .text(#"{"subquestions":["Luma"]}"#) }
            return .text("Luma is blue [1].")
        }
        try await harness.start()
        let ref: NativeTaskReference
        if document {
            let request = try NativeResearchTaskRequest(objective: DocumentLengthFixture.brief, deliverables: DocumentLengthFixture.inputs,
                workerType: "document", title: DocumentTightenFixture.title, length: DocumentTightenFixture.length)
            ref = try await harness.service.submit(origin: NativeTaskFixture.origin(repository), request: request, profile: harness.profile)
        } else {
            ref = try await harness.submit("Find the color of Luma.")
        }
        let ended = try await harness.wait(seconds: 30) {
            guard let state = try harness.state(ref) else { return false }
            return state.isTerminal || state == .needsDecision
        }
        await harness.stop()
        let count = await counter.count("generate:" + phase)
        let report = try repository.taskProjection(id: ref.id)?.snapshot?.result?.report ?? ""
        try require(ended && count == 2 && !report.contains("Stale answer") && report.contains(document ? "Shorter." : "Luma is blue"),
                    "A saved rule change during \(phase) retries the current step and discards the stale reply")
    }

    static func lostReview(_ worker: NativeHostWorker) async throws {
        let calls = NativeHostSelftest.Seen()
        let writing = NativeWritingComparison.portable {
            calls.add("start")
            if calls.all.count == 2 { throw NativeChatComparison.Failure.unavailable }
            return worker
        }
        let counter = NativeTaskEngineCounter()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try LocalChatRepository(url: directory.appendingPathComponent("review.sqlite"))
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: counter, writing: writing) { job in
            if job.phase == "plan" { return #"{"subquestions":[{"question":"What color?","query":"Luma"}]}"# }
            if job.phase == "review" { return "One source present." }
            return "Luma is blue [1]."
        }
        try await harness.start()
        let ref = try await harness.submit("Find the color of Luma while I keep chatting.")
        let paused = try await harness.wait(seconds: 15) { try harness.state(ref) == .needsDecision }
        let skipped = await counter.count("generate:review")
        await harness.tracker.retry(ref.id)
        let done = try await harness.wait(seconds: 15) { try harness.state(ref) == .completed }
        await harness.stop()
        let reviews = await counter.count("generate:review")
        let lookups = await counter.count("search")
        try require(paused && skipped == 0 && done && reviews == 1 && lookups == 1,
                    "Resume source review after a disconnect without repeating the search")
    }

    static func researchRun(_ writing: NativeWritingComparison) async throws -> [String] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("research.sqlite")
        let counter = NativeTaskEngineCounter()
        let search = NativeResearchSearch { query, _ in
            await counter.bump(query)
            if query == "site:esa.test Webb", await counter.count("site:esa.test Webb") == 1 { try await Task.sleep(for: .seconds(60)) }
            let first = query == "site:nasa.test Hubble"
            return [NativeResearchSource(n: 0, title: query, url: first ? "https://nasa.test/hubble" : "https://esa.test/webb",
                                         content: first ? "Hubble primary mirror measures 2.4 m." : "Webb primary mirror measures 6.5 m.")]
        }
        func open() throws -> NativeTaskEngineHarness {
            try NativeTaskEngineHarness.make(repository: LocalChatRepository(url: url), counter: counter, search: search, writing: writing) { job in
                if job.phase == "plan" { return #"{"publishers":[{"name":"NASA","domain":"nasa.test"},{"name":"ESA","domain":"esa.test"}],"subquestions":[{"question":"Hubble mirror","query":"Hubble"},{"question":"Webb mirror","query":"Webb"}]}"# }
                if job.phase == "review" { return "Both sources present." }
                let input = job.messages.last?.content ?? ""
                try NativeTaskFixture.require(input.contains("2.4 m") && input.contains("6.5 m"), "The resumed synthesis receives both source excerpts")
                return "Hubble measures 2.4 m [1]. Webb measures 6.5 m [2]."
            }
        }
        let first = try open()
        try await first.start()
        let ref = try await first.submit("Compare Hubble and Webb mirror sizes while I keep chatting. Cite NASA and ESA.")
        let started = try await first.waitAsync(seconds: 15) { await counter.count("site:esa.test Webb") == 1 }
        await first.crash()
        try require(started && ref.remoteTaskID != nil, "A trackable research job reaches its second source")
        let next = try open()
        try await next.start()
        let done = try await next.wait(seconds: 20) { try next.state(ref) == .completed }
        await next.stop()
        guard done, let result = try next.repository.taskProjection(id: ref.id)?.snapshot?.result else {
            throw NativeTaskFixture.Failure.assertion("Research resumes after reopening")
        }
        let urls = result.sources.map(\.url)
        let searches = await counter.count("site:nasa.test Hubble")
        let resumedSearches = await counter.count("site:esa.test Webb")
        try require(searches == 1 && resumedSearches == 2 && !result.report.contains("couldn’t verify") && urls == ["https://nasa.test/hubble", "https://esa.test/webb"] &&
                    result.report.contains("[1]") && result.report.contains("[2]"), "Keep prior sources and cite the two saved URLs")
        _ = try next.repository.deliverTaskMessages(id: ref.id)
        _ = try next.repository.deliverTaskMessages(id: ref.id)
        try require(try RuntimeBehaviorFixture.results(next.repository, ref).count == 1, "Post the research once in its original chat")
        return urls + [result.report]
    }

    static func guide(_ writing: NativeWritingComparison, resume: NativeWritingComparison? = nil) async throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("writing.sqlite")
        let counter = NativeTaskEngineCounter()
        let request = "Change the camping guide in progress to address experienced hikers. Add a water filter check. Keep all four original sections. Draft only."
        func open(_ route: NativeWritingComparison) throws -> NativeTaskEngineHarness {
            try NativeTaskEngineHarness.make(repository: LocalChatRepository(url: url), counter: counter, writing: route) { job in
                if job.phase == "outline" {
                    return #"{"sections":[{"heading":"Route","instructions":"Terrain"},{"heading":"Water","instructions":"Test the filter"},{"heading":"Food","instructions":"Pack meals"},{"heading":"Camp","instructions":"Shelter"}]}"#
                }
                if job.phase == "revise-1", await counter.count("generate:revise-1") <= 2 {
                    throw NativeTaskGenerationFailure(code: "request_timeout")
                }
                if job.phase.hasPrefix("draft") { return "Earlier section \(job.phase)." }
                return "Experienced hikers should check the water filter. \(job.phase).\n\n" +
                    String(repeating: "Verify the route before departure. ", count: 180)
            }
        }
        let first = try open(writing)
        try await first.start()
        let ref = try await first.submitDocument(title: "Camping guide", brief: request, inputs: ["Route, Water, Food, Camp"])
        let paused = try await first.wait(seconds: 30) { try first.state(ref) == .needsDecision }
        await first.crash()
        try require(paused, "An interrupted revision is retryable")
        let next = try open(resume ?? writing)
        try await next.start()
        await next.tracker.retry(ref.id)
        let done = try await next.wait(seconds: 30) { try next.state(ref) == .completed }
        await next.stop()
        guard done, let result = try next.repository.taskProjection(id: ref.id)?.snapshot?.result else {
            throw NativeTaskFixture.Failure.assertion("The revision resumes at its interrupted section")
        }
        let previous = await counter.count("generate:revise-0")
        let retried = await counter.count("generate:revise-1")
        try require(previous == 1 && retried == 3 && result.report.count > 24000 && !result.report.contains("Earlier section") &&
                    ["Route", "Water", "Food", "Camp"].allSatisfy { result.report.contains("## " + $0) } &&
                    result.report.contains("check the water filter"), "Keep finished sections and resume only the interrupted revision")
        _ = try next.repository.deliverTaskMessages(id: ref.id)
        let saved = try LocalChatRepository(url: url)
        _ = try saved.deliverTaskMessages(id: ref.id)
        let delivered = try RuntimeBehaviorFixture.results(saved, ref)
        try require(delivered.count == 1 && delivered.first?.displayBlocks.contains {
            if case .artifact(let artifact) = $0 { return artifact.report == result.report }
            return false
        } == true, "The one delivered guide matches the saved result after restart")
        return result.report
    }
}
