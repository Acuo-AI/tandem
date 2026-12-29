import Foundation

struct NativeResearchPages: Codable, Equatable, Sendable {
    var results: [NativeResearchSource]
    var indices: [Int]
    var completed = 0

    init(_ results: [NativeResearchSource], count: Int, request: String, checkpoint: NativeResearchCheckpoint) {
        let results = results.filter { checkpoint.evidence?.excludes($0.url) != true }
        self.results = results
        let publishers = checkpoint.evidence?.publishers ?? []
        let terms = Self.terms(request).subtracting(publishers.map { $0.name.lowercased() })
        let subjects = NativeResearchClaims.subjects(request, publishers: publishers)
        let named = Set(subjects.map { $0.lowercased() })
        var ranked = [(index: Int, priority: (Int, Int, Int))]()
        for (index, result) in results.enumerated() {
            if let previous = checkpoint.sources.first(where: { $0.url == result.url }) {
                if previous.snippetOnly == false { continue }
                self.results[index].content = Self.passage(result.content, snippet: previous.content, request: request,
                                                           subjects: subjects, limit: NativeResearchSearch.charactersPerPage)
            }
            let words = Self.terms(result.title + " " + result.content)
            let overlap = terms.intersection(words).count
            let mentions = named.intersection(words).count
            let requested = checkpoint.evidence?.owner(of: result) != nil
            let priority = (requested && overlap > 0 ? 3 : mentions > 0 ? 2 : requested ? 1 : 0, mentions, overlap)
            ranked.append((index, priority))
        }
        indices = ranked.sorted { $0.priority > $1.priority }.prefix(max(0, count)).map(\.index)
    }

    mutating func removeExcluded(_ evidence: NativeResearchEvidence?) {
        let kept = results.indices.filter { evidence?.excludes(results[$0].url) != true }
        let positions = Dictionary(uniqueKeysWithValues: kept.enumerated().map { ($0.element, $0.offset) })
        indices = indices.compactMap { positions[$0] }
        results = kept.map { results[$0] }
    }

    mutating func read(client: NativePageFetchClient, request: String, evidence: NativeResearchEvidence?,
                       policy: NativeResourcePolicy) async throws -> String? {
        guard let index = indices.first, results.indices.contains(index) else {
            indices = []
            return nil
        }
        indices.removeFirst()
        completed += 1
        let original = results[index]
        let page: NativePage
        do {
            if evidence?.excludes(original.url) == true { throw NativePageTransport.ExcludedDestination() }
            page = try await NativePageTransport.$permitsDestination.withValue({ evidence?.excludes($0.absoluteString) != true }) {
                try await NativePageFetch.fetch(original.url, characters: NativePageFetch.maximumCharacters, client: client)
            }
            if evidence?.excludes(page.url) == true { throw NativePageTransport.ExcludedDestination() }
        } catch {
            try Task.checkCancellation()
            return error is NativePageTransport.ExcludedDestination ? original.url : nil
        }
        try Task.checkCancellation()
        let redirected = URL(string: page.url)?.host?.lowercased() != URL(string: original.url)?.host?.lowercased()
        let excerpt = Self.passage(page.text, snippet: redirected ? "" : original.content, request: request,
                                   subjects: NativeResearchClaims.subjects(request, publishers: evidence?.publishers ?? []),
                                   limit: policy.sourceCharacters ?? NativeResearchSearch.charactersPerPage)
        if redirected {
            results.append(NativeResearchSource(n: 0, title: page.title, url: page.url, content: excerpt, snippetOnly: false))
        } else {
            results[index].content = excerpt
            results[index].snippetOnly = false
        }
        return nil
    }

    private static func terms(_ text: String) -> Set<String> {
        Set(NativeChatLookBack.words(text)).subtracting(NativeMemoryRetrievalLimits.commonWords)
    }

    static func passage(_ text: String, snippet: String, request: String, subjects: [String], limit: Int) -> String {
        let source = snippet.isEmpty || text.contains(snippet) ? text : text + "\n" + snippet
        if source.count <= limit { return source }
        let words = terms(request)
        let named = Set(subjects.map { $0.lowercased() })
        let component = NativeResearchClaims.component(request)
        let excerpts = source.replacingOccurrences(of: #"(?<=[.!?])\s+(?=\p{Lu})"#, with: "\n", options: .regularExpression)
        var seen = Set<String>()
        var pieces = [(line: String, priority: (Int, Int, Int, Int))]()
        for raw in excerpts.split(whereSeparator: \.isNewline) {
            let sentence = raw.trimmingCharacters(in: .whitespaces)
            guard !sentence.isEmpty, seen.insert(sentence).inserted else { continue }
            let lines = sentence.count <= limit ? [sentence] : NativeResourcePolicy.parts([sentence], budget: NativeResourcePolicy.reviewCharacters)
            for line in lines {
                let terms = terms(line)
                let mentioned = named.intersection(terms).count
                let relevant = words.intersection(terms).count
                let measured = !named.isEmpty && NativeResearchClaims.hasMeasurement(line)
                let specific = component.map { line.localizedCaseInsensitiveContains($0) } ?? false
                pieces.append((line, (measured && mentioned > 0 ? 1 : 0, specific ? 1 : 0, relevant, mentioned)))
            }
        }
        var chosen = [Int]()
        var room = limit
        for index in pieces.indices.sorted(by: { pieces[$0].priority > pieces[$1].priority }) {
            if room <= 0 { break }
            let size = pieces[index].line.count
            guard size <= room else { continue }
            chosen.append(index)
            room -= size + 1
        }
        return chosen.sorted().map { pieces[$0].line }.joined(separator: "\n")
    }

    static func limits(_ instructions: String) -> (total: Int?, perQuery: Int?) {
        let reading = #"(?:open|read|visit|fetch|follow|access|retrieve|click)"#
        let pages = #"(?:(?:web|result|source|full|linked|original|search)\s*)?(?:pages?|articles?|links?|websites?|urls?|results?)"#
        let negative = #"(?:no|never|avoid|without|do not|don't)"#
        let text = instructions.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"\b\#(negative)\s+(\#(reading))(?:ing)?\s+(?:any\s+)?more than\b"#,
                                  with: "$1 no more than", options: .regularExpression)
        let forbidden = #"\b\#(negative)\s+(?:\#(reading)(?:ing)?\s+(?:on\s+)?(?:any\s+(?:of\s+)?)?(?:(?:the|these|those|their)\s+)?\#(pages)|page (?:reads?|requests?|fetches))\b|\b(?:only|just)\s+(?:use\s+)?(?:the\s+)?(?:search\s+)?(?:snippets|excerpts|search results)\b|\b(?:snippets|excerpts|search results)\s+only\b"#
        if text.range(of: forbidden, options: .regularExpression) != nil { return (0, nil) }
        let numbers = NativeDocumentLength.units.merging(["zero": 0, "a single": 1, "single": 1]) { original, _ in original }
        let prefix = #"(?:\#(reading)\s+(?:(?:only|just|up to|at most|no more than|a maximum of)\s+)*|(?:limit|at most|only|up to|no more than)\s+(?=\S+\s+(?:web\s*pages?|page (?:reads?|requests?|fetches))))"#
        let pattern = #"\b\#(prefix)(\d+|\#(numbers.keys.sorted().joined(separator: "|")))\s+(?:page (?:reads?|requests?|fetches)|\#(pages))\b(\s+(?:per|for each)\s+(?:search|query|question))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return (nil, nil) }
        var total: Int?
        var perQuery: Int?
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let token = (text as NSString).substring(with: match.range(at: 1))
            guard let count = Int(token) ?? numbers[token] else { continue }
            if match.range(at: 2).location == NSNotFound { total = min(total ?? count, count) }
            else { perQuery = min(perQuery ?? count, count) }
        }
        return (total, perQuery)
    }
}
