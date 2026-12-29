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
        let routine: Set<String> = ["a", "an", "the", "please", "do", "use", "get", "make", "test", "check", "read", "lookup", "there", "now"]
        typealias Phrase = [String]
        func topics(_ text: String) -> [[Phrase]] {
            let names = proposal.name == NativeWeatherTools.toolName ? NativeWeatherLookup.expandedRegions(text) : text
            let active = names.lowercased().replacingOccurrences(of: "’", with: "'")
                .replacing(#/\bbrand[- ]new\b/#, with: "new").replacing(#/\bright now\b/#, with: "now")
            return active.split(separator: #/[.!?;\n]|\b(?:and|then|also|plus|but|as)\b/#).compactMap { part in
                let words = part.split(separator: #/\b(?:no|not|never|without|instead of|except)\b|n't\b/#,
                                       maxSplits: 1, omittingEmptySubsequences: false)
                let affirmative = String(words[0])
                let terms = Set(NativeTaskCallLedger.subjectTerms(affirmative)).subtracting(routine)
                let groups = NativeOnItsOwn.tokens(affirmative).split { !terms.contains($0) }.map { phrase in
                    phrase.reduce(into: [String]()) { result, term in
                        if ["fresh", "new", "latest", "live"].contains(term) {
                            if result.last != "new" { result.append("new") }
                        } else {
                            result.append(term)
                        }
                    }
                }
                return groups.isEmpty ? nil : groups
            }
        }
        var remaining = topics(asked).sorted { $0.count > $1.count }
        let requested = Set(remaining)
        let source = Set(topics(read).joined().joined())
        guard !source.isEmpty, source.isSubset(of: remaining.joined().joined()) else { return false }
        let fresh = ["new"]
        let namedLookup = fresh + NativeOnItsOwn.tokens(proposal.name)
        for clause in topics(start.objective) {
            var rest = clause[...]
            if remaining == [[fresh]], rest.first == namedLookup { rest[rest.startIndex] = fresh }
            while let index = remaining.firstIndex(where: { rest.starts(with: $0) }) {
                rest = rest.dropFirst(remaining.remove(at: index).count)
            }
            guard rest.count < clause.count else { return false }
            if remaining.isEmpty {
                return rest.isEmpty || (clause.first == namedLookup && requested.contains(Array(rest)))
            }
            if !rest.isEmpty { return false }
        }
        return false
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
