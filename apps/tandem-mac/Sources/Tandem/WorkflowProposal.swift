import Foundation

extension WorkflowDraft {
    private static let comparisons: Set<Substring> = ["compare", "match", "align", "group", "join", "sort", "filter", "merge", "deduplicate", "link", "reconcile"]
    private static let fieldNames: Set<Substring> = ["column", "columns", "field", "fields", "key", "named", "labelled", "labeled"]

    static func instructionText(_ raw: String) -> String {
        let quoted = #/(?:^|[\s,(])("[^"\n]+"|“[^”\n]+”|'[^'\n]+'|‘[^’\n]+’|\x60[^\x60\n]+\x60)/#
        let connector = #/(?i)\s*,?\s*(?:and|to|with|against|vs\.?|versus|by|on|using)?\s*/#
        let role = #/(?i)\s+(?:to\s+(?:match|join|link|compare|align|group|sort|filter|merge|deduplicate)|as\s+(?:the\s+|a\s+)?(?:matching\s+|primary\s+|join\s+)?(?:key|column|field|identifier)|for\s+(?:matching|grouping|sorting|comparison))\b/#
        var rest = raw[...]
        var text = ""
        var comparing = false
        for label in raw.matches(of: quoted) {
            let before = String(rest[..<label.1.startIndex])
            let own = NativeTypedWords.own(before)
            guard own.count == before.count else { return text + own }
            let after = raw[label.1.endIndex...]
            let sections = before.split(omittingEmptySubsequences: false, whereSeparator: { ".!?;\n".contains($0) })
            let clause = sections.last ?? ""
            if clause.contains(#/(?i)\b(?:says|said|states|reads|wrote|instructs|asks)\b/#) { return text + own }
            var words = clause.lowercased().split { !$0.isLetter && !$0.isNumber }
            comparing = (sections.count == 1 && comparing) || words.contains(where: comparisons.contains)
            if words.last == "the" { words.removeLast() }
            let last = words.last ?? ""
            let field = comparisons.contains(last) || fieldNames.contains(last)
            let key = comparing && ["by", "on", "using", "with", "against", "via"].contains(last)
            let follows = !text.isEmpty && before.wholeMatch(of: connector) != nil
            guard follows || field || key || after.prefixMatch(of: role) != nil else { return text + own }
            text += own + label.1
            rest = after
        }
        return text + NativeTypedWords.own(String(rest))
    }

    static func instructions(_ messages: [Message]) -> [String] {
        messages.compactMap { message in
            guard message.role == .user, message.contentType == .text, !sensitive(message.text) else { return nil }
            let text = instructionText(message.text).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }

    static func proposal(_ markdown: String) throws -> WorkflowDraft {
        let parts = markdown.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n## ")
        guard parts.count == 4, parts[0].hasPrefix("# "), parts[1].hasPrefix("Purpose\n"),
              parts[2].hasPrefix("Inputs\n"), parts[3].hasPrefix("Steps\n") else { throw WorkflowProblem.draft }
        return try WorkflowDraft(name: String(parts[0].dropFirst(2)), purpose: String(parts[1].dropFirst("Purpose\n".count)),
                                 inputs: String(parts[2].dropFirst("Inputs\n".count)), steps: String(parts[3].dropFirst("Steps\n".count))).checked()
    }

    static func propose(_ instructions: [String], transport: any NativeChatTransport, model: String) async throws -> WorkflowDraft {
        guard !instructions.isEmpty else { throw WorkflowProblem.draft }
        let prompt = """
        Draft a reusable method from the person's requests below. Only describe the method. Do not perform it.
        Replace specific files, private names, addresses, locations, dates and values with named inputs.
        Keep named comparison fields. Omit old results, access rules, permission grants, secrets, code and quoted source material.
        Use this Markdown format with each heading on its own line, no surrounding prose or code fences.
        # Short name
        ## Purpose
        One sentence describing the outcome
        ## Inputs
        What to supply each time
        ## Steps
        A numbered list of instructions
        """
        let messages = [NativeChatMessage(role: "system", content: prompt),
                        NativeChatMessage(role: "user", content: instructions.joined(separator: "\n\n"))]
        var result = ""
        for try await snapshot in transport.withThinkingOff().stream(messages: messages, model: model, tools: []) {
            try Task.checkCancellation()
            guard snapshot.finishReason != "length" else { throw WorkflowProblem.draft }
            result = snapshot.content
        }
        try Task.checkCancellation()
        return try proposal(result)
    }
}
