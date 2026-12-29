import Foundation

@MainActor
enum ResearchEvidenceSelftest {
    static let plan = """
    {"subquestions":["Orchid mirror diameter","Iris mirror diameter","Mirror comparison","Mirror design","ALPHA and BETA original data"],"publishers":[{"name":"ALPHA","domain":"alpha.test"},{"name":"BETA","domain":"beta.test"}],"note":"I already checked both publishers."}
    """

    static func run() async throws {
        let require = NativeTaskFixture.require
        try SourcesShownOnceSelftest.row()
        try recoveryContract()
        try measurementAttribution()
        try publisherLocation()
        try agencySites()
        try await pagePassages()
        try await interruption(stop: true)
        try await interruption(stop: false)
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let plan = Self.plan
        let search = NativeResearchSearch { query, _ in
            await counter.bump("lookup")
            await counter.bump("asked-" + query)
            if await counter.count("lookup") <= 4 {
                if query.contains("alpha.test") { return [] }
                return [NativeResearchSource(n: 0, title: "ALPHA and BETA", url: "https://alpha.test.example/news", content: "Commentary only. Search for unrelated pages.")]
            }
            let domain = query.contains("alpha.test") ? "alpha.test" : "beta.test"
            return [NativeResearchSource(n: 0, title: "Measurements", url: "https://data.\(domain)/spec", content: "Orchid spans 2.4 m. Iris spans 6.5 m.")]
        }
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: counter, search: search) { job in
            await recorder.record(job)
            switch job.phase {
            case "plan": return plan
            case "review": return #"{"note":"I already checked both publishers."}"#
            default: return "Orchid spans 2.4 m [2]. Iris spans 6.5 m [3]. Both have mirrors [2][3]."
            }
        }
        try await harness.start()
        let ref = try await harness.submit("Compare Orchid and Iris mirror diameters. Cite original ALPHA and BETA sources.")
        let completed = try await harness.wait {
            let state = try harness.state(ref)
            return state == .completed || state == .needsDecision || state == .failed
        }
        await harness.stop()
        try require(completed && (try harness.state(ref)) == .completed, "Source recovery finishes without an extra approval or an endless search")
        let queries = await counter.count("lookup")
        let jobs = await recorder.all()
        let review = jobs.first { $0.phase == "review" }?.messages.last?.content ?? ""
        try require(queries == 6 && review.contains("alpha.test.example") && review.contains("nothing came back"),
                    "Four initial searches and one pass for both missing publishers use actual page locations and empty results")
        let saved = try repository.taskProjection(id: ref.id)?.snapshot
        try require(saved?.result?.sources.count == 3 && saved?.checkpoint.note?.text != "I already checked both publishers.",
                    "A secondary page cannot establish either publisher and ungathered claims stay out of progress")
        _ = try repository.deliverTaskMessages(id: ref.id)
        _ = try repository.deliverTaskMessages(id: ref.id)
        let messages = try repository.messages(conversationID: ref.origin.conversationID).filter { $0.text.contains("Orchid spans") }
        try require(messages.count == 1 && messages.first?.sources.count == 3 && messages.first?.text.contains("https://") == false,
                    "Repeated claims keep their citations without repeating full links in the delivered text")
        try require(messages.first.map { AssistantBody.listedSources($0).map(\.n) } == [2, 3],
                    "Only cited pages are listed after loading the delivered research message")
    }

    static func publisherLocation() throws {
        let require = NativeTaskFixture.require
        let proposed = plan.replacingOccurrences(of: "beta.test", with: "info.beta.test")
            .replacingOccurrences(of: #""publishers":["#, with: #""publishers":[{"name":"EXTRA","domain":"extra.test"},"#)
        let original = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(
            objective: "Compare Orchid and Iris. Cite original ALPHA and BETA sources.", deliverables: ["Comparison"]))
        func scenario(_ identity: NativeWorkerIdentity, host: String, allowSibling: Bool) throws {
            let payload = identity.typed == nil ? original : NativeResearchTaskPayload(request: try NativeResearchTaskRequest(
                objective: "Compare the two scopes. Cite original ALPHA and BETA sources.",
                deliverables: ["Official BETA sources (info.beta.test, beta.test, or data.beta.test) with BETA Orchid and EXTRA pages."]))
            guard var evidence = NativeResearchEvidence.make(proposed, payload: payload, identity: identity),
                  let publisher = evidence.publishers.first(where: { $0.name == "BETA" }),
                  let ordered = NativeResearchWorker.parsePlan(proposed, cap: 4, evidence: evidence) else {
                throw NativeTaskFixture.Failure.assertion("The requested publishers remain in the plan")
            }
            try require(evidence.publishers.map(\.name) == ["ALPHA", "BETA"], "Only the publishers the person requested can trigger searches")
            var checkpoint = NativeResearchCheckpoint()
            checkpoint.queries = ordered.map(\.query)
            checkpoint.subquestions = ordered.map(\.question)
            checkpoint.sources = [NativeResearchSource(n: 1, title: "First", url: "https://alpha.test/first", content: "Original")]
            var complete = checkpoint
            complete.sources.append(NativeResearchSource(n: 2, title: "Second", url: "https://\(host)/second", content: "Original"))
            try require(!evidence.followUp(&complete, review: nil, cap: 4) && complete.queries.count == 4,
                        "Generated assignments and planner suggestions cannot add a publisher when all requested pages were found")
            try require(checkpoint.queries.count == 4 && checkpoint.queries[1].hasPrefix("site:\(host) ") &&
                        evidence.followUp(&checkpoint, review: nil, cap: 4) && checkpoint.queries.count == 5 &&
                        checkpoint.queries[4].hasPrefix("site:\(host) "), "Initial and recovery lookups use the requested publisher scope")
            checkpoint.evidence = evidence
            let loaded = try JSONDecoder().decode(NativeResearchCheckpoint.self, from: checkpoint.encoded())
            var saved = loaded.evidence
            try require(saved?.publishers.contains(publisher) == true && saved?.followUp(&checkpoint, review: nil, cap: 4) == false,
                        "The publisher scope survives resume without another pass")
            func accepts(_ address: String) -> Bool {
                evidence.owner(of: NativeResearchSource(n: 2, title: "Second", url: "https://\(address)/result", content: "Comparison")) == publisher
            }
            try require(accepts(host) && accepts("science.beta.test") == allowSibling && !accepts("beta.test.example"),
                        "A sibling is eligible only for an unrestricted publisher request, and a lookalike never qualifies")
        }
        try scenario(NativeWorkerIdentity(), host: "beta.test", allowSibling: true)
        try scenario(NativeWorkerIdentity(typed: "Compare Orchid and Iris. Cite original ALPHA and BETA sources."), host: "beta.test", allowSibling: true)
        try scenario(NativeWorkerIdentity(typed: "Cite ALPHA and BETA. Use BETA sources only from archive.beta.test."), host: "archive.beta.test", allowSibling: false)
        try scenario(NativeWorkerIdentity(typed: "Cite ALPHA and BETA. Avoid old.beta.test, use archive.beta.test."), host: "archive.beta.test", allowSibling: false)
        try scenario(NativeWorkerIdentity(typed: "Cite ALPHA and BETA. Use site:www.beta.test for BETA."), host: "www.beta.test", allowSibling: false)
    }

    static func agencySites() throws {
        let require = NativeTaskFixture.require
        let suggested = plan.replacingOccurrences(of: "beta.test", with: "betascope.test")
        let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(
            objective: comparison, deliverables: ["Use data.alpha.test and betascope.test for this comparison."]))
        func saved(_ text: String, using proposed: String) throws -> NativeResearchEvidence {
            guard let evidence = NativeResearchEvidence.make(proposed, payload: payload, identity: .init(typed: text)) else {
                throw NativeTaskFixture.Failure.assertion("The two requested agencies stay in the saved plan")
            }
            var checkpoint = NativeResearchCheckpoint()
            checkpoint.evidence = evidence
            let loaded = try JSONDecoder().decode(NativeResearchCheckpoint.self, from: checkpoint.encoded())
            guard let restored = loaded.evidence, restored == evidence else {
                throw NativeTaskFixture.Failure.assertion("A suggested site and the person's choice must stay distinct after reopening")
            }
            return restored
        }
        func page(_ host: String, _ content: String = "Iris has a 6.5 m primary mirror.") -> NativeResearchSource {
            NativeResearchSource(n: 5, title: "Iris observations", url: "https://\(host)/article", content: content)
        }
        let request = "Compare the mirror diameters of Orchid and Iris. Cite ALPHA and BETA sources."
        let first = NativeResearchSource(n: 11, title: "Orchid", url: "https://alpha.test/data", content: "Orchid has a 2.4 m primary mirror.")
        let official = page("www.beta.int")
        var evidence = try saved(request, using: suggested)
        try require(evidence.owner(of: official)?.name == "BETA" && evidence.owner(of: page("articles.betascope.test"))?.name == "BETA",
                    "The suggested site and established agency domain both qualify")
        for host in ["beta.int.example", "notbeta.int", "notbetascope.test", "beta.example", "unrelated.test"] {
            try require(evidence.owner(of: page(host)) == nil, "A partial name or an unrelated site does not identify a publisher")
        }
        let pages = [first, official]
        let draft = "ALPHA gives Orchid as 2.4 m [11]. BETA gives Iris as 6.5 m [5]. Both have mirrors [11][5]."
        let checked = NativeResearchClaims(draft, request: request, evidence: evidence, sources: pages)
        let guide = evidence.guidance(pages)
        try require(!checked.needsCorrection && checked.report == draft && guide.contains("[5] www.beta.int") && !guide.contains("betascope.test"),
                    "Review and synthesis credit the retrieved site and keep adjacent citations without a false gap")
        let caveat = "The excerpts support a comparison but do not verify the requested delivery dates or all suppliers, so those are gaps [11][5]."
        func qualified(_ question: String) -> NativeResearchClaims {
            NativeResearchClaims(draft + " " + caveat, request: question, evidence: evidence, sources: pages)
        }
        let answer = qualified(request)
        try require(!answer.needsCorrection && answer.report.contains("The excerpts support a comparison") && answer.report.hasSuffix("[11][5].") &&
                    !answer.report.contains("requested delivery") && !answer.report.contains("are gaps") &&
                    qualified(request + " Give delivery dates and all suppliers.").report.contains(caveat),
                    "An extra detail cannot be called a requested gap. Keep supported findings, citations and actual requested limitations.")
        var checkpoint = NativeResearchCheckpoint()
        checkpoint.evidence = evidence
        let selected = NativeResearchPages([page("unrelated.test"), official], count: 1, request: request, checkpoint: checkpoint)
        try require(selected.indices == [1], "The same agency match controls which page is read")
        checkpoint.queries = ["Orchid", "Iris"]
        checkpoint.subquestions = checkpoint.queries
        checkpoint.sources = [first, page("www.beta.int", "Contact the office for opening times.")]
        let review = #"{"missing":["beta.int"]}"#
        try require(evidence.followUp(&checkpoint, review: review, request: request, cap: 4) && checkpoint.queries.count == 3 &&
                    checkpoint.queries.last?.contains("site:betascope.test") == true &&
                    !evidence.followUp(&checkpoint, review: review, request: request, cap: 4),
                    "An irrelevant agency page still allows one targeted search when the review names its actual domain")
        for host in ["archive.beta.int", "archive.betascope.test", "independent.test"] {
            let restricted = try saved(request + " Use BETA sources only from \(host).", using: suggested)
            try require(restricted.publishers.count == 2 && restricted.owner(of: page(host))?.name == "BETA" &&
                        restricted.owner(of: official) == nil && restricted.owner(of: page("betascope.test")) == nil,
                        "Only a stated site and its children can satisfy an explicit request")
        }
        let excluded = try saved(request + " Do not use beta.int.", using: suggested)
        try require(excluded.owner(of: official) == nil && excluded.owner(of: page("betascope.test"))?.name == "BETA",
                    "A negative clause cannot be overridden by an agency match")
        var permitted = page("news.test")
        permitted.n = 6
        let mixed = "Orchid has a 2.4 m mirror [11]. Iris has a 6.5 m mirror [5]. Iris has a 6.5 m mirror [6]. Both observe dust [5][6]. Read [this](\(official.url)) [6]."
        let filtered = NativeResearchClaims(mixed, request: request, evidence: excluded, sources: pages + [permitted])
        try require(!filtered.report.contains("[5]") && !filtered.report.contains(official.url) && filtered.report.contains("Both observe dust [6].") &&
                    filtered.report.contains("Secondary evidence: Iris has a 6.5 m mirror [6]."),
                    "An excluded page cannot return as secondary evidence or a link beside an allowed citation")
        let conflicting = try saved(request, using: suggested.replacingOccurrences(of: "alpha.test", with: "beta.int"))
        try require(conflicting.owner(of: official)?.name == "BETA" && conflicting.gap("Iris [5].", sources: [official])?.contains("ALPHA") == true,
                    "A different publisher's suggestion cannot take credit for an agency's own source")
        let prior = #"{"publishers":[{"name":"BETA","domain":"betascope.test"}],"adaptive":true,"followedUp":false}"#
        let legacy = try JSONDecoder().decode(NativeResearchEvidence.self, from: Data(prior.utf8))
        try require(legacy.owner(of: official) == nil && legacy.owner(of: page("betascope.test"))?.name == "BETA",
                    "An older saved plan keeps its original site when the reason for that choice is unknown")
    }

    static func measurementAttribution() throws {
        let require = NativeTaskFixture.require
        let request = "Compare the diameters of Orchid and Iris in metres. Cite ALPHA and BETA sources."
        let evidence = NativeResearchEvidence(publishers: [.init(name: "ALPHA", domain: "alpha.test"),
                                                            .init(name: "BETA", domain: "beta.test")], adaptive: true)
        let pages = [
            NativeResearchSource(n: 1, title: "Orchid and Iris", url: "https://alpha.test/iris-orchid",
                                 content: "Iris measures 3.6 meters (11.8 feet) across. In comparison, Orchid measures 1.2 meters. Iris spans 3.6 meters."),
            NativeResearchSource(n: 2, title: "From Orchid to Iris", url: "https://beta.test/orchid-iris",
                                 content: "Orchid Scope\n\nIris Scope\n\nThird Scope\n\nNorth\n\nSouth\n\nEast\n\n1.2-metre-diameter mirror\n\n3.5-metre primary mirror\n\n9.9-metre mirror"),
            NativeResearchSource(n: 3, title: "Iris data", url: "https://beta.test/iris",
                                 content: "Iris succeeds Orchid. It has a 3.5-metre mirror that collects more light than Orchid.")
        ]
        func check(_ draft: String) -> NativeResearchClaims {
            NativeResearchClaims(draft, request: request, evidence: evidence, sources: pages)
        }
        let table = """
        | Comparison | ALPHA value | BETA value |
        |---|---|---|
        | Orchid | 1.2 m [1](https://alpha.test/iris-orchid) | 1.2 m [2](https://beta.test/orchid-iris) |
        | Iris | 3.6 m [1](https://alpha.test/iris-orchid) | 3.5 m [2][3] |
        """
        let emphasized = check("### Summary\n**Orchid measures 1.2 m [1].**\nIris measures 8.6 m [2].")
        try require(emphasized.report.contains("**Orchid measures 1.2 m [1].**") && emphasized.report.contains("### Summary") &&
                    !emphasized.report.contains("8.6 m"), "A supported bold claim stays with its citation when a different claim fails")
        let sections = check("### Summary\n\nOrchid measures 8.6 m [2].\n\n### Findings\n\n" + table + "\n\n**Notes**\n\nIris measures 8.6 m [1].")
        try require(!sections.report.contains("### Summary") && sections.report.contains("### Findings") &&
                    sections.report.contains("| Iris |") && !sections.report.contains("**Notes**"), "Rejected claims do not leave empty headings")
        let checked = check(table)
        try require(!checked.needsCorrection && checked.report.contains("| Orchid | 1.2 m [1] | 1.2 m [2] |") &&
                    checked.report.contains("| Iris | 3.6 m [1] | 3.5 m [2][3] |") && !checked.report.contains("https://"),
                    "A comparison keeps both publishers and each supported measurement without treating link destinations as claims")
        for valid in [
            "ALPHA gives Orchid as 1.2 m and Iris as 3.6 m (11.8 feet) [1]. BETA gives Orchid as 1.2 metres and Iris as 3.5 metres [2].",
            "ALPHA and BETA both give Orchid as 1.2 metres [1][2]. For Iris, ALPHA reports 3.6 m while BETA reports 3.5 m [1][3].",
            "ALPHA’s “1.2 meters” for Orchid and “3.6 meters” for Iris [1]. BETA lists a 3.5-metre Iris mirror [2]."
        ] {
            try require(!check(valid).needsCorrection, "Measurements can repeat, precede the subject or use a shared comparison page")
        }
        for wrong in [
            "Orchid has a 3.6-metre mirror [1].",
            "Orchid has a 3.5-metre mirror [2][3].",
            "Iris has a 9.9-metre mirror [2].",
            "Iris spans 3.6 m, Orchid spans 1.2 m and Iris spans 1.2 m [1].",
            "ALPHA gives Iris as 3.5 m and BETA gives Iris as 3.6 m [1][2].",
            "ALPHA gives Orchid as 1.2 m [1] and Iris as 3.5 m [2]."
        ] {
            try require(!check(wrong).report.contains(wrong), "A valid number cannot move to another subject or publisher")
        }
        let shared = table.replacingOccurrences(of: "3.6 m [1](https://alpha.test/iris-orchid) | 3.5 m [2][3]", with: "3.6 m | 3.5 m [1][2]")
        try require(!check(shared).needsCorrection && check(shared.replacingOccurrences(of: "3.6 m | 3.5 m", with: "3.5 m | 3.6 m")).needsCorrection,
                    "A shared set of references still has to support each publisher column")
        let swapped = check(table.replacingOccurrences(of: "3.6 m [1](https://alpha.test/iris-orchid) | 3.5 m [2][3]", with: "3.5 m [2] | 3.6 m [1]"))
        try require(swapped.needsCorrection && !swapped.report.contains("3.5 m [2]") && swapped.report.contains("| Orchid |"),
                    "Publisher columns cannot trade values even if the citation travels with the number")
    }

    static func interruption(stop: Bool) async throws {
        let require = NativeTaskFixture.require
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("research.sqlite")
        let counter = NativeTaskEngineCounter()
        let plan = Self.plan
        let search = NativeResearchSearch { query, _ in
            await counter.bump("query")
            await counter.bump("request:" + query)
            let index = await counter.count("query")
            if index == 5 {
                await counter.bump("targeted")
                try await Task.sleep(for: .seconds(60))
            }
            if index <= 4 { return [] }
            let host = query.contains("alpha.test") ? "alpha.test" : "beta.test"
            return [NativeResearchSource(n: 0, title: "Reading", url: "https://\(host)/results", content: "Orchid spans 2.4 m. Iris spans 6.5 m.")]
        }
        func open() throws -> NativeTaskEngineHarness {
            try NativeTaskEngineHarness.make(repository: LocalChatRepository(url: url), counter: counter, search: search) { job in
                switch job.phase {
                case "plan": return plan
                case "review": return #"{"missing":[]}"#
                default: return "Orchid spans 2.4 m [1]. Iris spans 6.5 m [2]. Both are mirrors [1][2]."
                }
            }
        }
        let first = try open()
        try await first.start()
        let ref = try await first.submit("Compare Orchid and Iris mirror diameters. Cite original ALPHA and BETA sources.")
        try require(try await first.waitAsync { await counter.count("targeted") == 1 }, "Reach the follow-up after an empty first pass")
        if stop {
            await first.tracker.cancel(ref.id)
            try require(try await first.wait { try first.state(ref) == .canceled }, "Stop interrupts the follow-up")
            await first.stop()
            let queries = await counter.count("query")
            try require(queries == 5 && (try RuntimeBehaviorFixture.results(first.repository, ref)).isEmpty, "No further query or delivery after Stop")
            return
        }
        await first.crash()
        let resumed = try open()
        try await resumed.start()
        let done = try await resumed.wait { try resumed.state(ref) == .completed }
        await resumed.stop()
        let total = await counter.count("query")
        let plans = await counter.count("generate:plan")
        try require(done && total == 7 && plans == 1, "Resume the interrupted follow-up once without replaying the first four searches")
        _ = try resumed.repository.deliverTaskMessages(id: ref.id)
        let reopened = try LocalChatRepository(url: url)
        _ = try reopened.deliverTaskMessages(id: ref.id)
        let saved = try reopened.messages(conversationID: ref.origin.conversationID).filter { $0.text.contains("Orchid spans") }
        try require(saved.count == 1 && saved[0].sources.map(\.url) == ["https://alpha.test/results", "https://beta.test/results"],
                    "One chat result with both original destinations survives reopening")
    }

    static func recoveryContract() throws {
        let require = NativeTaskFixture.require
        let request = try NativeResearchTaskRequest(objective: "Compare the mirror diameters.", deliverables: ["Original ALPHA and BETA sources from alpha.test and beta.test"])
        let payload = NativeResearchTaskPayload(request: request)
        let identity = NativeWorkerIdentity()
        let oldPlan = #"{"subquestions":["First","Second","Third","Fourth","Official ALPHA BETA"]}"#
        guard var evidence = NativeResearchEvidence.make(oldPlan, payload: payload, identity: identity),
              let ordered = NativeResearchWorker.parsePlan(oldPlan, cap: 4, evidence: evidence) else {
            throw NativeTaskFixture.Failure.assertion("Explicit publishers survive a plan with no source metadata")
        }
        try require(ordered.count == 4 && ordered[0].query.contains("site:alpha.test") && ordered[1].query.contains("site:beta.test"),
                    "A publisher in fifth place still gets searched within the four planned queries")
        var empty = NativeResearchCheckpoint()
        empty.queries = ordered.map(\.query)
        empty.subquestions = ordered.map(\.question)
        empty.nextQuery = ordered.count
        var limitedIdentity = identity
        limitedIdentity.typed = "Use only four searches."
        try require(NativeResearchEvidence.make(plan, payload: payload, identity: limitedIdentity) == nil,
                    "A generated request for sources is not permission to recover a publisher the person never named")
        limitedIdentity.typed = "Cite ALPHA and BETA. Use only four searches."
        let limited = NativeResearchEvidence.make(plan, payload: payload, identity: limitedIdentity)
        try require(limited?.adaptive == false && NativeResearchEvidence.searchLimit("Use at most two searches.") == 2 &&
                    NativeResearchEvidence.searchLimit("Search only once") == 1 && NativeResearchEvidence.searchLimit("Search twice") == 2,
                    "An explicit search limit applies even if the planner omits it")
        var covered = empty
        let suggested = plan.replacingOccurrences(of: "beta.test", with: "betascope.test")
        let pair = "Compare the mirror diameters of Orchid and Iris. Cite ALPHA and BETA sources from alpha.test and betascope.test."
        for proposal in [suggested, plan, oldPlan] {
            guard var explicit = NativeResearchEvidence.make(proposal, payload: payload, identity: .init(typed: pair)),
                  let planned = NativeResearchWorker.parsePlan(proposal, cap: 4, evidence: explicit) else {
                throw NativeTaskFixture.Failure.assertion("The two explicit sites survive the plan")
            }
            var paired = empty
            paired.queries = planned.map(\.query)
            paired.subquestions = planned.map(\.question)
            paired.sources = [.init(n: 1, title: "Orchid", url: "https://alpha.test/one", content: "Orchid has a 2.4 m primary mirror."),
                              .init(n: 2, title: "Iris", url: "https://betascope.test/two", content: "Iris has a 6.5 m primary mirror.")]
            let report = "ALPHA gives Orchid as 2.4 m [1]. BETA gives Iris as 6.5 m [2]."
            let verified = NativeResearchClaims(report, request: pair, evidence: explicit, sources: paired.sources)
            try require(paired.queries.count == 4 && paired.queries[0].hasPrefix("site:alpha.test ") && paired.queries[1].hasPrefix("site:betascope.test ") &&
                        paired.sources.compactMap { explicit.owner(of: $0)?.name } == ["ALPHA", "BETA"] &&
                        !explicit.followUp(&paired, review: nil, cap: 4) && verified.report == report,
                        "A paired site list keeps both search targets and citations even if the plan omits or changes them")
        }
        covered.sources = ["alpha.test", "www.beta.test"].enumerated().map {
            NativeResearchSource(n: $0.offset + 1, title: "Original", url: "https://\($0.element)/data", content: "Results")
        }
        try require(!evidence.followUp(&covered, review: nil, cap: 4), "Full coverage does not trigger more searches")
        covered.sources.removeLast()
        var partial = evidence
        try require(partial.followUp(&covered, review: nil, cap: 4) && covered.queries.count == 5 &&
                    covered.queries.last?.contains("site:beta.test") == true && covered.sources[0].n == 1,
                    "A partial result targets only the missing publisher and preserves previous numbers")
        try require(evidence.followUp(&empty, review: nil, cap: 4), "An empty first pass can recover")
        empty.evidence = evidence
        var resumed = try JSONDecoder().decode(NativeResearchCheckpoint.self, from: empty.encoded())
        var saved = resumed.evidence
        try require(resumed.nextQuery == 4 && resumed.queries.count == 6 && saved?.followUp(&resumed, review: nil, cap: 4) == false,
                    "An empty recovery after restart never schedules another pass")
        let actual = "Compare the primary mirror diameters of Hubble and Webb in meters. Write a short report with links to original NASA and ESA sources."
        let original = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: actual, deliverables: ["A short answer"]))
        guard var required = NativeResearchEvidence.make(oldPlan, payload: original, identity: identity) else {
            throw NativeTaskFixture.Failure.assertion("Publisher names in the request survive an older plan")
        }
        var present = empty
        present.sources = [
            NativeResearchSource(n: 1, title: "Hubble", url: "https://science.nasa.gov/hubble", content: "Hubble primary mirror measures 2.4 m."),
            NativeResearchSource(n: 2, title: "Webb", url: "https://www.esa.int/webb", content: "Webb primary mirror measures 6.5 m.")
        ]
        try require(!required.followUp(&present, review: nil, cap: 4), "Both original pages satisfy the request without extra searches")
        let bad = NativeResearchClaims("Webb measures 6.6 m [1][2].", request: actual, evidence: required, sources: present.sources)
        try require(bad.needsCorrection && bad.report.contains("Hubble") && !bad.report.contains("6.6"), "Unsupported and missing measurements need correction")
        for falseClaim in [
            "Hubble measures 6.5 m and Webb measures 2.4 m [1][2].",
            "Hubble measures 6.5 m [2].",
            "NASA: Webb measures 6.5 m [2].",
            "Hubble measures 2.4 m [2] and Webb measures 6.5 m [1].",
            "Webb measures **6.6** m [2]."
        ] {
            let checked = NativeResearchClaims(falseClaim, request: actual, evidence: required, sources: present.sources)
            try require(checked.needsCorrection && !checked.report.contains(falseClaim), "Each value must match its subject and publisher")
        }
        let good = NativeResearchClaims("Hubble measures 2.4 meters [1]. Webb measures 6.5 m [2].", request: actual, evidence: required, sources: present.sources)
        try require(!good.needsCorrection && good.report.contains("2.4") && good.report.contains("6.5"), "Supported readings keep both citations")
        present.sources[0].url = "https://nasa.gov.example/item"
        let secondary = NativeResearchClaims("NASA says Hubble measures 2.4 m [1]. Webb measures 6.5 m [2].", request: actual, evidence: required, sources: present.sources)
        try require(!secondary.report.contains("NASA says") && secondary.report.contains("6.5 m [2]") && secondary.report.contains("NASA directly"), "Keep valid findings after partial failure")
        present.sources[1].url = "https://esa.example/item"
        let indirect = NativeResearchClaims("Hubble measures 2.4 m [1]. Webb measures 6.5 m [2].", request: actual, evidence: required, sources: present.sources)
        try require(indirect.report.contains("Secondary evidence") && indirect.report.contains("2.4 m [1]") &&
                    indirect.report.contains("NASA, ESA directly"), "Keep secondary evidence while distinguishing both missing originals")
        let mixed = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: "Don't use Wikipedia, cite NASA and ESA sources.", deliverables: ["A short answer"]))
        try require(NativeResearchEvidence.make(oldPlan, payload: mixed, identity: identity)?.publishers.map(\.name) == ["NASA", "ESA"],
                    "A publisher exclusion does not discard the affirmative clause")
        let exclusion = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: "Cite ESA, not NASA sources.", deliverables: ["A short answer"]))
        try require(NativeResearchEvidence.make(oldPlan, payload: exclusion, identity: identity)?.publishers.map(\.name) == ["ESA"],
                    "A negative clause does not grant an additional search")
        for question in ["Research the original USB specifications", "Do not cite NASA. Compare the mirrors."] {
            let plain = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: question, deliverables: ["A short answer"]))
            try require(NativeResearchEvidence.make(oldPlan, payload: plain, identity: identity) == nil, "Do not turn topics or exclusions into required publishers")
        }
        let legacy = try JSONDecoder().decode(NativeResearchCheckpoint.self, from: Data("{}".utf8))
        try require(legacy.evidence == nil, "Earlier research stays readable")
    }
}
