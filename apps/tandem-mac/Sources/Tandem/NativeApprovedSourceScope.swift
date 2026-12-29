import Foundation

struct NativeApprovedSourceScope: Sendable {
    private static let join = #"\b(?:(?:and|but)(?:\s+(?:then|also|separately))?|then|also|separately|while(?:\s+you)?)\b"#
    private static let start = #"(?:^|[.!?,;:\n]|\#(join))\s*(?:(?:please|(?:can|could|will|would)\s+you)\s+)*"#
    private static let kind = #"(?:information|info|facts?|memories|memory|records?|notes?|details?)"#
    private static let only = #"(?:only|solely|exclusively)"#
    private static let personal = #"(?:in|from|using)\s+(?:\#(only)\s+)?(?:my|our|your)\s+(?:(?!\#(join))[\p{L}\p{N}_'-]+\s+)*?(?:\#(kind)|files?|documents?|chats?|history)"#
    private static let limit: String = {
        let approved = #"(?:(?:(?:my|the|our)\s+)?(?:(?:already|previously)\s+)?approved\s+\#(kind)|(?:the\s+)?\#(kind)\s+(?:that\s+)?i(?:'ve|\s+have)?\s+approved)"#
        let use = #"(?:use|using|from|(?:answer|respond|work|give\s+(?:the|your)\s+answer)\s+(?:from|using|with)|(?:rely|based)\s+on)"#
        let exclusive = #"(?:\#(only)\s+\#(use)|\#(use)\s+\#(only)|(?:answer|respond|work)\s+\#(only)\s+(?:from|using|with)|rely\s+\#(only)\s+on)"#
        let instruction = #"(?:\#(exclusive)\s+\#(approved)|(?:\#(use)\s+)?\#(approved)\s+\#(only))"#
        return #"(?i)\#(start)\#(instruction)\s*(?=$|[.!?,;:\n]|\b(?:and|but|then|for)\b)"#
    }()
    private static let instruction = #"(?:(?:please|also|then|(?:can|could|will|would)\s+you)\s+)*(?:use|using|only|rely|answer|respond|separately|tell|remind|give|get|show|check|search|look|read|find|research|browse|fetch|open|visit|do\s+not|don't|never)\b"#
    private static let questionStart = #"(?:what|where|which|who|when|why|how|do|does|can|could|will|would|should|is|are)\s+\w"#
    private static let lookup: NSRegularExpression? = {
        let action = #"(?:(?:search|browse)\s+(?:the\s+)?(?:web|internet|online)(?:\s+for)?|(look\s+up|find|check|research|search\s+for)|(?:fetch|visit|read|open)(?=\s+https?://))"#
        let question = #"(?:(?!\#(join)|[.!?;\n]).)*?\b(?:who|whom|whose|which|what|where|when|why|how)\b"#
        let end = #"(?=$|\n|[.,;!?](?:\s|$)|\s+\#(join)(?:,|\s+(?:\#(instruction)|\#(question)|\#(questionStart))))"#
        return try? NSRegularExpression(pattern: #"(?i)\#(start)\#(action)(\s+?.+?)\#(end)"#)
    }()
    private static let source = try? NSRegularExpression(
        pattern: #"(?i)\b(?:(?:\#(only)\s+)?(?:online|on\s+(?:the\s+)?(?:web|internet))|\#(personal))\b"#)

    private struct Subject: Sendable, Hashable {
        let text: String
        let exact: Bool
        let words: Set<Substring>

        init(_ raw: String) {
            let quoted = #"(?i)^(?:exactly\s+)?(?:“([^”]+)”|"([^"]+)"|'([^']+)'|‘([^’]+)’)$"#
            text = raw.replacingOccurrences(of: quoted, with: "$1$2$3$4", options: .regularExpression)
            exact = raw != text
            words = NativeApprovedSourceScope.words(text)
        }

        var searchable: Bool {
            let scheme = URL(string: text)?.scheme?.lowercased()
            return scheme != "https" && scheme != "http" && !words.isEmpty
        }

        func permits(_ query: String, words proposed: Set<Substring>) -> Bool {
            exact ? query == text : proposed.isSubset(of: words)
        }

        func matches(_ proposed: Set<Substring>) -> Bool {
            let terms = words.subtracting(["and", "or"])
            return (terms.isEmpty ? words : terms).isSubset(of: proposed) || (exact && proposed.isSubset(of: words))
        }
    }

    private let subjects: [Subject]?
    private let searches: Set<Subject>
    private let onlyScopedRequests: Bool

    init(_ request: String?) {
        let parts = request.flatMap(Self.parts)
        subjects = parts?.subjects
        searches = Set((subjects ?? []).filter(\.searchable))
        onlyScopedRequests = parts?.covered == true && !searches.isEmpty
    }

    private static func publicRanges(in text: String, clause: Range<String.Index>, requiresWeb: Bool) -> [Range<String.Index>] {
        guard let source else { return [] }
        func local(_ range: Range<String.Index>) -> Bool {
            text[range].range(of: #"(?i)\b\#(personal)\b"#, options: .regularExpression) != nil
        }
        if !requiresWeb && !local(clause) { return [clause] }
        let connector = #"(?i)\s+\#(join)\s+"#
        var targets: [Range<String.Index>] = []
        var start = clause.lowerBound
        for match in source.matches(in: text, range: NSRange(clause, in: text)) {
            guard let marker = Range(match.range, in: text) else { return [] }
            guard marker.lowerBound >= start else { continue }
            let next = text[marker.upperBound..<clause.upperBound].range(of: connector, options: .regularExpression)
            let group = start..<(next?.lowerBound ?? clause.upperBound)
            if local(group) {
                if start == clause.lowerBound, !requiresWeb, let join = text[group].range(of: connector, options: .regularExpression) {
                    targets.append(start..<join.lowerBound)
                }
            } else {
                let subject = start..<marker.lowerBound
                guard text[subject].contains(where: { !$0.isWhitespace }) else { continue }
                targets.append(subject)
            }
            start = next?.upperBound ?? clause.upperBound
        }
        let final = start..<clause.upperBound
        if !local(final) && text[final].range(of: #"(?i)\b(?:online|web|internet)\b"#, options: .regularExpression) != nil {
            targets.append(final)
        }
        return targets
    }

    private static func coveredByApproval(_ remainder: Substring) -> Bool {
        let next = #"(?i)\s+\#(join)\s+(?=\#(instruction)|\#(questionStart))"#
        let transition = #"(?i)^(?:\#(join)|as (?:a )?separate \w+)$"#
        let fallback = #"(?i)^(?:if\b[^,]+,|otherwise,?)\s*(?:say so|let me know|tell me)$"#
        let clauses = NativeResearchEvidence.affirmative(String(remainder))
            .replacingOccurrences(of: next, with: "\n", options: .regularExpression)
            .split(whereSeparator: { $0.isNewline || ".?!;".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))) }
            .filter { !$0.isEmpty && $0.range(of: transition, options: .regularExpression) == nil
                && $0.range(of: fallback, options: .regularExpression) == nil }
        guard let marker = clauses.firstIndex(where: { $0.range(of: limit, options: .regularExpression) != nil }) else { return clauses.isEmpty }
        if clauses.count == 1 { return true }
        guard clauses.count == 2, let directive = clauses[marker].range(of: limit, options: [.anchored, .regularExpression]) else { return false }
        let qualifier = clauses[marker][directive.upperBound...]
        if qualifier.isEmpty { return true }
        guard marker == 1, qualifier.range(of: #"(?i)^for\s+[^,:]+$"#, options: .regularExpression) != nil else { return false }
        if qualifier.range(of: #"(?i)^for\s+(?:this|that)(?:\s+(?:part|question|request))?$"#, options: .regularExpression) != nil { return true }
        let subject = words(String(qualifier)).subtracting(["for", "the", "my", "our", "this", "that"])
        return !subject.isEmpty && subject.isSubset(of: words(clauses[0]))
    }

    private static func parts(_ request: String) -> (subjects: [Subject], covered: Bool)? {
        guard request.localizedCaseInsensitiveContains("approved") else { return nil }
        let masked = NativeTurnToolAuthority.literalMask(request)
        let text = String(zip(request, masked).map { original, visible in
            visible == " " && !original.isWhitespace ? "_" : visible
        })
        guard text.range(of: limit, options: .regularExpression) != nil else { return nil }
        guard let lookup else { return ([], false) }
        let range = NSRange(text.startIndex..., in: text)
        var targets = [Range<String.Index>]()
        var start = text.startIndex
        var covered = true
        for match in lookup.matches(in: text, range: range) {
            guard let clause = Range(match.range(at: 2), in: text), let full = Range(match.range, in: text) else { continue }
            let online = publicRanges(in: text, clause: clause, requiresWeb: match.range(at: 1).location != NSNotFound)
            guard let last = online.last else { continue }
            targets += online
            covered = covered && coveredByApproval(text[start..<full.lowerBound])
            start = full.upperBound
            if let marker = source?.firstMatch(in: text, options: .anchored, range: NSRange(last.upperBound..<start, in: text)),
               let ending = Range(marker.range, in: text) {
                start = ending.upperBound
            }
        }
        let subjects = targets.compactMap { target -> Subject? in
            guard let first = request.index(request.startIndex, offsetBy: text.distance(from: text.startIndex, to: target.lowerBound), limitedBy: request.endIndex),
                  let last = request.index(first, offsetBy: text.distance(from: target.lowerBound, to: target.upperBound), limitedBy: request.endIndex) else { return nil }
            return Subject(request[first..<last].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (subjects, covered && !subjects.isEmpty && coveredByApproval(text[start...]))
    }

    private static func words(_ value: String) -> Set<Substring> {
        Set(value.lowercased().split { !$0.isLetter && !$0.isNumber })
    }

    var answerGuidance: String? {
        guard !searches.isEmpty else { return nil }
        return "Answer the separate online request from the web results already returned, if any. Say what you couldn't verify. Don't ask for a city, infer a place or time, or switch services for that search. Handle any separate request for local conditions on its own. Respect any decline."
    }

    func webGuidance(among tools: [NativeToolDefinition], activities: [NativeToolActivity]) -> String? {
        guard !searches.isEmpty, tools.contains(where: {
            $0.id == NativeWebTools.searchToolID && $0.name == NativeWebTools.searchToolName && $0.effect == .read
        }) else { return nil }
        if activities.contains(where: NativeResearchHandoff.webRead), let answerGuidance {
            return answerGuidance + " Use \(NativeWebTools.searchToolName) only for public terms still to check. Keep approved facts out of every query. Don't repeat a completed or declined search."
        }
        return "For the separate online request, use \(NativeWebTools.searchToolName) with just the public search terms the person gave. Keep approved facts out of the query. Keep any place or date they specified. Do not add a place or time, ask for a city, use device location or substitute another service for that search. Respect the person's permissions and any decline."
    }

    func substitutesWeather(_ definition: NativeToolDefinition) -> Bool {
        onlyScopedRequests && NativeWeatherLookup.handles(definition)
    }

    func resolved(_ calls: [NativeChatToolCall], among tools: [NativeToolDefinition]) -> [NativeChatToolCall] {
        guard !searches.isEmpty, calls.contains(where: { $0.name == NativeWebTools.searchToolName }),
              let search = tools.first(where: { $0.name == NativeWebTools.searchToolName && $0.id == NativeWebTools.searchToolID && $0.effect == .read }) else {
            return calls
        }
        let arguments = calls.map { call -> [String: NativeJSONValue]? in
            guard call.name == search.name else { return nil }
            return try? NativeHostAction.validated(call, definition: search, schema: search.schema).1
        }
        let queries = arguments.compactMap { $0?.webString("query", limit: 500) }
        var requested = Set(searches.filter { subject in
            queries.contains { subject.exact ? $0 == subject.text : $0.caseInsensitiveCompare(subject.text) == .orderedSame }
        })
        return zip(calls, arguments).map { call, values in
            guard var values, let proposed = values.webString("query", limit: 500) else { return call }
            let words = Self.words(proposed)
            guard !words.isEmpty, !searches.contains(where: { $0.permits(proposed, words: words) }) else { return call }
            let matches = searches.filter { $0.matches(words) }
            guard let subject = matches.max(by: { $0.words.count < $1.words.count }),
                  matches.allSatisfy({ $0.text == subject.text || $0.words.isStrictSubset(of: subject.words) }),
                  requested.insert(subject).inserted else { return call }
            values["query"] = .string(subject.text)
            return NativeChatToolCall(id: call.id, name: call.name, arguments: NativeEffectProposal.canonicalArguments(.object(values)))
        }
    }

    func excludes(_ definition: NativeToolDefinition, arguments: [String: NativeJSONValue],
                  found: @autoclosure () -> [String]) -> Bool {
        let web = NativeWebTools.researchCapableIDs.contains(definition.id) || definition.id == NativeWebTools.fetchToolID
        let research = definition.id == NativeTaskTools.toolID && arguments["worker_type"] == .string("research")
        guard web || research, let subjects else { return false }
        guard !subjects.isEmpty else { return true }
        if definition.id == NativeWebTools.fetchToolID {
            guard let url = NativeActionDescription.string(arguments, "url") else { return true }
            return !subjects.contains(where: { $0.text == url }) && !found().contains(url)
        }
        let keys = ["query", "question", "objective"]
        guard let query = keys.compactMap({ NativeActionDescription.string(arguments, $0) }).first else { return true }
        let proposed = Self.words(query)
        return proposed.isEmpty || !searches.contains { $0.permits(query, words: proposed) }
    }
}
