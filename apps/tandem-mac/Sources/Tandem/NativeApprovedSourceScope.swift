import Foundation

enum NativeApprovedSourceScope {
    private static let start = #"(?:^|[.!?,;:\n]|\b(?:and|but|then|also|separately))\s*(?:(?:please|(?:can|could|will|would)\s+you)\s+)*"#
    private static let limit: String = {
        let kind = #"(?:information|info|facts?|memories|memory|records?|notes?|details?)"#
        let approved = #"(?:(?:(?:my|the|our)\s+)?(?:(?:already|previously)\s+)?approved\s+\#(kind)|(?:the\s+)?\#(kind)\s+(?:that\s+)?i(?:'ve|\s+have)?\s+approved)"#
        let only = #"(?:only|solely|exclusively)"#
        let use = #"(?:use|using|from|(?:answer|respond|work|give\s+(?:the|your)\s+answer)\s+(?:from|using|with)|(?:rely|based)\s+on)"#
        let exclusive = #"(?:\#(only)\s+\#(use)|\#(use)\s+\#(only)|(?:answer|respond|work)\s+\#(only)\s+(?:from|using|with)|rely\s+\#(only)\s+on)"#
        let instruction = #"(?:\#(exclusive)\s+\#(approved)|(?:\#(use)\s+)?\#(approved)\s+\#(only))"#
        return #"(?i)\#(start)\#(instruction)\s*(?=$|[.!?,;:\n]|\b(?:and|but|then|for)\b)"#
    }()
    private static let lookup: NSRegularExpression? = {
        let action = #"(?:(?:search|browse)\s+(?:the\s+)?(?:web|internet|online)(?:\s+for)?|(?:look\s+up|find|check|research|search\s+for)(?=[^.!?;\n]*\b(?:online|web|internet)\b)|(?:fetch|visit|read|open)(?=\s+https?://))"#
        let end = #"(?=$|\n|[.,;!?](?:\s|$)|\s+(?:and|but|then)\s+(?:use|only|rely|answer|separately|who|what|where|when|how)\b)"#
        return try? NSRegularExpression(pattern: #"(?i)\#(start)\#(action)(\s+.+?)\#(end)"#)
    }()

    static func excludes(_ definition: NativeToolDefinition, arguments: [String: NativeJSONValue], request: String,
                         found: @autoclosure () -> [String]) -> Bool {
        let web = NativeWebTools.researchCapableIDs.contains(definition.id) || definition.id == NativeWebTools.fetchToolID
        let research = definition.id == NativeTaskTools.toolID && arguments["worker_type"] == .string("research")
        guard web || research, request.localizedCaseInsensitiveContains("approved") else { return false }
        let text = NativeTurnToolAuthority.literalMask(request)
        guard text.range(of: limit, options: .regularExpression) != nil else { return false }
        guard let lookup else { return true }
        let range = NSRange(text.startIndex..., in: text)
        let subjects = lookup.matches(in: text, range: range).compactMap { match -> String? in
            guard let target = Range(match.range(at: 1), in: text),
                  let first = request.index(request.startIndex, offsetBy: text.distance(from: text.startIndex, to: target.lowerBound), limitedBy: request.endIndex),
                  let last = request.index(first, offsetBy: text.distance(from: target.lowerBound, to: target.upperBound), limitedBy: request.endIndex) else { return nil }
            return String(request[first..<last]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !subjects.isEmpty else { return true }
        if definition.id == NativeWebTools.fetchToolID {
            guard let url = NativeActionDescription.string(arguments, "url") else { return true }
            return !subjects.contains(url) && !found().contains(url)
        }
        let keys = ["query", "question", "objective"]
        guard let query = keys.compactMap({ NativeActionDescription.string(arguments, $0) }).first else { return true }
        func words(_ value: String) -> Set<Substring> {
            Set(value.lowercased().split { !$0.isLetter && !$0.isNumber })
        }
        let proposed = words(query)
        return proposed.isEmpty || !subjects.contains { subject in
            let scheme = URL(string: subject)?.scheme?.lowercased()
            return scheme != "https" && scheme != "http" && proposed.isSubset(of: words(subject))
        }
    }
}
