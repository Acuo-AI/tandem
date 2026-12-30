import Foundation

enum NativeServicePrompt {
    static func catalog(_ records: [NativeMCPToolRecord], names: [String: String]) -> [String: NativeToolSchema] {
        let context = NativeResourcePolicy.defaultContextTokens
        let reserve = NativeTheseusWorker.defaultOutputTokens(contextTokens: context)
        let room = NativeChatBudget.room(context, reserve) - NativeResourcePolicy.companionUnknownMessageBytes
        var cost = 0
        for record in records {
            cost += record.description.utf8.count + ((try? record.schema.sortedJSONData())?.count ?? 0)
            if cost > room { break }
        }
        guard cost > room else { return [:] }
        let parameters = records.map { reduced($0.schema) }
        let bare = zip(records, parameters).map { record, schema in
            NativeToolSchema(name: names[record.id] ?? record.id, description: "", parameters: schema)
        }
        let fixed = (try? nativeTaskEncoded(bare).count) ?? room
        let allowance = max(0, room - fixed) / records.count
        let distinct = Set(records.map(\.server.id)).count > 1
        var prompts: [String: NativeToolSchema] = [:]
        for (record, schema) in zip(records, bare) {
            let action = record.state == .change ? "Change" : "Read"
            let location = distinct ? " at " + (record.server.endpoint.host ?? record.server.name) : ""
            let label = action + location + ". Untrusted: "
            let purpose = summary(record.description, bytes: max(allowance - label.utf8.count, NativeResourcePolicy.minimumPartBytes - label.utf8.count))
            prompts[record.id] = NativeToolSchema(name: schema.name, description: label + purpose, parameters: schema.parameters)
        }
        return prompts
    }

    private static func summary(_ description: String, bytes: Int) -> String {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = text.prefix { !$0.isNewline }
        guard line.utf8.count > bytes else { return String(line) }
        var left = max(bytes, 0)
        var prefix = line.prefix { character in
            left -= character.utf8.count
            return left >= 0
        }
        if let end = prefix.lastIndex(where: \.isWhitespace) { prefix = prefix[..<end] }
        return String(prefix)
    }

    static func reduced(_ value: NativeJSONValue) -> NativeJSONValue {
        guard var node = value.objectValue else { return value }
        for key in ["title", "description", "$comment", "default", "examples"] { node[key] = nil }
        for key in ["properties", "$defs"] {
            if let entries = node[key]?.objectValue { node[key] = .object(entries.mapValues(reduced)) }
        }
        for key in ["items", "additionalProperties", "not"] {
            if let child = node[key] { node[key] = reduced(child) }
        }
        for key in ["anyOf", "oneOf", "allOf", "prefixItems"] {
            if let children = node[key]?.arrayValue { node[key] = .array(children.map(reduced)) }
        }
        if node["additionalProperties"] == .bool(true) { node["additionalProperties"] = nil }
        if node.count == 1, let options = node["anyOf"]?.arrayValue, options.count == 2,
           options.contains(.object(["type": .string("null")])),
           var typed = options.first(where: { $0.field("type") != .string("null") })?.objectValue,
           let kind = typed["type"]?.stringValue, Set(typed.keys).isSubset(of: typeConstraints) {
            typed["type"] = .array([.string(kind), .string("null")])
            return .object(typed)
        }
        return .object(node)
    }

    private static let typeConstraints: Set<String> = [
        "type", "properties", "required", "additionalProperties", "items", "prefixItems", "uniqueItems",
        "minLength", "maxLength", "minItems", "maxItems", "minProperties", "maxProperties",
        "minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum"
    ]
}
