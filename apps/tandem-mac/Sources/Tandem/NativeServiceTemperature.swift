import Foundation

struct NativeServiceTemperature {
    private let place: [String]
    private let whole: Bool
    private let followUp: Bool
    private var searchID: String?
    private var chosen: (service: String, id: String)?
    private var pendingSensor = false
    private var checkingSensor = false
    private var modelCorrection = false
    private(set) var fallback: NativeChatToolCall?

    init?(_ request: String, previous: String?) {
        let plain = request.replacingOccurrences(of: "’", with: "'")
        let words = NativeOnItsOwn.tokens(plain)
        let explicit = words.contains("thermostat") && (words.contains("temperature") || words.contains("temp"))
        let related = !explicit && (words.contains("one") || words.contains("thermostat")) &&
            (words.starts(with: ["what", "about"]) || words.starts(with: ["how", "about"])) &&
            previous.flatMap { Self($0, previous: nil) } != nil
        guard explicit || related,
              !request.contains(#/[.!?;]\s+\S|\n/#),
              plain == NativeTurnToolAuthority.literalMask(plain) else { return nil }
        let framing: Set<String> = [
            "what", "what's", "is", "the", "our", "my", "on", "at", "for", "of", "from", "in", "does", "show", "shows",
            "reading", "read", "reads", "report", "reports", "say", "says", "how", "about", "current", "currently",
            "temperature", "temp", "thermostat", "right", "now", "check", "get", "please", "can", "you", "tell", "me"
        ]
        let excluded: Set<String> = [
            "sensor", "sensors", "thermostats", "set", "setting", "target", "yesterday", "previous", "earlier", "history", "last",
            "change", "adjust", "turn", "and", "or", "only", "without", "not", "no", "never", "avoid", "skip", "don't",
            "example", "explain", "if", "whether", "command", "before", "after", "why", "when", "should", "would", "used", "old",
            "humidity", "pressure", "moisture", "battery", "brightness", "co2", "speed", "power", "forecast", "quality"
        ]
        guard excluded.isDisjoint(with: words) else { return nil }
        let target = words.drop(while: { framing.contains($0) || (related && $0 == "one") })
        place = Array(target.reversed().drop(while: framing.contains).reversed())
        let area = place.filter { $0 != "of" && $0 != "the" }
        whole = area == ["rest", "house"] || area == ["rest", "home"] || area == ["whole", "house"] || area == ["whole", "home"]
        guard !place.isEmpty, !related || whole || words.contains("thermostat") || words.contains("in") || words.contains("at") else { return nil }
        followUp = related
    }

    func matches(_ row: NativeServiceEvidence.Entity) -> Bool {
        guard row.id.hasPrefix("climate."), NativeServiceDisplay.identifier(row.id) else { return false }
        let label = row.name ?? NativeServiceDisplay.label(row.id)
        let words = Array(NativeOnItsOwn.tokens(label).drop(while: { $0 == "the" })).filter { $0 != "thermostat" }
        return words == place || (whole && ["home", "house", "main", "central", "whole house", "whole home"].contains(words.joined(separator: " ")))
    }

    private static func action(_ definition: NativeToolDefinition, _ pattern: String) -> Bool {
        guard definition.effect == .read, definition.readingSource != nil, definition.isAvailable(),
              let name = NativeToolNames.toolPart(definition.name) else { return false }
        return name.range(of: "(?i)(?:^|_)(?:\(pattern))$", options: .regularExpression) != nil
    }

    private static func call(_ definition: NativeToolDefinition, _ fields: [String: NativeJSONValue]) -> NativeChatToolCall? {
        guard let json = try? NativeToolLoop.serializedResult(.object(fields)),
              (try? definition.validatedArguments(json)) != nil else { return nil }
        return NativeChatToolCall(id: UUID().uuidString, name: definition.name, arguments: json)
    }

    private struct Directory {
        let source: String
        let searchID: String
        let fields: [String: NativeJSONValue]
    }

    private struct Page {
        let source: String
        let selection: [String: NativeJSONValue]
        let ids: Set<String>
        let minimum: Double
        let complete: Bool

        init(source: String, fields: [String: NativeJSONValue], list: NativeJSONValue, records: [NativeServiceEvidence.Entity]) {
            self.source = source
            var result = fields.filter { !["fields", "limit", "offset", "entity_offset"].contains($0.key) && $0.value != .null }
            for key in ["query", "area_filter"] {
                guard let text = result[key]?.stringValue else { continue }
                let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                result[key] = lower.isEmpty ? nil : .string(lower)
            }
            selection = result
            ids = Set(records.map(\.id))
            let returned = list.field("entities").arrayValue?.count ?? 0
            let offsets = ["offset", "entity_offset"].flatMap { [fields[$0] ?? .null, list.field($0)] }
            let more = ["has_more", "entity_has_more"].contains { list.field($0) == .bool(true) } ||
                list.field("next_offset") != .null || list.field("entity_next_offset") != .null
            let start = offsets.reduce(0.0) { offset, value in
                if case .number(let position) = value { return max(offset, position) }
                return offset
            }
            var size = Double(returned)
            if case .number(let count) = list.field("count") { size = max(size, count) }
            let through = start > Double.greatestFiniteMagnitude - size ? Double.greatestFiniteMagnitude : start + size
            var lowerBound = more ? through + 1 : through
            for key in ["entity_total_matches", "total_matches"] {
                if case .number(let total) = list.field(key) { lowerBound = max(lowerBound, total) }
            }
            minimum = lowerBound
            complete = returned > 0 && returned == ids.count && !more && list.field("partial") != .bool(true) &&
                offsets.allSatisfy { $0 == .null || $0 == .number(0) }
        }
    }

    private var pages: [Page] = []
    private var directory: Directory?
    var needsDirectory: Bool { directory != nil }

    mutating func observe(_ tool: NativeToolDefinition, arguments: [String: NativeJSONValue], value: NativeJSONValue,
                          searches: [NativeJSONValue], records: [NativeServiceEvidence.Entity]) {
        guard let source = tool.readingSource else { return }
        if searches.count == 1, let list = searches.first {
            pages.append(Page(source: source, fields: arguments, list: list, records: records))
        }
        guard records.isEmpty, Self.action(tool, "search"), arguments["domain_filter"] == .string("climate") else { return }
        let response = value.field("content")
        let result = response.field("structuredContent")
        guard response.field("isError") != .bool(true), result.field("success") == .bool(true) else { return }
        if searches.count != 1 {
            pages.append(Page(source: source, fields: arguments, list: result, records: []))
        }
        guard directory == nil,
              case .number(let count) = result.field("count"), count >= 0, count.rounded() == count,
              result.field("entities") == .null || result.field("entities") == .array([]) else { return }
        let area = NativeOnItsOwn.tokens(arguments["area_filter"]?.stringValue ?? "")
        let query = NativeOnItsOwn.tokens(arguments["query"]?.stringValue ?? "")
        let extra = area.count > place.count && area.indices.contains { area[$0...].starts(with: place) }
        guard query.isEmpty || query == place, area.isEmpty || area == place || extra else { return }
        let projected = arguments["fields"]?.arrayValue?.contains(.string("entity_id")) == true
        guard count == 0 ? extra : projected else { return }
        var fields = arguments
        if extra { fields["area_filter"] = nil }
        if projected { fields["fields"] = nil }
        if !whole, query.isEmpty, tool.parameters.field("properties").field("query") != .null {
            fields["query"] = .string(place.joined(separator: " "))
        }
        directory = Directory(source: source, searchID: tool.id, fields: fields)
    }

    private func complete(_ row: NativeServiceEvidence.Entity, source: String) -> Bool {
        guard row.directoryMatch else { return false }
        let listings = pages.filter { $0.source == source }
        return listings.contains { page in
            guard page.complete, page.ids.contains(row.id) else { return false }
            return listings.allSatisfy { other in
                other.selection != page.selection || (Double(page.ids.count) >= other.minimum && other.ids.isSubset(of: page.ids))
            }
        }
    }

    private static func stateTool(_ tools: [NativeToolDefinition]) -> NativeToolDefinition? {
        let reads = tools.filter { action($0, "(?:get|read)_?state") && $0.parameters.field("properties").field("entity_id") != .null }
        return reads.count == 1 ? reads.first : nil
    }

    func directoryCall(_ offered: [NativeToolDefinition], counts: NativeServiceCounts) -> NativeChatToolCall? {
        guard let directory, let rows = counts.directoryRows(directory.source) else { return nil }
        let tools = offered.filter { $0.readingSource == directory.source }
        guard let read = Self.stateTool(tools),
              let search = tools.first(where: { $0.id == directory.searchID && Self.action($0, "search") }) else { return nil }
        let matches = rows.filter(self.matches)
        guard let row = matches.first else { return Self.call(search, directory.fields) }
        guard matches.count == 1, complete(row, source: directory.source) else { return nil }
        return Self.call(read, ["entity_id": .string(row.id)])
    }

    mutating func correction(_ note: String?) -> String? {
        guard pendingSensor else { return note }
        checkingSensor = true
        modelCorrection = note != nil
        return note ?? "Use the current measurement from the requested thermostat. A nearby sensor does not supply that reading."
    }

    mutating func next(_ offered: [NativeToolDefinition], activities: [NativeToolActivity],
                       states: [String: [String: NativeServiceEvidence.Entity]]) -> NativeChatToolCall? {
        pendingSensor = false
        fallback = nil
        guard chosen == nil, let first = activities.first,
              let firstTool = offered.first(where: { $0.id == first.toolID }), let service = firstTool.serviceID,
              let source = firstTool.readingSource else { return nil }
        let tools = offered.filter { $0.serviceID == service && $0.readingSource == source && $0.effect == .read && $0.isAvailable() }
        var repairSearch = false
        var narrower: String?
        var scopedLookup = false
        var sensor = false
        var sensorDirectory = false
        for activity in activities {
            guard activity.reads == true, let tool = tools.first(where: { $0.id == activity.toolID && $0.name == activity.name }),
                  let args = NativeToolActivityText.fields(activity.request) else { return nil }
            let search = Self.action(tool, "search")
            if activity.state != .succeeded {
                guard search, activity.state == .failed, activity.why == nil, !NativeToolActivityText.isDeclined(activity),
                      NativeToolActivityText.failureSummary(activity) == NativeMCPAuthority.serviceFailureLead ||
                      (try? tool.validatedArguments(activity.request)) == nil else { return nil }
                if activity.round == activities.last?.round { repairSearch = true }
                continue
            }
            guard activity.round == activities.last?.round else { continue }
            if search && args["domain_filter"] == .string("climate") {
                let query = NativeOnItsOwn.tokens(args["query"]?.stringValue ?? "")
                if query == place || followUp || activity.round == first.round || searchID != nil { scopedLookup = true }
                if !query.isEmpty && query != place {
                    repairSearch = true
                    if !whole && query.filter({ $0 != "thermostat" }) == place { narrower = place.joined(separator: " ") }
                }
            }
            if search && (args["domain_filter"] == nil || args["domain_filter"] == .null) {
                let query = NativeOnItsOwn.tokens(args["query"]?.stringValue ?? "")
                let area = NativeOnItsOwn.tokens(args["area_filter"]?.stringValue ?? "")
                let terms = ["thermostat", "temperature", "temp"]
                let kind = args["device_class_filter"]
                let temperature = kind == .string("temperature") || kind == .array([.string("temperature")])
                if (query.contains(where: terms.contains) && query.filter({ !terms.contains($0) }) == place) ||
                    (area == place && temperature) {
                    repairSearch = true
                    if !whole { narrower = place.joined(separator: " ") }
                }
            }
            if search && args["domain_filter"] == .string("sensor") { sensorDirectory = true }
            if let id = NativeServiceEvidence.directID(tool, arguments: args), id.hasPrefix("sensor.") { sensor = true }
        }
        let recovered = activities.contains { $0.id == searchID && $0.round == activities.last?.round }
        let missing = directory.flatMap { item in
            item.source == source && activities.contains { $0.toolID == item.searchID && $0.round == activities.last?.round } ? item : nil
        }
        guard repairSearch || scopedLookup || recovered || sensor || sensorDirectory || missing != nil else { return nil }
        let rows = states[service, default: [:]].values.filter(matches)
        guard let read = Self.stateTool(tools) else { return nil }
        if let row = rows.first {
            guard rows.count == 1, complete(row, source: source),
                  needsDirectory || row.readings["current_temperature"] == nil,
                  let call = Self.call(read, ["entity_id": .string(row.id)]) else { return nil }
            chosen = (service, row.id)
            if modelCorrection && !recovered {
                fallback = call
                return nil
            }
            return call
        }
        guard searchID == nil, repairSearch || sensor || sensorDirectory || missing != nil else { return nil }
        if let missing {
            guard let tool = tools.first(where: { $0.id == missing.searchID }),
                  !activities.contains(where: { $0.toolID == tool.id && NativeToolActivityText.fields($0.request) == missing.fields }),
                  let call = Self.call(tool, missing.fields) else { return nil }
            searchID = call.id
            return call
        }
        let searches = tools.filter { Self.action($0, "search") && $0.parameters.field("properties").field("domain_filter") != .null }
        guard searches.count == 1, let tool = searches.first else { return nil }
        var fields: [String: NativeJSONValue] = ["domain_filter": .string("climate")]
        if let narrower { fields["query"] = .string(narrower) }
        if fields["query"] == nil, tool.parameters.field("required").arrayValue?.contains(.string("query")) == true {
            fields["query"] = .string("")
        }
        guard !activities.contains(where: { $0.toolID == tool.id && NativeToolActivityText.fields($0.request) == fields }),
              let call = Self.call(tool, fields) else { return nil }
        if sensorDirectory && !sensor && !repairSearch && !checkingSensor && !followUp {
            pendingSensor = true
            return nil
        }
        searchID = call.id
        if modelCorrection {
            fallback = call
            return nil
        }
        return call
    }

    static func retry(_ stream: AsyncThrowingStream<NativeChatStreamSnapshot, Error>,
                      fallback: NativeChatToolCall) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var last: NativeChatStreamSnapshot?
                    var proposed = false
                    for try await snapshot in stream {
                        try Task.checkCancellation()
                        if let prior = last, prior.finishReason != nil {
                            guard prior.usage == nil, snapshot.usage != nil, prior.finishReason == snapshot.finishReason,
                                  prior.toolCalls == snapshot.toolCalls, prior.content.utf8.elementsEqual(snapshot.content.utf8) else {
                                throw NativeHostRun.Failure.invalid
                            }
                        }
                        proposed = proposed || !snapshot.toolCalls.isEmpty
                        last = snapshot
                    }
                    if let last {
                        try Task.checkCancellation()
                        if !proposed, last.finishReason == "stop" {
                            continuation.yield(.init(content: "", toolCalls: [fallback], finishReason: "tool_calls", usage: last.usage))
                        } else {
                            continuation.yield(last)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func subject(_ text: String) -> [String] {
        let verbs = ["is", "currently", "reads", "shows", "reports", "reading", "showing", "at"]
        let words = NativeOnItsOwn.tokens(text).drop(while: { ["the", "your", "and", "while", "but"].contains($0) })
        return Array(words.reversed().drop(while: verbs.contains).reversed())
    }

    private static func device(_ text: String, among rows: [NativeServiceEvidence.Entity]) -> NativeServiceEvidence.Entity? {
        let words = subject(text)
        let target = words.lastIndex(of: "named").map { Array(words.dropFirst($0 + 1)) } ?? words
        let matches = rows.filter { row in
            let name = NativeOnItsOwn.tokens(row.name ?? NativeServiceDisplay.label(row.id))
            return !name.isEmpty && (target == name || target == name + ["thermostat"] || target == name + ["device"])
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func scale(_ text: Substring) -> String? {
        let unit = text.lowercased()
        if unit.contains("f") { return "°F" }
        if unit.contains("c") { return "°C" }
        return nil
    }

    private static func formatted(_ value: Double) -> String {
        String(format: "%.15g", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    static func measured(_ row: NativeServiceEvidence.Entity, answer: String?, others: [NativeServiceEvidence.Entity] = []) -> String? {
        guard case .number(let value) = row.readings["current_temperature"], value.isFinite,
              row.state != "unavailable", row.state != "unknown" else { return nil }
        let unit = (row.readings["temperature_unit"] ?? row.readings["unit_of_measurement"])?.stringValue?.uppercased()
        let reading = formatted(value)
        guard let unit, ["°C", "°F"].contains(unit) else {
            return "The thermostat reads \(reading). The service didn’t report the unit."
        }
        let corrected = "The thermostat reads \(reading) \(unit)."
        let temperature = #/(?i)([-+]?\d+(?:\.\d+)?)\s*((?:(?:°|degrees?)\s*)?(?:celsius|fahrenheit|[cf])\b|°|degrees?\b)/#
        guard let answer, let first = answer.firstMatch(of: temperature),
              Double(first.1).map(formatted) == reading, scale(first.2) == unit else { return corrected }
        let subject = subject(String(answer[..<first.range.lowerBound]))
        let name = NativeOnItsOwn.tokens(row.name ?? NativeServiceDisplay.label(row.id))
        guard subject.isEmpty || subject == ["thermostat"] || subject == name || subject == name + ["thermostat"] else { return corrected }
        let rest = String(answer[first.range.upperBound...])
        if NativeOnItsOwn.tokens(rest).isEmpty { return answer }
        let additional = others.filter { device in
            guard device.id != row.id, let label = device.name, !label.isEmpty, device.hasReading else { return false }
            return rest.localizedCaseInsensitiveContains(label)
        }
        guard !additional.isEmpty else { return corrected }
        var changes = [(Range<String.Index>, String)]()
        var previous = first.range.upperBound
        for next in answer[previous...].matches(of: temperature) {
            let prefix = answer[previous..<next.range.lowerBound]
            let boundary = prefix.lastIndex { ".!?;\n".contains($0) }
            let start = boundary.map { answer.index(after: $0) } ?? previous
            let clause = String(answer[start..<next.range.lowerBound])
            guard let device = device(clause, among: [row] + additional),
                  device.state != "unavailable", device.state != "unknown",
                  case .number(let number) = device.readings["current_temperature"], number.isFinite,
                  let unit = (device.readings["temperature_unit"] ?? device.readings["unit_of_measurement"])?.stringValue?.uppercased(),
                  ["°C", "°F"].contains(unit) else { return corrected }
            if device.id == row.id, boundary != nil, NativeOnItsOwn.tokens(String(answer[next.range.upperBound...])).isEmpty {
                changes.append((start..<answer.endIndex, ""))
            } else if scale(next.2) != unit {
                changes.append((next.range, "\(formatted(number)) \(unit)"))
            } else if Double(next.1).map(formatted) != formatted(number) {
                changes.append((next.1.startIndex..<next.1.endIndex, formatted(number)))
            }
            previous = next.range.upperBound
        }
        var checked = answer
        for (range, value) in changes.reversed() { checked.replaceSubrange(range, with: value) }
        return checked.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func checked(_ draft: String, states: [String: [String: NativeServiceEvidence.Entity]]) -> String {
        guard let chosen, let row = states[chosen.service]?[chosen.id], matches(row), !row.directoryMatch,
              !draft.isEmpty else { return draft }
        func withNotices(_ text: String) -> String { NativeServiceDisplay.Status.verified(text).includingAnswer(draft) }
        let others = states[chosen.service]?.values.filter { $0.id != row.id } ?? []
        if let reading = Self.measured(row, answer: draft, others: others) { return reading == draft ? draft : withNotices(reading) }
        if draft.contains(#/(?i)\d\s*(?:°|degrees?\b|celsius\b|fahrenheit\b)|\b(?:reads?|shows?|reports?)\s+[-+]?\d/#) {
            return withNotices("I couldn’t verify the current temperature from that thermostat.")
        }
        return draft
    }
}
