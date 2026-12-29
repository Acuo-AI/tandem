import Foundation

enum NativeCompanionHandoff {
    static let progress = "I’ve started checking. I’ll follow up here."

    static let failed = "I couldn’t start that request."

    static func failedStart(_ activities: [NativeToolActivity], excluding recorded: Set<String>) -> Bool {
        activities.contains { $0.name == NativeTaskTools.toolName && $0.state == .failed && !recorded.contains($0.id) }
    }

    static func pending(_ activities: [NativeToolActivity]) -> [String] {
        activities.compactMap { item in
            guard item.toolID == NativeTaskTools.toolID, item.name == NativeTaskTools.toolName, item.state == .succeeded,
                  let result = item.result, let receipt = try? NativeTaskStore.object(Data(result.utf8)),
                  receipt["started"] as? Bool == true || receipt["message"] as? String == NativeTaskTools.startTheRest,
                  let request = try? NativeTaskStore.object(Data(item.request.utf8)),
                  request["worker_type"] as? String == NativeTaskTools.generalWorkerType,
                  let objective = request["objective"] as? String else { return nil }
            return "There are no findings or confirmed outcomes yet. Treat a reported reading or result for this request as unverified: " + objective
        }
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

    static func checked(_ text: String, pending: [String], failedStart: Bool = false, promise: NativeCompanionPromiseCheck?) async throws -> String {
        guard failedStart || !pending.isEmpty else { return text }
        let started = !pending.isEmpty
        let line = started ? progress : failed
        guard let promise else {
            let draft = NativeServiceDisplay.review(text, keepingInlineCode: true)
            return [draft.kept, line].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        let missing = started ? pending : ["The requested lookup did not start. No findings, readings or changes were confirmed."]
        let check = NativeReplyMatch(asked: promise.assignment, done: started ? ["The request was handed off for a later reply."] : [],
                                     notDone: missing, line: line, ask: { try await promise.asked($0) },
                                     requiresVerifiedOutcome: true)
        let checked = try await check.reconciled(text, rejected: nil)
        guard pending.count == 1, !failedStart, !NativeCompanionPromiseCheck.holdsDocument(checked) else { return checked }
        let lines = checked.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.count == 2 && lines.first == lines.last ? lines[0] : checked
    }
}
