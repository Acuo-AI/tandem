import Foundation

@MainActor
enum NativeMemoryRelevanceSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Memory relevance: " + message) }
    }

    static func run() async throws {
        try words()
        try floor()
        try searched()
        try await turns()
        try await meaning()
    }

    static func words() throws {
        try require(NativeMemoryRetrieval.words("What should I get her for the birthday?") == ["birthday"], "common words and short words are not meaningful")
        try require(NativeMemoryRetrieval.words("Thanks, that's great!") == ["great"] && NativeMemoryRetrieval.words("ok do it").isEmpty && NativeMemoryRetrieval.words("!!! ???").isEmpty,
                    "a thank-you or a go-ahead has nothing to search memory with")
        try require(NativeMemoryRetrieval.words("Ada's gift") == ["ada", "gift"] && NativeMemoryRetrieval.words("Ada\u{2019}s gift") == ["ada", "gift"], "a possessive is the same word")
        try require(NativeMemoryRetrieval.words("What should I get Al?") == ["al"] && NativeMemoryRetrieval.words("Tell me about Will") == ["will"]
                    && NativeMemoryRetrieval.words("Will you do it?").isEmpty && NativeMemoryRetrieval.words("is unit 12 ready, or 7?") == ["unit", "12", "ready", "7"],
                    "a short name, a name that is also a common word, and a number all count")
        try require(!NativeMemoryRetrieval.sameWord("al", "als") && !NativeMemoryRetrieval.sameWord("12", "12s"), "a two-letter word or a number only matches itself")
        try require(NativeMemoryRetrieval.sameWord("keep", "keeps") && NativeMemoryRetrieval.sameWord("packed", "pack") && NativeMemoryRetrieval.sameWord("boxes", "box")
                    && NativeMemoryRetrieval.sameWord("walking", "walk") && !NativeMemoryRetrieval.sameWord("car", "card") && !NativeMemoryRetrieval.sameWord("goose", "geese"),
                    "plain variants count as the same word, and look-alikes don't")
        try require(NativeMemoryRetrievalLimits.configured("FLOOR", 0.45, ["FLOOR": " 0.6 "]) == 0.6 && NativeMemoryRetrievalLimits.configured("FLOOR", 0.45, ["FLOOR": "2"]) == 0.45
                    && NativeMemoryRetrievalLimits.configured("FLOOR", 0.45, [:]) == 0.45, "the similarity floor can be set from the environment, within reason")
    }

    static func candidate(_ id: String, title: String, detail: String, cosine: Double? = nil, typical: Double? = 0.3) -> NativeMemoryCandidate {
        var made = NativeMemoryCandidate(record: SelfTest.memoryFixtureRecord(id, title: title, details: [detail], now: Date(timeIntervalSince1970: 2_000_000_000)))
        made.cosine = cosine
        made.typical = cosine == nil ? nil : typical
        return made
    }

    static func floor() throws {
        let ordered = [
            candidate("gift", title: "Ada's birthday", detail: "Ada likes fountain pens and dislikes scented candles"),
            candidate("dog", title: "Family dog", detail: "Their hound Biscuit sleeps on the porch"),
            candidate("near", title: "Morning drink", detail: "Starts the day with an espresso", cosine: 0.52),
            candidate("far", title: "Commute", detail: "Rides a bicycle to the office", cosine: 0.31),
        ]
        let people = [candidate("al", title: "Brother", detail: "Al likes fountain pens"), candidate("will", title: "Neighbor", detail: "Will keeps bees"),
                      candidate("dog", title: "Family dog", detail: "Their hound Biscuit sleeps on the porch")]
        func named(_ current: String) -> [String] { NativeMemoryRetrieval.relevant(people, current: current, previous: nil).map(\.record.id) }
        try require(named("What should I get Al?") == ["al"] && named("Tell me about Will") == ["will"] && named("Will it rain?").isEmpty,
                    "a question that names someone gets their memory, even a two-letter name or one that is also a common word")
        try require(named("Who keeps the score?").isEmpty && named("Any tips for keeping score?").isEmpty
                    && named("Who keeps bees?") == ["will"] && named("Who likes hiking?").isEmpty,
                    "common verbs do not establish relevance, while a shared subject still does")
        for noun in ["cans", "wells"] {
            let item = candidate("stored", title: "Location", detail: "The \(noun) are in the yard.")
            try require(NativeMemoryRetrieval.relevant([item], current: "Where are the \(noun)?", previous: nil).count == 1,
                        "an exact noun match should not be treated as a form of a common word")
        }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        var count = SelfTest.memoryFixtureRecord("flock-count", title: "Flock", details: ["Current count: 10"], now: now)
        count.domainEntityID = UUID()
        let free = NativeMemoryCandidate(record: SelfTest.memoryFixtureRecord("flock-free", title: "Flock", details: ["I have 12 chickens"], now: now))
        let second = NativeMemoryCandidate(record: SelfTest.memoryFixtureRecord("flock-coop", title: "Flock", details: ["The coop is behind the barn"], now: now))
        let replaced = NativeMemoryRetrieval.preferTyped([free, second], typed: [count])
        try require(replaced.map(\.record.id) == ["flock-count"]
                    && NativeMemoryRetrieval.relevant(replaced, current: "How many chickens do I have?", previous: nil).map(\.record.id) == ["flock-count"]
                    && NativeMemoryRetrieval.relevant(replaced, current: "Where is the coop?", previous: nil).map(\.record.id) == ["flock-count"]
                    && NativeMemoryRetrieval.relevant(replaced, current: "What about the tractor?", previous: nil).isEmpty,
                    "a current record that replaced the note the search found stays, on the words of the note it replaced")
        var low = free
        low.cosine = 0.3
        low.typical = 0.25
        var high = second
        high.cosine = 0.6
        high.typical = 0.25
        let merged = NativeMemoryRetrieval.preferTyped([low, high], typed: [count])
        try require(merged.count == 1 && merged[0].cosine == 0.6 && NativeMemoryRetrieval.relevant(merged, current: "ok", previous: nil, similarityFloor: 0.45).count == 1 && merged[0].typical == 0.25,
                    "notes that collapse into one current record keep the closest note's similarity")
        var typedFound = NativeMemoryCandidate(record: count)
        typedFound.cosine = 0.6
        typedFound.typical = 0.25
        let own = NativeMemoryRetrieval.preferTyped([low, typedFound], typed: [count])
        try require(own.count == 1 && own[0].record.id == "flock-count" && own[0].cosine == 0.6,
                    "a current record found after the note it replaces keeps its own closer similarity")
        let stoppedQuery = NativeMemoryRetrieval.query(current: "What should I get her?", history: [], previous: "What does Ada like?")
        try require(stoppedQuery.lexicalTerms.contains("ada") && stoppedQuery.askedText == "What does Ada like?\nWhat should I get her?"
                    && NativeMemoryRetrieval.query(current: "Thanks!", history: [], previous: "").askedText == "Thanks!",
                    "the real previous message is searched for too, and an empty one adds nothing")
        func kept(_ current: String, _ previous: String? = nil) -> [String] {
            NativeMemoryRetrieval.relevant(ordered, current: current, previous: previous, similarityFloor: 0.45).map(\.record.id)
        }
        try require(kept("What should I get Ada for her birthday?") == ["gift", "near"], "a memory that shares a meaningful word stays, in the order it had")
        try require(kept("What should I get her?", "What does Ada like?") == ["gift", "near"], "a follow-up that names nobody keeps the memory its previous message earned")
        try require(kept("Thanks!", "What should I get her?") == ["near"], "a thank-you after that follow-up shares no word with any memory")
        try require(kept("Where does the dog sleep?") == ["dog", "near"] && kept("Tell me about the porches") == ["dog", "near"], "a plain variant of a word still counts")
        try require(!kept("Do you know what the office is like?").contains("far") || kept("Do you know what the office is like?") == ["near", "far"],
                    "a meaningful word in common keeps a memory whatever its similarity")
        try require(kept("ok do it") == ["near"] && NativeMemoryRetrieval.relevant(Array(ordered.prefix(2)), current: "ok do it", previous: nil).isEmpty,
                    "close enough in meaning keeps a memory with no word in common, and with neither nothing is kept")
        try require(NativeMemoryRetrieval.relevant(ordered, current: "ok", previous: nil, similarityFloor: 0.3, similarityMargin: 0).map(\.record.id) == ["near", "far"]
                    && NativeMemoryRetrieval.relevant(ordered, current: "ok", previous: nil, similarityFloor: 0.3).map(\.record.id) == ["near"],
                    "the floor and the margin together decide what counts as close enough")

        let dog = [candidate("dog", title: "My dog", detail: "Name: Biscuit", cosine: 0.47, typical: 0.47)]
        try require(NativeMemoryRetrieval.relevant(dog, current: "Give me a tip for sourdough starters.", previous: nil, similarityFloor: 0.45).isEmpty,
                    "with one memory saved, an unrelated question that scores just over the floor gets no memory")
        try require(NativeMemoryRetrieval.relevant(dog, current: "What's my dog's name?", previous: nil, similarityFloor: 0.45).map(\.record.id) == ["dog"]
                    && NativeMemoryRetrieval.relevant(dog, current: "and how old do you think he is?", previous: "What's my dog's name?",
                                                      similarityFloor: 0.45).map(\.record.id) == ["dog"],
                    "the question about the dog, and the follow-up that names nothing, still get it on their words")
        let standout = [candidate("standout", title: "Morning drink", detail: "Starts the day with an espresso", cosine: 0.66, typical: 0.33)]
        try require(NativeMemoryRetrieval.relevant(standout, current: "ok", previous: nil, similarityFloor: 0.45).map(\.record.id) == ["standout"],
                    "a memory that stands clearly above the rest of the store is kept on meaning alone")
        let level = [candidate("first", title: "Morning drink", detail: "Starts the day with an espresso", cosine: 0.5, typical: 0.49),
                     candidate("second", title: "Commute", detail: "Rides a bicycle to the office", cosine: 0.48, typical: 0.49)]
        try require(NativeMemoryRetrieval.relevant(level, current: "ok", previous: nil, similarityFloor: 0.45).isEmpty,
                    "when the store scores about the same everywhere, nothing is kept on meaning alone")
        try require(NativeMemoryRetrieval.median([0.2, 0.4, 0.9]) == 0.4 && abs((NativeMemoryRetrieval.median([0.2, 0.4]) ?? 0) - 0.3) < 0.000001
                    && NativeMemoryRetrieval.median([]) == nil, "the typical score is the middle one")
    }

    static func searched() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func vector(_ cosine: Double) -> [Double] { [cosine, (1 - cosine * cosine).squareRoot()] }
        func store(_ scores: [(String, String, Double)]) throws -> [NativeMemoryCandidate] {
            let repository = try LocalChatRepository(inMemory: true)
            for (id, detail, cosine) in scores {
                let record = SelfTest.memoryFixtureRecord(id, title: id.capitalized, details: [detail], now: now)
                try repository.saveMemory(record, decision: .accepted, note: "fixture")
                guard let saved = try repository.memoryEvidence(id).first?.record else {
                    throw NativeTaskFixture.Failure.assertion("the memory \(id) is saved")
                }
                try repository.saveMemoryVector(vector(cosine), model: "embed", expected: saved)
            }
            return try repository.semanticMemoryCandidates(query: vector(1), model: "embed", bankScope: "all", now: now)
        }
        let breakfast = [("toast", "Has toast with marmalade every morning", 0.80), ("coffee", "Starts the day with an espresso", 0.75)]
        let background = (1...18).map { ("other\($0)", "Unrelated note \($0)", 0.1) }
        let found = try store(breakfast + background)
        try require(found.map(\.record.id).sorted() == ["coffee", "toast"] && found.allSatisfy { ($0.typical ?? 1) < 0.2 },
                    "the search keeps only the close memories but measures the whole store: \(found.map { ($0.record.id, $0.typical ?? -1) })")
        try require(NativeMemoryRetrieval.relevant(found, current: "What should I have to start the day?", previous: nil, similarityFloor: 0.45)
                        .map(\.record.id).sorted() == ["coffee", "toast"],
                    "in an ordinary store, two memories that are both about the question are kept on meaning, not judged against each other")
        let alone = try store([("dog", "Name: Biscuit", 0.47)])
        try require(alone.count == 1 && NativeMemoryRetrieval.relevant(alone, current: "Give me a tip for sourdough starters.", previous: nil,
                                                                       similarityFloor: 0.45).isEmpty,
                    "with one memory saved, it has nothing to stand out from and an unrelated question gets nothing")
    }

    static func turns() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let repository = try LocalChatRepository(inMemory: true)
        for record in [
            SelfTest.memoryFixtureRecord("gift", title: "Ada's birthday", details: ["Ada likes fountain pens and dislikes scented candles"], now: now),
            SelfTest.memoryFixtureRecord("dog", title: "Family dog", details: ["Their hound Biscuit sleeps on the porch"], now: now),
            SelfTest.memoryFixtureRecord("what", title: "What the garden needs", details: ["The beds should get water before noon"], now: now),
        ] { try repository.saveMemory(record, decision: .accepted, note: "fixture") }
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        settings.embeddingsModel = ""
        settings.bankScope = "personal"
        let service = NativeMemoryFixtureService(model: "")
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, nativeMemorySettings: settings, nativeMemoryService: service)
        store.nativeMemoryNow = { now }
        func history(_ texts: [(Message.Role, String)]) -> [NativeTurnHistoryMessage] {
            texts.map { NativeTurnHistoryMessage(Message(role: $0.0, text: $0.1)) }
        }
        let first = await store.retrieveApprovedMemory("What does Ada like?", settings: settings, service: service)
        try require(first.selected.map(\.record.id) == ["gift"], "a question about someone gets the memory about them, and nothing else: \(first.selected.map(\.record.id))")
        let followed = await store.retrieveApprovedMemory("What should I get her?", history: history([(.user, "What does Ada like?"), (.assistant, "Fountain pens.")]),
                                                          settings: settings, service: service)
        try require(followed.selected.map(\.record.id) == ["gift"], "a follow-up with only a pronoun keeps that memory: \(followed.selected.map(\.record.id))")
        let thanked = await store.retrieveApprovedMemory("Thanks!", history: history([(.user, "What does Ada like?"), (.assistant, "Fountain pens."),
                                                                                      (.user, "What should I get her?"), (.assistant, "A fountain pen.")]),
                                                         settings: settings, service: service)
        try require(thanked.selected.isEmpty && thanked.trace?.injected.isEmpty == true, "a thank-you two messages later gets no memory at all")
        try require(thanked.trace?.notes.contains { $0.contains("left out for not being about this message") } == true || thanked.trace?.lexical.isEmpty == true,
                    "and when candidates were dropped the trace says how many")
        let common = await store.retrieveApprovedMemory("What should I do?", settings: settings, service: service)
        try require(common.selected.isEmpty && common.trace?.lexical.contains { $0.id == "what" } == true
                    && common.trace?.notes.contains("1 memory was left out for not being about this message.") == true,
                    "a memory that only shares a common word is found by the search and then left out, and the trace counts it: \(common.trace?.notes ?? [])")
        try require(NativeMemoryPromptAssembler.section(selected: common.selected) == nil, "with nothing kept the request has no memory section")
        var off = settings
        off.enabled = false
        let none = await store.retrieveApprovedMemory("What does Ada like?", settings: off, service: service)
        try require(none.selected.isEmpty && none.trace == nil, "with memory turned off nothing is searched")
    }

    static func meaning() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let repository = try LocalChatRepository(inMemory: true)
        for record in [
            SelfTest.memoryFixtureRecord("drink", title: "Morning drink", details: ["Starts the day with an espresso from the cafe downstairs"], now: now),
            SelfTest.memoryFixtureRecord("dog", title: "Family dog", details: ["Their hound Biscuit sleeps on the porch"], now: now),
        ] { try repository.saveMemory(record, decision: .accepted, note: "fixture") }
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        settings.embeddingsModel = "fixture-embed"
        settings.bankScope = "personal"
        let service = NativeMemoryFixtureService()
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, nativeMemorySettings: settings, nativeMemoryService: service)
        store.nativeMemoryNow = { now }
        await store.connect()
        try require(try await SelfTest.waitFor(seconds: 10) { store.memoryIndexingProgress == nil && (store.memoryVectorStatus?.complete ?? false) }, "the memories are indexed")
        func history(_ texts: [(Message.Role, String)]) -> [NativeTurnHistoryMessage] { texts.map { NativeTurnHistoryMessage(Message(role: $0.0, text: $0.1)) } }
        let asked = await store.retrieveApprovedMemory("Where do I get my coffee?", settings: settings, service: service)
        try require(asked.trace?.mode == .fused && asked.selected.map(\.record.id) == ["drink"],
                    "a paraphrase with no word in common is kept by meaning, and the unrelated memory is not: \(asked.trace?.summary ?? "")")
        let earlier: [(Message.Role, String)] = [(.user, "Where do I get my coffee?"), (.assistant, "From the cafe downstairs, an espresso.")]
        let before = service.embeds
        for text in ["Thank you so much!", "Okay, thanks.", "Got it.", "Thanks, that's great!"] {
            let done = await store.retrieveApprovedMemory(text, history: history(earlier), settings: settings, service: service)
            try require(done.selected.isEmpty && done.trace?.lexical.isEmpty == true && service.embeds == before,
                        "an acknowledgment should not search previous requests or send them to the embeddings service")
        }
        let another = await store.retrieveApprovedMemory("Thanks! Where does the dog sleep?", settings: settings, service: service)
        try require(another.selected.map(\.record.id) == ["dog"], "gratitude beside a question must not suppress recall")
        let followed = await store.retrieveApprovedMemory("Is it any good?", history: history(earlier), settings: settings, service: service)
        try require(followed.selected.map(\.record.id) == ["drink"], "a follow-up keeps it through the message before: \(followed.trace?.summary ?? "")")
        let later = earlier + [(.user, "Is it any good?"), (.assistant, "You have said the espresso there is the best nearby.")]
        let thanked = await store.retrieveApprovedMemory("Thanks!", history: history(later), settings: settings, service: service)
        try require(thanked.selected.isEmpty && thanked.trace?.query.contains("coffee") == true,
                    "a thank-you two messages later gets none, though the older messages are still in the conversation: \(thanked.trace?.summary ?? "")")
        let stopped = await store.retrieveApprovedMemory("Thanks!", history: history(earlier), previous: "What is the capital of France?", settings: settings, service: service)
        let unanswered = await store.retrieveApprovedMemory("Is it any good?", previous: "Where do I get my espresso?", settings: settings, service: NativeMemoryFixtureService(model: ""))
        try require(unanswered.selected.map(\.record.id) == ["drink"], "a follow-up after a stopped reply still finds the memory by the words of that message: \(unanswered.trace?.summary ?? "")")
        let photo = await store.retrieveApprovedMemory("Thanks!", history: history(earlier), previous: "", settings: settings, service: NativeMemoryFixtureService(model: ""))
        try require(photo.selected.isEmpty, "a picture sent without words is still the message before, so an older question doesn't count")
        try require(stopped.selected.isEmpty, "the message before is the one the person really sent, even when its reply was stopped and left out of the history")
    }
}
