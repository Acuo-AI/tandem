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

    struct Reading: Hashable {
        let value: String
        let subject: String?
    }

    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"https?://[^\s)]+"#, with: "", options: .regularExpression)
            .filter { !"*_~`".contains($0) }
    }

    private static func names(_ text: String, among names: [String]) -> [String] {
        names.compactMap { name -> (String, Int)? in
            let pattern = #"(?i)(?<![\p{L}\d])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\p{L}\d])"#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let last = regex.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).last else { return nil }
            return (name, last.range.location)
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    private static var measurement: Regex<(Substring, Substring, Substring?, Substring, Substring?)> {
        /(?i)\b(\d+(?:\.\d+)?)\s*[-‐‑]?\s*(square\s+)?(km|mm|cm|m|kg|mg|g|ft|inches|inch|feet|foot|mi|miles?|(?:kilo|centi|milli)?met(?:er|re)s?|kilograms?|grams?)(²|\^2)?(?![\p{L}\d])/
    }

    static func hasMeasurement(_ text: String) -> Bool { text.firstMatch(of: measurement) != nil }

    static func component(_ request: String) -> String? {
        guard let name = request.firstMatch(of: /(?i)\b([\p{L}\d-]+)\s+(?:diameters?|lengths?|widths?|heights?|weights?|sizes?)\b/)?.1 else { return nil }
        let word = name.lowercased()
        return NativeMemoryRetrievalLimits.commonWords.contains(word) ? nil : word
    }

    private static func readings(_ text: String, subjects: [String], fallback: String? = nil,
                                 publishers: [String] = []) -> [(reading: Reading, owners: [String], refs: Set<Int>)] {
        let matches = text.matches(of: measurement)
        var subject = fallback
        var owners = [String]()
        return matches.enumerated().map { index, match in
            let start = index == 0 ? text.startIndex : matches[index - 1].range.upperBound
            let end = index + 1 == matches.count ? text.endIndex : matches[index + 1].range.lowerBound
            let before = String(text[start..<match.range.lowerBound])
            let after = String(text[match.range.upperBound..<end])
            let next = names(after, among: subjects).first
            let preceding = names(before, among: subjects).last
            if let next {
                let name = NSRegularExpression.escapedPattern(for: next)
                let explicit = #"(?i)^(?:[-‐‑]\w+|\s+[\w-]+){0,2}[”"']?\s+for\s+"# + name + #"\b"#
                let adjective = #"(?i)^\s+"# + name + #"\b"#
                if after.range(of: explicit, options: .regularExpression) != nil ||
                    (preceding == nil && after.range(of: adjective, options: .regularExpression) != nil) {
                    subject = next
                } else if let preceding { subject = preceding }
            } else if let preceding { subject = preceding }
            let attributed = names(before, among: publishers)
            if let last = attributed.last {
                let pair = attributed.suffix(2).map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: #"\s+(?:and|&)\s+"#)
                let joint = attributed.count > 1 && before.range(of: "(?i)" + pair + #"[^:;]*$"#, options: .regularExpression) != nil
                owners = joint ? attributed : [last]
            }
            let unit = String(match.3).lowercased().replacingOccurrences(of: "metre", with: "meter")
            let aliases = ["meters": "m", "meter": "m", "kilometers": "km", "kilometer": "km", "millimeters": "mm",
                           "millimeter": "mm", "centimeters": "cm", "centimeter": "cm", "kilograms": "kg", "kilogram": "kg",
                           "grams": "g", "gram": "g", "feet": "ft", "foot": "ft", "inches": "inch", "miles": "mi"]
            let square = match.2 != nil || match.4 != nil
            let value = String(match.1) + (aliases[unit] ?? unit) + (square ? "²" : "")
            let firstGroup = publishers.isEmpty ? nil : text[match.range.upperBound...].firstMatch(of: /(?:\[\d+\][ \t]*)+/)
            return (Reading(value: value, subject: subject), owners, firstGroup.map { NativeResearchWorker.citations(in: String($0.0)).numbers } ?? [])
        }
    }

    private struct Facts {
        var all = Set<Reading>()
        var specific = Set<Reading>()
        var context = [Reading: Set<String>]()

        static func terms(_ text: String, subjects: [String]) -> Set<String> {
            let wording = text.replacing(measurement, with: "").replacing(/\[\d+\]/, with: "")
            return Set(NativeChatLookBack.words(wording)).subtracting(NativeMemoryRetrievalLimits.commonWords)
                .subtracting(subjects.map { $0.lowercased() })
                .subtracting(["measure", "measures", "measuring", "measured", "spans", "span", "across", "wide", "long", "diameter", "diameters"])
        }

        func requested(_ reading: Reading) -> Bool {
            specific.contains(reading) || (context[reading]?.isEmpty != false && !specific.contains { $0.subject == reading.subject })
        }

        func supports(_ reading: Reading, claim: String, component: String?, subjects: [String]) -> Bool {
            let matches = all.filter { $0.value == reading.value && (reading.subject == nil || $0.subject == reading.subject) }
            guard !matches.isEmpty else { return false }
            guard let component, !matches.contains(where: requested) else { return true }
            guard !claim.localizedCaseInsensitiveContains(component) else { return false }
            let terms = Self.terms(claim, subjects: subjects)
            return matches.contains { context[$0]?.isDisjoint(with: terms) == false }
        }
    }

    private static func facts(_ page: NativeResearchSource, subjects: [String], component: String?) -> Facts {
        let content = plain(page.content).replacingOccurrences(of: #"([.!?])\s+(?=[\p{Lu}])"#, with: "$1\n", options: .regularExpression)
        let title = names(page.title, among: subjects)
        let fallback = title.count == 1 ? title.first : nil
        let lines = content.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var facts = Facts()
        var headers = [String?]()
        var columns = [String?]()
        var row = [Reading]()
        func finishRow() {
            if row.count >= 2, columns.count.isMultiple(of: row.count),
               columns.prefix(row.count).compactMap({ $0 }).count >= 2, columns.dropFirst(row.count).allSatisfy({ $0 == nil }) {
                for (name, item) in zip(columns, row) {
                    if let name { facts.all.insert(Reading(value: item.value, subject: name)) }
                }
            }
            row.removeAll()
        }
        for line in lines {
            let named = names(line, among: subjects)
            if line.wholeMatch(of: /(?:[\p{Lu}][\p{L}\d-]*)(?:\s+[\p{Lu}][\p{L}\d-]*)*/) != nil, named.count <= 1 {
                if !named.isEmpty || !headers.isEmpty { headers.append(named.first) }
            } else {
                if headers.compactMap({ $0 }).count >= 2 { columns = headers }
                headers.removeAll()
            }
            let items = readings(line, subjects: subjects, fallback: fallback).map(\.reading)
            if let component, !items.isEmpty {
                if line.localizedCaseInsensitiveContains(component) { facts.specific.formUnion(items) }
                else {
                    let terms = Facts.terms(line, subjects: subjects)
                    for item in items { facts.context[item, default: []].formUnion(terms) }
                }
            }
            if !columns.isEmpty && named.isEmpty && items.count == 1 {
                row.append(items[0])
            } else {
                finishRow()
            }
            if columns.isEmpty || !named.isEmpty || items.count != 1 { facts.all.formUnion(items) }
        }
        finishRow()
        return facts
    }

    private static func claimsAbsence(_ text: String, publisher: Bool) -> Bool {
        let source = #"\b(?:pages?|articles?|sites?|sources?|reports?|publications?)\b"#
        let excerpt = #"\b(?:excerpts?|snippets?|passages?|available text)\b"#
        let words = text.lowercased()
        guard publisher || words.range(of: source, options: .regularExpression) != nil,
              words.range(of: excerpt, options: .regularExpression) == nil else { return false }
        let verb = #"(?:contain|mention|state|give|specif|list|include|provid|report|show|appear|publish|disclose|offer|found|present|availabl)"#
        let absence = #"\b(?:(?:does|do|did|is|are|was|were|has|have)(?: not|n['’]t)\s+(?:explicitly\s+)?\#(verb)|lacks?\b|omits?\b|missing (?:from|on|in)\b|(?:\#(verb)\w*|has|have|had)\s+(?:no|neither)\b|(?:no|neither|none|nothing)\b[^.!?]*\b\#(verb))"#
        return words.range(of: absence, options: .regularExpression) != nil
    }

    private static func withoutEmptySections(_ lines: [String]) -> [String] {
        var kept = [String]()
        var depth: Int?
        for line in lines.reversed() {
            let text = line.trimmingCharacters(in: .whitespaces)
            let level = text.prefix(while: { $0 == "#" }).count
            let label = (level > 0 && text.dropFirst(level).first == " ") || text.wholeMatch(of: /\*\*[^*]+\*\*/) != nil
            if label && NativeResearchWorker.citations(in: text).numbers.isEmpty {
                let heading = level == 0 ? 1 : level
                guard let next = depth, next > heading else { continue }
                depth = heading
            } else if !text.isEmpty {
                depth = Int.max
            }
            if !text.isEmpty || kept.last?.isEmpty == false { kept.append(line) }
        }
        return kept.reversed()
    }

    init(_ draft: String, request: String, evidence: NativeResearchEvidence, sources: [NativeResearchSource]) {
        let subjects = Self.subjects(request, publishers: evidence.publishers)
        let component = Self.component(request)
        let provided = sources.map { PulseSource(n: $0.n, title: $0.title, url: $0.url) }
        let publisherNames = evidence.publishers.map(\.name)
        let pages = sources.map { page in
            (page: page, facts: Self.facts(page, subjects: subjects, component: component), owner: evidence.publishers.first(where: { $0.owns(page) })?.name)
        }
        let body = CitationResolver.withoutWrittenList(draft, sources: provided)
            .replacingOccurrences(of: #"\[(\d+)\]\(https?://[^\s)]+\)"#, with: "[$1]", options: .regularExpression)
        var verified = Set<String>()
        var rejected = false
        var headers = [String]()
        let lines = body.components(separatedBy: "\n").compactMap { line -> String? in
            let table = line.trimmingCharacters(in: .whitespaces).hasPrefix("|")
            let cells = table ? line.components(separatedBy: "|") : []
            if !table { headers = [] }
            if table && headers.isEmpty { headers = cells }
            let pieces = table ? line : line.replacingOccurrences(of: #"([.!?])\s+(?=[\p{Lu}])"#, with: "$1\n", options: .regularExpression)
            let kept = pieces.components(separatedBy: "\n").compactMap { part -> String? in
                let plain = Self.plain(part)
                let refs = NativeResearchWorker.citations(in: plain).numbers
                let cited = pages.filter { refs.contains($0.page.n) }
                let attribution = Self.names(plain, among: publisherNames)
                if Self.claimsAbsence(plain, publisher: !attribution.isEmpty) {
                    rejected = true
                    return nil
                }
                var items = Self.readings(plain, subjects: subjects, publishers: publisherNames)
                if table && !items.isEmpty && headers != cells && headers.count == cells.count {
                    let subject = Self.names(Self.plain(cells.dropFirst().first ?? ""), among: subjects)
                    let local = cells.enumerated().flatMap { index, cell in
                        let column = Self.names(Self.plain(headers[index]), among: publisherNames)
                        return Self.readings(Self.plain(cell), subjects: subjects, fallback: subject.count == 1 ? subject.first : nil,
                                             publishers: publisherNames).map { item in
                            (reading: item.reading, owners: item.owners + column, refs: item.refs)
                        }
                    }
                    if local.count == items.count {
                        items = zip(local, items).map { cell, row in
                            (cell.reading.subject == nil ? row.reading : cell.reading, cell.owners.isEmpty ? row.owners : cell.owners,
                             cell.refs.isEmpty ? row.refs : cell.refs)
                        }
                    }
                }
                let misplaced = attribution.contains { name in
                    !cited.contains { $0.owner == name } && (!refs.isEmpty || !items.isEmpty ||
                        plain.range(of: #"(?i)\b(?:according to|confirms?|reports?|states?|gives?|lists?|shows?|says?|published|verified|using)\b"#, options: .regularExpression) != nil)
                }
                guard !misplaced else {
                    rejected = true
                    return nil
                }
                guard !items.isEmpty else { return part }
                var supported = Set<String>()
                var secondary = false
                for item in items {
                    let matching = cited.filter { source in
                        guard item.refs.contains(source.page.n) else { return false }
                        return source.facts.supports(item.reading, claim: plain, component: component, subjects: subjects)
                    }
                    if matching.isEmpty || item.owners.contains(where: { name in !matching.contains { $0.owner == name } }) {
                        rejected = true
                        return nil
                    }
                    if matching.contains(where: { $0.owner != nil }) {
                        if let subject = item.reading.subject, !item.reading.value.hasSuffix("²"),
                           matching.contains(where: { $0.owner != nil && $0.facts.requested(item.reading) }) { supported.insert(subject) }
                    } else { secondary = true }
                }
                verified.formUnion(supported)
                if secondary && !plain.localizedCaseInsensitiveContains("secondary evidence") { return "Secondary evidence: " + part }
                return part
            }
            return kept.isEmpty ? nil : kept.joined(separator: " ")
        }
        let retained = (rejected ? Self.withoutEmptySections(lines) : lines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let missing = subjects.filter { !verified.contains($0) }
        var gaps = [String]()
        if let gap = evidence.gap(retained, sources: sources) { gaps.append(gap) }
        if !missing.isEmpty { gaps.append("I couldn’t verify the requested measurements for " + missing.joined(separator: " and ") + " from the available excerpts.") }
        if rejected && gaps.isEmpty { gaps.append("I left out details I couldn’t verify in the available excerpts.") }
        unresolved = missing.count + gaps.count + (rejected ? 1 : 0)
        needsCorrection = unresolved > 0
        let references = rejected && NativeResearchWorker.citations(in: retained).numbers.isEmpty
            ? "Available sources: " + sources.map { "[\($0.n)]" }.joined(separator: " ") : ""
        report = (gaps + [retained, references]).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
