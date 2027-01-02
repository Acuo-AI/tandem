import Foundation

struct NativeServiceEquipment {
    private struct Device: Hashable {
        let source: String?
        let id: String
    }

    private var observed: [Device: NativeServiceEvidence.Entity] = [:]

    mutating func observe(_ row: NativeServiceEvidence.Entity, source: String?, projection: NativeServiceEvidence.StateProjection?) {
        guard row.id.hasPrefix("climate.") else { return }
        let key = Device(source: source, id: row.id)
        var stored = row
        if let prior = observed[key], prior.name == nil || row.name == nil || prior.name == row.name {
            stored.includeEarlier(prior, projection: projection)
            stored.purpose = row.purpose ?? prior.purpose
            stored.product = row.product ?? prior.product
        }
        observed[key] = stored
    }

    private static let claim = try! NSRegularExpression(pattern: #"""
        (?ix)
        \b(?:(?:likely|probably|apparently|possibly|presumably)\s+)?
        (?:
          (?:is|are|(?<=\b(?:it|this|that))['’]s|seems?\s+to\s+be|appears?\s+to\s+be|looks?\s+like)\s+
          (?:(?:likely|probably|apparently|possibly|presumably)\s+)?
          (?:
             (?:dedicated\s+to|(?:used|meant|designed)\s+for|for|(?:(?:used|meant|designed)\s+)?to\s+(?:heat|cool|control|run|operate|power))\s+
            |(?=(?:[\p{L}/'-]+\s+){0,5}(?:heaters?|coolers?|furnaces?|incubators?|pumps?|boilers?|heat\s+(?:mats?|lamps?)|fans?)\b)
            |(?=(?:(?:a|an|the)\s+)?(?!(?:a|an|the)\s+controllers?\b)(?:[\p{L}/'-]+\s+){1,5}controllers?\b)
            |(?=[\p{L}\p{N}/'-]+(?:\h+[\p{L}\p{N}/'-]+)*,\h*not\h+(?:[\p{L}'-]+\h+){0,4}(?:thermostat|controller|device)\b)
          )
          |(?:controls?|heats?|cools?|powers?|operates?|(?:is|are)\s+(?:heating|cooling))\s+
            (?!(?:mode|set|at|and|or|but|with|from|to|on|since|until|in|is|are|now|right|currently|today|only|for|while|was|when|off)\b)
            (?=\p{L})
        )
        ((?:[^.!?;,\n]|\.(?=\d))+?)(?=[!?;,\n]|\.(?!\d)|\s+(?:and|but|while)\s+|\s+\(|\s+(?:(?:at|showing|reading|with)\s+)?[-+]?\d+(?:\.\d+)?\s*°|\z)
        """#)
    private static let label = #"\b(?:controllers?|thermostats?|climate (?:devices?|units?))(?:\s+(?:[a-z]|\d+))?$"#
    private static let uncertain = #"\b(?:unclear|unknown|unsure|cannot|can't|can’t|couldn't|couldn’t|don't|don’t|whether|if|what|which)\b"#
    private static let separator = try! NSRegularExpression(pattern: #"[.!?;](?=\s)|\n"#)
    private static let clause = try! NSRegularExpression(pattern: #"(?i)(?:[,;:]|\s+(?:but|while|however)\b)(?!\s*(?:\d|(?:(?:but|while|however)\s+)?(?:which|that)\b))\s*"#)
    private static let quote = try! NSRegularExpression(pattern: #"“[^”\n]*”|"[^"\n]*"|‘[^’\n]*’|(?<!\w)'[^'\n]*'(?!\w)|(?m:^\s*>.*$)"#)

    private static func words(_ text: String) -> [Substring] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { !["the", "a", "an"].contains($0) }
    }

    private typealias Entity = NativeServiceEvidence.Entity
    private static let relative = #"(?i)\s*[,:\p{Pd}]?\s+(?:(?:but|while|however)\s+)?(?:that|which)\s*$"#
    private static let observedSubject = #"(?i)(?:\s+(?:climate\s+)?(?:device|entity))?(?:\s+(?:showing|reading|at|reporting|set to|with)\s+[-+]?\d+(?:\.\d+)?\s*°[CF])?(?:\#(relative)|\s*$)"#
    private static let conjunction = try! NSRegularExpression(pattern: #"(?i)\s+and\s+(?![^()]*\))"#)
    private struct Subject {
        let start: Int
        let text: String
        let rows: [Entity]
        let missing: Bool
    }

    private struct Check {
        let devices: [Entity]
        let subjects: [Subject]
        var incomplete: Bool { subjects.contains(where: \.missing) }
    }

    private func normalized(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: #"["“”]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private func exact(_ part: String) -> [NativeServiceEvidence.Entity] {
        guard !part.isEmpty else { return [] }
        return observed.values.filter { $0.id == part || normalized($0.name ?? "") == part }
    }

    private func matching(_ part: String) -> [NativeServiceEvidence.Entity] {
        let exact = exact(part)
        guard exact.isEmpty else { return exact }
        return observed.values.filter { row in
            [row.id, row.name ?? ""].contains { label in
                let name = normalized(label)
                return !name.isEmpty && part.hasSuffix(" " + name)
            }
        }
    }

    private static func identifies(_ verb: String) -> Bool {
        verb.contains(#/(?i)^(?:is|are|['’]s|seems? to be|appears? to be|looks? like)\h+$/#)
    }

    private static func supports(_ claim: String, row: Entity, identifying: Bool) -> Bool {
        if identifying {
            let title = NativeOnItsOwn.plain(claim)
            let name = title.replacingOccurrences(of: #"^(?:a|an|the)\h+"#, with: "", options: .regularExpression)
            if [row.name, row.product].compactMap({ $0 }).contains(where: {
                let value = NativeOnItsOwn.plain($0)
                return !value.isEmpty && (value == title || value == name)
            }) { return true }
        }
        guard let purpose = row.purpose else { return false }
        return words(claim).allSatisfy(words(purpose).contains)
    }

    private func unsupported(_ claim: String, subject: String, location: Bool, identifying: Bool) -> Check? {
        let source = subject as NSString
        let bounds = NSRange(location: 0, length: source.length)
        let parts = Self.conjunction.matches(in: subject, range: bounds).map(\.range) + [NSRange(location: source.length, length: 0)]
        var subjects: [Subject] = []
        var start = 0
        for split in parts {
            let text = source.substring(with: NSRange(start..<split.location))
            let subject = text.replacingOccurrences(of: #"\([^()]*\)"#, with: " ", options: .regularExpression)
            let part = normalized(subject.replacingOccurrences(of: Self.observedSubject, with: "", options: .regularExpression))
            let rows = matching(part)
            let measured = text.contains("°") && part.range(of: #"\b(?:devices|units)$"#, options: .regularExpression) != nil
            if rows.isEmpty && !measured && part.range(of: Self.label, options: .regularExpression) == nil {
                subjects.removeAll()
            } else {
                let missing = rows.isEmpty && part.range(of: #"\b(?:controller|thermostat)\s+(?:[a-z]|\d+)$"#, options: .regularExpression) != nil
                subjects.append(Subject(start: start, text: text, rows: rows, missing: missing))
            }
            start = NSMaxRange(split)
        }
        guard let first = subjects.first else { return nil }
        let prefix = source.substring(from: first.start).lowercased().replacingOccurrences(of: Self.relative, with: " ", options: .regularExpression)
        guard prefix.range(of: Self.uncertain, options: .regularExpression) == nil else { return nil }
        let named = subjects.flatMap(\.rows)
        let incomplete = subjects.contains(where: \.missing)
        let words = Self.words(claim)
        guard !words.isEmpty else { return nil }
        let candidates = named.isEmpty && !incomplete ? Array(observed.values) : named
        if location && !incomplete && named.isEmpty && candidates.contains(where: { words.allSatisfy(Self.words($0.name ?? "").contains) }) { return nil }
        let supported = candidates.allSatisfy { row in
            if location && words.allSatisfy(Self.words(row.name ?? "").contains) { return true }
            return Self.supports(claim, row: row, identifying: identifying)
        }
        return incomplete || !supported ? Check(devices: candidates, subjects: subjects) : nil
    }

    private static let measurements = try! NSRegularExpression(pattern: #"(?i)([-+]?\d+(?:\.\d+)?)\s*(°[CF])\b"#)
    private static let following = try! NSRegularExpression(pattern:
        #"(?i)^\s+(?:\([^\n)]*°[CF][^\n)]*\)|(?:at\s+)?[-+]?\d+(?:\.\d+)?\s*°[CF](?:(?:,\s*|\s+and\s+)[-+]?\d+(?:\.\d+)?\s*°[CF])*)"#)

    private func correction(_ check: Check, trailing: String) -> String? {
        var candidates = check.devices
        var kept: [String] = []
        var unverified = check.incomplete
        func verify(_ text: String, attachedTo subject: Subject?) {
            let source = text as NSString
            let values = Self.measurements.matches(in: text, range: NSRange(location: 0, length: source.length))
            for (position, match) in values.enumerated() {
                let number = Double(source.substring(with: match.range(at: 1)))
                let unit = source.substring(with: match.range(at: 2)).uppercased()
                let owner = subject ?? (values.count == check.subjects.count ? check.subjects[position] : nil)
                guard let index = candidates.firstIndex(where: { row in
                    if let owner, owner.missing || (!owner.rows.isEmpty && !owner.rows.contains(where: { $0.id == row.id })) { return false }
                    guard case .number(let actual) = row.readings["current_temperature"], number == actual else { return false }
                    let scale = row.readings["temperature_unit"] ?? row.readings["unit_of_measurement"]
                    return scale?.stringValue?.uppercased() == unit
                }) else {
                    unverified = true
                    continue
                }
                let device = candidates.remove(at: index)
                kept.append("\(device.id) reads \(source.substring(with: match.range)).")
            }
        }
        for subject in check.subjects { verify(subject.text, attachedTo: subject) }
        verify(trailing, attachedTo: nil)
        guard unverified else { return nil }
        let unknown = kept.isEmpty ? "I couldn’t verify those controller details" : "I couldn’t verify the other controller details"
        return (kept + [unknown]).joined(separator: " ")
    }

    private static let explanation = try! NSRegularExpression(pattern: #"""
        (?ix)\s+\((?:(?:likely|probably|apparently|possibly|presumably)\s+)?
        (?:(?:used|meant|designed)\s+)?(?:for|to)\s+([^()\n°]+)\)
        (?:\s+rather\s+than\s+(?:[\w'-]+\s+){0,4}(?:thermostats?|controllers?|devices?|room)\b)?
        """#)

    private static let reportedUse = try! NSRegularExpression(pattern: #"""
        (?ix)\h+\(
        (?:(?:also|likely|probably|apparently|possibly|presumably)\s+)?
        (?:(?:is|appears?\s+to\s+be|seems?\s+to\s+be|looks?\s+like)\s+)?
        (?:(?:also|likely|probably|apparently|possibly|presumably)\s+)?
        (?:(?:a|an|the)\s+)?
        ((?:(?!(?:a|an|the|for|to)\s)[\p{L}/'-]+\s+){0,5}(?:controllers?|heaters?|coolers?|pumps?|boilers?|fans?))
        (?:,\s*(?:despite|given|based\s+on)\s+(?:the|its)\s+(?:name|label|settings?))?\)
        """#)

    private static let entry = try! NSRegularExpression(pattern: #"""
        (?ix)(?:^|[,;]|\b(?:and|but|while)\b)\h*(?:(?:[-*+]|\d+[.)])\h+)?
        ([^,\n;]+?)\h*(?:(?<!\d)\p{Pd}|\p{Pd}(?!\d)|:|,(?=\h*[-+]?\d)|\h+(?:reads?|shows?|at|is)\h+)\h*
        (?=[-+]?\d+(?:\.\d+)?\b|(?:in\h+)?(?:heat(?:ing)?|cool(?:ing)?|auto|off|mode|target|set[ -]?point)\b)
        """#)

    private func unsupportedEntry(_ claim: String, text: String, range: NSRange, identifying: Bool) -> Bool? {
        let labels = Self.entry.matches(in: text, range: range).map { normalized((text as NSString).substring(with: $0.range(at: 1))) }
        let setting = #/^(?:target|set[ -]?point|range|reading|temperature|temp|mode|unit|humidity|current)(?:\s|$)/#
        guard let owner = labels.last(where: { !$0.contains(setting) || !exact($0).isEmpty }) else { return nil }
        let rows = exact(owner)
        if rows.isEmpty {
            return labels.contains(where: { !exact($0).isEmpty }) ? true : nil
        }
        return !rows.allSatisfy { Self.supports(claim, row: $0, identifying: identifying) }
    }

    private func checkedAsides(_ text: String) -> String {
        let source = text as NSString
        let whole = NSRange(location: 0, length: source.length)
        let asides = (Self.explanation.matches(in: text, range: whole) + Self.reportedUse.matches(in: text, range: whole))
            .sorted { $0.range.location < $1.range.location }
        guard !asides.isEmpty else { return text }
        let held = NativeServiceDisplay.protectedSpans(text) + Self.quote.matches(in: text, range: whole).map(\.range)
        let claims = Self.claim.matches(in: text, range: whole)
        let breaks = Self.separator.matches(in: text, range: whole)
        var result = text
        for aside in asides.reversed() where !held.contains(where: { NSLocationInRange(aside.range.location, $0) }) {
            let end = claims.last(where: { NSMaxRange($0.range) == aside.range.location })?.range.location ?? aside.range.location
            let start = breaks.last(where: { $0.range.location < end }).map { NSMaxRange($0.range) } ?? 0
            let clause = Self.clause.matches(in: text, range: NSRange(start..<end)).last
            let subject = source.substring(with: NSRange((clause.map { NSMaxRange($0.range) } ?? start)..<end))
            let claim = source.substring(with: aside.range(at: 1))
            let identifying = aside.regularExpression == Self.reportedUse
            let unverified = unsupportedEntry(claim, text: text, range: NSRange(start..<end), identifying: identifying) ??
                (unsupported(claim, subject: subject, location: false, identifying: identifying) != nil)
            if unverified, claim.range(of: Self.uncertain, options: [.regularExpression, .caseInsensitive]) == nil,
               let range = Range(aside.range, in: result) {
                result.removeSubrange(range)
            }
        }
        return result
    }

    private static let reference = try! NSRegularExpression(pattern: #"""
        (?ix)(?:^|\h*[,:\p{Pd}]\h*|\h+(?=(?:and|but|while|however)\h+))
        \h*(?:(?:and|but|while|however)\h+)?(?:(?:like|unlike|as\h+with)\h+[^,\n]+,\h*)?
        (?:it|this|that)\h*$
        """#)
    private static let contrast = try! NSRegularExpression(pattern:
        #"(?i)^,?\h+(?:not|rather than|instead of)\h+(?:(?:a|an|the)\h+)?(?:[\p{L}'-]+\h+){0,3}(?:thermostat|controller|device|room|air|house)\b"#)

    private func devices(in reading: String) -> [Entity] {
        let annotated = reading.replacing(#/\([^()]*\)/#) { $0.output.contains("°") ? " ° " : " " }
        let main = annotated.replacingOccurrences(of: #"(?i),\h*(?:unlike|like|as with|compared (?:to|with))\h+[^,\n]+,"#,
                                                  with: " ", options: .regularExpression)
        let boundary = #/(?i)\h+(?:and|but|while|whereas|yet|however)\h+(?!(?:is\s+)?(?:heating|cooling|set\s+to|in\s+\w+\s+mode)\b)/#
        guard let subject = main.split(separator: boundary).last,
              subject.contains(#/(?i)°|\b(?:thermostat|controller|heat|heating|cooling|device|temperature)\b/#) else { return [] }
        let namePart = subject.prefix { $0 != "°" }
        let text = " " + NativeOnItsOwn.plain(String(namePart)) + " "
        var found = [Entity]()
        var last: Range<String.Index>?
        for row in observed.values {
            for label in [row.name, row.id].compactMap({ $0 }) {
                let name = NativeOnItsOwn.plain(label)
                guard !name.isEmpty, let range = text.range(of: " " + name + " ", options: .backwards) else { continue }
                if let last {
                    if last.upperBound > range.upperBound || (last.upperBound == range.upperBound && last.lowerBound < range.lowerBound) { continue }
                    if last != range { found.removeAll() }
                }
                last = range
                found.append(row)
            }
        }
        return found
    }

    private static let continuation = try! NSRegularExpression(pattern:
        #"(?i)^\h*[,;:\p{Pd}]?\h*(?:and|but|while|whereas)\h+(\p{L})"#)

    private func unsupportedReference(_ prefix: String, start: Int, breaks: [NSTextCheckingResult],
                                      text: String, match: NSTextCheckingResult) -> (NSRange, String)? {
        guard let reference = Self.reference.firstMatch(in: prefix, range: NSRange(prefix.startIndex..., in: prefix)) else { return nil }
        let source = text as NSString
        let from = start + reference.range.location
        let separate = from == start
        let reading: String
        if separate {
            let last = source.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted,
                                               options: .backwards, range: NSRange(0..<start))
            guard last.location != NSNotFound else { return nil }
            let prior = breaks.last(where: { NSMaxRange($0.range) <= last.location }).map { NSMaxRange($0.range) } ?? 0
            reading = source.substring(with: NSRange(prior..<NSMaxRange(last)))
        } else {
            reading = source.substring(with: NSRange(start..<from))
        }
        let rows = devices(in: reading)
        let claim = source.substring(with: match.range(at: 1))
        let words = Self.words(claim)
        let verb = source.substring(with: NSRange(match.range.location..<match.range(at: 1).location))
        let identifying = Self.identifies(verb)
        guard !rows.isEmpty, !words.isEmpty, !rows.allSatisfy({ Self.supports(claim, row: $0, identifying: identifying) }) else { return nil }
        var end = NSMaxRange(match.range)
        if let contrast = Self.contrast.firstMatch(in: text, range: NSRange(end..<source.length)) { end = NSMaxRange(contrast.range) }
        if separate, let join = Self.continuation.firstMatch(in: text, range: NSRange(end..<source.length)) {
            let following = source.substring(with: join.range(at: 1)).uppercased()
            return (NSRange(from..<NSMaxRange(join.range)), String(prefix.prefix { $0.isWhitespace }) + following)
        }
        if separate, source.substring(from: end).hasPrefix(".") { end += 1 }
        return (NSRange(from..<end), "")
    }

    func supported(_ original: String) -> String {
        guard !observed.isEmpty else { return original }
        let text = checkedAsides(original)
        let source = text as NSString
        let whole = NSRange(location: 0, length: source.length)
        let claims = Self.claim.matches(in: text, range: whole)
        guard !claims.isEmpty else { return text }
        let held = NativeServiceDisplay.protectedSpans(text) + Self.quote.matches(in: text, range: whole).map(\.range)
        let breaks = Self.separator.matches(in: text, range: whole)
        var result = text
        for (index, match) in claims.enumerated().reversed() where !held.contains(where: { NSLocationInRange(match.range.location, $0) }) {
            let start = breaks.last(where: { $0.range.location < match.range.location }).map { NSMaxRange($0.range) } ?? 0
            let prefix = source.substring(with: NSRange(start..<match.range.location))
            if let (unsupported, replacement) = unsupportedReference(prefix, start: start, breaks: breaks, text: text, match: match),
               let range = Range(unsupported, in: result) {
                result.replaceSubrange(range, with: replacement)
                continue
            }
            let afterClaim = index == 0 ? start : max(start, NSMaxRange(claims[index - 1].range))
            let clause = Self.clause.matches(in: text, range: NSRange(afterClaim..<match.range.location)).last
            let prior = clause.map { NSMaxRange($0.range) } ?? afterClaim
            let subject = source.substring(with: NSRange(prior..<match.range.location))
            let predicate = source.substring(with: match.range)
            let location = predicate.range(of: #"^(?:is|are)\s+for\s"#, options: [.regularExpression, .caseInsensitive]) != nil
            let verb = source.substring(with: NSRange(match.range.location..<match.range(at: 1).location))
            guard let check = unsupported(source.substring(with: match.range(at: 1)), subject: subject,
                                          location: location, identifying: Self.identifies(verb)),
                  let first = check.subjects.first else { continue }
            let from = prior + first.start
            let end = NSMaxRange(match.range)
            let trailing = Self.following.firstMatch(in: text, range: NSRange(end..<source.length))
            let through = trailing.map { NSMaxRange($0.range) } ?? end
            let trailingText = source.substring(with: NSRange(end..<through))
            if let note = correction(check, trailing: trailingText), let range = Range(NSRange(from..<through), in: result) {
                let head = source.substring(with: NSRange(from..<match.range.location))
                let gap = head.prefix { $0.isWhitespace }
                let lead = head.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("and ") ? "and " : ""
                result.replaceSubrange(range, with: gap + lead + note)
                continue
            }
            if trailing == nil, first.text.contains("°"),
               let tail = prefix.range(of: Self.relative, options: .regularExpression),
               let range = Range(NSRange(start + NSRange(tail, in: prefix).location..<end), in: result) {
                result.removeSubrange(range)
                continue
            }
            let isolated = from == start && (end == source.length || source.substring(with: NSRange(location: end, length: 1)) == ".")
                && !prefix.contains(where: \.isNumber) && prefix.range(of: #"\b(?:and|or|with|also)\b"#, options: [.regularExpression, .caseInsensitive]) == nil
            if isolated, let range = Range(NSRange(start..<min(source.length, end + 1)), in: result) {
                result.removeSubrange(range)
            } else if let range = Range(match.range, in: result) {
                let plural = check.subjects.count > 1 || first.text.range(of: #"\b(?:controllers|thermostats|units|devices)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
                result.replaceSubrange(range, with: plural ? "appear in the readings" : "appears in the readings")
            }
        }
        guard result != text else { return text }
        let clean = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "I couldn’t verify what the equipment controls." : clean
    }
}
