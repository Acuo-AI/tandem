import Foundation
import GRDB

extension LocalChatRepository {
    static func reconcileRecoveredLookups(_ db: Database, referenceID: UUID? = nil) throws {
        var query = """
            SELECT a.*, t.record_json, t.id AS turn_id, u.id AS asked_id, u.content AS question,
                   o.id AS work_id, o.reference_json, r.metadata_json AS delivery, r.content AS delivered_text
            FROM native_conversation_turns t
            JOIN messages a ON a.id = t.assistant_message_id AND a.conversation_id = t.conversation_id
            JOIN messages u ON u.id = t.user_message_id AND u.conversation_id = t.conversation_id
            JOIN native_task_projections p ON p.message_id = a.id
            JOIN native_task_outbox o ON o.id = p.reference_id AND o.conversation_id = t.conversation_id
            JOIN native_task_deliveries d ON d.reference_id = o.id AND d.conversation_id = t.conversation_id
            JOIN messages r ON r.id = d.message_id AND r.conversation_id = t.conversation_id
            WHERE t.state = 'interrupted' AND a.state = 'interrupted' AND a.role = 'assistant' AND a.failure = ?
              AND a.content_type = 'text' AND a.content = '' AND a.metadata_json IS NULL
              AND u.role = 'user' AND u.state = 'complete' AND u.content_type = 'text' AND u.attachments_json IS NULL
              AND o.orphaned = 0 AND d.kind = ? AND r.content_type = ? AND r.role = 'assistant'
              AND r.state = 'complete' AND r.failure IS NULL AND trim(r.content) != ''
            """
        var arguments: StatementArguments = [closedBeforeAnswer, NativeDeliveredMessage.result, MessageContentType.deliveredResult.rawValue]
        if let referenceID {
            query += " AND o.id = ?"
            arguments += [referenceID.uuidString]
        }
        for row in try Row.fetchAll(db, sql: query, arguments: arguments) {
            guard let reply = decodeMessages([row]).first, reply.attachments.isEmpty, reply.displayBlocks.isEmpty,
                  reply.sources.isEmpty, (reply.spokenText ?? "").isEmpty,
                  let raw: Data = row["reference_json"], let work = try? JSONDecoder().decode(NativeTaskReference.self, from: raw),
                  work.id.uuidString == row["work_id"], let task = work.completedLookup, let snapshot = work.snapshot, task.said == (row["question"] as String),
                  let report = snapshot.result?.report, let text: String = row["delivered_text"], text.hasSuffix(report),
                  let metadata: String = row["delivery"],
                  let delivery = try? JSONDecoder().decode(NativeDeliveredMessage.self, from: Data(metadata.utf8)),
                  delivery.isResult, delivery.finished, delivery.referenceID == work.id.uuidString,
                  !delivery.document, delivery.needsReview != true,
                  let record: String = row["record_json"],
                  var turn = try? JSONDecoder().decode(NativeConversationTurn.self, from: Data(record.utf8)),
                  turn.id.uuidString == row["turn_id"], turn.conversationID == row["conversation_id"], turn.userMessageID.uuidString == row["asked_id"],
                  turn.state == .interrupted, turn.stoppedByPerson != true, !turn.mayHaveEffect, turn.companionEvent == nil,
                  turn.assistantMessageID == reply.id, turn.assistantMessageID == work.origin.assistantMessageID,
                  turn.userMessageID == work.origin.userMessageID, turn.conversationID == work.origin.conversationID,
                  let original = turn.history.last, original.id == turn.userMessageID, original.role == "user",
                  original.text == task.said, original.attachments.isEmpty,
                  NativeCompanionHandoff.completeQuestion(reply.toolActivities, asked: original.text, content: reply.text,
                                                          delivered: snapshot),
                  try Bool.fetchOne(db, sql: """
                    SELECT 1 FROM native_task_outbox WHERE conversation_id = ? AND id != ?
                    AND CASE WHEN json_valid(CAST(reference_json AS TEXT))
                      THEN json_extract(CAST(reference_json AS TEXT), '$.origin.userMessageID') = ? ELSE 1 END LIMIT 1
                    """, arguments: [turn.conversationID, work.id.uuidString, turn.userMessageID.uuidString]) != true else { continue }
            turn.state = .complete
            try writeTurn(turn, db: db)
            try db.execute(sql: "UPDATE messages SET state='complete', failure=NULL WHERE id=?", arguments: [reply.id.uuidString])
        }
    }
}

private extension NativeTaskReference {
    var completedLookup: NativeCompanionTaskPayload? {
        guard deliveryState == .accepted, revoked != true, !cancelRequested, replacedBy == nil, pendingChange == nil,
              let task = request.dot, task.mode == "manual", task.inReply, origin.onItsOwn != true,
              let snapshot, snapshot.id == remoteTaskID, snapshot.state == .completed,
              !snapshot.cancelRequested, snapshot.payload == createRequest.payload, snapshot.payload.dot == task,
              let result = snapshot.result, result.query == task.assignment, result.stop == nil, result.leftUndone != true,
              result.usedNoTool != true, result.verificationNote == nil,
              !result.report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return task
    }
}

enum NativeRecoveredReading {
    static let context = NativeMemoryRetrievalLimits.commonWords.subtracting([
        "yesterday", "tomorrow", "before", "after", "then", "were", "was", "had", "will"
    ])

    static func answered(_ question: String, instructions: [Substring], by snapshot: NativeTaskSnapshot) -> Bool {
        guard let result = snapshot.result else { return false }
        let report = result.report.lowercased().replacingOccurrences(of: "’", with: "'")
        let answer = NativeOnItsOwn.tokens(report)
        guard !answer.isEmpty, !report.split(separator: #/[.!?;\n]/#).contains(where: { unconfirmed(NativeOnItsOwn.tokens(String($0))) }) else { return false }
        return snapshot.checkpoint.steps.contains { read in
            guard read.lookup == true, let subject = read.subject else { return false }
            let service = read.service?.trimmingCharacters(in: .whitespaces) ?? ""
            let source = #"(?i)\b(?:in|on|via|using|through|from|with)\s+"# + NSRegularExpression.escapedPattern(for: service) + #"\b"#
            let request = service.isEmpty ? question : question.replacingOccurrences(of: source, with: "", options: .regularExpression)
            let words = NativeOnItsOwn.tokens(request)
            let output = instructions.map { String($0) }.joined(separator: " ").lowercased()
            let counting = (request.lowercased() + " " + output).contains(#/\b(?:how many|counts?|number)\b/#)
            let states = Set(words + NativeOnItsOwn.tokens(output)).intersection(["on", "off"])
            for index in words.indices where ["and", "or", "then", "also", "plus", "while", "but"].contains(words[index]) {
                guard ["and", "or"].contains(words[index]), index > 0, index + 1 < words.count,
                      states.count == 2, Set([words[index - 1], words[index + 1]]) == states else { return false }
            }
            let ignored = context
                .union(["a", "whether", "check", "read", "find", "look", "quick", "counts", "count", "number", "individual"])
            let topics = Set(words).subtracting(ignored)
            let recorded = NativeOnItsOwn.tokens(subject)
            let connectors: Set<String> = ["in", "of", "at", "the", "a", "my", "our", "by", "from"]
            guard let first = words.firstIndex(where: topics.contains), let last = words.lastIndex(where: topics.contains),
                  words[first...last].allSatisfy({ topics.contains($0) || connectors.contains($0) }),
                  topics.allSatisfy({ topic in recorded.contains { NativeMemoryRetrieval.sameWord(topic, $0) } }),
                  matches(instructions, service: service, topics: topics) else { return false }
            if counting {
                return counted(report, states: states)
            }
            if answer == ["yes"] || answer == ["no"] { return true }
            if !states.isEmpty { return !Set(answer).isDisjoint(with: ["on", "off"]) }
            return answer.contains(where: { Int($0) != nil }) || topics.contains { topic in answer.contains { NativeMemoryRetrieval.sameWord(topic, $0) } }
        }
    }

    private static func unconfirmed(_ words: [String]) -> Bool {
        let unsupported: Set<String> = ["unknown", "unverified", "unconfirmed", "unavailable", "unable", "cannot", "failed", "unsure", "whether"]
        let action = #/^(?:chang(?:e|es|ed|ing)|modif(?:y|ied|ying|ications?)|adjust(?:s|ed|ing|ments?)?|alter(?:s|ed|ing|ations?)?)$/#
        let reading = #/^(?:verif(?:y|ied|ication)|confirm(?:ed|ation)?|check(?:ed)?|observ(?:e|ed|ations?)|measur(?:e|ed|ements?))$/#
        return words.indices.contains { index in
            let word = words[index]
            if unsupported.contains(word) { return true }
            guard word.hasSuffix("n't") || word == "not" || word == "never" else { return false }
            let scope = words[(index + 1)...].prefix { !["and", "but", "while", "then"].contains($0) }
            return !scope.contains { $0.contains(action) } || scope.contains { $0.contains(reading) }
        }
    }

    private static func counted(_ report: String, states: Set<String>) -> Bool {
        let numbers = NumberFormatter()
        numbers.locale = Locale(identifier: "en_US")
        numbers.numberStyle = .spellOut
        func number(_ word: String) -> Bool {
            Int(word) != nil || word == "none" || numbers.number(from: word) != nil
        }
        var covered = Set<String>()
        for sentence in report.split(separator: #/[.!?;\n]|\b(?:but|while)\b/#) {
            let all = NativeOnItsOwn.tokens(String(sentence))
            if states.isEmpty, all.contains(where: number) { return true }
            let parallel = all.filter { $0 != "and" }
            let labels = parallel.indices.filter { states.contains(parallel[$0]) }
            let values = parallel.indices.filter { number(parallel[$0]) }
            if labels.count == states.count, values.count == labels.count, labels.count > 1,
               let l = labels.first, let n = values.first, labels.last == l + 1, values.last == n + 1 {
                covered.formUnion(labels.map { parallel[$0] })
                continue
            }
            for clause in sentence.split(separator: #/,|\band\b/#) {
                let words = NativeOnItsOwn.tokens(String(clause))
                let readings = words.filter { states.contains($0) }
                guard !readings.isEmpty else { continue }
                let fields = words.compactMap { word -> Bool? in
                    if states.contains(word) { return true }
                    return number(word) ? false : nil
                }
                guard fields.contains(false) else { continue }
                if readings.count == 1 || (fields.count == 2 * readings.count && zip(fields, fields.dropFirst()).allSatisfy { $0 != $1 }) {
                    covered.formUnion(readings)
                }
            }
        }
        return !states.isEmpty && covered == states
    }

    private static func matches(_ instructions: [Substring], service: String, topics: Set<String>) -> Bool {
        let output = #"(?i)^(?:give|show|return|report|reply with) (?:just|only) (?:the )?(?:count|number|reading|value|status)\b"#
        let format = #"(?i)^(?:thanks|thank you|read[ -]only|(?:one|a single|\d+) (?:sentences?|lines?|words?)(?:,? no (?:\p{L}+ )?\p{L}+)?)$"#
        for instruction in instructions {
            let words = instruction.trimmingCharacters(in: .whitespaces)
            if words.range(of: format, options: .regularExpression) != nil { continue }
            if let verb = words.range(of: #"(?i)^(?:check|read|use) "#, options: .regularExpression) {
                let source = words[verb.upperBound...].replacingOccurrences(of: #"(?i) now$"#, with: "", options: .regularExpression)
                if !service.isEmpty && source.caseInsensitiveCompare(service) == .orderedSame { continue }
            }
            guard let prefix = words.range(of: output, options: .regularExpression) else { return false }
            let detail = words[prefix.upperBound...].lowercased()
            guard detail.isEmpty || (detail.hasPrefix(" of ") && detail.allSatisfy({ $0.isLetter || $0.isWhitespace })) else { return false }
            let terms = Set(NativeOnItsOwn.tokens(detail)).subtracting(context)
            guard terms.subtracting(["individual"]).isSubset(of: topics) else { return false }
        }
        return true
    }
}
