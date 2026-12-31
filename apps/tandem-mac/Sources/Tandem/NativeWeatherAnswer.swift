import Foundation

struct NativeWeatherAnswer {
    static let label = "the Apple Weather reading"
    let report: NativeWeatherReport
    let request: NativeWeatherRequest
    private let unique: Bool

    private init?(_ receipt: String?, arguments: [String: NativeJSONValue]?, unique: Bool = true) {
        guard let arguments, let request = try? NativeWeatherRequest(arguments), let receipt else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let report = try? decoder.decode(NativeWeatherReport.self, from: Data(receipt.utf8)),
              let lookup = NativeWeatherLookup(arguments), !lookup.confirmed(by: report, request: request.place ?? "").isEmpty else { return nil }
        self.unique = unique
        self.report = report
        self.request = request
    }

    init?(_ checkpoint: NativeCompanionCheckpoint) {
        guard let arguments = checkpoint.weatherArguments, let call = NativeRunStep.fingerprint(arguments),
              let step = checkpoint.steps?.last(where: { $0.tool == NativeWeatherTools.toolID }),
              step.lookup == true, step.call == call else { return nil }
        let reads = checkpoint.steps?.filter { $0.tool == NativeWeatherTools.toolID && $0.lookup == true }
        self.init(checkpoint.weatherResult, arguments: arguments, unique: reads?.count == 1)
    }

    static func includingReading(_ note: String, result: NativeResearchTaskResult) -> String {
        guard result.verification?.contains(where: { $0.lookup == true && $0.status == .verified && $0.label == label }) == true,
              let receipt = result.weatherResult else { return note }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let report = try? decoder.decode(NativeWeatherReport.self, from: Data(receipt.utf8)) else { return note }
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        let temperature = report.temperature.formatted(format) + report.temperatureUnit
        let feels = report.feelsLike.formatted(format) + report.temperatureUnit
        let wind = report.wind.formatted(format) + " " + report.windUnit
        let place = NativeToolLoop.escapedEvidence(report.place)
        let condition = NativeToolLoop.escapedEvidence(report.condition)
        let time = observed(report, in: zone(report))
        return "Apple Weather for \(place), \(time). \(condition), \(temperature), feels like \(feels), winds \(wind).\n\n" + note
    }

    static func checked(_ text: String, activities: [NativeToolActivity]) -> String {
        let reads = activities.filter {
            $0.toolID == NativeWeatherTools.toolID && $0.name == NativeWeatherTools.toolName && $0.state == .succeeded && $0.unconfirmed != true
        }
        guard reads.count == 1, let read = reads.first,
              let answer = Self(read.result, arguments: NativeToolActivityText.fields(read.request)) else { return text }
        return answer.checked(text)
    }

    static func isLookup(_ result: NativeRequestedResult, assignment: String) -> Bool {
        guard result.kind == .action, result.delivery != true, result.reminderAction == nil,
              result.value == nil, result.previous == nil, NativeOnItsOwn.plain(result.target) == "apple weather" else { return false }
        let references = assignment.matches(of: #/(?i)\bApple Weather\b/#)
        return !references.isEmpty && references.allSatisfy { reference in
            let before = assignment[..<reference.range.lowerBound]
            let after = assignment[reference.range.upperBound...]
            guard !after.contains(#/(?i)^\s+(?:(?:lookup|check|read)\s+)?(?:shortcut|settings?|alerts?|notifications?|preferences?|permissions?)\b/#) else { return false }
            return before.contains(#/(?i)\b(?:check|read|query|use|consult|look up (?:on|in)|(?:conditions?|weather|forecast)\b[^.!?;\n]*\b(?:from|using|via))\s+$/#)
                || after.contains(#/(?i)^\s+(?:lookup|check|read)\b/#)
        }
    }

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    private func includes(_ weekday: String, future: Bool) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.zone(report)
        let today = calendar.component(.weekday, from: report.observedAt) - 1
        let date = DateFormatter()
        date.calendar = calendar
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = calendar.timeZone
        date.dateFormat = "yyyy-MM-dd"
        return report.days.prefix(request.days).enumerated().contains { offset, day in
            guard Self.weekdays[(today + offset) % 7] == weekday else { return false }
            guard offset > 0 else { return !future }
            guard let expected = calendar.date(byAdding: .day, value: offset, to: report.observedAt) else { return false }
            return date.string(from: expected) == day.date
        }
    }

    private func continuation(_ clause: Substring) -> (forecast: Bool, location: Bool) {
        guard let verb = clause.prefixMatch(of: #/(?i)\s*(?:include|show|report|get|give|add|cover|check)\s+/#) else { return (false, false) }
        let phrase = clause[verb.range.upperBound...]
        let words = NativeOnItsOwn.tokens(String(phrase))
        let topic = words.drop(while: { ["the", "local", "current", "observed", "expected", "next"].contains($0) }).first ?? ""
        let details = ["date", "time", "units", "temperature", "wind", "conditions", "observation", "celsius", "fahrenheit", "humidity"]
        let field = details.contains(topic)
        let period = Self.weekdays.contains(topic) || topic == "tomorrow"
            || phrase.contains(#/(?i)^(?:the\s+)?(?:next\s+)?\d+[ -]days?\b/#)
        let subject: Substring
        if field || period {
            guard let preposition = phrase.firstMatch(of: #/(?i)\b(?:for|in|near|at)\s+/#) else { return (true, false) }
            subject = phrase[preposition.range.upperBound...]
            if words.contains("time") || words.contains("date") {
                let zone = String(subject).replacing(#/(?i)\s+(?:(?:daylight|standard)\s+)?time$/#, with: "")
                if clock(zone) != nil || TimeZone(identifier: zone) != nil || TimeZone(abbreviation: zone) != nil {
                    return (true, false)
                }
            }
        } else {
            subject = phrase.replacing(#/(?i)^for\s+/#, with: "")
        }
        let place = subject.replacing(#/(?i)(?:\b(?:too|as well|please|today|tomorrow|(?:on |next )?\w+day)\s*)+$/#, with: "")
        let location = place.contains(#/^\p{Lu}[\p{L}'-]*(?:\s+\p{Lu}[\p{L}'-]*)*\s*$/#)
            || place.contains(#/^[\p{L}' -]+,\s*[\p{L}' -]+$/#)
        return (field || period || location, location)
    }

    func matches(_ assignment: String) -> Bool {
        guard let place = request.place else { return false }
        let target = NativeOnItsOwn.tokens(NativeWeatherLookup.expandedRegions(place))
        guard !target.isEmpty else { return false }
        let scope = NativeWeatherLookup.expandedRegions(assignment)
            .replacing(#/(?i)\s+(?:right\s+now|in\s+(?:(?:degrees\s+)?(?:celsius|fahrenheit)|(?:metric|imperial)\s+units))\b/#, with: "")
        let clauses = scope.split(separator: #/(?i)[.!?;\n]+|\s+and\s+(?=check|tell|report|include|turn|email|send|save|show|write|get|read|make)\b/#)
        var named = false
        var linked = false
        var carriesForecast = false
        for clause in clauses {
            let words = NativeOnItsOwn.tokens(String(clause))
            let weather = words.contains("weather") || words.contains("forecast")
            let city = words.firstRange(of: target)
            let (continued, location) = carriesForecast && !weather ? continuation(clause) : (false, false)
            carriesForecast = weather || continued
            if carriesForecast {
                for i in words.indices where city?.contains(i) != true && Self.weekdays.contains(words[i]) {
                    guard includes(words[i], future: i > 0 && words[i - 1] == "next") else { return false }
                }
                for period in clause.matches(of: #/(?i)\b(\d+)[ -]days?\b/#) {
                    guard let days = Int(period.1), days <= request.days else { return false }
                }
                if words.contains("tomorrow"), request.days == 1 { return false }
            }
            let direct = weather && clause.contains(#/(?i)\b(?:weather|forecast|lookup|conditions|read|check)\s+(?:for|in|near|at)\s+(?!there\b)/#)
            let activeCity = clause.contains(#/(?i)\b(?:use|set|take|choose)\b.*\bas (?:the |my |our )?(?:test |current |new )?(?:city|place|location)\b/#)
                || clause.contains(#/(?i)\b(?:city|place|location) is\b/#)
            guard let match = city else {
                if direct || activeCity || location { return false }
                continue
            }
            let before = words[..<match.lowerBound]
            let after = words[match.upperBound...]
            let linkedPlace = before.isEmpty || ["use", "set", "take", "choose", "is", "city", "for", "in", "at", "near", "place", "check"].contains(before.last ?? "")
            let excluded = before.suffix(3).contains(where: { ["not", "skip", "avoid", "except"].contains($0) })
            if !linkedPlace || excluded {
                if direct || activeCity || location { return false }
                continue
            }
            if weather || activeCity || location {
                if let next = after.first, !["as", "now", "today", "tomorrow", "please", "using", "without", "including", "with", "for", "weather", "forecast", "from", "via", "again"].contains(next) { return false }
                if before.suffix(2).contains("and") || before.suffix(2).contains("or") { return false }
            }
            if weather {
                linked = true
            } else if activeCity {
                named = true
            }
        }
        return linked || named
    }

    private static func zone(_ report: NativeWeatherReport) -> TimeZone {
        report.observationTimeZone.flatMap(TimeZone.init(identifier:)) ?? .gmt
    }

    private static func observed(_ report: NativeWeatherReport, in zone: TimeZone, format: String = "MMM d, yyyy 'at' h:mm a z") -> String {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = zone
        date.dateFormat = format
        return date.string(from: report.observedAt)
    }

    private func clock(_ name: String) -> TimeZone? {
        switch name.lowercased() {
        case "eastern", "est", "edt", "et": return TimeZone(identifier: "America/New_York")
        case "central", "cst", "cdt", "ct": return TimeZone(identifier: "America/Chicago")
        case "mountain", "mst", "mdt", "mt": return TimeZone(identifier: "America/Denver")
        case "pacific", "pst", "pdt", "pt": return TimeZone(identifier: "America/Los_Angeles")
        case "utc", "gmt": return .gmt
        default: return nil
        }
    }

    private func describesReading(_ start: Substring) -> Bool {
        let prefix = NativeWeatherLookup.expandedRegions(String(start))
        let words = NativeOnItsOwn.tokens(prefix.replacing(#/(?i)['’]s\s+(?=updated\b)/#, with: " "))
        guard !words.contains(where: { ["previous", "earlier", "yesterday", "forecast"].contains($0) }) else { return false }
        let subject = words.reversed().prefix(while: { ["the", "current", "updated", "apple", "weather", "conditions", "temperature", "reading", "report", "was", "were"].contains($0) })
        let remaining = words.dropLast(subject.count)
        if remaining.isEmpty { return true }
        let places = [request.place, report.place].compactMap { $0 }
        return places.contains { name in
            let place = NativeOnItsOwn.tokens(NativeWeatherLookup.expandedRegions(name))
            guard !place.isEmpty, let span = remaining.firstRange(of: place) else { return false }
            let after = remaining[span.upperBound...]
            let before = remaining[..<span.lowerBound]
            return (before.isEmpty || ["for", "in", "from", "near", "at", "s", "is", "here's"].contains(before.last ?? ""))
                && after.allSatisfy { ["right", "now", "today"].contains($0) }
        }
    }

    private func times(_ sentence: String) -> String {
        guard unique else { return sentence }
        let zone = Self.zone(report)
        let observation = #/(?i)\b(observation (?:from|at|time(?: was)?)|observed(?: at)?)([:* ]+)(\d{1,2}:\d{2}\s*[ap]m)(?:\s+(Eastern|Central|Mountain|Pacific|[ECMP][SD]?T|UTC|GMT|local)(?: time)?)?(?:\s*/\s*\d{1,2}:\d{2}\s*[ap]m\s+(Eastern|Central|Mountain|Pacific|[ECMP][SD]?T|UTC|GMT|local)(?: time)?)?((?: on |, )(?:\w+day, )?(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?) \d{1,2}(?:, \d{4})?)?/#
        return sentence.replacing(observation) { match in
            guard describesReading(sentence[..<match.range.lowerBound]) else { return String(match.0) }
            let after = sentence[match.range.upperBound...]
            if after.contains(#/(?i)^\s+(?:in|for|near|at)\b/#), !describesReading(after) { return String(match.0) }
            let primary = match.4.flatMap { clock(String($0)) } ?? zone
            let other = match.5.flatMap { clock(String($0)) }
            let local = Self.observed(report, in: zone)
            let extras = [primary, other].compactMap { $0 }.filter { $0.identifier != zone.identifier }
            let correctDate = match.6.map { date in
                let given = String(date.dropFirst(date.hasPrefix(",") ? 2 : 4))
                let formats = ["MMM d", "MMMM d", "MMM d, yyyy", "MMMM d, yyyy", "EEEE, MMMM d, yyyy"]
                return formats.contains { Self.observed(report, in: zone, format: $0).caseInsensitiveCompare(given) == .orderedSame }
            } ?? true
            if extras.isEmpty && correctDate && local.lowercased().contains(" " + match.3.lowercased() + " ") { return String(match.0) }
            let labels = [local] + extras.map { Self.observed(report, in: $0) }
            return String(match.1) + match.2 + labels.joined(separator: " / ")
        }
    }

    static func claimsInventory(_ words: String, after previous: String) -> Bool {
        let provider = words.contains(#/\b(?:apple weather|weather (?:station|service|provider))\b/#)
        if provider {
            let latest = words.contains(#/\b(?:latest|newest|most recent) (?:weather )?(?:observation|reading) available (?:from|in|on)\b/#)
            let recorded = words.contains(#/\b(?:(?:has|had|did)(?:n't| not) (?:yet )?record(?:ed)? (?:anything newer|a newer (?:observation|reading))|recorded (?:nothing newer|no newer (?:observation|reading)))\b/#)
            if latest || recorded { return true }
        }
        let context = provider || previous.contains(#/(?i)\b(?:weather|station|observation)\b/#)
        return context && words.contains(#/^there(?: is|'s) no newer (?:weather )?(?:observation|reading) (?:on file|available)\b/#)
    }

    private func unsupported(_ clause: String, after previous: String) -> Bool {
        let words = NativeOnItsOwn.plain(clause.replacingOccurrences(of: "’", with: "'"))
        guard !clause.hasSuffix("?"), !words.contains(#/\b(?:whether|unclear|unknown|may|might|could|cannot|can't)\b/#) else { return false }
        if Self.claimsInventory(words, after: previous) { return true }
        let provider = words.contains(#/\b(?:apple(?:'s)?(?: own)? (?:weather|station|observation)|the (?:weather )?(?:station|service|provider)|station data)\b/#)
        let cadence = words.contains(#/\b(?:weather|provider|station|service|data|feed) (?:only |usually |normally |typically )?updates\b(?! (?:for|from|in|about|are|show|include)\b)/#)
        let change = words.contains(#/\b(?:did|does|will|has|had)(?:n't)? (?:not |yet |still )*(?:update|refresh)\b/#)
        var subject = words
        if let lead = words.split(separator: " ").first, ["for", "from", "in", "at"].contains(lead) {
            for name in [request.place, report.place].compactMap({ $0 }) {
                let prefix = String(lead) + " " + NativeOnItsOwn.plain(name) + " "
                if words.hasPrefix(prefix) {
                    subject = String(words.dropFirst(prefix.count))
                    break
                }
            }
        }
        let predicates = subject.replacing(#/^(?:(?:here's|here is|according to) )?(?:(?:the|an|this|that|our|your|its|(?:\p{L}+ )*\p{L}+'s) )?(?:recently )?updated (?=(?:apple weather |weather )?(?:readings?|observations?|reports?|conditions?|forecasts?)\b)/#, with: "")
        let scheduled = subject != predicates && words.split(separator: " and ").contains { part in
            part.contains(#/\bupdated\b/#) && part.contains(#/\b(?:(?:every|each|once|twice) (?:\w+ )?(?:minutes?|hours?|days?|weeks?)|hourly|daily|weekly)\b/#)
        }
        let publication = cadence || change || scheduled || predicates.contains(#/\b(?:published|refresh(?:es|ed)?|updates (?:every|only|at)|updated|newer (?:reading|observation)|update schedule)\b/#)
        let contextual = previous.contains(#/(?i)\b(?:weather|station|observation)\b/#)
            && words.contains(#/^(?:the )?(?:station|service|provider) (?:(?:has|had|did|does|is|was|will)(?:n't)? )?(?:not |yet |been |still )*(?:refresh(?:ed)?|update[ds]?)\b/#)
        return provider && publication && (contextual || words.contains(#/\b(?:weather|station|observations?|readings?)\b/#))
    }

    func checked(_ text: String) -> String {
        let protected = NativeServiceDisplay.protectedSpans(text)
        var previous = ""
        var changes = [(NSRange, String)]()
        var removed = false
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .substringNotRequired]) { _, part, _, _ in
            let range = NSRange(part, in: text)
            guard !protected.contains(where: { NSIntersectionRange(range, $0).length > 0 }) else {
                previous = ""
                return
            }
            let passage = text[part]
            let trailing = String(passage.reversed().prefix(while: \.isWhitespace).reversed())
            let clauses = passage.dropLast(trailing.count).split(separator: #/(?i)(?:[;,]?\s+(?:but|while|whereas|although|because)|,\s+and|;|(?:\s+\p{Pd}|[:,])(?=\s+(?:this|it|that) is the (?:latest|newest|most recent)\b))\s+/#)
            let kept = clauses.map(String.init).compactMap { clause -> String? in
                defer { previous = clause }
                guard unsupported(clause, after: previous) else { return clause }
                let reading = clause.replacing(#/(?i)\bthe (?:latest|newest|most recent) (observation|reading) available (?:from|in|on) Apple Weather(?=[: ]\s*\S)/#) { match in
                    "The Apple Weather " + match.1
                }
                return reading != clause && !unsupported(reading, after: previous) ? reading : nil
            }
            previous = String(passage)
            if kept == clauses.map(String.init) {
                let replacement = times(String(text[part]))
                if replacement != text[part] { changes.append((range, replacement)) }
            } else {
                removed = true
                let replacement = kept.map { times($0) + ($0.last?.isPunctuation == true ? "" : ".") }.joined(separator: " ")
                changes.append((range, replacement.isEmpty ? "" : replacement + trailing))
            }
        }
        let edited = NSMutableString(string: text)
        for (range, replacement) in changes.reversed() { edited.replaceCharacters(in: range, with: replacement) }
        let body = (edited as String).trimmingCharacters(in: .whitespacesAndNewlines)
        let time = Self.observed(report, in: Self.zone(report))
        guard removed, unique, !body.contains(time) else { return body }
        let stamp = "Apple Weather returned an observation for \(NativeToolLoop.escapedEvidence(report.place)) from \(time)."
        return body.isEmpty ? stamp : stamp + "\n\n" + body
    }
}
