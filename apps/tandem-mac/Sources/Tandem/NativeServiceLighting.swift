import Foundation

struct NativeServiceLighting {
    private var recorded: [(tool: String, fingerprint: String)] = []
    private var source: String?
    private var search: String?
    private var lookup = [String: NativeJSONValue]()
    private var listed = Set<String>()
    private var states = Set<String>()

    mutating func observe(_ tool: NativeToolDefinition, arguments: [String: NativeJSONValue], value: NativeJSONValue,
                          searches: [NativeJSONValue], records: [NativeServiceEvidence.Entity]) {
        guard let service = tool.readingSource, source == nil || source == service,
              !records.isEmpty,
              records.allSatisfy({ $0.id.hasPrefix("light.") && NativeServiceDisplay.identifier($0.id) }) else { return }
        let ids = Set(records.map(\.id))
        let response = value.field("content")
        let result = response.field("structuredContent")
        guard let fingerprint = NativeRunStep.fingerprint(arguments), ids.count == records.count,
              result.objectValue != nil, response.field("isError") != .bool(true), value.field("truncated") != .bool(true),
              result.field("success") != .bool(false), result.field("partial") != .bool(true),
              result.field("error") == .null, result.field("warning") == .null,
              ["errors", "warnings", "failed"].allSatisfy({ [.null, .array([]), .number(0)].contains(result.field($0)) }) else { return }
        for block in response.field("content").arrayValue ?? [] {
            guard block.field("type") == .string("text"), let text = block.field("text").stringValue,
                  (try? NativeJSONValue.readJSON(Data(text.utf8), maximumBytes: NativeMCPSDKConnection.responseBytes)) == result else { return }
        }
        if NativeServiceEvidence.search(tool.name) {
            guard search == nil, searches.count == 1, let list = searches.first else { return }
            let page = NativeServiceEvidence.Page(source: service, fields: arguments, list: list, records: records)
            guard page.complete, page.minimum == Double(ids.count) else { return }
            search = tool.id
            lookup = arguments
            listed = ids
        } else {
            guard let target = arguments["entity_id"], let key = ids.first,
                  NativeServiceEvidence.directID(tool, arguments: ["entity_id": .string(key)]) == key,
                  records.allSatisfy({ $0.state == "on" || $0.state == "off" }), states.isDisjoint(with: ids) else { return }
            let targets = target.arrayValue ?? [target]
            guard targets.count == ids.count, Set(targets.compactMap(\.stringValue)) == ids else { return }
            let returned = result.field("data").field("states").objectValue ?? result.field("states").objectValue
            if let returned {
                guard Set(returned.keys) == ids, returned.allSatisfy({ id, row in
                    (row.field("entity_id").stringValue ?? id) == id && row.field("success") != .bool(false) && row.field("error") == .null
                }) else { return }
            }
            states.formUnion(ids)
        }
        source = service
        recorded.append((tool.id, fingerprint))
    }

    private func matches(_ fields: [String: NativeJSONValue], area: String) -> Bool {
        let label = NativeOnItsOwn.tokens(area)
        guard fields["domain_filter"] == .string("light"), !label.isEmpty,
              fields.keys.allSatisfy({ ["query", "domain_filter", "area_filter", "include_disabled", "include_hidden",
                                         "per_domain_limit", "limit"].contains($0) }) else { return false }
        let query = NativeOnItsOwn.tokens(fields["query"]?.stringValue ?? "")
        let place = NativeOnItsOwn.tokens(fields["area_filter"]?.stringValue ?? "")
        return (!query.isEmpty || !place.isEmpty) && (place.isEmpty || place == label) &&
            (query.isEmpty || query == label || query == label + ["light"] || query == label + ["lights"])
    }

    func redundant(_ next: [NativeChatToolCall], tools: [NativeToolDefinition], steps: [NativeRunStep],
                   service: String, area: String, expected: Set<String>) -> Bool {
        guard source == service, states == expected, listed == expected, matches(lookup, area: area),
              recorded.count == steps.count, zip(recorded, steps).allSatisfy({ $0.tool == $1.tool && $0.fingerprint == $1.call }) else { return false }
        guard next.count == 1, let call = next.first, let tool = tools.first(where: { $0.name == call.name }),
              tool.id == search, tool.effect == .read, tool.isAvailable(), tool.readingSource == service,
              let fields = try? tool.validatedArguments(call.arguments) else { return false }
        return fields == lookup
    }
}
