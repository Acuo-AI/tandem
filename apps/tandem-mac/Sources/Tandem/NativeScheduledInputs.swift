import Foundation

enum NativeScheduledInputs {
    case supplied
    case fallback([Source])

    struct Source {
        let name: String
        let requested: Bool
    }

    init?(_ assignment: String) {
        let unquoted = assignment.replacingOccurrences(of: #""[^"]*"|“[^”]*”|‘[^’]*’|(?m)^\s*>.*$"#, with: " ", options: .regularExpression)
            .lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let instruction = unquoted.firstMatch(of: #/(?:^|[.!?;] )(?:please )?(?:do not|don['’]t|never) use (?:any )?tools(?:[,.!;]|$)/#),
           !unquoted[instruction.range.upperBound...].contains(#/\b(?:except|unless|apart from|other than|but|separately|instead)\b/#) {
            self = .supplied
        } else if let sources = Self.fallbackSources(assignment.split(whereSeparator: \.isWhitespace).joined(separator: " ")) {
            self = .fallback(sources)
        } else {
            return nil
        }
    }

    private static func fallbackSources(_ text: String) -> [Source]? {
        guard let condition = text.firstMatch(of: #/(?i)\b(?:if|when) (?:you )?(?:can(?:not|['’]t| not)|are unable to) (?:edit|write|change|save|update|append)\b/#) else { return nil }
        let original = String(text[..<condition.range.lowerBound])
        let fallback = text[condition.range.upperBound...]
        let files = NativeRequestedFiles.read(original)
        let destinations = files.appendTargets.union(files.files.map(\.target))
        guard destinations.count == 1, let target = destinations.first, let name = original.range(of: target) else { return nil }
        let action = original[..<name.lowerBound].lowercased()
        guard action.contains(#/^(?:please )?(?:append|edit|write|change|save|update|put|replace|create) /#) else { return nil }
        let other = String(original[..<name.lowerBound]) + " " + String(original[name.upperBound...]) + " " + fallback
        if !NativeRequestedFiles.read(String(other)).names.isEmpty {
            return namedInputs(in: String(other), destination: target)
        }
        guard !action.contains(#/[.,;!?]|\b(?:from|using|based on|contents|read|and|then)\b/#),
              let report = fallback.firstMatch(of: #/(?i)\b(?:report|say|state|tell me|reply|answer) (?:that |with (?=["“]))(.+)/#) else { return nil }
        let before = fallback[..<report.range.lowerBound].lowercased()
        let answer = report.1.lowercased()
        guard !answer.contains(#/[;!?]|\.\s|\b(?:also|then|and|if|when|unless|using|from|according to|based on|read|search|check|look up|open|list|compare)\b/#) else { return nil }
        let instructions = original[name.upperBound...].lowercased() + " " + before
        let linking: Set<Substring> = ["and", "then", "report", "say", "tell", "me", "whether", "if", "still",
                                       "keep", "leave", "the", "file", "it", "unchanged", "alone", "name", "item"]
        let supplied = Set(answer.split { !$0.isLetter && !$0.isNumber })
        guard instructions.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).allSatisfy({ linking.contains($0) || supplied.contains($0) }) else { return nil }
        return []
    }

    private static func namedInputs(in instruction: String, destination: String) -> [Source]? {
        var inputs = [Source]()
        let text = instruction.replacingOccurrences(of: #"(?i)\binstead, "#, with: "instead ", options: .regularExpression)
        let clauses = text.split(separator: #/(?i)[.!?;]\s+|,\s+|\s+(?:but|then|and)\s+(?=(?:please )?(?:do|don['’]t|never|skip|read|look|find|check|use|keep|leave|open|scan|search|list)\b)/#)
        for clause in clauses {
            let exclusion = clause.firstMatch(of: #/(?i)\b(?:do not|don['’]t|never|skip|avoid|without|except|rather than|instead of|not)\b/#)
            let positive = clause[..<(exclusion?.range.lowerBound ?? clause.endIndex)]
            let words = positive.lowercased()
            if words.contains(#/\b(?:list|browse|search|scan|read|inspect|check|look through|review) (?:the |my |our |each |every |all |other |shared |project )*(?:folders?|director(?:y|ies)|project|files|subfolders?|each file|every file)(?=\s|[.,;!?](?:\s|$)|$)/#) { return nil }
            if !words.contains(#/\b(?:keep|leave)\b.*\b(?:unchanged|alone|as is|intact)\b/#) {
                let read = words.contains(#/\b(?:read|open|search|scan|check|inspect|summarize|compare|consult|use|using|from|inside|in|contents|says?)\b/#)
                let names = NativeRequestedFiles.read(String(positive)).names.filter { read || $0 != destination }
                if !names.isEmpty && words.contains(#/\binstead\b/#) { inputs.removeAll() }
                inputs.append(contentsOf: names.map { Source(name: $0, requested: true) })
            }
            if let exclusion {
                let omitted = String(clause[exclusion.range.upperBound...])
                inputs.append(contentsOf: NativeRequestedFiles.read(omitted).names.map { Source(name: $0, requested: false) })
            }
        }
        return inputs.contains(where: \.requested) ? inputs : []
    }

    var needsFolders: Bool {
        if case .fallback(let sources) = self { return !sources.isEmpty }
        return false
    }

    func needs(_ definition: NativeToolDefinition, arguments: [String: NativeJSONValue], context: NativeCompanionWorkerContext) -> Bool {
        guard case .fallback(let sources) = self else { return false }
        guard definition.id == NativeFolderTools.toolID else { return true }
        guard definition.name == NativeFolderTools.readName || definition.name == NativeFolderTools.searchName,
              case .string(let path)? = arguments["path"] else { return false }
        guard !sources.isEmpty else { return false }
        let access = NativeFolderAccess(grants: context.currentFolders?() ?? context.sharedFolders)
        guard let file = try? access.locate(path) else { return sources.last { $0.name == path }?.requested == true }
        let relative = NativeFolderAccess(grants: [file.root])
        return sources.last { source in
            let folders = source.name.hasPrefix("/") ? access : relative
            return (try? folders.locate(source.name)) == file
        }?.requested == true
    }

    var guidance: String {
        switch self {
        case .supplied:
            return "The person requested no tools. Answer from the assignment alone. If asked for only an item or name, give that alone without a sentence or punctuation."
        case .fallback(let sources) where !sources.isEmpty:
            return "This run cannot edit files. Follow the fallback. Read only the named input files, without inspecting a file just because it was the edit destination."
        case .fallback:
            return "The file is only an edit destination. This run cannot edit it. Use the answer supplied in the fallback directly without looking for files."
        }
    }

    func itemAnswer(_ text: String, assignment: String) -> String? {
        guard case .supplied = self,
              let request = assignment.firstMatch(of: #/(?i)\b(?:give|return|show|report|reply with|answer with) (?:just|only) (?:the )?([\p{L} -]+ (?:item|name))\s*(?:[.!]|$)/#),
              let reply = text.wholeMatch(of: #/(?i)\s*(?:(?:the )?([\p{L} -]+?) is (?:the )?)?([\p{L}\d-]+(?: [\p{L}\d-]+)*)\.?\s*/#),
              reply.1 == nil || reply.1?.lowercased() == request.1.lowercased() else { return nil }
        let item = String(reply.2)
        let words = assignment[..<request.range.lowerBound].lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "-" }
        guard (" " + words.joined(separator: " ") + " ").contains(" " + item.lowercased() + " ") else { return nil }
        return item.prefix(1).uppercased() + item.dropFirst()
    }
}

extension NativeCompanionRun {
    var scheduledInputs: NativeScheduledInputs? {
        guard origin.mode == "scheduled" || origin.scheduleID != nil else { return nil }
        return NativeScheduledInputs(dot.assignment)
    }
}
