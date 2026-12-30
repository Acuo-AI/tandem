import Foundation
import GRDB

enum NativeReplyDocument {
    static let prefix = "reply-document:"

    private static func completedDraft(_ db: Database, reference: NativeTaskReference, snapshot: NativeTaskSnapshot) throws -> ArtifactDraft? {
        guard snapshot.state == .completed, reference.request.workerType == "document", reference.request.scheduleID == nil,
              reference.remoteTaskID == snapshot.id, reference.revoked != true, reference.replacedBy == nil, reference.pendingChange == nil,
              snapshot.result?.kind == "document_report", snapshot.result?.stop == nil, snapshot.result?.documentCheck?.status != .missing else { return nil }
        return try NativeTaskDelivery.libraryDraft(db, reference: reference, snapshot: snapshot, conversationID: reference.origin.conversationID)
    }

    static func adoptRevision(_ db: Database, directory: URL, reference: NativeTaskReference,
                              snapshot: NativeTaskSnapshot, blocks: [NativeDisplayBlock]) throws -> ArtifactVersion? {
        let message = reference.origin.assistantMessageID.uuidString
        guard snapshot.state == .completed, reference.request.workerType == "document",
              let target = try LocalChatRepository.revisionTarget(db, messageID: message),
              let draft = try completedDraft(db, reference: reference, snapshot: snapshot),
              try LocalChatRepository.artifactVersion(db, sourceKey: draft.sourceKey) == nil else { return nil }
        for block in blocks {
            guard case .artifact(let link) = block, link.isDocument, link.id.hasPrefix(prefix + message + ":"),
                  link.title == draft.title, link.report.utf8.elementsEqual(draft.data),
                  let version = try LocalChatRepository.artifactVersion(db, sourceKey: link.id),
                  version.artifactID == target, version.messageID == message, version.sourceKey == link.id, !version.details.unfinished,
                  version.contentHash == LocalChatRepository.contentHash(draft.data),
                  LocalChatRepository.versionText(version, directory: directory)?.utf8.elementsEqual(draft.data) == true else { continue }
            var details = version.details
            details.replySource = version.sourceKey
            try db.execute(sql: "UPDATE artifact_versions SET source_key = ?, details_json = ? WHERE id = ?",
                           arguments: [draft.sourceKey, String(decoding: try nativeTaskEncoded(details), as: UTF8.self), version.id])
            return version
        }
        return nil
    }

    static func projectedRevision(_ db: Database, message: UUID, target: String, title: String, content: Data) throws -> Bool {
        guard try LocalChatRepository.revisionTarget(db, messageID: message.uuidString) == target else { return false }
        let ids = try String.fetchAll(db, sql: """
            SELECT p.reference_id FROM native_task_projections p JOIN native_task_outbox o ON o.id = p.reference_id
            WHERE p.message_id = ? AND o.orphaned = 0
            """, arguments: [message.uuidString])
        for id in ids.compactMap(UUID.init(uuidString:)) {
            guard let reference = try LocalChatRepository.readTaskReference(db, id: id), reference.origin.assistantMessageID == message,
                  let snapshot = try LocalChatRepository.readTaskProjection(db, id: id)?.snapshot,
                  let saved = try completedDraft(db, reference: reference, snapshot: snapshot) else { continue }
            if saved.title == title && saved.data == content { return true }
        }
        return false
    }

    static func precedingDraft(_ db: Database, reference: NativeTaskReference, snapshot: NativeTaskSnapshot) throws -> ArtifactVersion? {
        guard reference.createRequest.workerType == "document", reference.request.scheduleID == nil,
              reference.remoteTaskID == snapshot.id, snapshot.state == .completed,
              let result = snapshot.result, result.kind == "document_report", result.stop == nil,
              result.revisionBase == nil, !result.report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let title = reference.request.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        let message = reference.origin.assistantMessageID.uuidString
        guard try LocalChatRepository.revisionTarget(db, messageID: message) == nil else { return nil }
        let rows = try Row.fetchAll(db, sql: """
            SELECT v.*, a.title FROM artifact_versions v JOIN artifacts a ON a.id = v.artifact_id
            WHERE v.message_id = ? AND a.conversation_id = ? AND a.kind = ? ORDER BY v.ordinal DESC
            """, arguments: [message, reference.origin.conversationID, ArtifactKind.document.rawValue])
        var draft: ArtifactVersion?
        for row in rows {
            let name: String = row["title"]
            guard name.caseInsensitiveCompare(title) == .orderedSame, let version = LocalChatRepository.decodeArtifactVersion(row),
                  version.sourceKey.hasPrefix(prefix + message + ":") else { continue }
            if let draft {
                if version.artifactID != draft.artifactID { return nil }
            } else {
                draft = version
            }
        }
        return draft
    }

    static func started(_ item: Artifact, in message: Message) -> Bool {
        message.toolActivities.contains { activity in
            guard activity.toolID == NativeTaskTools.toolID, activity.state == .succeeded,
                  let arguments = NativeToolActivityText.fields(activity.request), NativeTaskTools.createsDocument(arguments),
                  let outcome = NativeTaskTools.outcome(activity), [.started, .saved, .inProgress, .completed, .answered].contains(outcome) else { return false }
            let title = arguments["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            return title?.caseInsensitiveCompare(item.title) == .orderedSame
        }
    }

    static func named(_ item: Artifact, in request: String) -> Artifact? {
        guard item.type == .markdown, !item.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let positive = request.replacingOccurrences(of: #"(?i)\b(?:do not|don't|don’t|never|without|no)\s+(?:use |make |create |open |write |draft |save |prepare |produce |compose |want |need |a |an |the |editable |new )*(?:canvas|documents?)\b"#,
                                                    with: "", options: .regularExpression)
        let parts = positive.components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
        let requests = parts.filter { $0.range(of: #"(?i)\b(?:write|create|make|draft|save|prepare|produce|compose|want|need)\b[^.!?]*\bdocuments?\b"#,
                                               options: .regularExpression) != nil }
        guard !requests.isEmpty else { return nil }
        let canvas = positive.range(of: #"(?i)\bcanvas\b"#, options: .regularExpression) != nil
        if canvas && positive.range(of: #"(?i)\bcanvas\s+(?:called|named|titled)\b"#, options: .regularExpression) == nil { return nil }
        let title = NSRegularExpression.escapedPattern(for: item.title)
        let named = #"(?i)\bdocument\s+(?:called|named|titled)\s+["“']?("# + title
            + #")(?=["”',;]|\s*$|\s+(?:(?:and|plus)\s+)?(?:(?:make|create|open|write)\s+)?(?:a\s+|the\s+)?canvas\b)"#
        for part in requests {
            let line = part as NSString
            guard let match = try? NSRegularExpression(pattern: named).firstMatch(in: part, range: NSRange(location: 0, length: line.length)),
                  part.range(of: #"(?i)\b(?:in|on|using|as)\s+(?:a |the )?canvas\b"#, options: .regularExpression) == nil else { continue }
            var document = item
            document.title = line.substring(with: match.range(at: 1))
            if let first = item.content.firstIndex(where: \.isNewline), item.content[..<first] == "# " + item.title {
                document.content = "# " + document.title + item.content[first...]
            }
            return document
        }
        return canvas ? nil : item
    }
}

extension LocalChatRepository {
    static func saveReplyDocument(_ db: Database, directory: URL, draft: ArtifactDraft, revising target: String?,
                                  messageID: UUID, base: String?) throws -> [NativeDisplayBlock] {
        guard let row = try Row.fetchOne(db, sql: "SELECT display_blocks_json FROM messages WHERE id = ? AND conversation_id = ? AND role = 'assistant'",
                                         arguments: [messageID.uuidString, draft.conversationID]) else { throw DocumentEditError.missing }
        let bytes: Data? = row["display_blocks_json"]
        var blocks = try bytes.map { try JSONDecoder().decode([NativeDisplayBlock].self, from: $0) } ?? []
        if let target, try NativeReplyDocument.projectedRevision(db, message: messageID, target: target, title: draft.title, content: draft.data) {
            return blocks
        }
        var draft = draft
        try NativeDocumentRevision.keepSources(db, directory: directory, draft: &draft, target: target, base: base)
        let saved = try recordArtifact(db, directory: directory, draft: draft, revising: target)
        guard saved.contentHash == contentHash(draft.data), target == nil || target == saved.artifactID,
              let text = versionText(saved, directory: directory), text.utf8.elementsEqual(draft.data) else { throw DocumentEditError.missing }
        let block = NativeDisplayBlock.artifact(NativeResearchArtifact(id: draft.sourceKey, title: draft.title, report: text,
                                                                      sources: saved.details.sources, kind: "document"))
        if let index = blocks.firstIndex(where: { $0.id == block.id }) { blocks[index] = block }
        else { blocks.append(block) }
        try db.execute(sql: "UPDATE messages SET display_blocks_json = ? WHERE id = ?", arguments: [try nativeTaskEncoded(blocks), messageID.uuidString])
        return blocks
    }
}
