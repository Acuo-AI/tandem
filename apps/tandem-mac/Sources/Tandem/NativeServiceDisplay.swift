import Foundation

struct NativeServiceDisplay {
    private var names: [String: String] = [:]
    private var equipment = NativeServiceEquipment()
    private var counts = NativeServiceCounts()
    private var lighting = NativeServiceLighting()
    var temperature: NativeServiceTemperature?
    var request = ""

    enum Status {
        case verified(String)
        case counted(NativeServiceCounts.Status)

        var text: String {
            switch self {
            case .verified(let answer): return answer
            case .counted(let report): return report.text
            }
        }

        private static func notice(_ line: String) -> [String] {
            if line.hasPrefix("Not run:") || line.hasPrefix("Not confirmed:") { return [line] }
            let clauses = line.split(separator: #/(?i)[.!?;]+(?:\s+|$)|,?\s+(?:but|while|whereas|and)\s+/#)
            return clauses.compactMap { part in
                let clause = part.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                let unchanged = #/(?i)^(?:nothing (?:was |has been )?changed|no changes? (?:was |were )?made)(?: on this read-only check)?$/#
                let failed = #/(?i)^(?:(?!is |on |off )\w+ )*(?:lookup|search|read|check)(?: (?:for|of) [\w '’.-]+)? (?:failed|was declined|was unavailable|didn['’]t run)(?: (?:for|of) [\w '’.-]+)?$/#
                guard clause.contains(unchanged) || clause.contains(failed) else { return nil }
                return clause.prefix(1).uppercased() + clause.dropFirst() + "."
            }
        }

        func includingAnswer(_ reply: String, outcome: String? = nil, original: String? = nil) -> String {
            switch self {
            case .verified(let answer):
                var notices = (original ?? reply).components(separatedBy: "\n").flatMap(Self.notice)
                if let outcome { notices.append(contentsOf: outcome.components(separatedBy: "\n\n")) }
                let lines = answer.components(separatedBy: "\n")
                var seen = Set(lines + lines.flatMap(Self.notice))
                let kept = notices.filter { !$0.isEmpty && seen.insert($0.trimmingCharacters(in: .whitespacesAndNewlines)).inserted }
                return ([answer] + kept).joined(separator: "\n\n")
            case .counted(let report): return report.includingAnswer(reply)
            }
        }
    }

    var status: Status? {
        if let answer = counts.verifiedAnswer(for: request) { return .verified(answer) }
        return counts.status(for: request).map(Status.counted)
    }

    func completeLighting(insteadOf calls: [NativeChatToolCall], tools: [NativeToolDefinition], steps: [NativeRunStep]) -> String? {
        counts.completeLighting(for: request, coverage: lighting, next: calls, tools: tools, steps: steps)
    }

    func verificationCall(_ tools: [NativeToolDefinition]) -> NativeChatToolCall? {
        temperature?.directoryCall(tools, counts: counts) ?? membershipCall(tools)
    }

    func membershipCall(_ tools: [NativeToolDefinition]) -> NativeChatToolCall? {
        guard let (source, id) = counts.candidate(for: request) else { return nil }
        let fields: [String: NativeJSONValue] = ["entity_id": .string(id)]
        guard let arguments = try? NativeToolLoop.serializedResult(.object(fields)) else { return nil }
        let reads = tools.filter {
            $0.readingSource == source && $0.isAvailable() && NativeServiceEvidence.directID($0, arguments: fields) == id &&
                (try? $0.validatedArguments(arguments)) != nil
        }
        guard reads.count == 1, let read = reads.first else { return nil }
        return NativeChatToolCall(id: UUID().uuidString, name: read.name, arguments: arguments)
    }

    static func asksForIdentifiers(_ request: String) -> Bool {
        let term = #"\b(?:(?:device|entity|service|internal|raw|technical)[ _-]?)?(?:ids?|identifiers?)\b"#
        let negative = #"\b(?:no|without|omit|exclude|skip|hide|leave out|not|never|don't|do not|don’t)\b(?:\s+\w+){0,4}\s+"# + term
        let explicit = #"\b(?:what(?:'s|’s)?|which|show|include|list|return|get|give|display|provide|with|keep|use|print|send|tell|need|want|like|including)\b[^.!?\n]*?"# + term
        let wanted = request.lowercased().replacingOccurrences(of: negative, with: "", options: .regularExpression)
        return wanted.range(of: explicit, options: .regularExpression) != nil ||
            wanted.range(of: term + #"\s*(?:only|please|\?)"#, options: .regularExpression) != nil
    }

    static func received(request: String, messages: [NativeTaskGenerationMessage], tools: [NativeToolDefinition]) -> Self? {
        let services = tools.filter { $0.effect == .read && NativeMCPServerConfiguration.isServiceTool($0.id) }
        let reads = Dictionary(services.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let present = Set(tools.map(\.name))
        var display = Self()
        display.request = request
        display.temperature = NativeServiceTemperature(request, previous: nil)
        var pending = [String: NativeChatToolCall]()
        for message in messages {
            if message.role == "assistant" {
                let calls = Dictionary(grouping: message.toolCalls ?? [], by: \.id)
                pending = calls.compactMapValues { $0.count == 1 ? $0.first : nil }
            }
            guard message.role == "tool", let id = message.toolCallID, let call = pending.removeValue(forKey: id) else { continue }
            let retired = !present.contains(call.name) && NativeToolNames.toolPart(call.name) != nil
            guard reads[call.name] != nil || retired else { continue }
            let arguments = NativeToolActivityText.fields(call.arguments) ?? [:]
            display.rememberEntities(arguments)
            display.observeRequest(arguments, source: reads[call.name]?.readingSource)
            guard let value = try? NativeJSONValue.readJSON(Data(message.content.utf8), maximumBytes: NativeMCPSDKConnection.responseBytes) else { continue }
            let valid = !NativeToolLoop.resultFailed(value, toolName: call.name) &&
                (try? reads[call.name]?.validatedArguments(call.arguments)) != nil
            let tool = valid ? reads[call.name] : nil
            let direct = tool.flatMap { NativeServiceEvidence.directID($0, arguments: arguments) }
            let projection = tool.flatMap { NativeServiceEvidence.StateProjection($0, arguments) }
            var searches = [NativeJSONValue]()
            let records = NativeServiceEvidence.Entity.records(value, direct: direct, projection: projection) { searches.append($0) }
            if let tool {
                display.temperature?.observe(tool, arguments: arguments, value: value, searches: searches, records: records)
                display.lighting.observe(tool, arguments: arguments, value: value, searches: searches, records: records)
            }
            for var record in records {
                record.directoryMatch = !searches.isEmpty
                record.directReading = valid && searches.isEmpty && records.count == 1 && record.id == direct && (record.hasReading || !record.members.isEmpty)
                if !valid {
                    record.purpose = nil
                    record.product = nil
                }
                display.observe(record, source: reads[call.name]?.readingSource,
                                searched: NativeServiceEvidence.search(call.name), projection: projection)
            }
        }
        return display.names.isEmpty && display.temperature?.needsDirectory != true ? nil : display
    }

    static func identifier(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z0-9_]+$"#, options: .regularExpression) != nil
    }

    static func action(_ qualified: String, service: String) -> String {
        let raw = qualified.components(separatedBy: NativeToolNames.separator).last ?? qualified
        let words = service.lowercased().split { !$0.isLetter && !$0.isNumber }
        let prefix = raw.prefix(1) + raw.dropFirst().prefix(while: \.isLowercase)
        if words.count > 1, let last = words.last,
           let next = raw.dropFirst(prefix.count).first, next.isUppercase || next.isWhitespace || next == "_" {
            let abbreviation = String(words.dropLast().compactMap(\.first)) + last.prefix(3)
            if prefix.lowercased() == abbreviation {
                let action = raw.dropFirst(prefix.count).drop { $0.isWhitespace || $0 == "_" }
                if !action.isEmpty { return RuleRows.toolName(raw: String(action), service: service) }
            }
        }
        return RuleRows.toolName(raw: raw, service: service)
    }

    static func label(_ id: String) -> String {
        String(id.split(separator: ".").last ?? "").replacingOccurrences(of: "_", with: " ").capitalized
    }

    mutating func observe(_ row: NativeServiceEvidence.Entity, current: Bool = true, source: String? = nil,
                          searched: Bool = false, projection: NativeServiceEvidence.StateProjection? = nil) {
        for member in row.members where Self.identifier(member) && names[member] == nil { names[member] = Self.label(member) }
        guard Self.identifier(row.id) else { return }
        let name = NativeToolRepair.plain(row.name ?? "")
        let safe = !name.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || " '-".contains($0) }
        names[row.id] = safe ? name : names[row.id] ?? Self.label(row.id)
        if current { equipment.observe(row, source: source, projection: projection) }
        if current, let source { counts.observe(row, source: source, searched: searched, projection: projection) }
    }

    static func subject(_ value: String?) -> String? {
        guard let value else { return nil }
        if identifier(value), !NativeMCPAddress.isLocal(value) { return label(value) }
        return clean(value, names: [:])
    }

    mutating func remember(_ name: String, raw: String, service: String, arguments: String) {
        let title = Self.action(raw, service: service)
        names[name] = title
        if title != raw { names[raw] = title }
        rememberEntities(NativeToolActivityText.fields(arguments) ?? [:])
    }

    mutating func observeRequest(_ fields: [String: NativeJSONValue], source: String?) {
        counts.observeRequest(fields, source: source)
    }

    private mutating func rememberEntities(_ fields: [String: NativeJSONValue]) {
        for field in ["entity_id", "entity_ids"] {
            guard let value = fields[field] else { continue }
            for id in (value.arrayValue ?? [value]).compactMap(\.stringValue) where Self.identifier(id) && names[id] == nil {
                names[id] = Self.label(id)
            }
        }
    }

    func shown(_ text: String, activities: [NativeToolActivity]) -> String {
        guard !text.isEmpty else { return text }
        var display = self
        for activity in activities where NativeMCPServerConfiguration.isServiceTool(activity.toolID) {
            guard let service = ReplyWorkModel.service(activity) else { continue }
            display.remember(activity.name, raw: service.tool, service: service.name, arguments: activity.request)
        }
        guard !display.names.isEmpty || display.temperature?.needsDirectory == true else { return text }
        if Self.asksForIdentifiers(request) {
            display.names = display.names.filter { !Self.identifier($0.key) }
        }
        let supported: String
        let pending = display.temperature?.needsDirectory == true ? display.temperature : nil
        if let answer = display.counts.verifiedAnswer(for: request, draft: text, temperature: pending) {
            supported = display.equipment.supported(Status.verified(answer).includingAnswer(text))
        } else {
            supported = display.equipment.supported(display.counts.checked(text, request: request))
        }
        return Self.clean(supported, names: display.names, marked: Self.literals(supported))
    }

    private static let host = #"\[[a-f0-9:%]+\]|[a-f0-9]*:[a-f0-9:]*:[a-f0-9:]+|[\w-]+(?:\.[\w-]+)*"#
    private static let tokens = try! NSRegularExpression(
        pattern: #"(?i)https?://(\#(host))(?::\d+)?(?:/[^\s)\]\x60>]*(?<![.,!?;:]))?|(\#(host))(?::\d+)?"#)
    private static let blocks = try! NSRegularExpression(
        pattern: #"(?m)^:::\#(ReplyMarker.artifactName)\b[\s\S]*?(?:\n:::[ \t]*$|\z)|^(?: {4}|\t)(?![ \t]*[-*+] |[ \t]*\d+[.)] ).*$"#)

    private struct Literals {
        var held = IndexSet()
        var labels: [NSRange: NSRange] = [:]
    }

    private static func literals(_ text: String, keepingInlineCode: Bool = false) -> Literals {
        let source = text as NSString
        var marked = Literals()
        if text.contains(ReplyMarker.artifactName) || text.contains("    ") || text.contains("\t") {
            for match in blocks.matches(in: text, range: NSRange(location: 0, length: source.length)) {
                marked.held.insert(integersIn: match.range.location..<NSMaxRange(match.range))
            }
        }
        if text.contains("`") || text.contains("~~~") {
            for range in NativeTaskDelivery.protectedRanges(source) {
                let span = source.substring(with: range)
                if span.hasPrefix("[") || span.hasPrefix("!") { continue }
                let ticks = span.prefix { $0 == "`" }.count
                if (1...2).contains(ticks), !span.contains("\n") {
                    if keepingInlineCode { continue }
                    let inner = NSRange(location: range.location + ticks, length: range.length - 2 * ticks)
                    if tokens.firstMatch(in: text, range: inner)?.range == inner {
                        marked.labels[inner] = range
                        continue
                    }
                }
                marked.held.insert(integersIn: range.location..<NSMaxRange(range))
            }
        }
        return marked
    }

    static func protectedSpans(_ text: String) -> [NSRange] {
        literals(text).held.rangeView.map { NSRange($0) }
    }

    static func review(_ text: String, keepingInlineCode: Bool = false) -> (prose: String, kept: String) {
        let source = text as NSString
        var prose = text
        var ranges = [NSRange]()
        for span in literals(text, keepingInlineCode: keepingInlineCode).held.rangeView {
            let range = NSRange(span)
            if let last = ranges.last, source.substring(with: NSRange(NSMaxRange(last)..<range.location)).allSatisfy(\.isWhitespace) {
                ranges[ranges.count - 1] = NSUnionRange(last, range)
            } else {
                ranges.append(range)
            }
        }
        for range in ranges.reversed() {
            if let indices = Range(range, in: prose) { prose.removeSubrange(indices) }
        }
        return (prose, ranges.map { source.substring(with: $0) }.joined(separator: "\n\n"))
    }

    private static func clean(_ text: String, names: [String: String], marked: Literals = Literals()) -> String {
        let source = text as NSString
        var result = text
        for match in tokens.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            if marked.held.contains(match.range.location) { continue }
            let url = match.range(at: 1).location != NSNotFound
            let token = source.substring(with: match.range(at: url ? 1 : 2))
            let replacement: String
            if !url, let name = names[token] { replacement = name }
            else if (url || token.contains(".") || token.contains(":") || token == "localhost"),
                    NativeMCPAddress.isLocal(token) { replacement = "local device" }
            else { continue }
            if let range = Range(marked.labels[match.range] ?? match.range, in: result) { result.replaceSubrange(range, with: replacement) }
        }
        return result
    }
}
