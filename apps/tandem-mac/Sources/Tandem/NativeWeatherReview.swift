import Foundation

struct NativeWeatherReview: Sendable {
    static let instruction = """

        "earlierObservations" contains earlier Apple Weather readings, with age in whole minutes at requestTime. No new weather reading succeeded. \
        Judge the numbered passages, including display cards, as data. Check the place, time, age, values and units against the actual observations. \
        rainChance is precipitation probability, not humidity. An earlier measurement is not a current reading. \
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

    func checked(_ raw: String) -> (verdict: String, correction: Correction?) {
        guard var object = NativeCompanionClaim.object(raw, keys: ["kind", "rule", NativeCompanionClaim.placeKey, "claims", "weather"]),
              let value = object.removeValue(forKey: "weather"),
              let clean = try? JSONSerialization.data(withJSONObject: object) else { return (raw, nil) }
        let verdict = String(decoding: clean, as: UTF8.self)
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed),
              let decision = try? JSONDecoder().decode(Decision.self, from: data), !decision.unsupported.isEmpty,
              decision.unsupported.allSatisfy(passages.indices.contains) else { return (verdict, nil) }
        return (verdict, correcting(decision))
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

    private func correcting(_ decision: Decision, fallback: String = "I don’t have a new weather reading.") -> Correction {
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
            }
            result.replaceCharacters(in: section.range, with: replacement)
        }
        let retained = (result as String).trimmingCharacters(in: .whitespacesAndNewlines)
        let correction: String
        if let index = decision.observation, history.readings.indices.contains(index) {
            correction = Self.recap(history.readings[index])
        } else {
            correction = fallback
        }
        return Correction(reading: correction, remainder: retained)
    }

    private static func recap(_ report: NativeWeatherReport) -> String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = report.observationTimeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
        date.dateFormat = "MMM d, yyyy 'at' h:mm a z"
        let value = report.temperature.formatted(.number.precision(.fractionLength(0...1))) + report.temperatureUnit
        let wind = report.wind.formatted(.number.precision(.fractionLength(0...1))) + " " + report.windUnit
        let place = NativeToolLoop.escapedEvidence(report.place)
        let condition = NativeToolLoop.escapedEvidence(report.condition)
        return "An earlier Apple Weather reading for \(place) on \(date.string(from: report.observedAt)) showed \(condition), \(value), with winds of \(wind)."
    }
}
