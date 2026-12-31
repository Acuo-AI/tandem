import Foundation
import GRDB

struct NativeDocumentRevision {
    let title: String
    let text: String
    let base: ArtifactVersion
    let unclear: Bool
    private let change: Replacement
    private let original: String
    static let clarify = "Which passage in the document should I change?"

    private struct Replacement {
        let old: String
        let new: String
        let field: [String]
        let preserved: String
    }

    private static func replacement(_ request: String) -> Replacement? {
        let instruction = request.replacingOccurrences(of: #"(?i)^revise "[^\n]*?":\s*"#, with: "", options: .regularExpression)
        let value = #"(?:"[^"\n]+"|“[^”\n]+”|'[^'\n]+'|[\p{L}\p{N}]+(?:[-:/.,][\p{L}\p{N}]+)*)"#
        let scope = #"(?:\s*[.!?]\s*(?:leave|keep|preserve)\b([^.!?\n]*)\b(?:unchanged|intact|as is|the same))?"#
        let pattern = #"(?i)^\s*(?:please\s+)?(?:change|update|replace)\s+(?:only|just)\s+(?:(?:the\s+)?([\p{L}\p{N} \-]+?)\s+from\s+)?("#
            + value + #")\s+(?:to|with)\s+("# + value + ")" + scope + #"[.!?]?\s*$"#
        let ns = instruction as NSString
        guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: instruction, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func literal(_ index: Int) -> String {
            let raw = ns.substring(with: match.range(at: index))
            return raw.first.map { "\"'“".contains($0) } == true ? String(raw.dropFirst().dropLast()) : raw
        }
        let old = literal(2)
        let new = literal(3)
        guard old != new else { return nil }
        let field = match.range(at: 1).location == NSNotFound ? [] : ns.substring(with: match.range(at: 1)).lowercased().split(separator: " ").map(String.init)
        let preserved = match.range(at: 4).location == NSNotFound ? "" : ns.substring(with: match.range(at: 4))
        return Replacement(old: old, new: new, field: field, preserved: preserved)
    }

    static func changing(_ text: String, request: String, proposal: String = "") -> String? {
        guard let change = replacement(request) else { return nil }
        return replacing(change, in: text, proposal: proposal)
    }

    private static func replacing(_ change: Replacement, in text: String, proposal: String) -> String? {
        let source = text as NSString
        let token = #"(?<![\p{L}\p{N}_])(?<![\p{L}\p{N}][-:/.,])"# + NSRegularExpression.escapedPattern(for: change.old)
            + #"(?![\p{L}\p{N}_]|[-:/.,][\p{L}\p{N}])"#
        guard let matches = try? NSRegularExpression(pattern: token).matches(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        let field = change.field
        let connectors: Set<String> = ["number", "no", "is", "value", "of", "at"]
        let introductions: Set<String> = ["the", "a", "an", "from", "at", "to", "on", "in", "by", "with", "via", "uses", "use"]
        let candidates = matches.filter { occurrence in
            guard let label = field.last else { return true }
            let line = source.lineRange(for: occurrence.range)
            let before = source.substring(with: NSRange(location: line.location, length: occurrence.range.location - line.location))
            let prefix = before.lowercased().replacingOccurrences(of: #"\bno\."#, with: "no", options: .regularExpression)
            let start = prefix.lastIndex(where: { ".!?,;".contains($0) }).map { prefix.index(after: $0) } ?? prefix.startIndex
            let clause = prefix[start...]
            let words = clause.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            guard let index = words.lastIndex(of: label) else { return false }
            let names = words[..<index]
            let qualifier = field.dropLast()
            if !names.suffix(qualifier.count).elementsEqual(qualifier) {
                guard names.last.map(introductions.contains) ?? true,
                      let heading = source.substring(to: line.location).split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("#") }) else { return false }
                let section = heading.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                guard section.suffix(qualifier.count).elementsEqual(qualifier) else { return false }
            }
            let between = words[(index + 1)...]
            if between.allSatisfy(connectors.contains) { return true }
            guard matches.count == 1, between.starts(with: ["as", "of"]),
                  !between.contains(where: { $0.contains(where: \.isNumber) || ["and", "or", "but"].contains($0) }) else { return false }
            return source.replacingCharacters(in: occurrence.range, with: change.new).utf8.elementsEqual(proposal.utf8)
        }
        guard candidates.count == 1, let selected = candidates.first else { return nil }
        return source.replacingCharacters(in: selected.range, with: change.new)
    }

    static func resolve(_ db: Database, directory: URL, conversationID: String, reply: UUID, user: UUID,
                        target: String, proposal: String) throws -> Self? {
        guard let request = try String.fetchOne(db, sql: "SELECT content FROM messages WHERE id = ? AND conversation_id = ? AND role = 'user'",
                                                arguments: [user.uuidString, conversationID]),
              let change = replacement(request),
              let asked = try LocalChatRepository.revisionAsked(db, messageID: reply.uuidString),
              let row = try Row.fetchOne(db, sql: """
                SELECT v.*, a.title FROM artifact_versions v JOIN artifacts a ON a.id = v.artifact_id
                WHERE a.id = ? AND a.kind = ? AND a.conversation_id = ? AND v.created_at <= ?
                ORDER BY v.ordinal DESC LIMIT 1
                """, arguments: [target, ArtifactKind.document.rawValue, conversationID, asked.timeIntervalSince1970]),
              let version = LocalChatRepository.decodeArtifactVersion(row), !version.details.unfinished,
              let saved = LocalChatRepository.versionText(version, directory: directory),
              LocalChatRepository.contentHash(Data(saved.utf8)) == version.contentHash else { return nil }
        let changed = replacing(change, in: saved, proposal: proposal)
        return Self(title: row["title"], text: changed ?? saved, base: version, unclear: changed == nil, change: change, original: saved)
    }

    static func verifiedDraft(_ drafts: [Artifact], in local: LocalChatRepository, turn: NativeConversationTurn) async -> Self? {
        guard let draft = drafts.first else { return nil }
        return try? await local.database.read { db in
            guard let target = try LocalChatRepository.revisionTarget(db, messageID: turn.assistantMessageID.uuidString),
                  try LocalChatRepository.revisionTarget(db, messageID: turn.userMessageID.uuidString) == target,
                  let edit = try resolve(db, directory: local.artifactDirectory, conversationID: turn.conversationID,
                                         reply: turn.assistantMessageID, user: turn.userMessageID, target: target, proposal: draft.content),
                  !edit.unclear else { return nil }
            let expected = edit.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !expected.isEmpty, drafts.allSatisfy({
                $0.type == .markdown && $0.content.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(expected.utf8)
            }) else { return nil }
            return edit
        }
    }

    var evidence: String {
        let field = change.field.joined(separator: " ")
        return "The reply includes the revised draft of \(title) with the requested edit to \(field.isEmpty ? "the text" : field) from \(change.old) to \(change.new). This confirms the draft only. No separate action is confirmed."
    }

    func describesDraft(_ prose: String) -> Bool {
        let title = NativeOnItsOwn.tokens(self.title)
        let documents = [title, Array(title.suffix(1)), ["document"], ["draft"], ["version"], ["text"]].filter { !$0.isEmpty }
        let field = NativeOnItsOwn.tokens(change.field.joined(separator: " "))
        let subjects = [field, Array(field.suffix(1))].filter { !$0.isEmpty }
        let edits: Set<String> = ["changed", "updated", "revised", "edited", "corrected", "replaced"]
        let linking: Set<String> = ["the", "your", "i", "i've", "have", "has", "been", "was", "with", "only", "just", "now"]
        let old = NSRegularExpression.escapedPattern(for: change.old)
        let new = NSRegularExpression.escapedPattern(for: change.new)
        let values = "\\b(?:(?i:from)\\s+\(old)\\s+)?(?i:to)\\s+\(new)(?=[.!,:;]?(?:\\s|\\z))"
        let shown = prose.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "**", with: "")
        var start = shown.startIndex
        while true {
            let value = shown.range(of: values, options: .regularExpression, range: start..<shown.endIndex)
            let clause = shown[start..<(value?.lowerBound ?? shown.endIndex)]
            var words = NativeOnItsOwn.tokens(String(clause))[...]
            if start == shown.startIndex, words.first == "done" { words = words.dropFirst() }
            if start == shown.startIndex, let first = words.first, ["here", "here's", "this"].contains(first) {
                let description = words.dropFirst().drop(while: { ["is", "the", "your"].contains($0) })
                if let adjective = description.first, edits.contains(adjective),
                   let document = documents.first(where: { description.dropFirst().starts(with: $0) }) {
                    words = description.dropFirst(1 + document.count)
                    if value == nil && words.isEmpty { return true }
                }
            }
            if start != shown.startIndex && value == nil {
                return words.isEmpty || words.elementsEqual(["as", "requested"]) || describesPreservation(String(clause))
            }
            var named = false
            var edited = value != nil
            while let word = words.first {
                if !named, let subject = subjects.first(where: { words.starts(with: $0) }) {
                    named = true
                    words = words.dropFirst(subject.count)
                } else {
                    if edits.contains(word) { edited = true }
                    else if !linking.contains(word) { return false }
                    words = words.dropFirst()
                }
            }
            guard named, edited else { return false }
            guard let value else { return true }
            start = value.upperBound
        }
    }

    private func describesPreservation(_ prose: String) -> Bool {
        guard !change.preserved.isEmpty,
              let end = prose.range(of: #"(?i)\b(?:is|are|remain|remains)\s+(?:all\s+)?(?:unchanged|untouched|intact)[.!]?\s*$"#,
                                    options: .regularExpression) else { return false }
        func topics(_ list: String) -> [[String]] {
            list.replacingOccurrences(of: #"(?i)\band\b"#, with: ",", options: .regularExpression)
                .split(separator: ",").map { Array(NativeOnItsOwn.tokens(String($0)).drop(while: { ["the", "my", "your"].contains($0) })) }
                .filter { !$0.isEmpty }
        }
        let requested = topics(change.preserved)
        let claims = topics(String(prose[..<end.lowerBound]))
        return !claims.isEmpty && claims.allSatisfy { claim in
            guard let topic = requested.first(where: { claim.suffix($0.count).elementsEqual($0) }) else { return false }
            let detail = Array(claim.dropLast(topic.count))
            return detail.isEmpty || [original, text].allSatisfy { Self.states(detail, about: topic, in: $0) }
        }
    }

    private static func states(_ detail: [String], about topic: [String], in document: String) -> Bool {
        let subject = Array(topic.dropLast())
        if topic.last == "time", !subject.isEmpty {
            return statedTime(for: subject, in: document) == [detail.joined(separator: ":")]
        }
        let names = [topic, subject].flatMap { name -> [[String]] in
            guard let last = name.last else { return [] }
            return [name, Array(name.dropLast()) + [last + "s"]]
        }
        var heading: [String] = []
        for line in document.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#") {
                heading = NativeOnItsOwn.tokens(String(line))
                continue
            }
            if topic == ["table"], heading.starts(with: detail), line.contains("|") { return true }
            for sentence in line.split(whereSeparator: { ".!?;".contains($0) }) {
                let words = NativeOnItsOwn.tokens(String(sentence)).drop(while: { $0 == "the" })
                if let name = names.first(where: { words.starts(with: $0) }) {
                    let value = words.dropFirst(name.count).drop(while: { $0 == "is" || $0 == "are" })
                    if value.elementsEqual(detail) { return true }
                }
            }
        }
        return false
    }

    private static func statedTime(for subject: [String], in document: String) -> Set<String> {
        var labels = Set<String>()
        var events = Set<String>()
        var heading: [String] = []
        let field = subject + ["time"]
        for line in document.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#") {
                heading = NativeOnItsOwn.tokens(String(line))
                continue
            }
            for sentence in line.split(whereSeparator: { ".!?;,".contains($0) }) {
                var start = sentence.startIndex
                for clock in sentence.matches(of: /\b\d{1,2}:\d{2}\b/) {
                    var before = NativeOnItsOwn.tokens(String(sentence[start..<clock.range.lowerBound]))
                    start = clock.range.upperBound
                    guard !before.contains(where: { ["not", "no", "never"].contains($0) || $0.hasSuffix("n't") }) else { continue }
                    while let last = before.last, ["at", "is", "was"].contains(last) { before.removeLast() }
                    let time = String(clock.output)
                    if before.suffix(field.count).elementsEqual(field) {
                        labels.insert(time)
                    } else if before.isEmpty {
                        if heading == subject { events.insert(time) }
                    } else {
                        let verb = before.removeLast()
                        let event = switch verb {
                        case "leave", "leaves", "leaving", "left", "depart", "departs", "departed", "departing": "departure"
                        case "arrive", "arrives", "arriving", "arrived": "arrival"
                        default: verb
                        }
                        if (before + [event]).suffix(subject.count).elementsEqual(subject) { events.insert(time) }
                    }
                }
            }
        }
        return labels.isEmpty ? events : labels
    }

    static func keepSources(_ db: Database, directory: URL, draft: inout ArtifactDraft, target: String?, base: String?) throws {
        guard let base, let target else { return }
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM artifact_versions WHERE artifact_id = ? AND id = ?", arguments: [target, base]),
              let version = LocalChatRepository.decodeArtifactVersion(row) else { throw DocumentEditError.missing }
        draft.details.sources = LocalChatRepository.keptSources(version.details.sources, text: String(decoding: draft.data, as: UTF8.self),
                                                                 was: LocalChatRepository.versionText(version, directory: directory))
    }

    static func apply(_ db: Database, directory: URL, reference: NativeTaskReference, to snapshot: inout NativeTaskSnapshot) throws {
        guard snapshot.state == .completed, snapshot.workerType == "document", reference.request.scheduleID == nil,
              let result = snapshot.result, result.kind == "document_report", result.stop == nil, !result.report.isEmpty,
              let target = try LocalChatRepository.revisionTarget(db, messageID: reference.origin.assistantMessageID.uuidString),
              let edit = try resolve(db, directory: directory, conversationID: reference.origin.conversationID,
                                     reply: reference.origin.assistantMessageID, user: reference.origin.userMessageID,
                                     target: target, proposal: result.report) else { return }
        if edit.unclear {
            snapshot.result?.documentCheck = NativeDocumentCheck(status: .unclear, version: edit.base.id, contentHash: edit.base.contentHash)
        }
        if !result.report.utf8.elementsEqual(edit.text.utf8) {
            snapshot.result?.report = edit.text
            snapshot.result?.summary = nil
        }
        snapshot.result?.title = edit.title
        snapshot.result?.revisionBase = edit.base.id
    }
}
