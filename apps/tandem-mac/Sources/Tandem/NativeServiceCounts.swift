import Foundation

struct NativeServiceCounts {
    static func history(_ original: [NativeTaskGenerationMessage], taskID: String, snapshot: NativeTaskPlainJSON?,
                        checkpoint: NativeCompanionCheckpoint, store: NativeTheseusStateStore, tools: [NativeToolDefinition], requireEvidence: Bool = false) -> [NativeTaskGenerationMessage] {
        let steps = checkpoint.steps ?? []
        guard steps.contains(where: { $0.lookup == true && NativeMCPServerConfiguration.isServiceTool($0.tool) }),
              let revision = checkpoint.historyRevision, case .number(let p) = snapshot?.value.field("position"),
              let count = Int(exactly: p), count > 0,
              let events = try? store.evidence(taskID: taskID, revision: revision, range: 0..<count) else { return requireEvidence ? [] : original }
        let available = Dictionary(tools.filter { $0.effect == .read && $0.readingSource != nil }.map { ($0.name, $0) },
                                   uniquingKeysWith: { first, _ in first })
        var calls = [Double: NativeChatToolCall]()
        var messages = [NativeTaskGenerationMessage]()
        for event in events {
            let data = event.value.field("data")
            if event.value.field("type") == .string("tool/call"),
               case .number(let seq) = event.value.field("seq"), let id = data.field("callId").stringValue,
               let name = data.field("name").stringValue, let tool = available[name],
               let arguments = data.field("arguments").stringValue, let fields = NativeToolActivityText.fields(arguments),
               let fingerprint = NativeRunStep.fingerprint(fields),
               steps.contains(where: { $0.lookup == true && $0.tool == tool.id && $0.call == fingerprint }) {
                calls[seq] = NativeChatToolCall(id: id, name: name, arguments: arguments)
            }
            let message = data.field("message")
            guard event.value.field("type") == .string("tool/result"),
                  case .number(let seq) = event.value.field("sourceEventSeqs").arrayValue?.first,
                  let call = calls.removeValue(forKey: seq), message.field("toolCallId") == .string(call.id),
                  let text = message.field("content").arrayValue?.first?.field("text").stringValue else { continue }
            messages.append(.init(role: "assistant", content: "", toolCalls: [call]))
            messages.append(.init(role: "tool", content: text, toolCallID: call.id))
        }
        return messages + checkpoint.transcript
    }

    private typealias Entity = NativeServiceEvidence.Entity
    private var sources = [String: [String: Entity]]()
    private var listed = [String: Set<String>]()
    private var requested = [String: Set<String>]()

    func directoryRows(_ source: String) -> [NativeServiceEvidence.Entity]? {
        guard requested.isEmpty, sources.keys.allSatisfy({ $0 == source }) else { return nil }
        return Array(sources[source, default: [:]].values)
    }

    mutating func observeRequest(_ fields: [String: NativeJSONValue], source: String?) {
        guard let source, let value = fields["entity_id"] else { return }
        for id in (value.arrayValue ?? [value]).compactMap(\.stringValue) where id.hasPrefix("climate.") && NativeServiceDisplay.identifier(id) {
            requested[source, default: []].insert(id)
        }
    }

    mutating func observe(_ row: NativeServiceEvidence.Entity, source: String, searched: Bool = false) {
        guard NativeServiceDisplay.identifier(row.id) else { return }
        if searched && row.directoryMatch { listed[source, default: []].insert(row.id) }
        var current = row
        if let prior = sources[source]?[row.id] {
            if current.name == nil { current.name = prior.name }
            if current.directoryMatch {
                if current.members.isEmpty && current.group != false { current.members = prior.members }
                if prior.directReading, current.readings["current_temperature"] == nil,
                   current.state != "unavailable", current.state != "unknown" {
                    current.directReading = true
                    for key in ["current_temperature", "temperature_unit", "unit_of_measurement"] {
                        current.readings[key] = prior.readings[key]
                    }
                }
            }
        }
        sources[source, default: [:]][row.id] = current
    }

    static func mentionsCounts(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(?:\d+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|\w+teen|\w+ty|hundred)\b"#, options: .regularExpression) != nil
    }

    private static func groupScope(_ request: String) -> Bool? {
        let normalized = request.lowercased().replacingOccurrences(of: "’", with: "'")
        let words = normalized.matches(of: #/[\w']+|[.,;?!]/#).map(\.output)
        var intent: Bool?
        var included: Bool?
        for (i, word) in words.enumerated() {
            switch word {
            case "include", "includes", "including", "included", "count", "counting", "counted", "add", "adding", "added", "plus", "with":
                let before = words[..<i].last ?? ""
                intent = !before.hasSuffix("n't") && !["not", "never", "without", "avoid"].contains(before)
            case "exclude", "excludes", "excluding", "excluded", "without", "skip", "omit", "except":
                intent = false
            case "group", "groups":
                let next = words[(i + 1)...]
                let clause = next.prefix { ![".", ",", ";", "?", "!", "and", "but"].contains($0) }
                let verbs = next.prefix { ["is", "are", "was", "were", "should", "be", "also", "not"].contains($0) }
                if let field = next.first, ["name", "names", "status", "state", "label", "id", "identifier", "members", "membership"].contains(field) {
                    intent = nil
                    continue
                }
                if clause.contains(where: { ["separately", "separate", "apart"].contains($0) }) {
                    included = false
                } else if let verb = next.dropFirst(verbs.count).first, ["included", "counted", "excluded"].contains(verb) {
                    included = verb != "excluded" && !verbs.contains("not")
                } else if let intent {
                    included = intent
                }
                intent = nil
            case ".", ",", ";", "?", "!", "but", "in", "by", "from", "of", "for", "excepting",
                 "report", "show", "list", "describe", "give", "separate", "separately", "apart":
                intent = nil
            default: break
            }
        }
        return included
    }

    private struct Claim {
        let phrase: String
        let match: NSTextCheckingResult

        func field(_ index: Int) -> String {
            guard let span = Range(match.range(at: index), in: phrase) else { return "" }
            return String(phrase[span])
        }

        var paired: Bool { !field(7).isEmpty }
        var named: Bool { !field(4).isEmpty || !field(1).allSatisfy(\.isWhitespace) }
        var byName: Bool { field(4).contains(#/(?i)\bwith\b/#) }
        var parts: [(Int, String)] {
            let first = (3, field(6).lowercased())
            return paired ? [first, (7, field(10).lowercased())] : [first]
        }
    }

    private struct Scope {
        let kind: String
        let rows: [Entity]
        let groups: [Entity]
        let individuals: [Entity]
        let complete: Bool
        let subject: Set<String>
        let label: String
        let matched: Bool

        var partialMembership: (members: [Entity], others: [Entity])? {
            guard !complete, !groups.isEmpty else { return nil }
            let groupIDs = Set(groups.map(\.id))
            let ids = Set(groups.flatMap(\.members)).subtracting(groupIDs)
            let members = individuals.filter { ids.contains($0.id) }
            let others = rows.filter { !groupIDs.contains($0.id) && !ids.contains($0.id) }
            return (members, others)
        }

        var membershipNote: String {
            guard let (members, others) = partialMembership else { return "I couldn’t verify which entries were groups." }
            func memberStates(_ ids: [String]) -> String? {
                let subjects = Set(ids).subtracting(groups.map(\.id))
                let observed = members.filter { subjects.contains($0.id) }
                return NativeServiceCounts.summary(observed, noun: subjects.count == 1 ? "member" : "members", members: subjects.count)
            }
            let labels = groups.map { entry -> String in
                guard let name = entry.name, !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || " '-".contains($0) }) else {
                    return "group"
                }
                return name + (name.lowercased().hasSuffix(" group") ? "" : " group")
            }
            var details = [String]()
            if Set(labels.map(NativeOnItsOwn.plain)).count == groups.count {
                for (group, label) in zip(groups, labels).sorted(by: { $0.1 < $1.1 }) {
                    if let state = group.state, state == "on" || state == "off" {
                        details.append("The \(label) is \(state).")
                    } else {
                        details.append("I couldn’t verify whether the \(label) is on.")
                    }
                    if group.members.isEmpty {
                        details.append("I couldn’t verify the members of the \(label).")
                    } else if let states = memberStates(group.members) {
                        details.append(states)
                    }
                }
            } else {
                if let states = NativeServiceCounts.summary(groups, noun: "groups") { details.append(states) }
                if let states = memberStates(groups.flatMap(\.members)) { details.append(states) }
            }
            if let extra = NativeServiceCounts.summary(others, noun: others.count == 1 ? "other match" : "other matches") {
                details.append(extra)
            }
            if others.contains(where: { $0.group == nil }) {
                details.append(others.count == 1 ? "I couldn’t verify whether that match is a group." :
                    "I couldn’t verify which other matches are groups.")
            }
            return details.joined(separator: " ")
        }

        func listing(_ noun: String) -> String {
            guard let span = noun.range(of: #"\s*\([^()]*\)"#, options: .regularExpression) else { return noun }
            func labels(_ rows: [Entity]) -> Set<String> {
                Set(rows.flatMap { row in [row.name, row.id].compactMap { $0?.lowercased() } })
            }
            let list = String(noun[span]).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "()")))
            let parts = list.replacingOccurrences(of: #"(?i)^including\s+"#, with: "", options: .regularExpression)
                .split(separator: #/(?i)\s*(?:,\s*(?:and\s+)?|\s+(?:and|&)\s+)\s*/#).map(String.init)
            let excluded = labels(groups)
            guard parts.contains(where: { excluded.contains($0.lowercased()) }) else { return noun }
            let members = labels(individuals)
            let examples = parts.filter { members.contains($0.lowercased()) && !excluded.contains($0.lowercased()) }
            let kept = examples.isEmpty ? "" : " (including " + examples.formatted(.list(type: .and)) + ")"
            return noun.replacingCharacters(in: span, with: kept)
        }
    }

    private func scope(_ request: String) -> Scope? {
        let words = NativeOnItsOwn.tokens(request)
        let terms = Set(words)
        let scopes = sources.values.flatMap { rows in
            Dictionary(grouping: rows.values, by: { String($0.id.prefix { $0 != "." }) }).filter { kind, _ in
                terms.contains(kind) || terms.contains(kind + "s") || terms.contains(kind + "es")
            }
        }
        guard scopes.count == 1, let (kind, results) = scopes.first,
              let index = words.firstIndex(where: { $0 == kind || $0 == kind + "s" || $0 == kind + "es" }) else { return nil }
        let boundary: Set<String> = ["the", "my", "our", "a", "an", "these", "those", "all", "any", "what", "which", "how", "many",
                                     "individual", "each", "of", "in", "for", "count", "check", "show", "list", "are", "is", "on", "off",
                                     "that", "and", "or", "group", "including", "excluding", "right", "currently", "now", "please",
                                     "no", "not", "never", "without"]
        var subject = Set(words[..<index].reversed().prefix { !boundary.contains($0) })
        let after = words[(index + 1)...]
        if after.first == "in" {
            let place = after.dropFirst().drop(while: { ["the", "my", "our"].contains($0) })
            subject.formUnion(place.prefix { !boundary.contains($0) })
        }
        let named = results.filter { subject.isSubset(of: NativeOnItsOwn.tokens(($0.name ?? "") + " " + $0.id)) }
        let matching = Set(named.map(\.id))
        let included = matching.union(named.flatMap(\.members))
        let selected = results.filter { included.contains($0.id) || (!$0.members.isEmpty && matching.isSuperset(of: $0.members)) }
        let rows = selected.isEmpty ? results : selected
        let groups = rows.filter { $0.group == true || ($0.group == nil && !$0.members.isEmpty) }
        let members = Set(groups.flatMap(\.members))
        let individuals = rows.filter { $0.members.isEmpty && $0.group != true }
        let complete = !individuals.isEmpty && members.isSubset(of: Set(rows.map(\.id))) &&
            individuals.count + groups.count == rows.count && (rows.allSatisfy { $0.group != nil } ||
            (!members.isEmpty && members == Set(individuals.map(\.id)) && groups.allSatisfy { !$0.members.isEmpty }))
        let label = words.filter(subject.contains).joined(separator: " ")
        return Scope(kind: kind, rows: rows, groups: groups, individuals: individuals, complete: complete,
                     subject: subject, label: label, matched: !selected.isEmpty)
    }

    private func scopes(_ request: String, answering: Bool = false) -> [Scope] {
        let clauses = request.split(separator: #/(?i)[.?!;\n]+|\s+and\s+(?=(?:are|is|what|which|how|check|show|list)\b)/#)
        var found = [Scope]()
        for clause in clauses {
            if answering {
                let terms = Set(NativeOnItsOwn.tokens(String(clause)))
                guard !terms.isDisjoint(with: ["on", "off", "state", "status"]),
                      !terms.isDisjoint(with: ["are", "is", "what", "which", "how", "count", "check", "show", "list"]) else { continue }
            }
            guard let item = scope(String(clause)), !found.contains(where: { $0.kind == item.kind && $0.subject == item.subject }) else { continue }
            found.append(item)
        }
        return found.filter { item in
            !item.subject.isEmpty || !found.contains { $0.kind == item.kind && !$0.subject.isEmpty }
        }
    }

    private func area(_ request: String, forLookup: Bool = false) -> (source: String, scope: Scope, entry: Entity)? {
        guard sources.count == 1, let source = sources.keys.first,
              request == NativeTurnToolAuthority.literalMask(request),
              let scope = scope(request), scope.matched, !scope.label.isEmpty, scope.rows.count > 1,
              scope.kind == "light", let listed = listed[source], scope.rows.allSatisfy({ listed.contains($0.id) }),
              Self.groupScope(request) != true else { return nil }
        let terms = Set(NativeOnItsOwn.tokens(request))
        let framing: Set<String> = ["are", "is", "the", "my", "our", "any", "all", "of", "on", "off", "in", "light", "lights",
                                    "current", "currently", "right", "now", "what", "status", "state", "check", "please", "which",
                                    "how", "many", "count", "number", "individual"]
        let qualifiers: Set<String> = ["search", "results", "directory", "list", "only", "use", "using", "just", "from", "entries",
                                       "do", "not", "look", "up", "anything", "else", "another", "call", "make", "any", "read", "again"]
        let extra = terms.subtracting(framing).subtracting(scope.subject)
        guard !terms.isDisjoint(with: ["on", "off", "status", "state"]),
              forLookup ? extra.isEmpty && !request.contains(#/[.!?;]\s+\S|\n/#) : extra.isSubset(of: qualifiers),
              scope.subject.isDisjoint(with: ["without", "not", "skip", "no", "avoid", "never", "except", "only", "don't", "and", "or"]) else { return nil }
        let subject = NativeOnItsOwn.tokens(scope.label)
        let entries = scope.rows.filter { row in
            let label = NativeOnItsOwn.tokens(row.name ?? NativeServiceDisplay.label(row.id))
            return label == subject || label == subject + [scope.kind + "s"]
        }
        guard entries.count == 1, let entry = entries.first else { return nil }
        return (source, scope, entry)
    }

    func completeLighting(for request: String, coverage: NativeServiceLighting, next: [NativeChatToolCall],
                          tools: [NativeToolDefinition], steps: [NativeRunStep]) -> String? {
        guard let (source, scope, entry) = area(request, forLookup: true),
              scope.complete, scope.groups.count == 1, entry.directReading, entry.group != false,
              !entry.members.isEmpty, entry.members.count == scope.individuals.count,
              Set(entry.members) == Set(scope.individuals.map(\.id)),
              coverage.redundant(next, tools: tools, steps: steps, service: source, area: scope.label,
                                 expected: Set(scope.rows.map(\.id))) else { return nil }
        return verifiedAnswer(for: request)
    }

    func candidate(for request: String) -> (String, String)? {
        guard let (source, scope, entry) = area(request, forLookup: true), !scope.complete,
              entry.directoryMatch, entry.members.isEmpty, entry.group == nil else { return nil }
        return (source, entry.id)
    }

    func verifiedAnswer(for request: String, draft: String? = nil, temperature: NativeServiceTemperature? = nil) -> String? {
        if let target = temperature ?? NativeServiceTemperature(request, previous: nil) {
            guard !requested.isEmpty || target.needsDirectory else { return nil }
            let matches = sources.flatMap { source, rows in rows.values.filter(target.matches).map { (source, $0) } }
            if matches.count > 1 {
                guard let draft else { return nil }
                if draft.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") && !draft.contains(where: \.isNumber) { return nil }
                return "Which thermostat should I check?"
            }
            let unsupported = draft.map {
                target.uncertainFilter || Self.mentionsCounts($0) || (target.needsDirectory && $0.contains(#/(?i)\b(?:I['’]ll|let me|I will|I['’]m going to|I['’]m checking)\b/#))
            } == true
                ? "I couldn’t verify the current temperature from that thermostat." : nil
            guard let (source, row) = matches.first, requested[source]?.contains(row.id) == true else { return unsupported }
            let others = sources[source]?.values.filter { $0.id != row.id } ?? []
            guard let measured = NativeServiceTemperature.measured(row, answer: draft, others: others) else { return unsupported }
            guard row.directReading else { return target.needsDirectory ? unsupported : nil }
            return measured == draft ? nil : measured
        }
        guard let (_, scope, entry) = area(request),
              let answer = reading(scope, request: request, distinct: false) else { return nil }
        var text = answer.text
        if scope.complete && !entry.members.isEmpty, let state = entry.state, state == "on" || state == "off" {
            text += " The \(scope.label.capitalized) group is \(state)."
        }
        func list(_ rows: [Entity], label: String? = nil) {
            for state in ["on", "off"] {
                let names = rows.filter { $0.state == state }.compactMap(\.name).filter {
                    !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || " '-".contains($0) }
                }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                let title = label.map { $0 + " " + state } ?? state.capitalized
                if !names.isEmpty { text += "\n\n\(title): " + names.formatted(.list(type: .and)) + "." }
            }
        }
        if let split = scope.partialMembership {
            list(split.members, label: "Members")
            list(split.others, label: "Other matches")
        } else {
            list(scope.complete ? scope.individuals : scope.rows)
        }
        return text
    }

    struct Status {
        let readings: [Reading]
        var text: String { readings.map(\.text).joined(separator: " ") }

        func includingAnswer(_ reply: String) -> String {
            let protected = NativeServiceDisplay.protectedSpans(reply)
            var remainder = reply
            reply.enumerateSubstrings(in: reply.startIndex..<reply.endIndex, options: [.bySentences, .reverse]) { sentence, range, _, _ in
                guard let sentence, !protected.contains(where: { NSIntersectionRange($0, NSRange(range, in: reply)).length > 0 }) else { return }
                let separator = #/(?i);\s*|,\s*(?:but|while|whereas)\s+|,?\s+(?:but|while|whereas|and)\s+(?=(?:a|an|i|we|nothing|the|my|our|they|it|all|every|[\w ]+ (?:is|are|was|were|failed))\b)/#
                let parts = sentence.split(separator: separator).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                let kept = parts.compactMap { clause -> String? in
                    for reading in readings {
                        if let named = reading.namedState(clause) { return named }
                        if reading.covers(clause) { return nil }
                    }
                    return clause
                }
                guard kept != parts else { return }
                let result = kept.map { clause in
                    clause.prefix(1).uppercased() + clause.dropFirst() + (clause.last?.isPunctuation == true ? "" : ".")
                }
                let gap = String(sentence.reversed().prefix(while: \.isWhitespace).reversed())
                remainder.replaceSubrange(range, with: result.isEmpty ? "" : result.joined(separator: " ") + gap)
            }
            let clean = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? text : NativeReplyMatch.added(clean, to: text)
        }
    }

    struct Reading {
        let text: String
        let subject: Set<String>
        let kind: String
        let distinct: Bool
        let named: [String: String]

        func namedState(_ clause: String) -> String? {
            let observation = #/(?i)^(.+?)\s*(?:\s+(?:is|was|reads?|shows?|reports?)\s+|:\s*)(?:(?:currently|still|now)\s+)?(on|off)\b/#
            guard let match = clause.firstMatch(of: observation),
                  let state = named[NativeOnItsOwn.plain(String(match.1))] else { return nil }
            guard state == "on" || state == "off" else { return "I couldn’t verify the state of \(match.1)." }
            if state == match.2.lowercased(), clause[match.range.upperBound...].allSatisfy({ $0.isPunctuation || $0.isWhitespace }) { return clause }
            return "\(match.1) is \(state)."
        }

        func covers(_ clause: String) -> Bool {
            if clause == "I couldn’t verify which entries were groups." && text.contains(clause) { return true }
            let phrase = clause.lowercased()
                .replacingOccurrences(of: #"\([^()]*\)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^(?:i|we)\s+(?:couldn['’]t|can['’]t|cannot|could not)\s+(?:verify|confirm|tell|determine)\s+(?:if|whether)\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^(?:as of|at)\s+\d+(?::\d+)?\s*(?:am|pm)?[,\s]+"#, with: "", options: .regularExpression)
            guard !phrase.contains(#/\b(?:i|we)\s+(?:switched|turned)\b/#) else { return false }
            let tokens = NativeOnItsOwn.tokens(phrase)
            let head = tokens.prefix { $0 != "on" && $0 != "off" }
            let counted = NativeServiceCounts.mentionsCounts(head.joined(separator: " "))
            var words = Set(head)
            if let noun = head.firstIndex(of: kind), let next = head[(noun + 1)...].first, Int(next) != nil { return false }
            if let place = phrase.firstMatch(of: #/\b(?:on|off)\s+in\s+(?:(?:the|my|our)\s+)?(?!the last|last|past)([\w ]+?)(?=[,.!?]|$|\s+(?:as|since|now|at|right|and)\b)/#) {
                words.formUnion(NativeOnItsOwn.tokens(String(place.1)))
            }
            let named = !words.isDisjoint(with: [kind, kind + "s", kind + "es", "entities", "entry", "entries"])
            let implicit = !distinct && (counted || !words.isDisjoint(with: ["they", "all", "every", "none"]))
            guard (named || implicit), head.count != tokens.count || (named && counted) else { return false }
            let grammar: Set<String> = [kind, kind + "s", kind + "es", "the", "a", "an", "my", "our", "in", "of", "them", "there",
                                        "all", "every", "each", "none", "no", "yes", "any", "some", "both", "they", "are", "is", "were", "was",
                                        "individual", "matching", "entities", "entry", "entries", "currently", "now", "still", "as", "reported",
                                        "show", "shows", "read", "reads", "remain", "remains", "i", "we", "found", "counted", "see", "not",
                                        "switched", "turned", "have", "has", "been", "report", "reports", "right", "today", "only"]
            let names = words.subtracting(grammar).filter { !NativeServiceCounts.mentionsCounts($0) }
            if !named { return implicit && names.isEmpty }
            return names == subject || (!distinct && names.isEmpty)
        }
    }

    func status(for request: String) -> Status? {
        let requested = scopes(request, answering: true)
        let readings = requested.compactMap { reading($0, request: request, distinct: requested.count > 1) }
        return readings.isEmpty ? nil : Status(readings: readings)
    }

    private static func summary(_ rows: [Entity], noun: String, members: Int? = nil) -> String? {
        let on = rows.count { $0.state == "on" }
        let off = rows.count { $0.state == "off" }
        let count = members ?? rows.count
        if on + off == 0 {
            guard members != nil, count > 0 else { return nil }
            return count == 1 ? "I couldn’t verify the member’s state." : "I couldn’t verify the states of the \(count) members."
        }
        if on == count || off == count {
            let state = on == 0 ? "off" : "on"
            return count == 1 ? "One \(noun) is \(state)." : "All \(count) \(noun) are \(state)."
        }
        let tallies = [(on, "on"), (off, "off")].compactMap { count, state in
            count > 0 ? "\(count) \(count == 1 ? "is" : "are") \(state)" : nil
        }
        var result = "Of the \(count) \(noun), " + tallies.joined(separator: " and ") + "."
        let unknown = count - on - off
        if unknown > 0 {
            if members == nil { result += " I couldn’t verify the rest." }
            else if unknown == 1 { result += " I couldn’t verify one member’s state." }
            else { result += " I couldn’t verify the states of \(unknown) members." }
        }
        return result
    }

    private func reading(_ scope: Scope, request: String, distinct: Bool) -> Reading? {
        guard scope.matched else { return nil }
        let individual = scope.complete && Self.groupScope(request) != true
        let rows = individual ? scope.individuals : scope.rows
        let plural = scope.kind.hasSuffix("ch") || scope.kind.hasSuffix("s") ? scope.kind + "es" : scope.kind + "s"
        let label = distinct && !scope.label.isEmpty ? scope.label + " " : ""
        let noun = individual ? "individual " + label + (rows.count == 1 ? scope.kind : plural)
                              : "matching " + label + (rows.count == 1 ? "entry" : "entries")
        guard var result = Self.summary(rows, noun: noun) else { return nil }
        if !scope.complete { result += " " + scope.membershipNote }
        let labels = Dictionary(grouping: scope.rows, by: { NativeOnItsOwn.plain($0.name ?? "") })
        let named = labels.filter { !$0.key.isEmpty && $0.value.count == 1 }.mapValues { $0[0].state ?? "unknown" }
        return Reading(text: result, subject: scope.subject, kind: scope.kind, distinct: distinct, named: named)
    }

    func checked(_ text: String, request: String) -> String {
        guard !sources.isEmpty, Self.mentionsCounts(text) else { return text }
        let requested = scopes(request)
        return requested.reduce(text) { checked($0, request: request, scope: $1, distinct: requested.count > 1) }
    }

    private func checked(_ text: String, request: String, scope: Scope, distinct: Bool) -> String {
        guard scope.rows.count > 1 else { return text }
        let (kind, rows, groups, individuals, complete) = (scope.kind, scope.rows, scope.groups, scope.individuals, scope.complete)
        guard !groups.isEmpty || rows.contains(where: { $0.directoryMatch && $0.group == nil }) else { return text }
        guard rows.allSatisfy({ $0.state == "on" || $0.state == "off" }) else { return text }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        func number(_ value: Int) -> String { formatter.string(from: NSNumber(value: value)) ?? String(value) }
        let qualifier = scope.subject.union(["individual"]).sorted().joined(separator: "|")
        let noun = #"(?:(?:\#(qualifier))\s+)*\#(kind)(?:es|s)?\b"#
        let on = rows.count { $0.state == "on" }
        let off = rows.count - on
        let numbers = Set([rows.count, on, off]).sorted().flatMap { [String($0), number($0)] }.joined(separator: "|")
        let label = #"(\s*(?:\#(noun)\s*[:,-]\s*)?)"#
        let opening = #"((?:(?:yes|no)\s*[,:\p{Pd}]\s*)?(?:(?:there (?:are|is)|I (?:found|counted|see)|all)\s+)?)"#
        let subject = #"(?:\#(qualifier))(?:\s+(?:\#(qualifier)))*"#
        let byName = #"\s+with\s+["'“‘]?\#(subject)["'”’]?\s+in\s+(?:their|the)\s+names?"#
        let place = #"(?:\s+in\s+(?:the\s+)?\#(subject)|\#(byName))?"#
        let detail = #"(?:\s*\([^()]*\))?"#
        let together = #"(?:,?\s+and\s+(?:every one|each|all)(?: of them)?)?"#
        let part = #"(\#(numbers))(\s+\#(noun)\#(place)\#(detail))?(?:(\#(together)\s+(?:(?:are|is|currently|show|as|switched|turned)\s+)*)(on|off)\b)?"#
        let join = #"\s*(?:,?\s*and|,|&)\s*"#
        let excluding = #"(?:\s*,?\s+(?:excluding|except|without|not including|not counting)\s+[\w\s'"-]*groups?)?"#
        let shape = #"(?i)^\#(label)\#(opening)\#(part)(?:\#(join)\#(part))?\#(excluding)(\s*:\s+.+)?\s*$"#
        guard let totals = try? NSRegularExpression(pattern: shape) else { return text }
        let held = NativeServiceDisplay.protectedSpans(text)
        let sentences = try! NSRegularExpression(pattern: #"(?:[^.!?;\n]|(?<=\d)\.(?=\d))+"#)
        let source = text as NSString
        var result = text
        var unsure = false
        let clauses = sentences.matches(in: text, range: NSRange(location: 0, length: source.length))
        let claims = clauses.map { clause -> Claim? in
            guard !held.contains(where: { NSIntersectionRange($0, clause.range).length > 0 }),
                  let range = Range(clause.range, in: text), !text[range.upperBound...].hasPrefix("?") else { return nil }
            let phrase = source.substring(with: clause.range)
            guard let match = totals.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase)) else { return nil }
            let claim = Claim(phrase: phrase, match: match)
            if !claim.field(11).isEmpty && !claim.byName { return nil }
            let subjects = [claim.field(1), claim.field(4), claim.field(8)].joined(separator: " ")
                .replacingOccurrences(of: #"\([^()]*\)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "'", with: "")
            let names = Set(NativeOnItsOwn.tokens(subjects)).subtracting([kind, kind + "s", kind + "es", "in", "the", "individual",
                                                                           "with", "their", "name", "names"])
            guard names == scope.subject || (!distinct && names.isEmpty) else { return nil }
            if claim.paired {
                guard Set(claim.parts.map(\.1)) == ["on", "off"] else { return nil }
            } else if !claim.named && claim.field(6).isEmpty { return nil }
            guard claim.parts.allSatisfy({ index, state in
                let all = rows.count { state.isEmpty || $0.state == state }
                return claim.field(index) == String(all) || claim.field(index).lowercased() == number(all)
            }) else { return nil }
            return claim
        }
        func explainsTotal(_ index: Int, states: Set<String>) -> Bool {
            guard clauses.indices.contains(index),
                  !held.contains(where: { NSIntersectionRange($0, clauses[index].range).length > 0 }) else { return false }
            let detail = source.substring(with: clauses[index].range)
            guard detail.contains(#/(?i)\bgroups?\b/#) else { return false }
            if let included = Self.groupScope(detail) { return included }
            guard complete, !detail.contains(#/(?i)\b(?:no|never|not|without|except)\b|n['’]t\b/#) else { return false }
            func amount(_ count: Int) -> String { "(?:\(count)|\(number(count)))" }
            return states.contains { state in
                let contributors = groups.count { state.isEmpty || $0.state == state }
                guard contributors > 0 else { return false }
                let members = individuals.count { state.isEmpty || $0.state == state }
                let whole = amount(contributors + members)
                let reference = #"(?:\s+of\s+(?:them|these|those|(?:the|these|those)\s+\#(whole)(?:\s+\#(noun))?))?"#
                let note = #"(?:\s*\([^()]*\)|\s+(?:of|with|containing|comprising)\s+[\w'-]+\s+(?:\#(noun)|members?|devices?))?"#
                let group = #"(?:(?!(?:and|plus|in|of|from|members?)\b)[\w'-]+\s+)*groups?\#(note)"#
                let count = amount(contributors) + reference
                let isOne = #"\#(count)\s+(?:is|are)\s+\#(group)|\#(group)\s+(?:is|are)\s+\#(count)"#
                let share = #"(?:\s+(?:is|are))?\s+"#
                let groupPart = count + share + group
                let memberPart = amount(members) + share + #"(?:\#(noun)|individuals?|members?)"#
                let plus = #"\s*(?:,?\s*and|,|\+|plus|&)\s*"#
                let split = groupPart + plus + memberPart + "|" + memberPart + plus + groupPart
                let pattern = #"(?i)^\s*(?:\#(isOne)|\#(split))\s*$"#
                return detail.range(of: pattern, options: .regularExpression) != nil
            }
        }
        let inclusive = Self.groupScope(request) == true
        var end = claims.count
        while end > 0 {
            let upper = end
            end -= 1
            guard claims[end] != nil else { continue }
            while end > 0 && claims[end - 1] != nil { end -= 1 }
            let run = end..<upper
            var states = Set(claims[run].compactMap { $0 }.flatMap { $0.parts.map(\.1) })
            let both = states.contains("on") && states.contains("off")
            if both { states.insert("") }
            let withGroup = inclusive || explainsTotal(end - 1, states: states) || explainsTotal(upper, states: states)
            for i in run.reversed() {
                guard let claim = claims[i], claim.named || both,
                      let range = Range(clauses[i].range, in: result) else { continue }
                let phrase = claim.phrase
                if !scope.matched {
                    guard scope.subject.isSubset(of: NativeOnItsOwn.tokens(phrase)) else { continue }
                    let label = scope.label.isEmpty ? "that count" : "the \(scope.label) count"
                    result.replaceSubrange(range, with: phrase.prefix(while: \.isWhitespace) + "I couldn’t verify " + label)
                    continue
                }
                let field = claim.field
                let individual = phrase.contains(#/(?i)\bindividuals?\b/#) || Self.groupScope(phrase) == false
                if claim.byName, !claim.paired, !individual,
                   field(3) == String(rows.count) || field(3).lowercased() == number(rows.count) {
                    let plural = kind.hasSuffix("ch") || kind.hasSuffix("s") ? kind + "es" : kind + "s"
                    let members = "\(individuals.count) individual \(individuals.count == 1 ? kind : plural)"
                    let group = "\(groups.count) \(groups.count == 1 ? "group" : "groups")"
                    let breakdown = complete ? " (\(members) and \(group))" : ""
                    let named = field(4).replacingOccurrences(of: #"(?i)^\s+\#(noun)"#, with: " matching entries", options: .regularExpression)
                    let counted = [field(1), field(2), field(3), named, breakdown, field(5), field(6), field(11)]
                    result.replaceSubrange(range, with: counted.joined())
                    unsure = unsure || !complete
                    continue
                }
                if !individual && (withGroup || (complete && Self.groupScope(phrase) == true)) { continue }
                let match = claim.match
                if !complete {
                    let entry = field(3) == "1" || field(3).lowercased() == "one" ? " matching entry" : " matching entries"
                    let label = field(4).replacingOccurrences(of: #"(?i)^\s+\#(noun)"#, with: entry, options: .regularExpression)
                    let counts = claim.paired ? "Of the \(rows.count) matching entries, \(on) are on and \(off) are off" :
                        field(2) + field(3) + (label.isEmpty ? entry : label) + field(5) + field(6)
                    result.replaceSubrange(range, with: field(1) + counts)
                    unsure = true
                    continue
                }
                var changed = phrase
                for (index, state) in claim.parts.reversed() {
                    let actual = individuals.count { state.isEmpty || $0.state == state }
                    let original = field(index)
                    guard original != String(actual), original.lowercased() != number(actual),
                          let digits = Range(match.range(at: index), in: changed) else { continue }
                    let subjectText = field(index + 1)
                    let verb = field(index + 2)
                    let end = changed.index(digits.upperBound, offsetBy: subjectText.count + verb.count)
                    let spelled = actual == 0 && !subjectText.isEmpty ? "no" : number(actual)
                    let value = Int(original) == nil ? spelled : String(actual)
                    let fixed = original.first?.isUppercase == true ? value.prefix(1).uppercased() + value.dropFirst() : value
                    let plural = kind.hasSuffix("ch") || kind.hasSuffix("s") ? kind + "es" : kind + "s"
                    let subject = subjectText.replacingOccurrences(of: #"(?i)^(\s+(?:(?:\#(qualifier))\s+)*)\#(kind)(?:es|s)?\b"#,
                                                                  with: "$1" + (actual == 1 ? kind : plural), options: .regularExpression)
                    func agree(_ verb: String) -> String {
                        guard !verb.contains(#/(?i)\b(?:every|each|all)\b/#) else { return verb }
                        return verb.replacingOccurrences(of: #"\b(?:is|are)\b"#, with: actual == 1 ? "is" : "are", options: .regularExpression)
                    }
                    changed.replaceSubrange(digits.lowerBound..<end, with: fixed + scope.listing(subject) + agree(verb))
                    if index == 3, let intro = Range(match.range(at: 2), in: changed) {
                        changed.replaceSubrange(intro, with: agree(field(2)))
                    }
                }
                if changed != phrase { result.replaceSubrange(range, with: changed) }
            }
        }
        if unsure { result += " " + scope.membershipNote }
        return result
    }
}
