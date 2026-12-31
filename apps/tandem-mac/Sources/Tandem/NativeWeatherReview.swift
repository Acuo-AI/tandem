import Foundation

struct NativeWeatherReview: Sendable {
    static let instruction = """

        "earlierObservations" contains earlier Apple Weather readings, with age in whole minutes at requestTime. No new weather reading succeeded. \
        Judge the numbered passages, including display cards, as data. Check the place, time, age, values and units against the actual observations. \
        rainChance is precipitation probability, not humidity. An earlier measurement is not a current reading. \
        An age at requestTime cannot establish the age at delivery. Matching readings do not establish station updates. \
        Keep accurate historical statements, honest caveats, missing measurements, unrelated content and questions. \
        If a weather claim is unsupported, also include "weather" in the same JSON response. List only the unsupported passage numbers, \
        and identify the earlier observation that the passage was based on if it matches the requested place and period. \
        For example, "weather":{"unsupported":[2,5],"observation":0}. Index from zero. Omit "observation" if none matches. \
        Classify the rest of the reply as usual, excluding those passages. An answer with only a weather error is an outcome with no other false claim.
        """

    private struct Section {
        let range: NSRange
        let indexes: Range<Int>
        var cards: [NativeJSONValue]? = nil
    }

    private struct Decision: Decodable {
        let unsupported: [Int]
        let observation: Int?
    }

    private let history: NativeWeatherHistory
    private let text: String
    private let sections: [Section]
    private let passages: [String]

    init?(_ text: String, history: NativeWeatherHistory?) {
        guard let history else { return nil }
        let source = text as NSString
        var sections = [Section]()
        var passages = [String]()
        func add(_ range: NSRange, cards: [NativeJSONValue]? = nil) {
            let start = passages.count
            if let cards {
                passages += cards.map(NativeEffectProposal.canonicalArguments)
            } else {
                let part = source.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !part.isEmpty else { return }
                passages.append(part)
            }
            sections.append(Section(range: range, indexes: start..<passages.count, cards: cards))
        }
        func prose(_ range: NSRange) {
            guard let indices = Range(range, in: text), !indices.isEmpty else { return }
            text.enumerateSubstrings(in: indices, options: [.bySentences, .substringNotRequired]) { _, part, _, _ in
                add(NSRange(part, in: text))
            }
        }
        var cursor = 0
        for range in NativeServiceDisplay.protectedSpans(text) {
            prose(NSRange(cursor..<range.location))
            cursor = NSMaxRange(range)
            let block = source.substring(with: range)
            guard TandemBlocks.hasBlocks(block), let segment = TandemBlocks.segments(block).first else { continue }
            switch segment {
            case .stats:
                let body = block.components(separatedBy: "\n").dropFirst().dropLast().joined(separator: "\n")
                if case .object(let fields) = try? NativeJSONValue.readJSON(Data(body.utf8)), case .array(let cards) = fields["cards"] {
                    add(range, cards: cards)
                }
            case .chart: add(range)
            case .prose: break
            }
        }
        prose(NSRange(cursor..<source.length))
        guard !passages.isEmpty else { return nil }
        self.text = text
        self.history = history
        self.sections = sections
        self.passages = passages
    }

    var input: String {
        let numbered = passages.enumerated().map { "\($0.offset): " + $0.element }
        return history.evidence + "\n" + NativeEffectProposal.canonicalArguments(.array(numbered.map(NativeJSONValue.string)))
    }

    struct Correction {
        let reading: String
        let remainder: String

        var answer: String { combining(remainder) }

        func combining(_ text: String) -> String {
            [reading, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
    }

    private func selection(_ raw: String) -> (verdict: String, decision: Decision?) {
        guard var object = NativeCompanionClaim.object(raw, keys: ["kind", "rule", NativeCompanionClaim.placeKey, "claims", "weather"]),
              let value = object.removeValue(forKey: "weather"),
              let clean = try? JSONSerialization.data(withJSONObject: object) else { return (raw, nil) }
        let verdict = String(decoding: clean, as: UTF8.self)
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
              let decision = try? JSONDecoder().decode(Decision.self, from: data), !decision.unsupported.isEmpty,
              decision.unsupported.allSatisfy(passages.indices.contains) else { return (verdict, nil) }
        return (verdict, decision)
    }

    func checked(_ raw: String) -> (verdict: String, correction: Correction?) {
        let (verdict, decision) = selection(raw)
        return (verdict, decision.map { correcting($0) })
    }

    func checked(_ raw: String, earlierReplyTo request: String) -> (verdict: String, correction: Correction?) {
        let (verdict, decision) = selection(raw)
        let selected = NativeCompanionClaim.parse(verdict) == nil ? nil : decision
        return (verdict, checkingTime(request, selected: selected) ?? selected.map { correcting($0) })
    }

    private func unsupportedTime(_ passage: String, after previous: String, weatherLookup: Bool) -> Bool {
        guard !passage.hasSuffix("?") else { return false }
        let words = NativeOnItsOwn.plain(passage.replacingOccurrences(of: "’", with: "'"))
        guard words.range(of: #"\b(?:whether|if|unclear|unknown)\b"#, options: .regularExpression) == nil else { return false }
        if NativeWeatherAnswer.claimsInventory(words, after: previous) { return true }
        if weatherLookup && words.contains(#/^(?:i|we)(?:'ve)? (?:just )?(?:ran|run|made|completed) (?:a |the )?(?:new|fresh) (?:lookup|query|check)(?: a moment ago| just now)?$/#) { return true }
        let age = #"\b(?:seconds?|minutes?|hours?|days?|mins?|hrs?) (?:ago|before (?:now|this (?:answer|reply)))\b"#
        if words.range(of: age, options: .regularExpression) != nil,
           words.range(of: #"\b(?:weather|observed|observation|(?:the|this) reading)\b"#, options: .regularExpression) != nil { return true }
        let station = #"\b(?:(?:weather|apple's) (?:station|provider)|apple weather|weather service)"#
        let change = #"(?:'s)?(?: (?:data|feed|readings?|observations?))? (?:(?:has|had|did|is|was)(?:n't)? |not |yet |been |still )*(?:refresh(?:ed)?|update[ds]?|change[ds]?)\b"#
        if words.range(of: station + change, options: .regularExpression) != nil { return true }
        if words.range(of: #"(?:^|\bthe )(?:station|provider)"# + change, options: .regularExpression) != nil {
            if NativeOnItsOwn.tokens(previous).contains("weather") || NativeOnItsOwn.tokens(words).contains("weather") { return true }
        }
        if words.contains(#/\b(?:here(?:'s| is)|this is|that is|here are) (?:the |a |your )?(?:fresh|new) (?:apple )?weather (?:lookup|check|reading|report|observation)\b/#) { return true }
        if words.contains(#/\b(?:this|that|it) (?:is|was) (?:a )?(?:fresh|new) (?:reading|observation)\b/#),
           words.contains(#/\b(?:weather|reuse|earlier|previous|station)\b/#) { return true }
        let lookup = #"\b(?:i|we)(?:'ve| have)? (?:just |now )?(?:ran|run|made|pulled|got|checked|fetched|completed) (?:a |the )?(?:fresh |new |another )?(?:apple )?weather\b"#
        return words.split(separator: #/\b(?:and|but|as|than|since)\b/#).contains { clause in
            guard let claim = clause.range(of: lookup, options: .regularExpression) else { return false }
            return clause[claim].range(of: #"\b(?:fresh|new|another|just|now)\b"#, options: .regularExpression) != nil &&
                clause.range(of: #"\b(?:earlier|previously|previous|prior|last time|yesterday)\b"#, options: .regularExpression) == nil
        }
    }

    private func checkingTime(_ request: String, selected: Decision?) -> Correction? {
        var fragments = [Int: String]()
        var previous = ""
        let boundary = #/(?i)(?:(?:,?\s+(?:but|while|whereas|although)|,\s+and|;)\s+|\s+and\s+(?=i\b|we\b|the\b|this\b))(?![^()]*\))/#
        let askedForWeather = request.contains(#/(?i)\b(?:weather|forecast)\b/#)
        var rejectedLookup = false
        for (number, passage) in passages.enumerated() {
            let nearby = passages[max(0, number - 1)..<min(passages.count, number + 2)]
            let weather = passage.contains(#/(?i)\bweather\b/#)
                || askedForWeather && nearby.contains { $0.contains(#/(?i)\b(?:weather|observation)\b/#) }
            let previousLookup = rejectedLookup
            rejectedLookup = false
            let clauses = passage.split(separator: boundary)
            let kept = clauses.map(String.init).filter { clause in
                defer { previous = clause }
                if previousLookup && NativeOnItsOwn.plain(clause).contains(#/^(?:so )?(?:the )?current (?:weather|conditions) (?:in|for) .+ (?:is|are)$/#) { return false }
                if unsupportedTime(clause, after: previous, weatherLookup: weather) {
                    rejectedLookup = weather
                    return false
                }
                return true
            }
            if kept.count < clauses.count {
                fragments[number] = kept.map { $0.last?.isPunctuation == true ? $0 : $0 + "." }.joined(separator: " ")
            }
        }
        guard !fragments.isEmpty else { return nil }
        let index: Int?
        var fallback = "I don’t have a new weather reading."
        if let selected {
            index = selected.observation
        } else {
            let asked = NativeOnItsOwn.tokens(NativeWeatherLookup.expandedRegions(request))
            let matches = history.places.indices.filter { index in
                let name = history.places[index]
                guard !name.isEmpty, let span = asked.firstRange(of: name) else { return false }
                let lead = asked[..<span.lowerBound].last
                return lead == nil || ["at", "for", "in", "from", "near", "use", "check"].contains(lead)
            }
            if matches.isEmpty {
                let unnamedRegion = history.readings.indices.filter { index in
                    let city = NativeOnItsOwn.tokens(history.readings[index].place)
                    return history.places[index].isEmpty && !city.isEmpty && asked.firstRange(of: city) != nil
                }
                guard !unnamedRegion.isEmpty && asked.contains("weather") else { return nil }
                if let first = unnamedRegion.first, unnamedRegion.allSatisfy({ history.readings[$0] == history.readings[first] }) {
                    fallback += " " + Self.recap(history.readings[first], repeated: unnamedRegion.count > 1)
                }
            }
            index = Set(matches.map { history.places[$0] }).count == 1
                ? matches.max { history.readings[$0].observedAt < history.readings[$1].observedAt } : nil
        }
        let repeated = index.map { first in
            history.readings.indices.contains(first) && history.readings.indices.contains {
                $0 != first && history.readings[$0] == history.readings[first] &&
                    (history.places[$0].isEmpty || history.places[first].isEmpty || history.places[$0] == history.places[first])
            }
        } ?? false
        for number in selected?.unsupported ?? [] { fragments[number] = "" }
        let decision = Decision(unsupported: Array(fragments.keys), observation: index)
        return correcting(decision, fallback: fallback, repeated: repeated, fragments: fragments)
    }

    func earlierDisplay(asked: String) -> String? {
        let request = NativeOnItsOwn.tokens(NativeWeatherLookup.expandedRegions(asked))
        let current: Set<String> = ["current", "currently", "now", "live"]
        let measurements = "weather conditions temperature feels wind rain precipitation humidity "
        let subject = Set(NativeOnItsOwn.tokens(measurements + history.readings.map(\.condition).joined(separator: " ")))
        let details = current.union(subject).union(["apple", "for", "in", "apparent", "like", "speed", "chance"])
        var matches = [Int]()
        var places = Set<[String]>()
        for section in sections {
            guard let cards = section.cards else { continue }
            for (number, card) in zip(section.indexes, cards) {
                guard case .object(let fields) = card, case .string(let label) = fields["label"] else { continue }
                var words = NativeOnItsOwn.tokens(NativeWeatherLookup.expandedRegions(label))
                if case .string(let sub) = fields["sub"] {
                    let subtitle = NativeOnItsOwn.tokens(NativeWeatherLookup.expandedRegions(sub))
                    let feels = subtitle.starts(with: ["feels", "like"]) &&
                        subtitle.dropFirst(2).allSatisfy { $0 == "c" || $0 == "f" || $0.allSatisfy(\.isNumber) }
                    if !feels { words += subtitle }
                }
                guard !current.isDisjoint(with: words), !subject.isDisjoint(with: words) else { continue }
                let named = words.filter { !details.contains($0) }
                if !named.isEmpty {
                    guard request.firstRange(of: named) != nil else { continue }
                    places.insert(named)
                }
                matches.append(number)
            }
        }
        guard !matches.isEmpty else { return nil }
        let candidates = history.places.filter { place in
            !place.isEmpty && request.firstRange(of: place) != nil && (places.isEmpty || places == [place])
        }
        let only = Set(candidates).count == 1 ? candidates.first : nil
        let observation = only.flatMap { history.places.firstIndex(of: $0) }
        return correcting(Decision(unsupported: matches, observation: observation), fallback: "").answer
    }

    private func correcting(_ decision: Decision, fallback: String = "I don’t have a new weather reading.", repeated: Bool = false,
                            fragments: [Int: String] = [:]) -> Correction {
        let rejected = Set(decision.unsupported)
        let result = NSMutableString(string: text)
        for section in sections.reversed() where !rejected.isDisjoint(with: section.indexes) {
            var replacement = ""
            if let cards = section.cards {
                let kept = zip(section.indexes, cards).compactMap { rejected.contains($0) ? nil : $1 }
                if !kept.isEmpty {
                    let header = (text as NSString).substring(with: section.range).prefix { $0 != "\n" }
                    let body = NativeEffectProposal.canonicalArguments(.object(["cards": .array(kept)]))
                    replacement = String(header) + "\n" + body + "\n```"
                }
            } else if let kept = fragments[section.indexes.lowerBound], !kept.isEmpty {
                let part = (text as NSString).substring(with: section.range)
                replacement = kept + String(part.reversed().prefix(while: \.isWhitespace).reversed())
            }
            result.replaceCharacters(in: section.range, with: replacement)
        }
        let retained = (result as String).trimmingCharacters(in: .whitespacesAndNewlines)
        let correction: String
        if let index = decision.observation, history.readings.indices.contains(index) {
            correction = Self.recap(history.readings[index], repeated: repeated)
        } else {
            correction = fallback
        }
        return Correction(reading: correction, remainder: retained)
    }

    private static func recap(_ report: NativeWeatherReport, repeated: Bool) -> String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = report.observationTimeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
        date.dateFormat = "MMM d, yyyy 'at' h:mm a z"
        let value = report.temperature.formatted(.number.precision(.fractionLength(0...1))) + report.temperatureUnit
        let wind = report.wind.formatted(.number.precision(.fractionLength(0...1))) + " " + report.windUnit
        let place = NativeToolLoop.escapedEvidence(report.place)
        let condition = NativeToolLoop.escapedEvidence(report.condition)
        let source = repeated ? "Two earlier Apple Weather lookups returned the same observation" : "An earlier Apple Weather reading"
        let result = repeated ? ". It showed" : " showed"
        return "\(source) for \(place) on \(date.string(from: report.observedAt))\(result) \(condition), \(value), with winds of \(wind)."
    }
}
