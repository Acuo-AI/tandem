import Foundation

struct NativeServiceCounts {
    static func history(_ original: [NativeTaskGenerationMessage], taskID: String, snapshot: NativeTaskPlainJSON?,
                        checkpoint: NativeCompanionCheckpoint, store: NativeTheseusStateStore, tools: [NativeToolDefinition]) -> [NativeTaskGenerationMessage] {
        let steps = checkpoint.steps ?? []
        guard steps.contains(where: { $0.lookup == true && NativeMCPServerConfiguration.isServiceTool($0.tool) }),
              let revision = checkpoint.historyRevision, case .number(let p) = snapshot?.value.field("position"),
              let count = Int(exactly: p), count > 0,
              let events = try? store.evidence(taskID: taskID, revision: revision, range: 0..<count) else { return original }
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

    mutating func observe(_ row: NativeServiceEvidence.Entity, source: String) {
        guard NativeServiceDisplay.identifier(row.id) else { return }
        sources[source, default: [:]][row.id] = row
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
        var parts: [(Int, String)] {
            let first = (3, field(6).lowercased())
            return paired ? [first, (7, field(10).lowercased())] : [first]
        }
    }

    func checked(_ text: String, request: String) -> String {
        guard !sources.isEmpty, Self.mentionsCounts(text) else { return text }
        let terms = Set(request.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let scopes = sources.values.flatMap { rows in
            Dictionary(grouping: rows.values, by: { String($0.id.prefix { $0 != "." }) }).filter { kind, _ in
                terms.contains(kind) || terms.contains(kind + "s") || terms.contains(kind + "es")
            }
        }
        guard scopes.count == 1, let (kind, rows) = scopes.first, rows.count > 1 else { return text }
        let groups = rows.filter { !$0.members.isEmpty || $0.group == true }
        let members = Set(groups.flatMap(\.members))
        let individuals = rows.filter { $0.members.isEmpty && $0.group != true }
        let complete = !groups.isEmpty && !individuals.isEmpty && (rows.allSatisfy { $0.group != nil } ||
            (!members.isEmpty && members == Set(individuals.map(\.id)) && groups.allSatisfy { !$0.members.isEmpty }))
        guard !groups.isEmpty || rows.contains(where: { $0.directoryMatch && $0.group == nil }) else { return text }
        guard rows.allSatisfy({ $0.state == "on" || $0.state == "off" }) else { return text }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        func number(_ value: Int) -> String { formatter.string(from: NSNumber(value: value)) ?? String(value) }
        let labels = terms.subtracting([kind, kind + "s", kind + "es", "no", "not", "never", "without"])
        let qualifier = labels.union(["individual"]).sorted().joined(separator: "|")
        let noun = #"(?:(?:\#(qualifier))\s+)*\#(kind)(?:es|s)?\b"#
        let on = rows.count { $0.state == "on" }
        let off = rows.count - on
        let numbers = Set([rows.count, on, off]).sorted().flatMap { [String($0), number($0)] }.joined(separator: "|")
        let label = #"(\s*(?:\#(noun)\s*[:,-]\s*)?)"#
        let opening = #"((?:(?:there (?:are|is)|I (?:found|counted|see))\s+)?)"#
        let part = #"(\#(numbers))(\s+\#(noun))?(?:(\s+(?:(?:are|is|currently|show|as|switched|turned)\s+)*)(on|off)\b)?"#
        let join = #"\s*(?:,?\s*and|,|&)\s*"#
        let excluding = #"(?:\s*,?\s+(?:excluding|except|without|not including|not counting)\s+[\w\s'"-]*groups?)?"#
        let shape = #"(?i)^\#(label)\#(opening)\#(part)(?:\#(join)\#(part))?\#(excluding)\s*$"#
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
                let individual = phrase.contains(#/(?i)\bindividuals?\b/#) || Self.groupScope(phrase) == false
                if !individual && withGroup { continue }
                let field = claim.field
                let match = claim.match
                if !complete {
                    let entry = field(3) == "1" || field(3).lowercased() == "one" ? " matching entry" : " matching entries"
                    let counts = claim.paired ? "Of the \(rows.count) matching entries, \(on) are on and \(off) are off" :
                        field(2) + field(3) + entry + field(5) + field(6)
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
                    let noun = field(index + 1)
                    let verb = field(index + 2)
                    let end = changed.index(digits.upperBound, offsetBy: noun.count + verb.count)
                    let spelled = actual == 0 && !noun.isEmpty ? "no" : number(actual)
                    let value = Int(original) == nil ? spelled : String(actual)
                    let fixed = original.first?.isUppercase == true ? value.prefix(1).uppercased() + value.dropFirst() : value
                    let plural = kind.hasSuffix("ch") || kind.hasSuffix("s") ? kind + "es" : kind + "s"
                    let subject = noun.replacingOccurrences(of: "(?i)" + kind + "(?:es|s)?$", with: actual == 1 ? kind : plural, options: .regularExpression)
                    func agree(_ verb: String) -> String {
                        verb.replacingOccurrences(of: #"\b(?:is|are)\b"#, with: actual == 1 ? "is" : "are", options: .regularExpression)
                    }
                    changed.replaceSubrange(digits.lowerBound..<end, with: fixed + subject + agree(verb))
                    if index == 3, let intro = Range(match.range(at: 2), in: changed) {
                        changed.replaceSubrange(intro, with: agree(field(2)))
                    }
                }
                if changed != phrase { result.replaceSubrange(range, with: changed) }
            }
        }
        if unsure { result += " I couldn’t verify which entries were groups." }
        return result
    }
}
