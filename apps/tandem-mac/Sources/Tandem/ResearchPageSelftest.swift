import Foundation

extension ResearchEvidenceSelftest {
    static let comparison = "Compare Orchid and Iris for observing dust. Give their primary mirror diameters, the wavelengths each observes and one limit. Link an actual ALPHA source and an actual BETA source."
    static let mirrors = """
    Iris uses a primary mirror 21 feet (6.5 meters) across, assembled from 18 segments. In contrast, Orchid has a single eight-foot (2.4 meter) primary mirror.
    """
    static let distractor = "Iris also carries a folding shield that measures 21 meters."
    static let sourceURL = "https://data.alpha.test/comparison"

    static func pagePassages() async throws {
        try pageClaims()
        try await excludedSite(middle: false)
        try await excludedSite(middle: true)
        try await firstPass(.inferredSite)
        try await firstPass(.complete)
        try await firstPass(.ranges)
        try await firstPass(.repeatedUnits)
        try await firstPass(.absent)
        try await firstPass(.unrelated)
        try await storedPassages()
        try await unavailablePage(instruction: "Do not open more than one page.", configured: 2, expected: 1)
        try await unavailablePage(instruction: "Do not open any of the links.", configured: 2, expected: 0)
        try await unavailablePage(instruction: "Search once.", configured: 0, expected: 0)
        try await latePage(stop: true)
        try await latePage(stop: false)
    }

    enum SecondPublisher { case complete, ranges, repeatedUnits, inferredSite, absent, unrelated }

    static func firstPass(_ second: SecondPublisher) async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let suggestion = second == .inferredSite ? "betascope.test" : "beta.test"
        let optional = "Instrument inventory"
        let plan = Self.plan.replacingOccurrences(of: "beta.test", with: suggestion)
            .replacingOccurrences(of: "Mirror comparison", with: optional)
        let mirror = NativeResearchSource(n: 0, title: "Comparison", url: sourceURL, content: """
        Iris carries a primary mirror consisting of eighteen segments that unfold together in space and span 21 feet (6.5 meters) across when aligned and focused on a common target.
        Orchid uses a single primary mirror cast as one piece and ground to its final eight-foot (2.4 meter) diameter before shipment to the integration facility.
        """, snippetOnly: false)
        let text = switch second {
        case .ranges: "Iris: 0.6–28 microns. Orchid: 0.1–2.5 microns."
        case .repeatedUnits: "Iris observes 0.6 microns to 28 microns. Orchid observes 0.1 microns to 2.5 microns."
        default: "Iris observes 0.6–28 microns in the infrared. By comparison, Orchid observes 0.1–2.5 microns."
        }
        let title = second == .ranges || second == .repeatedUnits ? "Wavelength ranges" : "Observing guide"
        let host = second == .inferredSite ? "www.beta.int" : "beta.test"
        let bands = NativeResearchSource(n: 0, title: title, url: "https://\(host)/bands", content: text, snippetOnly: false)
        let unrelated = NativeResearchSource(n: 0, title: "Iris and Orchid", url: "https://beta.test/contacts",
            content: "Contact the Iris and Orchid visitor office to reserve a parking space.", snippetOnly: true)
        let search = NativeResearchSearch { query, _ in
            await counter.bump("search")
            let index = await counter.count("search")
            if index > 4 {
                await counter.bump("extra:" + query)
                return [bands]
            }
            if index <= 2 {
                return (1...4).map { NativeResearchSource(n: 0, title: "News", url: "https://news.test/\(index)/\($0)", content: "Commentary.") }
            }
            guard index == 4 else { return [] }
            switch second {
            case .complete, .ranges, .repeatedUnits, .inferredSite: return [mirror, bands]
            case .absent: return [mirror]
            case .unrelated: return [mirror, unrelated]
            }
        }
        let expected = second == .unrelated ? 11 : 10
        let claim = second == .repeatedUnits ? "from 0.6 to 28 microns" : "up to 28 microns"
        let report = "Orchid has a 2.4 m mirror [9]. Iris has a 6.5 m mirror [9]. BETA reports that Iris observes wavelengths \(claim) [\(expected)]."
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: counter, search: search) { job in
            await recorder.record(job)
            if job.phase == "plan" { return plan }
            if job.phase == "review" { return #"{"missing":["alpha.test","\#(suggestion)"]}"# }
            return report
        }
        try await harness.start()
        let ref = try await harness.submit(comparison + " Do not create files or contact anyone.")
        let finished = try await harness.wait {
            let state = try harness.state(ref)
            return state == .completed || state == .failed || state == .needsDecision
        }
        await harness.stop()
        let total = await counter.count("search")
        let targeted = await counter.count(prefix: "extra:site:beta.test ")
        let extra = second == .absent || second == .unrelated ? 1 : 0
        try require(total == 4 + extra && targeted == extra,
                    "A mistaken review repeats no useful searches, even with a different suggested site. Sent \(total) with \(suggestion).")
        let calls = await recorder.all()
        let review = calls.first { $0.phase == "review" }?.messages.last?.content ?? ""
        let full = calls.last { $0.phase == "synthesize" }?.messages.last?.content ?? ""
        try require(!review.contains("2.4 meter") && full.contains("2.4 meter") && full.contains("6.5 meters"),
                    "The report uses the full saved evidence even when a measurement falls outside the short review")
        let record = try harness.engine.store.get(ref.remoteTaskID!)
        let checkpoint = try JSONDecoder().decode(NativeResearchCheckpoint.self, from: record.checkpoint)
        let saved = try repository.taskProjection(id: ref.id)?.snapshot
        try require(finished && saved?.state == .completed && saved?.result?.report == report &&
                    saved?.result?.sources.last?.url == bands.url && checkpoint.reviewed &&
                    checkpoint.evidence?.followedUp == (extra == 1), "The saved review decision and both citations survive the result")
        if second == .inferredSite {
            try require(checkpoint.subquestions.contains(optional), "The saved plan includes the additional search topic")
            try require(review.contains(comparison) && full.contains(comparison) && !review.contains(optional) && !full.contains(optional),
                        "A search topic added by the planner cannot become a requested gap in review or synthesis")
            let requested = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: comparison, deliverables: [optional]))
            try require(NativeResearchWorker.notesHeading(requested, checkpoint: checkpoint).contains(optional),
                        "The same detail stays in scope when the person explicitly requests it")
            try require(checkpoint.queries.contains { $0.hasPrefix("site:betascope.test ") } &&
                        checkpoint.evidence?.gap(report, sources: checkpoint.sources) == nil,
                        "A suggested search site never becomes an exclusive site requirement after saving")
            _ = try repository.deliverTaskMessages(id: ref.id)
            _ = try repository.deliverTaskMessages(id: ref.id)
            let messages = try repository.messages(conversationID: ref.origin.conversationID).filter { $0.text == report }
            try require(messages.count == 1 && messages.first.map { AssistantBody.listedSources($0).map(\.url) } == [mirror.url, bands.url],
                        "The single report cites the two actual pages in the original order")
        }
    }

    static func excludedSite(middle: Bool) async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let blocked = "https://archive.beta.int/observations"
        let backup = "https://news.test/story"
        let first = sourceURL
        let second = "https://beta.test/iris"
        let sibling = "https://redirect.test/other"
        let redirect = ["url": "https://redirect.test/moved", "content": "Moved to another site."]
        let primary = ["url": second, "content": "Iris has a 6.5 m primary mirror."]
        let search = NativeResearchSearch.live(base: { URL(string: "https://search.test") }, searchClient: NativeWebSearchClient { _, _ in
            await counter.bump("lookup")
            let index = await counter.count("lookup")
            let results: [[String: String]] = switch index {
            case 1: [["url": blocked, "content": "Orchid and Iris have mirrors of 7.8 m."],
                     ["url": backup, "content": "Both instruments observe dust."]]
            case 2: [["url": first, "content": "Orchid has a 2.4 m primary mirror."],
                     middle ? redirect : primary, middle ? primary : redirect]
            case 3: [redirect]
            case 4: [["url": "https://redirect.test/moved", "content": "The same result."],
                     ["url": "https://REDIRECT.test:443/moved#details", "content": "The same page with a fragment."]] +
                    (middle ? [["url": sibling, "content": "The region is dusty."]] : [])
            default: []
            }
            return (try JSONSerialization.data(withJSONObject: ["results": results]), 200)
        }, fetchClient: NativePageFetchClient { url, _, _ in
            await counter.bump(url.absoluteString == blocked ? "excluded" : "read")
            if url.path == "/moved", let destination = URL(string: blocked) {
                await counter.bump("redirect")
                try NativePageTransport.checkDestination(destination)
            }
            return NativePageResponse(status: 503, contentType: nil, body: Data(), truncated: false, finalURL: url)
        })
        let plan = Self.plan
        let report = "Both instruments observe dust [1]. Orchid has a 2.4 m mirror [2]. Iris has a 6.5 m mirror [\(middle ? 4 : 3)]." +
            (middle ? " The region is dusty [5]." : "")
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: counter, search: search) { job in
            await recorder.record(job)
            if job.phase == "plan" { return plan }
            if job.phase == "review" { return #"{"missing":[]}"# }
            return report
        }
        try await harness.start()
        let ref = try await harness.submit(comparison + " Do not use beta.int.")
        let finished = try await harness.wait {
            let state = try harness.state(ref)
            return state == .completed || state == .failed || state == .needsDecision
        }
        await harness.stop()
        let excluded = await counter.count("excluded")
        let read = await counter.count("read")
        let jobs = await recorder.all()
        let snapshot = try repository.taskProjection(id: ref.id)?.snapshot
        let redirects = await counter.count("redirect")
        let sites = [backup, first, second] + (middle ? [sibling] : [])
        let numbers = middle ? [1, 2, 4, 5] : [1, 2, 3]
        let searches = await counter.count("lookup")
        try require(searches == 4 && excluded == 0 && read == (middle ? 5 : 4) && redirects == 1 &&
                    !jobs.contains { $0.messages.contains { $0.content.contains(blocked) || $0.content.contains("/moved") } },
                    "A ruled-out subdomain never gets a read or reaches the report writer")
        try require(finished && snapshot?.result?.report == report && snapshot?.result?.sources.map(\.url) == sites &&
                    snapshot?.checkpoint.sources.map(\.n) == numbers && snapshot?.result?.sources.map(\.n) == numbers,
                    "The permitted secondary page and both original publishers keep their saved numbers")
        guard let id = ref.remoteTaskID, let saved = snapshot?.result?.sources else {
            throw NativeTaskFixture.Failure.assertion("The saved report is available after delivery")
        }
        let record = try harness.engine.store.get(id)
        let restored = try JSONDecoder().decode(NativeResearchCheckpoint.self, from: record.checkpoint)
        try require(restored.evidence?.excludes("https://REDIRECT.test:443/moved#new") == true &&
                    restored.evidence?.excludes(sibling) == false && restored.omittedSources == [middle ? 3 : 4] &&
                    (try? NativeTaskProjection.displaySources(saved, omitting: [1])) == nil,
                    "Reopening remembers the excluded address and keeps distinct citation numbers for all other pages")
        _ = try repository.deliverTaskMessages(id: ref.id)
        let chat = try repository.messages(conversationID: ref.origin.conversationID).filter { $0.text.contains("Both instruments observe dust") }
        let delivered = chat.first?.text ?? ""
        try require(chat.count == 1 && sites.allSatisfy { delivered.contains("](\($0))") } &&
                    !delivered.contains(blocked) && !delivered.contains("/moved"),
                    "Only permitted links accompany the single chat report")
    }

    static func storedPassages() async throws {
        let require = NativeTaskFixture.require
        let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(objective: comparison, deliverables: []))
        let policy = NativeResourcePolicy(nil)
        let counter = NativeTaskEngineCounter()
        let link = sourceURL
        let text = mirrors
        let search = NativeResearchSearch.live(base: { URL(string: "https://search.test") }, searchClient: NativeWebSearchClient { _, _ in
            await counter.bump("lookup")
            let results = [["url": link, "title": "Iris and Orchid", "content": text],
                           ["url": "https://beta.test/story", "content": "Optical observatories."]]
            return (try JSONSerialization.data(withJSONObject: ["results": results]), 200)
        }, fetchClient: NativePageFetchClient { url, _, _ in
            await counter.bump("read")
            let same = url.absoluteString == link
            let content = same ? "A maintenance notice." : "Iris spans 9.9 m."
            return NativePageResponse(status: 200, contentType: "text/plain", body: Data(content.utf8), truncated: false,
                                      finalURL: same ? url : URL(string: "https://other.test/story")!)
        })
        var checkpoint = NativeResearchCheckpoint()
        checkpoint.evidence = NativeResearchEvidence.make(plan, payload: payload, identity: NativeWorkerIdentity())
        checkpoint.sources = [.init(n: 1, title: "Iris and Orchid", url: link, content: "Iris observes dust.", snippetOnly: true)]
        for _ in 0...1 {
            let result = try await search.gather("Comparison", payload: payload, checkpoint: &checkpoint, identity: NativeWorkerIdentity(),
                                                policy: policy, checking: {})
            try require(result == nil, "Search and the first page finish as separate steps")
            checkpoint = try JSONDecoder().decode(NativeResearchCheckpoint.self, from: checkpoint.encoded())
        }
        let finished = try await search.gather("Comparison", payload: payload, checkpoint: &checkpoint, identity: NativeWorkerIdentity(),
                                               policy: policy, checking: {})
        let searches = await counter.count("lookup")
        let reads = await counter.count("read")
        try require(searches == 1 && reads == 2 && checkpoint.pendingPages == nil && checkpoint.pagesRead == 2,
                    "Reloading a saved search and first page does not repeat either request")
        try require(finished?.first?.content.contains(text) == true && finished?.first?.content.contains("Iris observes dust.") == true,
                    "A complete excerpt and earlier evidence survive an unrelated page body")
        try require(finished?.last?.url == "https://other.test/story" && finished?[1].content.contains("9.9") == false,
                    "A redirect must not attribute a different publisher's content to the search result")
        let limited = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(
            objective: comparison + " Do not open more than one page.", deliverables: []))
        var restricted = NativeResearchCheckpoint()
        restricted.evidence = checkpoint.evidence
        for query in ["First comparison", "Second comparison"] {
            while try await search.gather(query, payload: limited, checkpoint: &restricted, identity: NativeWorkerIdentity(),
                                          policy: policy, checking: {}) == nil {
                restricted = try JSONDecoder().decode(NativeResearchCheckpoint.self, from: restricted.encoded())
            }
            restricted = try JSONDecoder().decode(NativeResearchCheckpoint.self, from: restricted.encoded())
        }
        let finalReads = await counter.count("read")
        try require(finalReads == reads + 1 && restricted.pagesRead == 1, "One page limit applies across searches and after restart")
    }

    static func pageClaims() throws {
        let require = NativeTaskFixture.require
        let publisher = NativeResearchEvidence.Publisher(name: "ALPHA", domain: "alpha.test")
        let evidence = NativeResearchEvidence(publishers: [publisher], adaptive: true)
        var source = NativeResearchSource(n: 9, title: "Iris and Orchid", url: sourceURL, content: mirrors + " " + distractor)
        for text in [distractor, "Iris and Orchid wavelengths are not available.", "Orchid and Iris mirror diameters"] {
            var unrelated = source
            unrelated.content = text
            try require(!NativeResearchClaims.contributes(unrelated, request: comparison, publishers: [publisher]),
                        "Headings, unavailable data and measurements of other components still need a search")
        }
        func claims(_ draft: String) -> NativeResearchClaims {
            NativeResearchClaims(draft, request: comparison, evidence: evidence, sources: [source])
        }
        let good = "Orchid has a 2.4 m mirror [9]. Iris has a 6.5 m mirror [9]."
        try require(!claims(good).needsCorrection, "Both parenthetical metric values belong to the same subjects as the imperial measurements")
        let title = "ALPHA’s [Orchid vs. Iris](\(sourceURL))"
        let complete = title + " gives the primary mirror of Iris as 6.5 m [9]. Orchid has a 2.4 m mirror [9]."
        let unsupported = title + " gives the primary mirror of Iris as 8.5 m [9]. " + good
        try require(claims(complete).report == complete && !claims(unsupported).report.contains("[Orchid vs.") &&
                    claims(unsupported).report.contains(good), "A period in a link label cannot leave half a title on the next supported sentence")
        let bands = NativeResearchSource(n: 10, title: "Wavelength ranges", url: "https://data.alpha.test/bands",
                                         content: "Iris: 0.6–28 microns. Orchid: 0.1–2.5 microns.")
        func ranges(_ text: String) -> NativeResearchClaims {
            NativeResearchClaims(good + "\n" + text, request: comparison, evidence: evidence, sources: [source, bands])
        }
        let both = "Orchid observes wavelengths from 0.1 to 2.5 µm [10]. Iris observes wavelengths from 0.6 to 28 micrometres [10]."
        let short = "Orchid: 0.1–2.5 μm [10]. Iris: 0.6–28 μm [10]."
        try require(ranges(both).report.contains(both) && !ranges(both).needsCorrection && ranges(short).report.contains(short),
                    "Equivalent units and compact labels preserve both ranges")
        for wrong in ["Iris observes wavelengths up to 280 microns [10].", "Iris observes wavelengths from 0.1 to 28 microns [10].",
                      "Iris observes wavelengths up to 0.6 microns [10].", "Orchid observes wavelengths down to 2.5 microns [10].",
                      "Orchid observes wavelengths from 0.6 to 28 microns [10].", "Iris observes wavelengths up to 28 microns [9].",
                      "Iris has a 28 micron mirror [10]."] {
            try require(!ranges(wrong).report.contains(wrong), "The unit, range endpoints, subject and source must all agree")
        }
        for wrong in ["Iris has a 21 m mirror [9].", "Iris has a diameter of 21 m [9].", "Iris measures 21 m [9].",
                      "Orchid has a 6.5 m mirror [9].", "Iris has a 2.4 m mirror [9].", "Iris has a 6.5 ft mirror [9]."] {
            try require(!claims(wrong).report.contains(wrong), "Neither a different component, another subject nor the wrong unit can establish a claim")
        }
        let shield = claims("Orchid has a 2.4 m mirror [9]. The shield on Iris measures 21 m [9].")
        try require(shield.needsCorrection && shield.report.contains("shield on Iris measures 21 m") && shield.report.contains("for Iris from the available excerpts"),
                    "A supported measurement of another component is useful but does not complete the requested comparison")
        try require(!claims("## Diameters\nOrchid 2.4 m [9].\nIris 21 m [9].").report.contains("21 m"), "A heading cannot make an unrelated value the diameter")
        source.content = "Orchid has a 2.4 m primary mirror. Iris carries a 6.5 m primary mirror and a 21 m shield."
        try require(!claims(good).needsCorrection && !claims("Iris has a 21 m mirror [9].").report.contains("21 m"),
                    "Measurements of two different components in one sentence stay separate")
        source.content = "Orchid has a 2.4 m primary mirror. " + distractor
        let incomplete = claims("Orchid has a 2.4 m mirror [9]. Iris has a 21 m mirror [9].")
        try require(incomplete.needsCorrection && incomplete.report.contains("2.4 m mirror [9]") && !incomplete.report.contains("21 m"),
                    "The shield cannot stand in for a measurement missing from the available text")
        source.content = "Orchid spans 2.4 m. Iris spans 6.5 m."
        try require(!claims(good).needsCorrection, "Plain measurements without a different component still support their subjects")
        source.content = "Orchid and Iris observe dust."
        source.snippetOnly = true
        for wrong in ["The page does not contain the diameters [9].", "ALPHA did not provide either figure [9].", "The diameters are not listed in the article [9].",
                      "The ALPHA page gives no diameters [9].", "Neither source provides the diameters [9].", "No diameters are given on the ALPHA page [9]."] {
            let result = claims("Both observe dust [9]. " + wrong)
            try require(result.needsCorrection && !result.report.contains(wrong) && result.report.contains("available excerpts") &&
                        result.report.contains("Both observe dust [9]."), "A partial excerpt can establish a finding but never the absence of a fact on the full page")
        }
        try require(NativeResearchPages.limits("Read only one page per search.").perQuery == 1 &&
                    NativeResearchPages.limits("Open at most one page.").total == 1 &&
                    NativeResearchPages.limits("Don't open any web pages.").total == 0 &&
                    NativeResearchPages.limits("Use only search results.").total == 0 &&
                    NativeResearchPages.limits("Read zero pages.").total == 0 &&
                    NativeResearchPages.limits("Write only one page with no links.").total == nil, "A report length does not change the reading limit")
    }

    static func unavailablePage(instruction: String, configured: Int, expected: Int) async throws {
        let require = NativeTaskFixture.require
        let counter = NativeTaskEngineCounter()
        let plan = Self.plan
        let link = sourceURL
        let search = NativeResearchSearch.live(base: { URL(string: "https://search.test") }, searchClient: NativeWebSearchClient { _, _ in
            await counter.bump("search")
            let results = [
                ["url": "https://alpha.test/hours", "content": "Our office hours and phone numbers."],
                ["url": link, "content": "Orchid has a 2.4 m primary mirror. Iris observes dust."],
                ["url": "https://beta.test/iris", "content": "Iris observes dust."]
            ]
            return (try JSONSerialization.data(withJSONObject: ["results": results]), 200)
        }, fetchClient: NativePageFetchClient { url, _, _ in
            await counter.bump("read")
            if url.absoluteString == link { await counter.bump("comparison") }
            return NativePageResponse(status: 503, contentType: nil, body: Data(), truncated: false, finalURL: url)
        })
        let repository = try LocalChatRepository(inMemory: true)
        let harness = try NativeTaskEngineHarness.make(repository: repository, counter: counter, search: search) { job in
            if job.phase == "plan" { return plan }
            if job.phase == "review" { return #"{"missing":[]}"# }
            return "Orchid has a 2.4 m mirror [2]. Iris observes dust [3]. The ALPHA page gives no diameters [2]."
        }
        let service = NativeTaskHandoffService(repository: repository, client: harness.engine.client,
            researchOptions: NativeTaskResearchOptions(subquestions: 4, pagesPerQuestion: configured),
            configuredBase: { NativeTaskLocalEngine.identity.base })
        try await harness.start()
        let request = try NativeResearchTaskRequest(objective: comparison + " " + instruction, deliverables: [])
        let ref = try await service.submit(origin: NativeTaskFixture.origin(repository), request: request, profile: harness.profile)
        let finished = try await harness.wait {
            let state = try harness.state(ref)
            return state == .completed || state == .failed || state == .needsDecision
        }
        await harness.stop()
        let total = await counter.count("read")
        let relevant = await counter.count("comparison")
        let searches = await counter.count("search")
        let saved = try repository.taskProjection(id: ref.id)?.snapshot
        let report = saved?.result?.report ?? ""
        try require(finished && saved?.state == .completed && total == expected && relevant == expected && searches == (configured == 0 ? 1 : 4),
                    "The most relevant result gets the sole read, a failed read counts and zero or snippets only prevents every read")
        try require(report.contains("2.4 m mirror [2]") && report.contains("for Iris from the available excerpts") &&
                    !report.contains("gives no diameters"), "An inaccessible page preserves a supported snippet without claiming the other diameter is absent")
    }

    static func latePage(stop: Bool) async throws {
        let require = NativeTaskFixture.require
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("research.sqlite")
        let counter = NativeTaskEngineCounter()
        let recorder = NativeTaskJobRecorder()
        let link = sourceURL
        let plan = Self.plan
        let body = "<article><p>" + String(repeating: "Read about the workshop. ", count: 130)
            + "</p><p>" + mirrors + "</p><p>" + distractor + "</p></article>"
        let search = NativeResearchSearch.live(base: { URL(string: "https://search.test") }, searchClient: NativeWebSearchClient { url, _ in
            await counter.bump("search")
            let index = await counter.count("search")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
            await counter.bump(query.hasPrefix("site:beta.test ") ? "beta" : "other")
            let articles = (1...8).map { ["url": "https://news.test/article\($0)", "content": "An introduction to dust."] }
            var entries = [[String: String]]()
            if index == 1 { entries = Array(articles.prefix(4)) }
            if index == 3 { entries = Array(articles.suffix(4)) }
            if index == 5 {
                entries = Array(articles.prefix(3)) + [["url": link, "title": "Iris and Orchid", "content": "Two telescopes that observe dust."]]
            }
            return (try JSONSerialization.data(withJSONObject: ["results": entries]), 200)
        }, fetchClient: NativePageFetchClient { url, _, _ in
            await counter.bump("page")
            if url.absoluteString == link {
                await counter.bump("original")
                if stop { while await counter.count("release") == 0 { try await Task.sleep(for: .milliseconds(10)) } }
                return NativePageResponse(status: 200, contentType: "text/html", body: Data(body.utf8), truncated: false, finalURL: url)
            }
            return NativePageResponse(status: 503, contentType: nil, body: Data(), truncated: false, finalURL: url)
        })
        func open() throws -> NativeTaskEngineHarness {
            try NativeTaskEngineHarness.make(repository: LocalChatRepository(url: file), counter: counter, search: search) { job in
                await recorder.record(job)
                if job.phase == "plan" { return plan }
                if job.phase == "review" { return #"{"missing":["alpha.test","beta.test"]}"# }
                if await counter.count("generate:synthesize") == 1 { try await Task.sleep(for: .seconds(60)) }
                return "Orchid’s primary mirror is 2.4 m [9]. Iris has a 6.5 m primary mirror [9]."
            }
        }
        let first = try open()
        try await first.start()
        let ref = try await first.submit(comparison)
        let started = try await first.waitAsync(seconds: 12) {
            if await counter.count("original") > 0 && stop { return true }
            return await counter.count("generate:synthesize") > 0
        }
        let original = await counter.count("original")
        guard started && original == 1 else {
            await first.stop()
            throw NativeTaskFixture.Failure.assertion("A requested publisher late in the results gets a page read within the existing allowance")
        }
        if stop {
            await first.tracker.cancel(ref.id)
            await counter.bump("release")
            try require(try await first.wait { try first.state(ref) == .canceled }, "Stop cancels a publisher page read")
            await first.stop()
            let queries = await counter.count("search")
            try require(queries == 5 && (try RuntimeBehaviorFixture.results(first.repository, ref)).isEmpty, "No more searches or delivery after Stop")
            return
        }
        let record = try first.engine.store.get(ref.remoteTaskID!)
        let saved = try JSONDecoder().decode(NativeResearchCheckpoint.self, from: record.checkpoint)
        let page = saved.sources.last
        try require(page?.n == 9 && page?.url == link && page?.content.contains("21 feet (6.5 meters)") == true &&
                    page?.content.contains("eight-foot (2.4 meter)") == true &&
                    (page?.content.count ?? Int.max) <= NativeResearchWorker.perSourceCharacters,
                    "The original keeps both measurements with their names, units and source number inside the legacy allowance")
        let calls = await recorder.all()
        let input = calls.last?.messages.last?.content ?? ""
        try require(input.contains("21 feet (6.5 meters)") && input.contains("eight-foot (2.4 meter)"), "The synthesis gets the actual comparison passage")
        await first.crash()
        let resumed = try open()
        try await resumed.start()
        let finished = try await resumed.wait {
            let state = try resumed.state(ref)
            return state == .completed || state == .needsDecision || state == .failed
        }
        if try resumed.state(ref) == .needsDecision {
            await resumed.tracker.retry(ref.id)
            try require(try await resumed.wait { try resumed.state(ref) == .completed }, "Retry the interrupted draft")
        }
        await resumed.stop()
        let lookups = await counter.count("search")
        let beta = await counter.count("beta")
        let reads = await counter.count("original")
        let total = await counter.count("page")
        try require(finished && lookups == 6 && beta == 2 && reads == 1 && total <= 6,
                    "Restart keeps the completed page, two empty publisher searches and one recovery pass")
        _ = try resumed.repository.deliverTaskMessages(id: ref.id)
        let reopened = try LocalChatRepository(url: file)
        _ = try reopened.deliverTaskMessages(id: ref.id)
        let messages = try reopened.messages(conversationID: ref.origin.conversationID).filter { $0.text.contains("2.4 m") }
        let result = try reopened.taskProjection(id: ref.id)?.snapshot?.result
        try require(messages.count == 1 && messages.first?.text == result?.report && messages.first?.text.contains("6.5 m primary mirror [9]") == true &&
                    messages.first?.text.contains("BETA directly") == true && messages.first.map { AssistantBody.listedSources($0).map(\.url) } == [link],
                    "Both claims keep the same citation and the missing publisher stays separate after one delivery and reopening")
    }
}
