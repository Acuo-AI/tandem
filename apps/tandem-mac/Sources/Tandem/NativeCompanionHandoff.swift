import Foundation
import NaturalLanguage

enum NativeCompanionHandoff {
    static let progress = "I’ve started checking. I’ll follow up here."

    static let failed = "I couldn’t start that request."

    static func failedStart(_ activities: [NativeToolActivity], excluding recorded: Set<String>) -> Bool {
        activities.contains { $0.name == NativeTaskTools.toolName && $0.state == .failed && !recorded.contains($0.id) }
    }

    static func superseded(_ original: NativeTaskReference, by draft: NativeTaskReference) -> Bool {
        draft.deliveryState == .accepted && draft.isActiveDraft && draft.origin.replacingDraft == original.id &&
            original.origin.conversationID == draft.origin.conversationID && original.correctionMessageID == draft.origin.assistantMessageID &&
            original.replacedBy == draft.id && original.cancelRequested && original.revoked == true
    }

    static func replacement(in references: [NativeTaskReference], for turn: NativeConversationTurn) -> (draft: NativeTaskReference, previous: String)? {
        let current = references.filter { $0.origin.conversationID == turn.conversationID && $0.origin.userMessageID == turn.userMessageID }
        guard current.count == 1, let draft = current.first, draft.origin.assistantMessageID == turn.assistantMessageID,
              let state = draft.snapshot?.state, state == .running || state == .queued,
              let original = draft.origin.replacingDraft, let old = references.first(where: { $0.id == original }),
              superseded(old, by: draft) else { return nil }
        return (draft, old.request.title ?? "")
    }

    static func revisionStart(_ activities: [NativeToolActivity], record: NativeToolTurnRecord, draft: NativeTaskReference) -> String? {
        let starts = activities.filter { item in
            guard item.name == NativeTaskTools.toolName, NativeTaskTools.outcome(item) == .started,
                  record.changed.contains(where: { $0.id == item.id }), let fields = NativeToolActivityText.fields(item.request),
                  NativeTaskTools.createsDocument(fields) else { return false }
            let key = NativeTaskCallLedger.key(fields)
            return key.objective == draft.request.objective && key.deliverables.filter({ !$0.isEmpty }) == draft.request.deliverables
        }
        return starts.count == 1 ? starts.first?.id : nil
    }

    static func correctedStarts(_ activities: [NativeToolActivity], record: NativeToolTurnRecord, revision: String? = nil,
                                asked: String = "", earlier: String? = nil) -> [String: NativeToolActivity] {
        let requests = activities.filter { $0.toolID == NativeTaskTools.toolID && $0.name == NativeTaskTools.toolName }
        var starts = requests.filter { item in
            NativeTaskTools.outcome(item) == .started && record.changed.contains { $0.id == item.id }
        }
        var corrected = [String: NativeToolActivity]()
        for proposal in requests where proposal.state == .failed && proposal.why == nil && proposal.unconfirmed != true {
            guard !starts.isEmpty, let result = proposal.result.flatMap(NativeToolActivityText.fields),
                  result["not_run"] == .bool(true), result["fault"] == .string(NativeToolCallFault.invalidArguments.rawValue),
                  result["problems"] != nil, let fields = NativeToolActivityText.fields(proposal.request) else { continue }
            if let index = starts.firstIndex(where: {
                $0.round > proposal.round && (sameWork(fields, as: $0, asked: asked, earlier: earlier) || ($0.id == revision && sameRevision(fields, as: $0, asked: asked)))
            }) {
                corrected[proposal.id] = starts.remove(at: index)
            }
        }
        return corrected
    }

    private static func sameRevision(_ original: [String: NativeJSONValue], as start: NativeToolActivity, asked: String) -> Bool {
        guard !asked.isEmpty, original["worker_type"] == nil, original[NativeTaskTools.placeKey] == .string(NativeTaskTools.asDocument),
              NativeActionDescription.string(original, "title") != nil, let accepted = NativeToolActivityText.fields(start.request),
              original.allSatisfy({ $0.key == "objective" || $0.key == "deliverables" || accepted[$0.key] == $0.value }),
              case .array(let before)? = original["deliverables"], before.allSatisfy({ $0.stringValue != nil }) else { return false }
        let first = NativeTaskCallLedger.key(original)
        let second = NativeTaskCallLedger.key(accepted)
        let items = second.deliverables.filter { !$0.isEmpty }
        guard !items.isEmpty, items.allSatisfy(first.deliverables.contains), first.objective != nil else { return false }
        let requested = Set(NativeTaskCallLedger.subjectTerms(asked))
        func requirements(_ key: NativeTaskCallLedger.Key) -> (included: Set<String>, excluded: Set<String>) {
            let negative: Set<String> = ["no", "not", "never", "without", "don't", "skip", "omit", "remove", "exclude", "avoid",
                                         "omitted", "removed", "excluded"]
            var included = Set<String>()
            var excluded = Set<String>()
            for line in [key.objective ?? ""] + key.deliverables {
                let tagger = NLTagger(tagSchemes: [.lexicalClass])
                tagger.string = line
                for sentence in line.split(whereSeparator: { ".!?,;:".contains($0) || $0.isNewline }) {
                    var instructions = [Substring]()
                    for phrase in sentence.split(separator: #/(?i)\s+(?:and|but|then|yet|while)\s+/#) {
                        let first = tagger.tag(at: phrase.startIndex, unit: .word, scheme: .lexicalClass).0
                        if let last = instructions.last, first != .verb && first != .adverb {
                            instructions[instructions.count - 1] = sentence[last.startIndex..<phrase.endIndex]
                        } else {
                            instructions.append(phrase)
                        }
                    }
                    for instruction in instructions {
                        let words = NativeOnItsOwn.tokens(String(instruction).replacingOccurrences(of: "’", with: "'"))
                        let topics = requested.intersection(words)
                        if negative.isDisjoint(with: words) { included.formUnion(topics) }
                        else { excluded.formUnion(topics) }
                    }
                }
            }
            return (included, excluded)
        }
        let proposal = requirements(first)
        let replacement = requirements(second)
        return !proposal.included.isEmpty && proposal.included.isSubset(of: replacement.included) && proposal.excluded == replacement.excluded
    }

    private static func sameWork(_ original: [String: NativeJSONValue], as start: NativeToolActivity, asked: String, earlier: String?) -> Bool {
        guard let accepted = NativeToolActivityText.fields(start.request),
              case .string(let proposed)? = original["objective"], case .string(let objective)? = accepted["objective"],
              original.allSatisfy({ $0.key == "objective" || accepted[$0.key] == $0.value }) else { return false }
        let current = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        let prior = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return false }
        if prior == current { return true }
        if accepted["worker_type"] == .string(NativeTaskTools.generalWorkerType), original["worker_type"] == nil,
           original[NativeTaskTools.placeKey] == .string(NativeTaskTools.inReply), NativeActionDescription.string(original, "title") != nil,
           accepted.count == original.count + 1, !asked.isEmpty {
            return Lookup(name: NativeWeatherTools.toolName).sameReading(prior, current, asked: asked, earlier: earlier)
        }
        let brief = current.dropLast(current.hasSuffix(".") ? 1 : 0)
        guard NativeTaskTools.createsDocument(accepted), original["title"] != nil,
              case .array(let items)? = original["deliverables"], !items.isEmpty,
              !brief.isEmpty, prior.hasPrefix(brief), let boundary = prior.dropFirst(brief.count).first, ",.;".contains(boundary) else { return false }
        let extra = prior.dropFirst(brief.count).split { ",.;".contains($0) }
        return extra.allSatisfy { part in
            let clause = part.trimmingCharacters(in: .whitespaces)
            if let length = NativeDocumentLength.stated(in: clause), clause.hasSuffix(length),
               case .string(let size)? = original["length"], size.localizedCaseInsensitiveContains(length),
               clause.dropLast(length.count).wholeMatch(of: #/(?i)(?:keep )?(?:the )?(?:whole )?(?:document |it )?/#) != nil { return true }
            guard let rule = clause.wholeMatch(of: #/(?i)(?:and )?do not (?:attempt to |try to )?(.+)/#)?.1 else { return false }
            return brief.split { ".;".contains($0) }.contains { $0.contains(#/(?i)\bdo not /#) && $0.hasSuffix(" " + rule) }
        }
    }

    private static func documentHeading(_ title: String) -> ArraySlice<String> {
        NativeOnItsOwn.tokens(String(title.prefix { !":(,".contains($0) })).prefix { !["for", "to", "on", "about", "with"].contains($0) }
    }

    struct RetiredDraft {
        private(set) var subject = Reference.other
        let title: [String]
        let subjects: Set<String>
        let requested: [String]?
        let scope: Set<String>
        static let edits: Set<String> = ["replace", "change", "revise", "rewrite", "edit", "update"]
        static let earlier: Set<String> = ["original", "first", "old", "previous", "earlier", "initial", "current", "existing", "prior"]
        static let articles: Set<String> = ["the", "your", "my", "our", "that", "this"]

        init(title: String, request: String) {
            let heading = documentHeading(title).last
            let named = NativeOnItsOwn.tokens(title.replacingOccurrences(of: "’", with: "'")).drop { Self.articles.contains($0) }
            self.title = Array(named)
            subjects = Set(["document", "draft", "job", "work", "one", "version", "request"])
                .union([heading].compactMap { $0 }).union(NativeOnItsOwn.tokens(NativeTaskTools.toolName).suffix(1))
            let words = NativeOnItsOwn.tokens(request.replacingOccurrences(of: "’", with: "'"))
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = request
            let tags = tagger.tags(in: request.startIndex..<request.endIndex, unit: .word, scheme: .lexicalClass)
            scope = Set(tags.compactMap { tag, range in tag == .noun ? request[range].lowercased() : nil })
            let aliases = words.indices.compactMap { index -> [String]? in
                let stop = words[index] == "stop" || words[index] == "cancel"
                guard stop || Self.edits.contains(words[index]) else { return nil }
                let phrase = words[(index + 1)...].drop { Self.articles.contains($0) }
                    .prefix { !["and", "then", "with", "instead", "for", "to", "in"].contains($0) }
                guard let heading, phrase.last == heading else { return nil }
                if stop {
                    let next = words[phrase.endIndex...].drop { ["and", "then", "instead", "please"].contains($0) }
                    guard let verb = next.first, ["start", "create", "write", "draft", "begin"].contains(verb) else { return nil }
                }
                return Array(phrase.elementsEqual(named) ? phrase : phrase.drop { Self.earlier.contains($0) })
            }
            requested = aliases.count == 1 ? aliases.first : nil
        }

        mutating func checked(_ text: String, documents: [[String: NativeJSONValue]] = []) -> String {
            let result = reviewedDocument(text, documents: documents, outcome: nil, retired: self)
            subject = result.subject
            return result.text
        }

        enum Reference {
            case other, accurate, contradiction, both, joined, offer, started, separate, otherPair

            var previous: Bool { self == .accurate || self == .contradiction }
            var pair: Bool { self == .both || self == .joined }
        }

        func reference(_ clause: Substring, after antecedent: Reference) -> Reference {
            let words = NativeOnItsOwn.tokens(String(clause).replacingOccurrences(of: "’", with: "'"))
            func previous(_ phrase: ArraySlice<String>) -> Bool {
                let target = phrase.drop { Self.articles.contains($0) }
                guard let first = target.first else { return false }
                if target.elementsEqual(title) || requested == Array(target) { return true }
                if antecedent.previous && target.elementsEqual(["it"]) { return true }
                if let kind = target.last, subjects.contains(kind),
                   target.dropLast().drop(while: { ["already", "still", "currently"].contains($0) }).elementsEqual(["running"]) { return true }
                if subjects.contains(first) {
                    let state = target.dropFirst().drop { ["that", "that's", "which", "is", "already", "still", "currently", "now"].contains($0) }
                    if state.elementsEqual(["running"]) || state.elementsEqual(["underway"]) || state.elementsEqual(["in", "progress"]) {
                        return true
                    }
                }
                let named = Self.earlier.contains(first)
                var rest = named ? target.dropFirst() : target
                if named, ["draft", "version", "copy"].contains(rest.first ?? ""), rest.dropFirst().first == "of" {
                    rest = rest.dropFirst(2).drop { Self.articles.contains($0) }
                }
                if rest.elementsEqual(title) || requested == Array(rest) { return true }
                return named && (rest.isEmpty || (rest.count == 1 && subjects.contains(rest[rest.startIndex])))
            }
            func pair(_ phrase: ArraySlice<String>) -> Reference? {
                func current(_ phrase: ArraySlice<String>) -> Bool {
                    let target = phrase.drop { Self.articles.contains($0) || $0 == "its" }
                    guard let name = target.first, ["new", "replacement", "revised", "updated", "it"].contains(name) else { return false }
                    guard target.count > 1 else { return true }
                    guard target.count == 2, let noun = target.last else { return false }
                    return subjects.contains(noun) || (noun.hasSuffix("s") && subjects.contains(String(noun.dropLast())))
                }
                let reference = phrase.drop { Self.articles.contains($0) }
                if let join = reference.firstIndex(of: "and") {
                    let left = reference[..<join].drop { $0 == "both" }
                    let right = reference[(join + 1)...]
                    return (previous(left) && current(right)) || (current(left) && previous(right)) ? .joined : nil
                }
                guard let quantity = reference.first, quantity == "both" || quantity == "two" else { return nil }
                let names = reference.dropFirst().drop { Self.articles.contains($0) || $0 == "of" }
                if names.isEmpty || names.elementsEqual(["them"]) {
                    if antecedent == .otherPair { return .otherPair }
                    return antecedent.previous || antecedent == .started ? .both : nil
                }
                guard names.count == 1, let name = names.first, name.hasSuffix("s"),
                      subjects.contains(String(name.dropLast())) || name == "copies" else { return nil }
                return antecedent == .otherPair ? .otherPair : .both
            }
            func revision(_ phrase: ArraySlice<String>, proposed: Bool) -> Reference {
                let forms: Set<String> = ["revising", "rewriting", "fresh", "new", "revised", "replacement"]
                let target = phrase.drop {
                    Self.articles.contains($0) || ["a", "an", "writing", "drafting", "preparing"].contains($0) || forms.contains($0)
                }
                let length: Int
                if let requested, !requested.isEmpty, target.starts(with: requested) {
                    length = requested.count
                } else if let noun = target.first, subjects.contains(noun) {
                    guard noun == title.last || (["one", "version", "draft", "document"].contains(noun) &&
                          !forms.isDisjoint(with: phrase[..<target.startIndex])) else { return .separate }
                    length = 1
                } else {
                    return .other
                }
                let rest = target.dropFirst(length)
                if let next = rest.first {
                    let about = rest.drop { $0 == "aimed" || $0 == "intended" }
                    if let topic = about.first, ["for", "on", "about", "at"].contains(topic) {
                        let named = about.dropFirst().prefix { !["with", "using", "and", "including", "in", "from", "at", "near"].contains($0) }
                            .filter { !Self.articles.contains($0) && !["a", "an"].contains($0) }
                        if !named.isEmpty && scope.isDisjoint(with: named) { return .separate }
                    } else if !["to", "with", "in", "now", "instead", "as"].contains(next), !next.hasSuffix("ed"), !next.hasSuffix("ing") {
                        return .other
                    }
                }
                return proposed ? .offer : .started
            }
            func denied(_ terms: ArraySlice<String>) -> Bool {
                terms.contains { ["no", "not", "cannot", "unable", "failed", "never"].contains($0) || $0.hasSuffix("n't") }
            }
            func object(after index: Int) -> Bool {
                let phrase = words[(index + 1)...]
                if previous(phrase) { return true }
                let endings = [["from", "here"], ["in", "this", "chat"], ["here"], ["too"], ["as", "well"], ["directly"], ["now"], ["right", "now"]]
                return endings.contains { phrase.suffix($0.count).elementsEqual($0) && previous(phrase.dropLast($0.count)) }
            }
            let edit: Set<String> = ["change", "modify", "update", "revise", "edit", "replace", "rewrite", "amend"]
            if let action = words.firstIndex(where: edit.contains), object(after: action), denied(words[..<action]) {
                return .contradiction
            }
            if let action = words.firstIndex(where: { ["start", "begin", "started", "began", "begun", "starting"].contains($0) }),
               let actor = words.first, ["i", "i've", "i'm", "i'll", "we", "we've", "we're", "we'll"].contains(actor),
               words[1..<action].allSatisfy({ ["can", "could", "will", "have", "already", "just", "now", "also"].contains($0) }) {
                let proposed = ["start", "begin"].contains(words[action]) || words[1..<action].contains { ["can", "could", "will"].contains($0) }
                return revision(words[(action + 1)...], proposed: proposed)
            }
            let stopped: Set<String> = ["stopped", "canceled", "cancelled", "halted", "pulled", "withdrawn"]
            let cancel = stopped.union(["stop", "cancel", "halt", "pull", "withdraw"])
            if let action = words.firstIndex(where: cancel.contains), object(after: action) {
                return denied(words[..<action]) ? .contradiction : .accurate
            }
            if let action = words.firstIndex(where: { ["left", "leaving", "kept", "keeping"].contains($0) }), !denied(words[..<action]) {
                let rest = words[(action + 1)...]
                let name = rest.prefix { !["alone", "untouched", "intact", "running", "going", "unchanged", "in", "as", "where"].contains($0) }
                let result = rest.dropFirst(name.count)
                if previous(name), let first = result.first,
                   !["in", "as", "where"].contains(first) || result.starts(with: ["in", "place"]) ||
                    result.starts(with: ["as", "is"]) || result.starts(with: ["as", "it", "was"]) || result.starts(with: ["where", "it", "was"]) {
                    return .contradiction
                }
            }
            let auxiliary: Set<String> = ["can", "cannot", "could", "will", "should", "would", "may", "might", "was", "is", "are", "has", "still"]
            let intended = clause.contains(#/(?i)\bto\s+be\s+delivered\b/#)
            let subject = words.prefix { !auxiliary.contains($0) && !$0.hasSuffix("n't") && !(intended && $0 == "to") }
            if !stopped.isDisjoint(with: words), previous(subject) {
                return denied(words[...]) ? .contradiction : .accurate
            }
            guard !denied(words[...]) else { return .other }
            let future = words.contains { ["still", "may", "might", "could", "will", "would", "should"].contains($0) || $0.hasSuffix("'ll") }
            if future, let receive = words.firstIndex(where: { ["receive", "get", "see", "send", "deliver", "show"].contains($0) }) {
                let target = words[(receive + 1)...].drop { $0 == "you" }.prefix { !["here", "soon", "later", "when"].contains($0) }
                if let pair = pair(target) { return pair }
                if object(after: receive) { return .contradiction }
            }
            let pending = clause.contains(#/(?i)\b(?:is|are)\s+(?:still\s+)?(?:running|underway|coming|in\s+progress|on\s+the\s+way|being\s+(?:written|delivered))\b/#)
            let delivery = words.contains { ["arrive", "appear", "deliver", "delivered", "finish"].contains($0) } ||
                clause.contains(#/(?i)\b(?:show\s+up|come\s+through|reach\s+you)\b/#)
            guard pending || intended || (future && delivery) else { return .other }
            if let pair = pair(subject) { return pair }
            return previous(subject) ? .contradiction : .other
        }
    }

    static let revisionReceipt = "I’ve started revising the document."

    static func documentReply(_ text: String, documents: [[String: NativeJSONValue]], outcome: String, retired: RetiredDraft? = nil) -> String {
        reviewedDocument(text, documents: documents, outcome: outcome, retired: retired).text
    }

    private static func reviewedDocument(_ text: String, documents: [[String: NativeJSONValue]], outcome: String?,
                                         retired: RetiredDraft?) -> (text: String, subject: RetiredDraft.Reference) {
        let names = documents.compactMap { NativeActionDescription.string($0, "title") }
        let headings = names.map(documentHeading)
        let titles = Set(headings.compactMap(\.last))
        let formats: Set<String> = ["document", "file", "draft", "pdf", "markdown"]
        let documents = titles.union(formats).union(["it", "it's"])
        let subjects = documents.union(["work", "request"]).union(NativeOnItsOwn.tokens(NativeTaskTools.toolName).suffix(1))
        let status: Set<String> = ["start", "started", "starting", "begin", "began", "begun", "finish", "finished", "complete", "completed",
                                   "reworked", "revised", "edited", "rewrote", "rewritten", "updated", "redrafted", "replaced",
                                   "done", "ready", "create", "created", "written", "wrote", "prepared", "saved", "queued", "failed", "running", "underway"]
        let modifiers: Set<String> = ["a", "an", "the", "my", "our", "your", "its", "this", "that", "new", "updated", "finished", "requested",
                                      "original", "revised", "replacement", "final", "already", "now", "just", "also"]
        let qualifier: Set<String> = ["for", "before", "after", "without", "from", "with", "because", "if", "when", "unless", "about", "on", "of"]
        let destination: Set<String> = ["in", "into", "to", "at", "under", "as", "inside", "on", "onto"]
        let versions: Set<String> = ["version", "draft", "revision", "rewrite", "copy", "edition", "update"]
        let linking: Set<String> = ["is", "was", "has", "had", "been", "now", "already", "just", "not", "isn't", "wasn't", "t", "isn", "wasn", "s"]
        func namesDraft(_ phrase: ArraySlice<String>) -> Bool {
            for index in phrase.indices where subjects.contains(phrase[index]) {
                let before = phrase[..<index]
                guard before.indices.allSatisfy({ position in
                    let word = before[position]
                    return !qualifier.contains(word) || (word == "of" && before[..<position].last.map(versions.contains) == true)
                }) else { continue }
                let suffix = phrase[(index + 1)...].drop { formats.contains($0) || (titles.contains(phrase[index]) && versions.contains($0)) }
                if let next = suffix.first, !linking.contains(next), !next.hasSuffix("ing"),
                   !(destination.contains(next) && documents.contains(phrase[index])),
                   !(titles.contains(phrase[index]) && qualifier.contains(next)) { continue }
                if before.isEmpty || before.last.map(modifiers.contains) == true { return true }
                if headings.contains(where: { $0.count > 1 && phrase[...index].suffix($0.count).elementsEqual($0) }) { return true }
            }
            return false
        }
        func claimsStatus(_ words: [String]) -> Bool {
            for index in words.indices where status.contains(words[index]) {
                if namesDraft(words[..<index]) || namesDraft(words[(index + 1)...]) { return true }
            }
            return false
        }
        func describesStart(_ clause: Substring) -> Bool {
            if outcome?.contains(clause) == true { return true }
            let words = NativeOnItsOwn.tokens(String(clause))
            if outcome == nil, names.isEmpty || !words.contains("replacement") { return false }
            if words == ["done"] || words == ["all", "done"] || claimsStatus(words) { return true }
            let parts = clause.split { ",:".contains($0) }
            return parts.count > 1 && parts.contains { claimsStatus(NativeOnItsOwn.tokens(String($0))) }
        }
        let draft = NativeServiceDisplay.review(Artifact.opened(text), keepingInlineCode: true)
        var changes = [(Range<String.Index>, String)]()
        var antecedent = retired?.subject ?? .other
        var announced = false
        draft.prose.enumerateSubstrings(in: draft.prose.startIndex..<draft.prose.endIndex, options: .bySentences) { part, range, _, _ in
            guard let sentence = part?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty else { return }
            let parts = retired == nil
                ? sentence.split(separator: #/(?i);\s*|,?\s+(?:but|and|yet|while|although|however),?\s+/#)
                : sentence.split(separator: #/(?i)(?:;\s*|\s+\p{Pd}\s+)(?:(?:but|and|yet|while|although|however|so|because),?\s+)?|,?\s+(?:but|and|yet|while|although|however|so|because),?\s+/#)
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = sentence
            let words = tagger.tags(in: sentence.startIndex..<sentence.endIndex, unit: .word, scheme: .lexicalClass,
                                    options: [.omitPunctuation, .omitWhitespace])
            func predicate(_ phrase: Substring) -> Bool {
                let first = words.first { $0.1.lowerBound >= phrase.startIndex && $0.1.lowerBound < phrase.endIndex && $0.0 != .adverb }
                return first?.0 == .verb || first?.0 == .adjective
            }
            func namesObject(_ phrase: Substring) -> Bool {
                let direct = words.drop { $0.1.lowerBound < phrase.startIndex }.prefix { $0.1.lowerBound < phrase.endIndex && $0.0 != .preposition }
                return direct.contains { tag, range in
                    tag == .noun || (tag == .pronoun && !["i", "we"].contains(phrase[range].lowercased()))
                }
            }
            func continuesDescription(_ part: Substring, after previous: Substring) -> Bool {
                let join = sentence[previous.endIndex..<part.startIndex]
                guard join.localizedCaseInsensitiveContains("and"),
                      previous.contains(#/(?i)\b\w+ing\b/#), part.contains(#/(?i)^\w+ing\b/#) else { return false }
                let phrase = words.filter { $0.1.lowerBound >= part.startIndex && $0.1.lowerBound < part.endIndex }
                return !phrase.dropFirst().contains { tag, range in
                    tag == .verb && !part[range].hasSuffix("ing") && (range == phrase.last?.1 || part[range].hasSuffix("s") || part[range].hasSuffix("ed"))
                }
            }
            var clauses = [Substring]()
            for part in parts {
                if let previous = clauses.last, let retired, !previous.contains(#/(?i)\band\b/#),
                   sentence[previous.endIndex..<part.startIndex].localizedCaseInsensitiveContains("and"),
                   retired.reference(sentence[previous.startIndex..<part.endIndex], after: antecedent) == .joined {
                    clauses[clauses.count - 1] = sentence[previous.startIndex..<part.endIndex]
                } else if let previous = clauses.last, predicate(part),
                          !namesObject(previous) || (describesStart(previous) && (!namesObject(part) || continuesDescription(part, after: previous))) {
                    clauses[clauses.count - 1] = sentence[previous.startIndex..<part.endIndex]
                } else {
                    clauses.append(part)
                }
            }
            var describingStart = false
            let statements = clauses.flatMap { clause -> [Substring] in
                guard outcome == revisionReceipt, let retired else { return [clause] }
                if retired.reference(clause, after: antecedent) == .started { describingStart = true }
                guard describingStart else { return [clause] }
                return clause.split(separator: #/(?i)(?:,\s*|\s+)(?:with|which(?:\s+means)?|meaning|so(?:\s+that)?)\s+|,\s+/#)
            }
            func otherPair(_ clause: Substring, after previous: Substring?) -> Bool {
                guard let retired else { return false }
                let forms: Set<String> = ["documents", "copies", "drafts", "files", "versions"]
                func namesAnother(_ part: Substring) -> Bool {
                    words.contains { tag, range in
                        guard tag == .noun, range.lowerBound >= part.startIndex, range.upperBound <= part.endIndex else { return false }
                        let name = part[range].lowercased()
                        let root = name.hasSuffix("s") ? String(name.dropLast()) : name
                        return !forms.contains(name) && !RetiredDraft.edits.contains(root) && !retired.title.contains(root) &&
                            !retired.scope.contains(name) && !retired.scope.contains(root) && !retired.subjects.contains(root)
                    }
                }
                guard namesAnother(clause) else { return false }
                let terms = words.filter { $0.1.lowerBound >= clause.startIndex && $0.1.upperBound <= clause.endIndex }
                if let count = terms.firstIndex(where: { ["two", "both"].contains(clause[$0.1].lowercased()) }) {
                    let named = terms[(count + 1)...].prefix { $0.0 != .verb }
                    if let kind = named.prefix(while: { $0.0 != .preposition }).last, forms.contains(clause[kind.1].lowercased()),
                       let end = named.last?.1.upperBound, namesAnother(clause[terms[count].1.upperBound..<end]) { return true }
                    guard terms[..<count].allSatisfy({ $0.0 == .determiner }) else { return false }
                } else {
                    guard let previous, sentence[previous.endIndex..<clause.startIndex].contains(#/(?i)\band\b/#),
                          namesAnother(previous) else { return false }
                }
                guard let subject = terms.firstIndex(where: { $0.0 == .noun }) else { return false }
                let predicate = terms[(subject + 1)...].drop { $0.0 != .verb }
                let outcomes = status.union(["pending", "requested", "ordered", "approved", "canceled", "cancelled", "sent", "coming",
                                             "submitted", "delayed", "delivered", "received", "issued", "rejected", "stopped"])
                return predicate.contains { outcomes.contains(clause[$0.1].lowercased()) }
            }
            var previous: Substring?
            var singular = Set<String.Index>()
            let independent = statements.split { clause in
                defer { previous = clause }
                let subject = retired?.reference(clause, after: antecedent) ?? .other
                if subject == .other, !describesStart(clause), otherPair(clause, after: previous) {
                    antecedent = .otherPair
                    return false
                }
                if (antecedent.pair || (antecedent.previous && announced)) && clause.contains(#/(?i)^neither\s+will\s+be\s+(sent|shared|posted|published)\b/#) {
                    singular.insert(clause.startIndex)
                }
                if antecedent == .started, subject == .other, let retired {
                    let details = NativeOnItsOwn.tokens(String(clause))
                    if let first = details.first, linking.contains(first), !details.contains("being"), claimsStatus(["it"] + details) { return true }
                    if !retired.scope.isDisjoint(with: details) && !describesStart(clause) { return false }
                }
                antecedent = subject
                if subject.pair || subject == .contradiction || (subject == .offer && !names.isEmpty) { return true }
                if subject == .separate { return false }
                if subject == .started, outcome == revisionReceipt {
                    defer { announced = true }
                    return announced
                }
                return describesStart(clause)
            }
            guard independent.first?.count != statements.count || !singular.isEmpty else { return }
            let remaining = independent.compactMap { group -> String? in
                guard let first = group.first, let last = group.last else { return nil }
                var fragment = String(sentence[first.startIndex..<last.endIndex])
                if singular.contains(first.startIndex), let lead = fragment.firstMatch(of: #/(?i)^neither\s+will\b/#) {
                    fragment.replaceSubrange(lead.range, with: "The draft won’t")
                } else if first.startIndex != sentence.startIndex {
                    if predicate(first), !first.contains(#/(?i)^\w+ing\b/#),
                       let actor = words.first.map({ sentence[$0.1] }), ["i", "we"].contains(actor.lowercased()) {
                        fragment = actor + " " + fragment
                    } else {
                        fragment = fragment.prefix(1).uppercased() + fragment.dropFirst()
                    }
                }
                if last.endIndex != sentence.endIndex { fragment += "." }
                return fragment
            }
            if remaining.isEmpty {
                changes.append((range, ""))
            } else if let body = draft.prose[range].range(of: sentence) {
                changes.append((body, remaining.joined(separator: " ")))
            }
        }
        if outcome == nil, changes.isEmpty { return (text, antecedent) }
        var kept = draft.prose
        for (range, words) in changes.reversed() { kept.replaceSubrange(range, with: words) }
        let result = [kept.trimmingCharacters(in: .whitespacesAndNewlines), draft.kept, announced ? "" : outcome ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        return (result, antecedent)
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

    static func accepted(in references: [NativeTaskReference], for turn: NativeConversationTurn) -> NativeCompanionTaskPayload? {
        let replies = references.filter { $0.origin.conversationID == turn.conversationID && $0.origin.userMessageID == turn.userMessageID }
        guard replies.count == 1, let reply = replies.first, reply.origin.assistantMessageID == turn.assistantMessageID,
              reply.deliveryState == .accepted, reply.replacedBy == nil, reply.pendingChange == nil, reply.revoked != true,
              !reply.cancelRequested, reply.snapshot?.cancelRequested != true, reply.snapshot?.state != .canceled,
              let payload = reply.request.dot, payload.mode == "manual", payload.inReply, payload.readsMessage else { return nil }
        return payload
    }

    static func replacesProposal(_ proposal: NativeToolActivity, read: String, asked: String, start: Pending,
                                 handoff: NativeCompanionTaskPayload) -> Bool {
        guard start.started, NativeToolActivityText.fields(proposal.request)?.isEmpty == true,
              handoff.said == asked, handoff.assignment == start.objective.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        let lookup = Lookup(name: proposal.name)
        let request = lookup.clauses(asked)
        let names = request.flatMap(lookup.targets)
        let work = lookup.clauses(handoff.assignment, retaining: Set(names.joined()))
        let source = Set(lookup.clauses(read).flatMap(\.phrases).joined())
        let dates = lookup.dates(in: request)
        guard !source.isEmpty, source.isSubset(of: request.flatMap(\.phrases).joined()), dates == lookup.dates(in: work),
              work.allSatisfy({ lookup.consistent($0, names: names, source: source, dates: dates) }) else { return false }
        if names.count == 1 {
            let fresh = request.contains { !lookup.refresh.isDisjoint(with: $0.modifiers(of: names[0])) }
            return lookup.covers(names[0], source: source, fresh: fresh, work: work)
        }
        var remaining = lookup.requests(request).sorted { $0.phrases.count > $1.phrases.count }
        guard remaining.allSatisfy({ !$0.phrases.isEmpty }) else { return false }
        for item in lookup.requests(work) {
            guard !item.phrases.isEmpty else { return false }
            if remaining.isEmpty {
                guard item.clause.detail, !lookup.directed(item.clause) else { return false }
                continue
            }
            var rest = item.phrases[...]
            while let index = remaining.firstIndex(where: { $0.days == item.days && rest.starts(with: $0.phrases) }) {
                rest = rest.dropFirst(remaining.remove(at: index).phrases.count)
            }
            guard rest.isEmpty else { return false }
        }
        return remaining.isEmpty
    }

    private struct Lookup {
        typealias Phrase = [String]
        struct Clause {
            let sentence: String.Index
            let tokens: [String]
            let detail: Bool
            let excluded: [String]
            let phrases: [Phrase]
            let places: Set<Phrase>
            let labels: Set<Phrase>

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
        let relative: Set<String> = ["today", "tomorrow", "yesterday"]
        let previous: Set<String> = ["cached", "earlier", "prior", "reuse", "previous", "old", "saved", "stored"]
        let actions: Set<String> = ["run", "lookup", "check", "read", "fetch", "retrieve", "query"]
        let descriptors: Set<String>

        init(name: String) {
            self.name = name
            descriptors = refresh.union(relative).union(NativeOnItsOwn.tokens(name))
                .union(["current", "conditions", "reading", "observation", "query", "data", "report", "tool"])
        }

        var instructions: Set<String> { actions.union(["get", "take", "make", "switch", "instead", "replace"]) }

        func clauses(_ text: String, retaining namesToKeep: Set<String> = []) -> [Clause] {
            let reports: Set<String> = ["report", "include", "show", "give", "list", "provide", "display", "return", "reply", "answer", "cite", "format", "if", "keep"]
            func normalized(_ text: String) -> String {
                name == NativeWeatherTools.toolName ? NativeWeatherLookup.expandedRegions(text) : text
            }
            let commands = instructions.union(reports)
            let prepositions: Set<String> = ["in", "for", "near", "at", "from"]
            let active = text.replacingOccurrences(of: "’", with: "'")
                .replacing(#/(?i)\b(?:brand[- ]new|up[- ]to[- ]date)\b/#, with: "fresh")
                .replacing(#/(?i)\blook up\b/#, with: "lookup").replacing(#/(?i)\bright now\b/#, with: "now")
                .replacing(#/,\s+(\p{L}+)\b/#) { commands.contains($0.1.lowercased()) ? ": " + $0.1 : String($0.0) }
            let parentheses = active.ranges(of: #/\([^()]*\)/#)
            let qualifiers = refresh.union(previous)
            return active.split(separator: #/[.!?;\n]/#).flatMap { sentence in
                let tokens = NativeOnItsOwn.tokens(String(sentence)).drop(while: { $0 == "please" })
                let reporting = sentence.trimmingCharacters(in: .whitespaces).hasPrefix("-") ||
                    tokens.first.map(reports.contains) == true || (tokens.first == "use" && !formats.isDisjoint(with: tokens))
                let includes = sentence.firstRange(of: #/(?i)\bincluding\b/#)?.upperBound ?? sentence.endIndex
                return sentence.split(separator: #/(?i)[():]|\b(?:and|then|also|plus|but|as|including)\b/#).compactMap { part -> Clause? in
                    let halves = part.split(separator: #/(?i)\b(?:no|not|never|without|instead of|rather than|except)\b|n't\b/#,
                                            maxSplits: 1, omittingEmptySubsequences: false)
                    let original = normalized(String(halves[0]))
                    let affirmative = NativeResearchEvidence.affirmative(original)
                    let words = NativeOnItsOwn.tokens(affirmative)
                    let labels = String(halves[0]).matches(of: #/\b\p{Lu}[\p{L}']*(?:[ ,]+\p{Lu}[\p{L}']*)*/#).map {
                        NativeOnItsOwn.tokens(normalized(String($0.output)))
                    }
                    let subjects = NativeTaskCallLedger.subjectTerms(affirmative.lowercased(), skippingModifiersOf: namesToKeep.isEmpty ? [] : descriptors)
                    let terms = Set(subjects).subtracting(routine).subtracting(prepositions).union(namesToKeep)
                    let phrases = words.split { !terms.contains($0) }
                    let places = phrases.filter { phrase in
                        let marker = words[..<phrase.startIndex].last { !routine.contains($0) }
                        return marker.map(prepositions.contains) == true
                    }
                    if !namesToKeep.isEmpty, let aside = parentheses.first(where: { $0.contains(part.startIndex) }),
                       halves.count == 1, affirmative == original, !reporting, namesToKeep.isDisjoint(with: words),
                       roles.isDisjoint(with: words), places.isEmpty || instructions.isDisjoint(with: words),
                       !words.contains("use"), !words.contains("instead"), words.first.map(commands.contains) != true {
                        guard !qualifiers.isDisjoint(with: words) || !days(words).isEmpty else { return nil }
                        let lead = active[..<aside.lowerBound]
                        let start = lead.lastIndex { ".!?;:\n".contains($0) }.map { active.index(after: $0) } ?? active.startIndex
                        let context = String(lead[start...])
                        if NativeResearchEvidence.affirmative(context) != context { return nil }
                    }
                    let excluded = halves.count == 2 ? NativeOnItsOwn.tokens(String(halves[1])) :
                        (affirmative == original ? [] : Array(NativeOnItsOwn.tokens(original).dropFirst(words.count + 1)))
                    return Clause(sentence: sentence.startIndex, tokens: words, detail: reporting || part.startIndex >= includes,
                                  excluded: excluded, phrases: phrases.map(Array.init), places: Set(places.map(Array.init)), labels: Set(labels))
                }
            }
        }

        func sameReading(_ proposed: String, _ accepted: String, asked: String, earlier: String?) -> Bool {
            let question = NativeWeatherLookup.expandedRegions(asked).replacingOccurrences(of: "’", with: "'")
            let words = NativeOnItsOwn.tokens(question).drop(while: { $0 == "please" })
            let target: Phrase
            if words.first == "use", let end = words.firstIndex(of: "as") {
                target = Array(words[..<end].dropFirst())
            } else {
                let terms = Set(words).subtracting(routine).subtracting(instructions).subtracting(["in", "for"])
                let names = clauses(question.replacing(#/[.\p{Pd}]/#, with: " "), retaining: terms).flatMap(targets)
                guard names.count == 1, let name = names.first else { return false }
                target = name
            }
            guard !target.isEmpty else { return false }
            let pattern = target.map(NSRegularExpression.escapedPattern).joined(separator: #"(?:\h+|\h*[,.\p{Pd}]\h*)"#)
            func facts(_ text: String, quoted: Bool = false) -> Set<Phrase>? {
                var result = Set<Phrase>()
                var bound = false
                var reading = false
                let normalized = NativeWeatherLookup.expandedRegions(text).replacingOccurrences(of: "’", with: "'")
                    .replacingOccurrences(of: "\\b\(pattern)\\b", with: target.joined(separator: " "), options: [.regularExpression, .caseInsensitive])
                    .replacing(#/(?i)\blook up\b/#, with: "lookup")
                for sentence in normalized.split(separator: #/[!?;\r\n]|[.:](?!\d)/#) {
                    let words = sentence.split(separator: #/\s+|,(?!\d)/#).map { $0.lowercased() }.drop(while: { $0 == "please" })
                    guard let verb = words.first else { continue }
                    if words.starts(with: ["do", "not"]) || verb == "don't" {
                        for rule in words.dropFirst(verb == "don't" ? 1 : 2).split(separator: "or") {
                            let limit = rule.first == "guess" && rule.last.map(roles.contains) == true
                                ? rule.filter { !["the", "any", "other"].contains($0) } : Array(rule)
                            result.insert(["not"] + limit)
                        }
                        continue
                    }
                    if quoted {
                        if words.last.map(roles.contains) == true, words.starts(with: ["i", "have", "not"]),
                           words.count == 6, ["provided", "specified", "given"].contains(words.dropFirst(3).first ?? "") { continue }
                        guard words.contains("weather"), words.allSatisfy({ routine.contains($0) ||
                            ["can", "could", "you", "my", "local", "weather", "current"].contains($0) }) else { return nil }
                        continue
                    }
                    let binding = words.split(separator: "as", maxSplits: 1)
                    if words.elementsEqual(target) || (binding.count == 2 && binding[0].elementsEqual(["use"] + target) &&
                        roles.contains(binding[1].last ?? "") && binding[1].dropLast().allSatisfy(routine.contains)) {
                        bound = true
                        continue
                    }
                    let label = words.drop(while: routine.contains)
                    if label.first.map(roles.contains) == true, label.count == 5, ["provided", "chosen", "specified"].contains(label.dropFirst().first ?? ""),
                       label.suffix(3).elementsEqual(["by", "the", "user"]) { continue }
                    guard !reading, actions.contains(verb) || verb == "get" else { return nil }
                    reading = true
                    var subject = Array(words.dropFirst().drop(while: { $0 == "the" }))
                    if subject.suffix(3).elementsEqual(["for", "the", "user"]) { subject.removeLast(3) }
                    if subject.suffix(target.count).elementsEqual(target), let marker = subject.dropLast(target.count).last,
                       marker == "in" || marker == "for" {
                        subject.removeLast(target.count + 1)
                        bound = true
                    } else if subject.starts(with: target) {
                        subject.removeFirst(target.count)
                        bound = true
                    } else if subject.last == "there" {
                        subject.removeLast()
                    }
                    guard subject.contains("weather"), previous.isDisjoint(with: subject) else { return nil }
                    let goal = subject.replacing(["weather", "conditions"], with: ["weather"])
                    result.insert(goal == ["current", "weather"] ? ["weather"] : goal)
                }
                return quoted || (bound && reading) ? result : nil
            }
            guard let expected = facts(asked) else { return false }
            var context = Set<Phrase>()
            var first = proposed
            if let earlier, !earlier.isEmpty, proposed.hasPrefix(earlier), proposed.dropFirst(earlier.count).first?.isWhitespace == true {
                guard let limits = facts(earlier, quoted: true) else { return false }
                context = limits
                first = String(proposed.dropFirst(earlier.count))
            }
            guard let initial = facts(first), let final = facts(accepted) else { return false }
            return initial.union(context) == final && final == expected.union(context)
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

        struct Request {
            let clause: Clause
            var phrases: [Phrase]
            var days: Set<String>
            var hasTarget: Bool
        }

        func requests(_ clauses: [Clause]) -> [Request] {
            var requests = [Request]()
            for clause in clauses {
                let periods = days(clause.tokens)
                let named = !targets(clause).isEmpty
                let phrases = clause.phrases.map { $0.filter { !relative.contains($0) } }.filter { !$0.isEmpty }
                if let index = requests.indices.last, requests[index].clause.sentence == clause.sentence,
                   !requests[index].hasTarget || phrases.isEmpty {
                    requests[index].days.formUnion(periods)
                    requests[index].phrases += phrases
                    if named { requests[index].hasTarget = true }
                } else if !phrases.isEmpty || !periods.isEmpty {
                    requests.append(Request(clause: clause, phrases: phrases, days: periods, hasTarget: named))
                }
            }
            return requests
        }

        func days(_ words: [String]) -> Set<String> {
            relative.intersection(words.map { $0.hasSuffix("'s") ? String($0.dropLast(2)) : $0 })
        }

        func dates(in clauses: [Clause]) -> Set<String> {
            let requested = days(clauses.flatMap(\.tokens))
            return requested.isEmpty ? ["today"] : requested
        }

        func directed(_ item: Clause) -> Bool {
            !refresh.isDisjoint(with: item.words) || !instructions.isDisjoint(with: item.words) || !roles.isDisjoint(with: item.words) ||
                (item.words.contains("use") && !item.detail)
        }

        func withdrawn(_ item: Clause, names: [Phrase], source: Set<String>, dates: Set<String>) -> Bool {
            let denied = item.excluded
            guard !denied.isEmpty else { return false }
            if item.words.isEmpty && denied.first == "lookup" { return true }
            if !previous.isDisjoint(with: denied) { return false }
            if !days(denied).isDisjoint(with: dates) { return true }
            if !roles.isDisjoint(with: denied) {
                if names.count > 1 && !Set(denied).isDisjoint(with: ["first", "last", "second"]) { return true }
            }
            if !actions.isDisjoint(with: item.words) && !Set(denied).isDisjoint(with: ["authorized", "allowed", "permitted"]) { return true }
            let terms = denied.filter { word in
                !actions.contains(where: { NativeMemoryRetrieval.sameWord(word, $0) }) &&
                    !routine.contains(word) && !["for", "in", "this", "today"].contains(word)
            }
            if let omitted = subject(terms) {
                if names.contains(where: { $0.starts(with: omitted) }) { return true }
                return !refresh.isDisjoint(with: denied.replacing(omitted, with: [])) && roles.isDisjoint(with: denied)
            }
            return !source.isDisjoint(with: denied) || !actions.isDisjoint(with: denied) || !refresh.isDisjoint(with: denied)
        }

        func consistent(_ item: Clause, names: [Phrase], source: Set<String>, dates: Set<String>) -> Bool {
            guard !withdrawn(item, names: names, source: source, dates: dates),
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
                } else if !narrow && names.contains(where: { $0.count > 1 && item.labels.contains($0) && place.starts(with: $0) }) {
                    continue
                } else if !named.isDisjoint(with: place) || (specifies && phrase.contains("only")) ||
                            ((narrow || specifies) && item.places.contains(phrase)) {
                    return false
                }
            }
            return true
        }

        func names(_ phrase: Phrase, target: Phrase) -> Bool {
            guard phrase.suffix(target.count).elementsEqual(target) else { return false }
            let prefix = Array(phrase.dropLast(target.count))
            return prefix.isEmpty || (!roles.isDisjoint(with: prefix) && subject(prefix) == nil)
        }

        func covers(_ target: Phrase, source: Set<String>, fresh: Bool, work: [Clause]) -> Bool {
            var found = false
            var refreshed = false
            var confirmed = Set<String>()
            for item in work {
                let subjects = targets(item)
                let matches = subjects.count == 1 && names(subjects[0], target: target)
                let words = item.modifiers(of: target)
                if subjects.isEmpty, !actions.isDisjoint(with: words), !roles.isDisjoint(with: words),
                   let first = item.tokens.firstIndex(where: roles.contains), first > 0, !routine.contains(item.tokens[first - 1]),
                   subject(Array(item.tokens[1...first])) != nil { return false }
                if !matches && instructions.isDisjoint(with: words) && roles.isDisjoint(with: words) {
                    if item.detail { continue }
                    if found, let noun = subjects.first, subjects.count == 1, noun.count == 1, item.places.isEmpty,
                       words.contains("the"), !refresh.isDisjoint(with: words), !item.labels.contains(noun),
                       Set(noun).isDisjoint(with: target) { continue }
                }
                guard subjects.isEmpty || matches else { return false }
                found = found || matches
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
