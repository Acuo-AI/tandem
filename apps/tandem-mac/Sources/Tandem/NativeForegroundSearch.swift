import Foundation

struct NativeForegroundSearch {
    let limit: Int
    private let publishers: [String]
    private let excluded: Set<String>
    private let adaptive: Bool
    private enum Match { case direct, possible }
    private var pages = [String: [String]]()

    init(request: NativeTrustedRequest?, maximum: Int?) {
        guard let text = request?.text else {
            limit = maximum ?? 2
            publishers = []
            excluded = []
            adaptive = false
            return
        }
        let positive = Self.requestedSources(text)
        let requested = Self.searchLimit(text)
        limit = min(maximum ?? 2, requested ?? .max)
        let restrictions = #"(?i)\b(?:no|never|avoid|without|don't|don’t|do not|only|just|limit|single|once)\b[^\n.!?]{0,50}\b(?:search(?:es)?|quer(?:y|ies)|lookups?|pass(?:es)?|follow[- ]?ups?|retr(?:y|ies)|try again|requests?)\b|\b(?:search|look up)\s+(?:only|once|twice|just)\b"#
        adaptive = maximum == nil && requested == nil && text.range(of: restrictions, options: .regularExpression) == nil

        func hosts(_ value: String) -> Set<String> {
            Set(value.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "." && $0 != "-" }
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter(NativeResearchEvidence.validHost))
        }
        let sites = hosts(positive)
        excluded = hosts(text).subtracting(sites)
        let namedSites = positive.matches(of: /(?i)(?:\bsite:\s*|\(\s*|\b(?:from|cite|use|only|on|at|link to|search|(?:sources?|sites?|domains?|search(?:es)?|results?|restricted|limited) to)\s+(?:only\s+)?)(?:https?:\/\/)?((?:[a-z0-9-]+\.)+[a-z]+)\b/)
        let domains = sites.intersection(namedSites.map { $0.1.lowercased() })
        if !domains.isEmpty {
            publishers = domains.sorted()
            return
        }
        let names = #"([A-Z][A-Z0-9-]+(?:\s*(?:,|and|&)\s*[A-Z][A-Z0-9-]+)*)\b"#
        let patterns = [
            #"(?i:\b(?:directly from|sources? from|cite|according to|link to)\s+(?:the\s+)?(?:original |official )?)"# + names,
            #"\b"# + names + #"(?i:\s+(?:sources?|websites?|pages?|publications?|reports?)\b)"#
        ]
        var targets = [String]()
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: positive, range: NSRange(positive.startIndex..., in: positive)) {
                let list = (positive as NSString).substring(with: match.range(at: 1))
                for word in list.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }) where word != "and" {
                    let name = String(word)
                    if !targets.contains(name) { targets.append(name) }
                }
            }
        }
        publishers = targets
    }

    private static func searchLimit(_ text: String) -> Int? {
        let normalized = text.lowercased()
            .replacingOccurrences(of: #"[;!?]|\.(?=\s|$)"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\bquery\b"#, with: "search", options: .regularExpression)
            .replacingOccurrences(of: #"\b(?:web|online) (?=search(?:es)?|queries|lookups?)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\b(?:limit|budget|maximum|cap|capped at|limited to)\s*(?::|=|is\b|of\b)\s*"#, with: "limit ", options: .regularExpression)
        let stated = NativeResearchEvidence.searchLimit(normalized)
        guard stated == 1 else { return stated }
        let allocation = #"\b(?:(?:\d+|one|single|two|three|four|five) (?:search(?:es)?|queries|lookups?)|(?:search|look up) (?:only )?(?:once|twice))\b"#
        let perTopic = allocation + #" (?:per|each|apiece|for (?:each|every))\b"#
        let subject = #"(?:(?!(?:one|once|1|for|and|then|with|both|all)\b)[\p{L}\p{N}'’-]+ )+"#
        let paired = allocation + #" (?:for|on|about) "# + subject + #"(?:and|then) (?:"# + allocation + #"|one|1|once) (?:for|on|about)\b"#
        let separate = #"^(?:(?:please|run|use|make|perform|do|then|and) )*"# + allocation + #" (?:for|on|about) "#
        var topics = Set<String>()
        for sentence in normalized.split(separator: "\n") {
            let instruction = sentence.trimmingCharacters(in: .whitespaces)
            guard NativeResearchEvidence.searchLimit(instruction) == 1 else { continue }
            let positive = NativeResearchEvidence.affirmative(instruction)
            guard !positive.isEmpty else { return 1 }
            let shared = positive.replacingOccurrences(of: perTopic, with: " ", options: .regularExpression)
                .replacingOccurrences(of: paired, with: " ", options: .regularExpression)
            let totals = instruction.replacingOccurrences(of: positive, with: shared)
            guard NativeResearchEvidence.searchLimit(totals) == 1 else { continue }
            guard shared == positive, let range = totals.range(of: separate, options: .regularExpression) else { return 1 }
            let topic = String(totals[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !topic.isEmpty, topic.range(of: #"\b(?:all|both|overall|total|only|limit)\b"#, options: .regularExpression) == nil,
                  NativeResearchEvidence.searchLimit(topic) == nil else { return 1 }
            topics.insert(topic)
        }
        return topics.count == 1 ? 1 : 2
    }

    private static func requestedSources(_ text: String) -> String {
        let clauses = text.replacingOccurrences(of: #"(?i)\bno\s+(?!more than\b)"#, with: "avoid ", options: .regularExpression)
            .replacingOccurrences(of: #"[;!?]|\.(?=\s|$)"#, with: "\n", options: .regularExpression)
        return clauses.split(separator: "\n").map { sentence in
            var excluding = false
            return sentence.split(separator: ",").compactMap { clause -> String? in
                let part = clause.trimmingCharacters(in: .whitespaces)
                if excluding && part.firstMatch(of: /(?i)^(?:but |then )?(?:use|cite|include|link|search|check|prefer|find)\b/) == nil { return nil }
                let kept = NativeResearchEvidence.affirmative(part)
                excluding = kept != part
                return kept
            }.joined(separator: ", ")
        }.joined(separator: "\n")
    }

    private func match(_ host: String, _ target: String) -> Match? {
        guard !excluded.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        if target.contains(".") { return host == target || host.hasSuffix("." + target) ? .direct : nil }
        let parts = host.split(separator: ".")
        guard parts.count >= 2 && parts[parts.count - 2] == target.lowercased() else { return nil }
        return ["gov", "int", "edu", "mil"].contains(parts.last ?? "") ? .direct : .possible
    }

    func numbered(_ value: NativeJSONValue, sources: inout [String: Int], used: Int) -> NativeJSONValue {
        guard !publishers.isEmpty else { return NativeWebTools.numbered(value, sources: &sources) }
        let pending = publishers.contains { pages[$0] == nil }
        let another = used < limit || (used == limit && adaptive)
        return NativeWebTools.numbered(value, sources: &sources) { address in
            guard another, pending, let host = URL(string: address)?.host?.lowercased(),
                  !publishers.contains(where: { match(host, $0) != nil }) else { return 0 }
            return NativeWebSearch.maximumResults
        }
    }

    mutating func observe(_ displayed: String) {
        guard !publishers.isEmpty, let result = try? NativeJSONValue.readJSON(Data(displayed.utf8), maximumBytes: displayed.utf8.count) else { return }
        for page in result.field("results").arrayValue ?? [result] {
            guard let address = page.field("url").stringValue, let host = URL(string: address)?.host?.lowercased() else { continue }
            for publisher in publishers {
                guard let kind = match(host, publisher) else { continue }
                var link = page.objectValue?.webInt("n").map { "[\($0)]" } ?? "(use the returned page URL)"
                if kind == .possible { link += " (check publisher attribution before using)" }
                if pages[publisher]?.contains(link) != true { pages[publisher, default: []].append(link) }
            }
        }
    }

    var canRecover: Bool {
        adaptive && publishers.contains { pages[$0] == nil }
    }

    func targetsMissing(_ arguments: [String: NativeJSONValue]) -> Bool {
        guard let query = arguments.webString("query", limit: 500)?.lowercased() else { return false }
        let words = query.split(whereSeparator: \.isWhitespace)
        guard words.count > 1, !words.contains("or"), query.components(separatedBy: "site:").count == 2,
              let site = words.first(where: { $0.hasPrefix("site:") }) else { return false }
        let host = String(site.dropFirst(5))
        return NativeResearchEvidence.validHost(host) && publishers.contains { pages[$0] == nil && match(host, $0) == .direct }
    }

    func guidance(used: Int, closing: Bool = false) -> String? {
        guard !publishers.isEmpty else { return nil }
        let locations = publishers.map { publisher in
            publisher + " " + (pages[publisher]?.joined(separator: " ") ?? "(no direct result)")
        }
        var note = "Requested sources: " + locations.joined(separator: ", ") + ". Cite the numbered pages that support each fact. A mention elsewhere is secondary evidence. Say which details you could not verify directly."
        if !closing && limit > 0 {
            note += used == limit ? " One extra search is available only for a missing requested publisher." : " Prioritize the requested publisher from the first search."
            note += " Put site: followed by the official hostname once in each query. Keep queries short, omit guessed answers and search separate subjects separately when the budget allows. Follow the person's limits."
        }
        return note
    }
}
