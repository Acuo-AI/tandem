import Foundation

struct NativeServiceDisplay {
    private var names: [String: String] = [:]

    static func identifier(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z0-9_]+$"#, options: .regularExpression) != nil
    }

    static func action(_ raw: String, service: String) -> String {
        let words = service.lowercased().split { !$0.isLetter && !$0.isNumber }
        let prefix = raw.prefix(1) + raw.dropFirst().prefix(while: \.isLowercase)
        if words.count > 1, let last = words.last,
           let next = raw.dropFirst(prefix.count).first, next.isUppercase || next.isWhitespace || next == "_" {
            let initials = String(words.dropLast().compactMap(\.first))
            let token = prefix.lowercased()
            if token.hasPrefix(initials), token.count > initials.count, last.hasPrefix(token.dropFirst(initials.count)) {
                let action = raw.dropFirst(prefix.count).drop { $0.isWhitespace || $0 == "_" }
                if !action.isEmpty { return RuleRows.toolName(raw: String(action), service: service) }
            }
        }
        return RuleRows.toolName(raw: raw, service: service)
    }

    static func label(_ id: String) -> String {
        String(id.split(separator: ".").last ?? "").replacingOccurrences(of: "_", with: " ").capitalized
    }

    mutating func observe(_ row: NativeServiceEvidence.Entity) {
        for member in row.members where Self.identifier(member) && names[member] == nil { names[member] = Self.label(member) }
        guard Self.identifier(row.id) else { return }
        let name = NativeToolRepair.plain(row.name ?? "")
        let safe = !name.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || " '-".contains($0) }
        names[row.id] = safe ? name : Self.label(row.id)
    }

    static func subject(_ value: String?) -> String? {
        guard let value else { return nil }
        if identifier(value), !NativeMCPAddress.isLocal(value) { return label(value) }
        return clean(value, names: [:])
    }

    func shown(_ text: String, activities: [NativeToolActivity]) -> String {
        guard !text.isEmpty else { return text }
        var labels = names
        var connected = false
        for activity in activities where NativeMCPServerConfiguration.isServiceTool(activity.toolID) {
            guard let service = ReplyWorkModel.service(activity) else { continue }
            connected = true
            let title = Self.action(service.tool, service: service.name)
            labels[activity.name] = title
            if title != service.tool { labels[service.tool] = title }
            let fields = ReplyWorkModel.arguments(activity)
            for field in ["entity_id", "entity_ids"] {
                guard let value = fields[field] else { continue }
                for id in (value.piArray ?? [value]).compactMap(\.piString) where Self.identifier(id) && labels[id] == nil {
                    labels[id] = Self.label(id)
                }
            }
        }
        return connected ? Self.clean(text, names: labels) : text
    }

    private static let tokens = try! NSRegularExpression(
        pattern: #"(?i)(?:https?://)?(\[[a-f0-9:%]+\]|[a-f0-9]*:[a-f0-9:]*:[a-f0-9:]+|[\w-]+(?:\.[\w-]+)*)(?::\d+)?(?:/[^\s)\]\x60>]*)?"#)

    private static func clean(_ text: String, names: [String: String]) -> String {
        let source = text as NSString
        var result = text
        for match in tokens.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let token = source.substring(with: match.range(at: 1))
            let replacement: String
            if let name = names[token] { replacement = name }
            else if (token.contains(".") || token.contains(":") || match.range.location != match.range(at: 1).location || token == "localhost"),
                    NativeMCPAddress.isLocal(token) { replacement = "local device" }
            else { continue }
            if let range = Range(match.range, in: result) { result.replaceSubrange(range, with: replacement) }
        }
        return result
    }
}
