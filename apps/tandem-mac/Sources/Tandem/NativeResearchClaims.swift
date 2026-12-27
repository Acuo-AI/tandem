import Foundation

struct NativeResearchClaims {
    let report: String
    let needsCorrection: Bool
    let unresolved: Int

    static func subjects(_ request: String, publishers: [NativeResearchEvidence.Publisher]) -> [String] {
        guard request.range(of: #"(?i)\b(?:measurements?|nominal|dimensions?|sizes?|diameters?|lengths?|widths?|heights?|distances?|weights?|meters?|metres?|kilograms?|miles?)\b"#, options: .regularExpression) != nil else { return [] }
        let pairs = request.matches(of: /\b([A-Z][\p{L}\d-]*)\s+(?:and|vs\.?|versus|with)\s+([A-Z][\p{L}\d-]*)\b/)
        var result: [String] = []
        for pair in pairs {
            for subject in [String(pair.1), String(pair.2)] where !result.contains(subject) {
                if !publishers.contains(where: { $0.name.localizedCaseInsensitiveContains(subject) }) { result.append(subject) }
            }
        }
        return result
    }

    static func measurements(_ text: String) -> Set<String> {
        let pattern = /(?i)\b(\d+(?:\.\d+)?)\s*(km|mm|cm|m|kg|mg|g|ft|inches|inch|feet|foot|mi|miles?|(?:kilo|centi|milli)?met(?:er|re)s?|kilograms?|grams?|%)\b/
        let plain = text.filter { !"*_~`".contains($0) }
        return Set(plain.matches(of: pattern).map { match in
            let unit = String(match.2).lowercased().replacingOccurrences(of: "metres", with: "meters")
            let aliases = ["meters": "m", "meter": "m", "metre": "m", "kilometers": "km", "millimeters": "mm", "centimeters": "cm",
                           "kilograms": "kg", "grams": "g", "feet": "ft", "foot": "ft", "inches": "inch", "miles": "mi"]
            return String(match.1) + (aliases[unit] ?? unit)
        })
    }

    static func spans(_ text: String, subjects: [String]) -> [(name: String, values: Set<String>, refs: Set<Int>)] {
        let ranges = subjects.compactMap { name in
            text.range(of: name, options: .caseInsensitive).map { (name, $0.lowerBound) }
        }.sorted { $0.1 < $1.1 }
        return ranges.enumerated().map { index, pair in
            let start = index == 0 ? text.startIndex : pair.1
            let end = index + 1 < ranges.count ? ranges[index + 1].1 : text.endIndex
            let part = String(text[start..<end])
            return (pair.0, measurements(part), NativeResearchWorker.citations(in: part).numbers)
        }
    }

    static func supports(_ text: String, subjects: [String], pages: [NativeResearchSource]) -> Bool {
        let claims = spans(text, subjects: subjects)
        let separate = claims.dropLast().contains { !$0.refs.isEmpty }
        return claims.allSatisfy { name, values, refs in
            guard !values.isEmpty else { return false }
            return pages.contains { page in
                guard !separate || refs.contains(page.n) else { return false }
                let passages = spans(page.content, subjects: subjects)
                if passages.isEmpty {
                    return page.title.localizedCaseInsensitiveContains(name) && values.isSubset(of: measurements(page.content))
                }
                return passages.contains { $0.name == name && values.isSubset(of: $0.values) }
            }
        }
    }

    init(_ draft: String, request: String, evidence: NativeResearchEvidence, sources: [NativeResearchSource]) {
        let subjects = Self.subjects(request, publishers: evidence.publishers)
        let provided = sources.map { PulseSource(n: $0.n, title: $0.title, url: $0.url) }
        let body = CitationResolver.withoutWrittenList(draft, sources: provided)
        var verified = Set<String>()
        var rejected = false
        let lines = body.components(separatedBy: "\n").map { line -> String in
            let pieces = line.replacingOccurrences(of: #"([.!?])\s+(?=[\p{Lu}])"#, with: "$1\n", options: .regularExpression)
            return pieces.components(separatedBy: "\n").compactMap { part -> String? in
                let refs = NativeResearchWorker.citations(in: part).numbers
                let cited = sources.filter { refs.contains($0.n) }
                let measures = Self.measurements(part)
                let attribution = evidence.publishers.filter { part.localizedCaseInsensitiveContains($0.name) }
                let misplaced = attribution.contains { publisher in
                    !cited.contains(where: publisher.owns) && (!refs.isEmpty || !measures.isEmpty ||
                        part.range(of: #"(?i)\b(?:according to|confirms?|reports?|states?|gives?|lists?|shows?|says?|published|verified|using)\b"#, options: .regularExpression) != nil)
                }
                guard !misplaced else {
                    rejected = true
                    return nil
                }
                guard !measures.isEmpty else { return part }
                let eligible = cited.filter { page in attribution.isEmpty || attribution.contains { $0.owns(page) } }
                let originals = eligible.filter { page in evidence.publishers.contains { $0.owns(page) } }
                let mentioned = subjects.filter { part.localizedCaseInsensitiveContains($0) }
                func supports(_ pages: [NativeResearchSource]) -> Bool {
                    if mentioned.isEmpty {
                        return measures.isSubset(of: pages.reduce(into: Set<String>()) { $0.formUnion(Self.measurements($1.content)) })
                    }
                    return Self.supports(part, subjects: subjects, pages: pages)
                }
                if supports(originals) {
                    verified.formUnion(mentioned)
                    return part
                }
                if attribution.isEmpty && supports(eligible) { return "Secondary evidence: " + part }
                rejected = true
                return nil
            }.joined(separator: " ")
        }
        let retained = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let missing = subjects.filter { !verified.contains($0) }
        var gaps = [String]()
        if let gap = evidence.gap(retained, sources: sources) { gaps.append(gap) }
        if !missing.isEmpty { gaps.append("I couldn’t verify the requested measurements for " + missing.joined(separator: " and ") + ".") }
        if rejected && gaps.isEmpty { gaps.append("I left out details I couldn’t verify in the cited pages.") }
        unresolved = missing.count + gaps.count + (rejected ? 1 : 0)
        needsCorrection = unresolved > 0
        let references = rejected && NativeResearchWorker.citations(in: retained).numbers.isEmpty
            ? "Pages checked: " + sources.map { "[\($0.n)]" }.joined(separator: " ") : ""
        report = (gaps + [retained, references]).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
