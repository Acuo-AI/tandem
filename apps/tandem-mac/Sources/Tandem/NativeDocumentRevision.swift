import Foundation
import GRDB

struct NativeDocumentRevision {
    let title: String
    let text: String
    let base: ArtifactVersion
    let unclear: Bool
    static let clarify = "Which passage in the document should I change?"

    private struct Replacement {
        let old: String
        let new: String
        let field: [String]
    }

    private static func replacement(_ request: String) -> Replacement? {
        let instruction = request.replacingOccurrences(of: #"(?i)^revise "[^\n]*?":\s*"#, with: "", options: .regularExpression)
        let value = #"(?:"[^"\n]+"|“[^”\n]+”|'[^'\n]+'|[\p{L}\p{N}]+(?:[-:/.,][\p{L}\p{N}]+)*)"#
        let scope = #"(?:\s*[.!?]\s*(?:leave|keep|preserve)\b[^.!?\n]*\b(?:unchanged|intact|as is|the same))?"#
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
        return Replacement(old: old, new: new, field: field)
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
        return Self(title: row["title"], text: changed ?? saved, base: version, unclear: changed == nil)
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
