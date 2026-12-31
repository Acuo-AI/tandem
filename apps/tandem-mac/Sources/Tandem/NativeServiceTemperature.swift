import Foundation

struct NativeServiceTemperature {
    private typealias Entity = NativeServiceEvidence.Entity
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

    private func matches(_ row: Entity) -> Bool {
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
            if search && args["domain_filter"] == .string("sensor") { sensorDirectory = true }
            if let id = NativeServiceEvidence.directID(tool, arguments: args), id.hasPrefix("sensor.") { sensor = true }
        }
        let recovered = activities.contains { $0.id == searchID && $0.round == activities.last?.round }
        guard repairSearch || scopedLookup || recovered || sensor || sensorDirectory else { return nil }
        let rows = states[service, default: [:]].values.filter(matches)
        let reads = tools.filter { Self.action($0, "(?:get|read)_?state") && $0.parameters.field("properties").field("entity_id") != .null }
        guard reads.count == 1, let read = reads.first else { return nil }
        if let row = rows.first {
            guard rows.count == 1, row.directoryMatch, row.readings["current_temperature"] == nil,
                  let call = Self.call(read, ["entity_id": .string(row.id)]) else { return nil }
            chosen = (service, row.id)
            if modelCorrection && !recovered {
                fallback = call
                return nil
            }
            return call
        }
        guard searchID == nil, repairSearch || sensor || sensorDirectory else { return nil }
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

    func checked(_ draft: String, states: [String: [String: NativeServiceEvidence.Entity]]) -> String {
        guard let chosen, let row = states[chosen.service]?[chosen.id], matches(row), !row.directoryMatch,
              !draft.isEmpty else { return draft }
        let notices = draft.components(separatedBy: "\n").filter { $0.hasPrefix("Not run:") }
        func withNotices(_ text: String) -> String { ([text] + notices).joined(separator: "\n\n") }
        let unit = (row.readings["temperature_unit"] ?? row.readings["unit_of_measurement"])?.stringValue?.uppercased()
        let scale = unit.flatMap { ["°C", "°F"].contains($0) ? " " + $0 : nil } ?? ""
        guard case .number(let value) = row.readings["current_temperature"], value.isFinite,
              row.state != "unavailable", row.state != "unknown" else {
            if draft.contains(#/(?i)\d\s*(?:°|degrees?\b|celsius\b|fahrenheit\b)|\b(?:reads?|shows?|reports?)\s+[-+]?\d/#) {
                return withNotices("I couldn’t verify the current temperature from that thermostat.")
            }
            return draft
        }
        let reading = NSNumber(value: value).stringValue
        let concise = reading.hasSuffix(".0") ? String(reading.dropLast(2)) : reading
        let answer = draft.components(separatedBy: "\n").filter { !notices.contains($0) }.joined(separator: "\n")
        if let first = answer.firstMatch(of: #/(?i)([-+]?\d+(?:\.\d+)?)\s*(°[cf])\b/#), Double(first.1) == value,
           first.2.uppercased() == unit, NativeOnItsOwn.tokens(String(answer[first.range.upperBound...])).isEmpty {
            let prefix = NativeOnItsOwn.tokens(String(answer[..<first.range.lowerBound])).drop(while: { ["the", "your"].contains($0) })
            let verbs = ["is", "currently", "reads", "shows", "reports", "reading", "showing", "at"]
            let subject = Array(prefix.reversed().drop(while: verbs.contains).reversed())
            let name = NativeOnItsOwn.tokens(row.name ?? NativeServiceDisplay.label(row.id))
            if subject.isEmpty || subject == ["thermostat"] || subject == name || subject == name + ["thermostat"] { return draft }
        }
        return withNotices("The thermostat reads \(concise)\(scale).")
    }
}
