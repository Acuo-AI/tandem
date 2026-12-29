import Foundation

struct NativeRequestedFiles {
    var names: [String] = []
    var files: [NativeRequestedResult] = []
    var canceled: Set<String> = []
    var appendTargets: Set<String> = []

    mutating func include(_ result: NativeRequestedResult, explicit: Bool) {
        let specified = result.value != nil || result.countItems != nil
        if explicit && specified && result.previous == nil {
            files.removeAll { $0.target == result.target && $0.previous != nil }
        }
        let sameFile = files.indices.filter { files[$0].target == result.target }
        if let index = sameFile.first(where: { files[$0].previous == result.previous || files[$0].previous == nil }) {
            let unspecified = files[index].value == nil && files[index].countItems == nil
            if explicit && specified || unspecified { files[index] = result }
        } else if sameFile.isEmpty || result.previous != nil {
            files.append(result)
        }
    }

    static func read(_ request: String, proposed: [NativeRequestedResult] = []) -> Self {
        var output = Self()
        let filename = #/(?i)(?:^|[\s,;\(\['])(?:"([^"\n]+\.[\p{L}\d]+)"|[\x60“]([^\x60”\n]+\.[\p{L}\d]+)[\x60”]|((?:\.{0,2}\/)?[\w-]+(?:[.\/][\w-]+)*\.[\p{L}][\p{L}\d]*))(?![\w\/])/#
        let operation = #/(?i)\b(do not|don['’]t|cancel|skip|omit|instead of|rather than|leave out|read|open|look at|explain|compare|summarize|check|describe|what|how|where|why|save|write|create|make|generate|export|build|update|edit|change|replace|put|use)\b/#
        let replacement = #/(?i)\b(?:change|replace|substitute)\s+(?:"([^"\n]+)"|[“\x60]([^”\x60\n]+)[”\x60]|([^\s,]+))\s+(?:to|with)\s+(?:"([^"\n]*)"|[“\x60]([^”\x60\n]*)[”\x60]|([^\s,]+))/#
        let contents = #/(?i)\b(?:save|write|put|use)\s+(?:the\s+(?:text|word)\s+)?(?:"([^"\n]*)"|[“\x60]([^”\x60\n]*)[”\x60]|([^,;\n]+?(?=\s+(?:instead of|rather than)\s)|[^\s,;]+))\s+(?:(instead of|rather than)\s+(?:"[^"\n]+"|[“\x60][^”\x60\n]+[”\x60]|[^,;\n]+?)\s+)?(?:to|into|in)\s*$/#
        for line in request.components(separatedBy: .newlines) {
            if !output.files.isEmpty, !line.contains(filename),
               let change = line.wholeMatch(of: #/(?i)\s*(?:please\s+)?(?:use|write|save|put)\s+(.+?)\s+(?:instead of|rather than)\s+(.+?)\s*[.!]?\s*/#) {
                let quotes = CharacterSet(charactersIn: "\"“”\u{60}")
                let old = change.2.trimmingCharacters(in: quotes)
                let matches = output.files.indices.filter { output.files[$0].value == old }
                if matches.count == 1, let index = matches.first {
                    output.files[index].value = change.1.trimmingCharacters(in: quotes)
                }
                continue
            }
            var last = line.startIndex
            var writing = false
            var omitting = false
            for match in line.matches(of: filename) {
                guard let name = match.1 ?? match.2 ?? match.3 else { continue }
                let target = String(name)
                output.names.append(target)
                let before = line[last..<match.range.lowerBound]
                if line[..<match.range.lowerBound].contains(#/(?i)\bappend\b[^;!?\n]*\b(?:to|into)\s*$/#) {
                    output.appendTargets.insert(target)
                }
                last = match.range.upperBound
                let write = before.firstMatch(of: contents)
                let commands = before.matches(of: operation).compactMap { command -> String? in
                    if let write, command.range.lowerBound > write.range.lowerBound { return nil }
                    return command.1.lowercased()
                }
                let negative = ["do not", "don't", "don’t", "cancel", "skip", "omit", "instead of", "rather than", "leave out"]
                if commands.contains(where: negative.contains) {
                    omitting = true
                    writing = false
                } else if let command = commands.last {
                    omitting = false
                    writing = ["save", "write", "create", "make", "generate", "export", "build", "update", "edit", "change", "replace", "put"].contains(command)
                    if command == "use" {
                        writing = write?.4 != nil ||
                            line[last...].firstMatch(of: #/(?i)^\s+instead\b/#) != nil
                    }
                    if commands.first(where: { ["how", "what", "why", "where"].contains($0) }) != nil,
                       before.firstMatch(of: #/(?i)\b(?:how|what|why|where)\b.*\b(?:can|do|would|should|could)\b/#) != nil {
                        writing = false
                    }
                }
                if omitting {
                    output.canceled.insert(target)
                    output.files.removeAll { $0.target == target }
                    continue
                }
                guard writing, before.last != ":", !target.contains("://") else { continue }
                output.canceled.remove(target)
                var changes = before.matches(of: replacement)
                if changes.isEmpty {
                    let after = line[last...].prefix { !";!?".contains($0) }
                    let following = after.matches(of: replacement)
                    if !following.isEmpty, after.firstMatch(of: filename) == nil { changes = following }
                }
                for change in changes {
                    guard let source = change.1 ?? change.2 ?? change.3,
                          let value = change.4 ?? change.5 ?? change.6 else { continue }
                    let text = change.6 == nil ? String(value) : String(value).trimmingCharacters(in: .punctuationCharacters)
                    output.include(.init(kind: .file, target: target, value: text, previous: String(source)), explicit: true)
                }
                guard changes.isEmpty else { continue }
                var result = NativeRequestedResult(kind: .file, target: target)
                let names = countItems(before)
                if let write, let value = write.1 ?? write.2 ?? write.3 {
                    let references = ["it", "this", "that", "them", "these", "those", "everything"]
                    let refersToCounts = ["count", "counts"].contains(value.lowercased()) && names != nil
                    if write.3 == nil || (!references.contains(value.lowercased()) && !refersToCounts) {
                        result.value = String(value)
                    }
                }
                if result.value == nil { result.value = quotedContents(after: line[last...]) }
                if result.value == nil { result.countItems = names }
                if result.value == nil, result.countItems == nil {
                    let matches = proposed.filter {
                        $0.kind == .file && $0.target == target && $0.previous == nil && $0.value != nil && $0.grounded(in: line)
                    }
                    if matches.count == 1 { result.value = matches.first?.value }
                }
                output.include(result, explicit: true)
            }
        }
        return output
    }

    private static func quotedContents(after filename: Substring) -> String? {
        let instruction = #/(?i)\s+(?:so\s+(?:that\s+)?it\s+|to\s+)(?:says?|reads?|contains?)\s+(?:(?:only|exactly)\s+)?/#
        guard let lead = filename.prefixMatch(of: instruction),
              let text = filename[lead.range.upperBound...].prefixMatch(of: #/(?:"([^"\n]*)"|“([^”\n]*)”|‘([^’\n]*)’|'([^'\n]*)'|\x60([^\x60\n]*)\x60)/#) else { return nil }
        return (text.1 ?? text.2 ?? text.3 ?? text.4 ?? text.5).map(String.init)
    }

    static func countItems(_ instruction: Substring) -> [String]? {
        guard let action = instruction.matches(of: #/(?i)\b(?:save|write|put|export|create)\b/#).last else { return nil }
        let subject = instruction[action.range.upperBound...]
        guard subject.contains(#/(?i)\b(?:it|them|this|that|these|those|results?|counts?|inventory|stock|how many)\b/#) ||
                ["", "in", "to", "into"].contains(subject.trimmingCharacters(in: .whitespaces).lowercased()) else { return nil }
        for clause in [subject, instruction[..<action.range.lowerBound]] {
            let items = NativeCountEvidence.items(in: clause)
            if !items.isEmpty { return items }
        }
        return nil
    }

    static func matches(_ counts: [String: Int], in text: String) -> Bool {
        if let number = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return counts.count == 1 && counts.values.first == number
        }
        var found = Set<String>()
        for line in text.split(whereSeparator: { $0.isNewline || $0 == "," || $0 == ";" }) {
            let amounts = line.matches(of: #/[+-]?\d+(?:\.\d+)?/#).map { Int($0.0) }
            guard !amounts.isEmpty else { continue }
            let words = " " + line.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
            for (name, count) in counts {
                let labels = NativeRequestedResult.countLabels(name).filter { words.contains(" \($0) ") }
                guard !labels.isEmpty || (counts.count == 1 && words == " count \(count) ") else { continue }
                guard amounts.contains(count) else { return false }
                if amounts.count > 1, !labels.contains(where: { item in
                    words.contains(" \(count) \(item) ") || words.contains(" \(item) \(count) ") || words.contains(" \(item) count \(count) ")
                }) { return false }
                found.insert(name)
            }
        }
        return found.count == counts.count
    }
}

struct NativeCountEvidence {
    let confirmed: [String: Int]
    let missing: [String]?

    static func sameItem(_ a: String, _ b: String) -> Bool {
        let labels = NativeRequestedResult.countLabels(a)
        return NativeRequestedResult.countLabels(b).contains(where: labels.contains)
    }

    static func items(in clause: Substring, requiringLookup: Bool = false) -> [String] {
        let count = #/(?i)\b(?:counts?|how many|(?:stock|inventory) (?:of|for)|on hand)\b/#
        guard clause.contains(count) else { return [] }
        var items = [String]()
        for sentence in clause.split(separator: #/[\n;]|[.!?](?=\s|$)/#) where sentence.contains(count) {
            var pending = [String]()
            var listing = false
            var looking = !requiringLookup
            for part in sentence.split(separator: #/(?i)\b(?:and|then)\b|[,&]/#) {
                let verb = part.matches(of: #/(?i)\b(?:look up|check|get|find|read|fetch|how many|report|tell me|send|write|save|order)\b/#).last
                if let verb {
                    pending.removeAll()
                    listing = false
                    looking = !["send", "order", "write", "save"].contains(verb.0.lowercased())
                }
                guard looking else { continue }
                if part.contains(#/(?i)\b(?:do not|don['’]t|skip|never|without)\b/#) { continue }
                let subject = part[(verb?.range.upperBound ?? part.startIndex)...]
                let start = subject.firstMatch(of: #/['’]s\s+/#)?.range.upperBound ?? subject.startIndex
                let words = subject[start...].lowercased().split { !$0.isLetter && !$0.isNumber }
                let names = words.drop { ["the", "a", "an", "both", "current", "latest", "our", "my", "counts", "count", "of", "for", "inventory", "stock"].contains($0) }
                let name = names.prefix { !["count", "counts", "in", "into", "to", "on", "are", "we", "the", "does", "do", "remain", "have", "there"].contains($0) }.joined(separator: " ")
                if !name.isEmpty && name != "it" { pending.append(name) }
                if part.contains(count) { listing = true }
                if listing {
                    for item in pending where !items.contains(where: { sameItem($0, item) }) { items.append(item) }
                    pending.removeAll()
                }
            }
        }
        return items
    }

    init?(_ items: [String]?, observations: [String: Int]?) {
        guard let items, !items.isEmpty else { return nil }
        let observed = observations ?? [:]
        var verified = [String: Int]()
        var absent = [String]()
        for item in items {
            if let exact = observed[item] {
                verified[item] = exact
            } else if let match = observed.first(where: { Self.sameItem($0.key, item) }) {
                verified[match.key] = match.value
            } else {
                absent.append(item)
            }
        }
        confirmed = verified
        missing = absent.isEmpty ? nil : absent
    }
}

struct NativeVerifiedEdit {
    let start: Int
    let old: String
    let new: String

    init?(_ record: NativeEffectRecord) {
        guard record.proposal.function == NativeFolderTools.editName, let args = record.checkedArguments,
              case .string(let before)? = args["old_text"], case .string(let after)? = args["new_text"],
              let offset = record.outputCheck?.editOffset else { return nil }
        start = offset
        old = before
        new = after
    }

    func position(of request: NativeRequestedResult, among requests: [NativeRequestedResult]) -> Int? {
        guard let previous = request.previous, let value = request.value,
              let range = old.range(of: previous, options: .literal) else { return nil }
        if old.replacingCharacters(in: range, with: value).utf8.elementsEqual(new.utf8) {
            return start + old[..<range.lowerBound].utf8.count
        }
        var changes = [(Range<String.Index>, String)]()
        for item in requests where item.kind == .file && item.target == request.target {
            guard let previous = item.previous, let value = item.value,
                  let part = old.range(of: previous, options: .literal) else { continue }
            changes.append((part, value))
        }
        var cursor = old.startIndex
        var expected = ""
        var position: Int?
        for (part, replacement) in changes.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            guard cursor <= part.lowerBound else { return nil }
            expected += old[cursor..<part.lowerBound]
            if part == range { position = start + expected.utf8.count }
            expected += replacement
            cursor = part.upperBound
        }
        expected += old[cursor...]
        return expected.utf8.elementsEqual(new.utf8) ? position : nil
    }

    func moved(_ position: Int, length: Int) -> Int? {
        if position >= start + old.utf8.count { return position + new.utf8.count - old.utf8.count }
        if position + length <= start { return position }
        let prefix = position + length - start
        if prefix <= old.utf8.count, new.utf8.starts(with: old.utf8.prefix(prefix)) { return position }
        let suffix = start + old.utf8.count - position
        if suffix <= old.utf8.count, old.utf8.suffix(suffix).elementsEqual(new.utf8.suffix(suffix)) {
            return position + new.utf8.count - old.utf8.count
        }
        return nil
    }

    static func matches(_ request: NativeRequestedResult, among requests: [NativeRequestedResult], text: String,
                        final: NativeEffectRecord, records: [NativeEffectRecord]) -> Bool {
        guard let value = request.value, let path = final.savedFile, let output = final.outputCheck,
              let end = records.firstIndex(where: { $0.digest == final.digest }) else { return false }
        var revision = output.content
        var later = [Self]()
        for item in records[...end].reversed() where item.savedFile == path && item.state == .completed {
            guard let check = item.outputCheck, check.content == revision, check.grantID == output.grantID,
                  check.directory == output.directory, let receipt = item.receipt, !NativeCompanionWorker.ranWithFailure(receipt),
                  let edit = Self(item) else { return false }
            if var position = edit.position(of: request, among: requests) {
                for following in later.reversed() {
                    guard let moved = following.moved(position, length: value.utf8.count) else { return false }
                    position = moved
                }
                return position >= 0 && position <= text.utf8.count && text.utf8.dropFirst(position).starts(with: value.utf8)
            }
            revision = check.before
            later.append(edit)
        }
        return false
    }
}
