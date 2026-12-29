import Foundation

enum NativeCompanionHandoff {
    static let progress = "I’ve started checking. I’ll follow up here."

    static let failed = "I couldn’t start that request."

    static func failedStart(_ activities: [NativeToolActivity], excluding recorded: Set<String>) -> Bool {
        activities.contains { $0.name == NativeTaskTools.toolName && $0.state == .failed && !recorded.contains($0.id) }
    }

    static let startedWork = "Work has started. The answer will appear here."
    static let awaitingStart = "Your request was saved. Its start hasn’t been confirmed."

    struct Pending: Sendable {
        let id: String
        let started: Bool
        let objective: String
        let title: String?

        var unverified: String {
            let status = started ? "There are no findings or confirmed outcomes yet." : "The request was saved. A start is not confirmed."
            return status + " Treat a reported reading or result for this request as unverified: " + objective
        }
    }

    static func pending(_ activities: [NativeToolActivity]) -> [Pending] {
        activities.compactMap { item in
            guard item.name == NativeTaskTools.toolName, let outcome = NativeTaskTools.outcome(item),
                  outcome == .started || (outcome == .saved && item.result.flatMap(NativeToolActivityText.fields)?["message"] == .string(NativeTaskTools.startTheRest)),
                  let request = NativeToolActivityText.fields(item.request), request["worker_type"] == .string(NativeTaskTools.generalWorkerType),
                  case .string(let objective)? = request["objective"] else { return nil }
            let title = NativeTaskDelivery.shownTitle(NativeActionDescription.string(request, "title"))
            return Pending(id: item.id, started: outcome == .started, objective: objective, title: title)
        }
    }

    static func replacesProposal(_ proposal: NativeToolActivity, read: String, asked: String, start: Pending) -> Bool {
        guard start.started, NativeToolActivityText.fields(proposal.request)?.isEmpty == true else { return false }
        let lookup = Lookup(name: proposal.name)
        let request = lookup.clauses(asked)
        let names = request.flatMap(lookup.targets)
        let work = lookup.clauses(start.objective, retaining: Set(names.joined()))
        let source = Set(lookup.clauses(read).flatMap(\.phrases).joined())
        guard !source.isEmpty, source.isSubset(of: request.flatMap(\.phrases).joined()),
              lookup.dates(in: request) == lookup.dates(in: work) else { return false }
        guard work.allSatisfy({ lookup.consistent($0, names: names, source: source) }) else { return false }
        if names.count == 1 {
            let fresh = request.contains { !lookup.refresh.isDisjoint(with: $0.modifiers(of: names[0])) }
            return lookup.covers(names[0], source: source, fresh: fresh, work: work)
        }
        var remaining = request.map(\.phrases).filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        for clause in work where !clause.phrases.isEmpty {
            if remaining.isEmpty {
                guard clause.detail, !lookup.directed(clause) else { return false }
                continue
            }
            var rest = clause.phrases[...]
            while let index = remaining.firstIndex(where: { rest.starts(with: $0) }) {
                rest = rest.dropFirst(remaining.remove(at: index).count)
            }
            guard rest.isEmpty else { return false }
        }
        return remaining.isEmpty
    }

    private struct Lookup {
        typealias Phrase = [String]
        struct Clause {
            let tokens: [String]
            let detail: Bool
            let excluded: [String]
            let phrases: [Phrase]
            let places: Set<Phrase>

            var words: Set<String> { Set(tokens) }

            func modifiers(of target: Phrase) -> Set<String> {
                Set(tokens.replacing(target, with: []))
            }
        }

        let name: String
        let routine: Set<String> = ["a", "an", "the", "please", "do", "use", "get", "make", "test", "check", "read", "lookup", "there", "now", "explicitly"]
        let refresh: Set<String> = ["fresh", "new", "latest", "live", "refresh", "updated", "again"]
        let roles: Set<String> = ["city", "place", "location"]
        let formats: Set<String> = ["time", "units", "format", "degrees"]
        let previous: Set<String> = ["cached", "earlier", "prior", "reuse", "previous", "old", "saved", "stored"]
        let actions: Set<String> = ["run", "lookup", "check", "read", "fetch", "retrieve", "query"]
        let descriptors: Set<String>

        init(name: String) {
            self.name = name
            descriptors = refresh.union(NativeOnItsOwn.tokens(name))
                .union(["current", "conditions", "reading", "observation", "query", "data", "report", "tool"])
        }

        func clauses(_ text: String, retaining namesToKeep: Set<String> = []) -> [Clause] {
            let reports: Set<String> = ["report", "include", "show", "give", "list", "provide", "display", "return", "reply", "answer", "cite", "format", "if", "keep"]
            let names = name == NativeWeatherTools.toolName ? NativeWeatherLookup.expandedRegions(text) : text
            let active = names.lowercased().replacingOccurrences(of: "’", with: "'")
                .replacing(#/\b(?:brand[- ]new|up[- ]to[- ]date)\b/#, with: "fresh")
                .replacing(#/\blook up\b/#, with: "lookup").replacing(#/\bright now\b/#, with: "now")
            return active.split(separator: #/[.!?;\n]/#).flatMap { sentence in
                let tokens = NativeOnItsOwn.tokens(String(sentence))
                let reporting = sentence.trimmingCharacters(in: .whitespaces).hasPrefix("-") ||
                    tokens.first.map(reports.contains) == true || (tokens.first == "use" && !formats.isDisjoint(with: tokens))
                let includes = sentence.firstRange(of: #/\bincluding\b/#)?.upperBound ?? sentence.endIndex
                return sentence.split(separator: #/[():]|\b(?:and|then|also|plus|but|as|including)\b/#).map { part in
                    let halves = part.split(separator: #/\b(?:no|not|never|without|instead of|rather than|except)\b|n't\b/#,
                                            maxSplits: 1, omittingEmptySubsequences: false)
                    let affirmative = String(halves[0])
                    let words = NativeOnItsOwn.tokens(affirmative)
                    let terms = Set(NativeTaskCallLedger.subjectTerms(affirmative)).subtracting(routine).union(namesToKeep)
                    let phrases = words.split { !terms.contains($0) }
                    let places = phrases.filter { phrase in
                        phrase.startIndex > 0 && ["in", "for", "near", "at", "from"].contains(words[phrase.startIndex - 1])
                    }
                    let aside = part.startIndex > sentence.startIndex && active[active.index(before: part.startIndex)] == "("
                    let excluded = halves.count == 2 ? NativeOnItsOwn.tokens(String(halves[1])) : []
                    return Clause(tokens: words, detail: reporting || aside || part.startIndex >= includes,
                                  excluded: excluded, phrases: phrases.map(Array.init), places: Set(places.map(Array.init)))
                }
            }
        }

        func subject(_ phrase: Phrase) -> Phrase? {
            if !roles.isDisjoint(with: phrase),
               Set(phrase).subtracting(roles).isSubset(of: ["specified", "named", "explicit", "requested", "only"]) { return nil }
            let terms = phrase.filter { $0 != "only" }
            guard !descriptors.isSuperset(of: terms) else { return nil }
            return terms.filter { $0 == "new" || !descriptors.contains($0) }
        }

        func targets(_ item: Clause) -> [Phrase] {
            item.phrases.compactMap(subject)
        }

        func dates(in clauses: [Clause]) -> Set<String> {
            let relative: Set<String> = ["tomorrow", "yesterday", "tomorrow's", "yesterday's"]
            return relative.intersection(clauses.flatMap(\.words))
        }

        func directed(_ item: Clause) -> Bool {
            let instructions = actions.union(["get", "take", "make", "switch", "instead", "replace"])
            return !refresh.isDisjoint(with: item.words) || !instructions.isDisjoint(with: item.words) || !roles.isDisjoint(with: item.words) ||
                (item.words.contains("use") && !item.detail)
        }

        func withdrawn(_ item: Clause, names: [Phrase], source: Set<String>) -> Bool {
            let denied = item.excluded
            guard !denied.isEmpty else { return false }
            if item.words.isEmpty && denied.first == "lookup" { return true }
            if !previous.isDisjoint(with: denied) { return false }
            if !roles.isDisjoint(with: denied) {
                if names.count > 1 && !Set(denied).isDisjoint(with: ["first", "last", "second"]) { return true }
            }
            if !actions.isDisjoint(with: item.words) && !Set(denied).isDisjoint(with: ["authorized", "allowed", "permitted"]) { return true }
            let terms = denied.filter {
                !actions.contains($0) && !routine.contains($0) && !["for", "in", "this", "today"].contains($0)
            }
            if let omitted = subject(terms) {
                if names.contains(where: { $0.starts(with: omitted) }) { return true }
                return !refresh.isDisjoint(with: denied.replacing(omitted, with: [])) && roles.isDisjoint(with: denied)
            }
            return !source.isDisjoint(with: denied) || !actions.isDisjoint(with: denied) || !refresh.isDisjoint(with: denied)
        }

        func consistent(_ item: Clause, names: [Phrase], source: Set<String>) -> Bool {
            guard !withdrawn(item, names: names, source: source),
                  previous.isDisjoint(with: item.words.subtracting(names.joined())),
                  actions.isDisjoint(with: item.words) || item.words.isDisjoint(with: ["skip", "cancel", "stop"]) else { return false }
            guard item.detail else { return true }
            let named = Set(names.joined())
            let narrow = item.words.contains("only")
            let specifies = !source.isDisjoint(with: item.words) || !item.words.isDisjoint(with: ["conditions", "reading", "observation"])
            for phrase in item.phrases {
                guard let place = subject(phrase) else { continue }
                if !formats.isDisjoint(with: place) && named.isDisjoint(with: place) { continue }
                if names.contains(where: { $0.starts(with: place) }) {
                    if narrow && names.count > 1 { return false }
                } else if !named.isDisjoint(with: place) || (specifies && phrase.contains("only")) ||
                            ((narrow || specifies) && item.places.contains(phrase)) {
                    return false
                }
            }
            return true
        }

        func covers(_ target: Phrase, source: Set<String>, fresh: Bool, work: [Clause]) -> Bool {
            var found = false
            var refreshed = false
            var confirmed = Set<String>()
            for item in work {
                let subjects = targets(item)
                let words = item.modifiers(of: target)
                guard subjects.isEmpty || subjects == [target] else {
                    if directed(item) || !item.detail { return false }
                    continue
                }
                found = found || !subjects.isEmpty
                refreshed = refreshed || !refresh.isDisjoint(with: words) || (words.contains("now") && directed(item))
                confirmed.formUnion(source.intersection(item.words))
            }
            return found && (!fresh || refreshed) && source == confirmed
        }
    }

    static func mixedOutcomes(_ pending: [Pending], asked: String) -> [String: String] {
        guard pending.contains(where: \.started), pending.contains(where: { !$0.started }) else { return [:] }
        let clauses = asked.replacing(#/(?i)\b(?:and|also|then|plus)\b/#, with: "\n")
            .split { $0.isNewline || ".?!;,".contains($0) }.compactMap { NativeTaskDelivery.shownTitle(String($0)) }
        let terms = pending.map { item in
            let opening = item.objective.prefix { !$0.isNewline && !".?!;,".contains($0) }
            return NativeTaskCallLedger.subjectTerms(String(opening))
        }
        var labels = [Int: [String]]()
        for clause in clauses {
            let words = NativeTaskCallLedger.subjectTerms(clause)
            guard !words.isEmpty else { continue }
            let matches = terms.indices.filter { index in
                var rest = terms[index][...]
                for word in words {
                    guard let found = rest.firstIndex(of: word) else { return false }
                    rest = rest[(found + 1)...]
                }
                return true
            }
            if matches.count == 1 { labels[matches[0], default: []].append(clause) }
        }
        var outcomes = [String: String]()
        for (index, item) in pending.enumerated() {
            let label: String
            if let parts = labels[index], parts.count == 1 {
                label = "“" + NativeTaskDelivery.escapedTitle(parts[0]) + "”"
            } else if let title = item.title, NativeTaskCallLedger.wording(title) != NativeTaskCallLedger.wording(item.objective),
                      pending.filter({ $0.title?.caseInsensitiveCompare(title) == .orderedSame }).count == 1 {
                label = "“" + NativeTaskDelivery.escapedTitle(title) + "”"
            } else {
                let order = NumberFormatter.localizedString(from: NSNumber(value: index + 1), number: .ordinal)
                label = "The " + order + " request received"
            }
            outcomes[item.id] = label + (item.started ? " has started." : " was saved. Its start hasn’t been confirmed.")
        }
        return outcomes
    }

    static func hasRoom(_ budget: NativeChatBudget, receiptOnly: Bool = false) -> Bool {
        guard let room = budget.room, room > 0 else { return receiptOnly }
        return budget.used * 100 < room * NativeChatCompactionPolicy.backstopPercent
    }

    static func completeQuestion(_ activities: [NativeToolActivity], asked: String, content: String,
                                 startedForThem: Bool = false, delivered: NativeTaskSnapshot? = nil) -> Bool {
        let question = asked.trimmingCharacters(in: .whitespacesAndNewlines)
        guard activities.count == 1, let item = activities.first, item.round == 1,
              item.name == NativeTaskTools.toolName, NativeTaskTools.outcome(item) == .started,
              content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !question.contains(where: \.isNewline),
              let result = item.result, NativeToolActivityText.fields(result)?["message"] == .string(NativeTaskTools.startTheRest),
              let request = NativeToolActivityText.fields(item.request), request["worker_type"] == .string(NativeTaskTools.generalWorkerType),
              case .string(let objective)? = request["objective"] else { return false }
        if let delivered {
            guard objective == delivered.payload.dot?.assignment, request[NativeTaskTools.placeKey] == .string(NativeTaskTools.inReply),
                  let end = question.firstIndex(of: "?") else { return false }
            let questionWords = String(question[...end])
            let instructions = question[question.index(after: end)...].split(separator: ".")
            guard NativeRecoveredReading.answered(questionWords, instructions: instructions, by: delivered) else { return false }
        } else {
            guard question.last == "?", !question.dropLast().contains("?") else { return false }
        }
        if request[NativeTaskTools.placeKey] == .string(NativeTaskTools.inReply) {
            return objective.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces) == question
        }
        return startedForThem && request[NativeTaskTools.placeKey] == .string(NativeTaskTools.asDocument) &&
            objective == asked && singleLookup(question)
    }

    private static func singleLookup(_ question: String) -> Bool {
        let body = question.dropLast()
        guard body.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || $0 == "'" || $0 == "’" }) else { return false }
        let words = NativeOnItsOwn.tokens(body.replacingOccurrences(of: "’", with: "'"))
        let openings: Set<String> = ["what", "what's", "which", "how", "where", "when", "who", "is", "are", "was", "were", "do", "does", "did", "has", "have"]
        let separate: Set<String> = ["and", "then", "also", "plus", "or", "but", "while", "before", "after", "meanwhile", "separately", "you",
                                     "write", "draft", "save", "document", "report"]
        guard words.count > 1, let first = words.first, openings.contains(first) else { return false }
        return separate.isDisjoint(with: words)
    }

    static func checked(_ text: String, pending: [Pending], failedStart: Bool = false, promise: NativeCompanionPromiseCheck?) async throws -> String {
        guard failedStart || !pending.isEmpty else { return text }
        let started = pending.contains(where: \.started)
        let saved = pending.contains { !$0.started }
        let mixed = mixedOutcomes(pending, asked: promise?.assignment ?? "")
        var statuses = pending.compactMap { mixed[$0.id] }
        if statuses.isEmpty && !pending.isEmpty { statuses.append(saved ? awaitingStart : progress) }
        if failedStart { statuses.append(failed) }
        let line = statuses.joined(separator: "\n")
        if saved && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return line }
        guard let promise else {
            let draft = NativeServiceDisplay.review(text, keepingInlineCode: true)
            return [draft.kept, line].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        var missing = pending.map(\.unverified)
        if failedStart { missing.append("The requested lookup did not start. No findings, readings or changes were confirmed.") }
        let check = NativeReplyMatch(asked: promise.assignment, done: started ? ["The request was handed off for a later reply."] : [],
                                     notDone: missing, line: line, ask: { try await promise.asked($0) },
                                     requiresVerifiedOutcome: true)
        let checked = try await check.reconciled(text, rejected: nil)
        guard pending.count == 1, !failedStart, !NativeCompanionPromiseCheck.holdsDocument(checked) else { return checked }
        let lines = checked.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.count == 2 && lines.first == lines.last ? lines[0] : checked
    }
}
