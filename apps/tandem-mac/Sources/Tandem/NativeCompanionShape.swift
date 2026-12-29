import Foundation
import cmark_gfm
import cmark_gfm_extensions

enum NativeCompanionShape {
    static let answer = "answer"
    static let document = "document"
    static let inlineLimit = 1500
    static let classifierAttempt = "-shape"
    static let classifierSeconds: Double = 60

    static let classifierPrompt = "Decide whether the person asked for something to keep: a document, plan, list, draft, letter, email or other written piece to save. Questions, lookups, reminders, errands and actions do not need a saved document. A fallback answer after an unavailable change does not itself need a document. Decide keep separately from results. Use kind file for each requested file creation, edit or append. Use kind action for each requested app or service change. For a file of counts, list each requested item name verbatim in the countItems array. Never supply the numbers. When replacing exact text copy the original text into previous and its replacement into value. Copy the exact target from the request and set value only when the exact replacement, complete file contents or resulting state was specified verbatim. Honor the latest correction and omit canceled changes. Omit standalone lookups, explanations and examples. Never decide whether something happened. Return only JSON with a boolean keep and an array of results, for example {\"keep\":false,\"results\":[{\"kind\":\"file\",\"target\":\"plan.txt\",\"value\":\"Friday\"}]}. For a question return {\"keep\":false,\"results\":[]}."

    static func classifierMessages(assignment: String) -> [NativeTaskGenerationMessage] {
        [NativeTaskGenerationMessage(role: "system", content: classifierPrompt),
         NativeTaskGenerationMessage(role: "user", content: assignment)]
    }

    static func requested(_ reply: String, assignment: String) -> (keep: Bool, results: [NativeRequestedResult]) {
        guard let body = NativeCompanionClaim.object(reply, keys: ["keep", "results"]),
              let keep = body["keep"] as? NSNumber, CFGetTypeID(keep) == CFBooleanGetTypeID(),
              let rows = body["results"] as? [[String: Any]] else { return (parseKeep(reply), []) }
        var distinct = Set<NativeRequestedResult>()
        let results = rows.compactMap { row -> NativeRequestedResult? in
            guard Set(row.keys).isSubset(of: ["kind", "target", "value", "previous", "countItems"]),
                  let type = row["kind"] as? String, let kind = NativeRequestedResult.Kind(rawValue: type), kind != .count,
                  let target = row["target"] as? String, row["value"] == nil || row["value"] is String,
                  row["previous"] == nil || row["previous"] is String else { return nil }
            var request = NativeRequestedResult(kind: kind, target: target, value: row["value"] as? String, previous: row["previous"] as? String)
            if let items = row["countItems"] as? [String], kind == .file, request.value == nil, request.previous == nil {
                let grounded = items.filter { !$0.isEmpty && assignment.range(of: $0, options: .literal) != nil }
                if !grounded.isEmpty { request.countItems = grounded.map(NativeRequestedResult.normalized) }
            }
            return request.grounded(in: assignment) && distinct.insert(request).inserted ? request : nil
        }
        return (keep.boolValue, results)
    }

    static func parseKeep(_ reply: String) -> Bool {
        guard let keep = NativeCompanionClaim.object(reply, keys: ["keep"])?["keep"] as? NSNumber, CFGetTypeID(keep) == CFBooleanGetTypeID() else { return false }
        return keep.boolValue
    }

    static func decide(keep: Bool, text: String) -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if keep || body.count > inlineLimit || hasStructure(text) { return document }
        return answer
    }

    static func hasStructure(_ text: String) -> Bool {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return false }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "autolink", "tasklist"] {
            if let syntax = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, syntax) }
        }
        cmark_parser_feed(parser, text, text.utf8.count)
        guard let root = cmark_parser_finish(parser) else { return false }
        defer { cmark_node_free(root) }
        guard let iterator = cmark_iter_new(root) else { return false }
        defer { cmark_iter_free(iterator) }
        while true {
            let event = cmark_iter_next(iterator)
            if event == CMARK_EVENT_DONE { return false }
            guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator),
                  let type = cmark_node_get_type_string(node) else { continue }
            if ["heading", "table"].contains(String(cString: type)) { return true }
        }
    }
}
