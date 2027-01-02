import Foundation

extension NativeServiceContextSelftest {
    static func readingContext() async throws {
        var catalog = longerCatalog()
        var fields = catalog[0].inputSchema.field("properties").objectValue ?? [:]
        fields["fields"] = .object(["anyOf": .array([Fixture.string, Fixture.strings])])
        fields["attribute_keys"] = Fixture.strings
        catalog[0] = Fixture.tool(read, catalog[0].description, Fixture.schema(fields, required: ["entity_id"]), read: true)
        let server = try NativeMCPServerConfiguration(id: Fixture.serverID, name: serviceName, endpoint: Fixture.endpoint,
            readTools: Set(catalog.map(\.name)).subtracting([write]), actTools: [write], scopes: ["focused", IntegrationsText.ownWorkScope])
        let unrelated = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"entities":[
              {"entity_id":"climate.other","friendly_name":"Greenhouse switch","purpose":"greenhouse fan controller","state":"heat"},
              {"entity_id":"climate.office","friendly_name":"Office","state":"heat"},
              {"entity_id":"climate.main","friendly_name":"Main thermostat","state":"heat"}]}}
            """#.utf8))
        let climate = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"states":{
             "climate.main":{"state":"heat","attributes":{"friendly_name":"Main thermostat","current_temperature":19.5,"temperature_unit":"°C"}},
             "climate.office":{"state":"heat","attributes":{"friendly_name":"Office","current_temperature":21.6,"temperature_unit":"°C"}},
             "climate.east":{"state":"heat","attributes":{"friendly_name":"Office Green Box","current_temperature":22.5,"temperature_unit":"°C"}},
             "climate.west":{"state":"heat","attributes":{"friendly_name":"Green Box","model":"Nursery vent controller","current_temperature":23.5,"temperature_unit":"°C"}}
            }}}}
            """#.utf8))
        let readings = try NativeJSONValue.readJSON(Data(#"""
            {"data":{"states":{
             "climate.east":{"state":"heat","attributes":{"friendly_name":"Office Green Box","current_temperature":22.5,"temperature_unit":"°C"}},
             "climate.west":{"state":"heat","attributes":{"friendly_name":"Green Box","current_temperature":23.5,"temperature_unit":"°C"}}
            }}}
            """#.utf8))
        let model = try NativeJSONValue.readJSON(Data(#"""
            {"data":{"states":{"climate.west":{"attributes":{"model":"Nursery vent controller"}}}}}
            """#.utf8))
        let purpose = try NativeJSONValue.readJSON(Data(#"""
            {"data":{"states":{"climate.east":{"attributes":{"purpose":"greenhouse fan"}}}}}
            """#.utf8))
        let directModel = NativeJSONValue.object(["data": model.field("data").field("states").field("climate.west")])
        let directPurpose = NativeJSONValue.object(["data": purpose.field("data").field("states").field("climate.east")])
        let light = try lightRecords()
        let ids = ["light.room"] + lights
        let values = Dictionary(uniqueKeysWithValues: ids.map { ($0, NativeJSONValue.object(["state": .string("on")])) })
        let levels = Dictionary(uniqueKeysWithValues: ids.map {
            ($0, NativeJSONValue.object(["state": .string("on"), "entity_id": .string($0), "attributes": .object(["brightness": .number(150)])]))
        })
        let attributes = levels.mapValues { NativeJSONValue.object(["attributes": $0.field("attributes")]) }
        var recorded = values
        recorded["light.room"] = .object(["state": .string("on"), "is_group": .bool(true)])
        let flags = try response(["data": .object(["states": .object(recorded)])], bytes: 830, envelope: 1800)
        let keyed = try response(["data": .object(["states": .object(attributes)])], bytes: 800, envelope: 1700)
        let stateOnly = try response(["data": .object(["states": .object(values)])], bytes: 830, envelope: 1800)
        let brightness = try response(["data": .object(["states": .object(levels)])], bytes: 1800, envelope: 4000)
        let connection = NativeToolEvalHomeConnection(tools: catalog) { name, arguments in
            if name == "search" { return arguments["domain_filter"] == .string("light") ? light[0] : unrelated }
            if name == "get_state" {
                if arguments["entity_id"] == .string("light.room") { return light[1] }
                if arguments["fields"] == .string("attributes.model") {
                    return arguments["entity_id"] == .string("climate.west") ? directModel : model
                }
                if arguments["fields"] == .string("attributes.purpose") {
                    return arguments["entity_id"] == .string("climate.east") ? directPurpose : purpose
                }
                if arguments["entity_id"]?.arrayValue?.first == .string("climate.east") { return readings }
                if arguments["fields"] == .string("attributes.brightness") { return keyed }
                if arguments["fields"]?.arrayValue?.contains(.string("is_group")) == true { return flags }
                if arguments["fields"] != nil { return stateOnly }
                if arguments["attribute_keys"] != nil { return brightness }
                if arguments["entity_id"]?.stringValue == "climate.main" { return response(arguments) }
                return climate
            }
            return Fixture.text("Unavailable", failed: true)
        }
        let manager = NativeMCPManager(servers: [server], enabled: Set(catalog.map { server.toolID($0.name) }), factory: { _ in connection })
        await manager.connect(server.id)
        let tools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let automatic = NativeModelWindow.reported(1_048_576)
        var display = NativeServiceDisplay()
        for row in NativeServiceEvidence.Entity.records(unrelated) + NativeServiceEvidence.Entity.records(climate) {
            display.observe(row, source: serviceName)
        }
        let quoted = #"Green Box reads 23.5 °C. "This is a greenhouse fan controller." The hallway lookup failed."#
        let literal = "Green Box reads 23.5 °C. `This is a greenhouse fan controller.`"
        let supported = "Greenhouse switch is heating. That’s for a greenhouse fan."
        let independent = "The meeting is set for Monday. It’s for a separate project."
        for text in [quoted, literal, supported, independent] {
            try require(display.shown(text, activities: []) == text, "Keep direct quotations, supported uses and separate outcomes")
        }
        let interpretations = try await contextualUse(tools)
        let metadata = try await selectedMetadata(tools, focused: manager.authority.definitions(scope: "focused"),
                                                  readings: readings, purpose: purpose)
        let directory = NativeChatToolCall(id: "directory", name: search, arguments: #"{"domain_filter":"light","query":"kitchen"}"#)
        let targets = NativeJSONValue.array(ids.map(NativeJSONValue.string))
        let state = NativeChatToolCall(id: "states", name: read, arguments: try NativeToolLoop.serializedResult(
            .object(["entity_id": targets, "fields": .string("state")])))
        let level = NativeChatToolCall(id: "levels", name: read, arguments: try NativeToolLoop.serializedResult(
            .object(["entity_id": targets, "attribute_keys": .array([.string("brightness")])])))
        let attribute = NativeChatToolCall(id: "attributes", name: read, arguments: try NativeToolLoop.serializedResult(
            .object(["entity_id": targets, "fields": .string("attributes.brightness")])))
        let flag = NativeChatToolCall(id: "flag", name: read, arguments: try NativeToolLoop.serializedResult(
            .object(["entity_id": targets, "fields": .array([.string("state"), .string("is_group")])])))
        let answer = "All 10 matching entries are on. I couldn’t verify which entries were groups."
        let group = NativeChatToolCall(id: "membership", name: read, arguments: #"{"entity_id":"light.room"}"#)
        var membership = true
        for hosted in [false, true] {
            let flagged = try await projectedReport(tools, automatic, kitchen, [[directory], [group], [flag]], answer, hosted: hosted)
            print("  verified group flag delegated \(hosted) \(flagged)")
            if !flagged.contains("All 9 individual lights are on.") || !flagged.contains("Kitchen group is on") ||
                flagged.contains("verify") { membership = false }
            let keyedDraft = try await projectedReport(tools, automatic, kitchen, [[directory], [group], [state], [attribute]], answer, hosted: hosted)
            print("  keyed brightness delegated \(hosted) \(keyedDraft)")
            if !keyedDraft.contains("All 9 individual lights are on.") || !keyedDraft.contains("Kitchen group is on") ||
                keyedDraft.contains("verify") { membership = false }
            for known in [false, true] {
                let before = connection.count(read)
                let path = [[directory]] + (known ? [[group]] : []) + [[state], [level]]
                let reported = try await projectedReport(tools, automatic, kitchen, path, answer, hosted: hosted)
                let reads = connection.count(read) - before
                print("  projected lights delegated \(hosted) earlier membership \(known) \(reads) reads \(reported)")
                if reads != 3 || !reported.contains("9 individual lights") || !reported.contains("Kitchen group is on") ||
                    reported.contains("verify") { membership = false }
            }
        }
        let before = connection.count(read)
        let bulkOnly = tools.map { tool in
            var limited = tool
            if tool.id == server.toolID(read) {
                limited.argumentValidator = { fields in
                    try tool.argumentValidator?(fields)
                    guard fields["entity_id"]?.arrayValue != nil else { throw NativeToolError.invalidArguments("Expected a list of devices") }
                }
            }
            return limited
        }
        let scoped = try await projectedReport(bulkOnly, automatic, kitchen, [[directory], [state], [level]], answer, hosted: true)
        print("  limited projected lights \(connection.count(read) - before) reads \(scoped)")
        try require(connection.count(read) - before == 2 && scoped.contains("10 matching entries") &&
                    scoped.contains("verify which entries were groups"), "Keep missing membership explicit when no further lookup is allowed")
        let verified = try partialProjection(tools, focused: manager.authority.definitions(scope: "focused"),
                                             pairs: [(directory, light[0]), (group, light[1]), (state, stateOnly)],
                                             flag: flag, call: attribute, keyed: attributes)
        membership = membership && verified
        let brief = try await shortFollowup(tools)
        print("  reading context device uses \(interpretations) projected membership \(membership) short request \(brief)")
        try require(interpretations && metadata && membership && brief && connection.count(write) == 0, "Keep proof with the right device and its current reading")
        await manager.disconnect(server.id)
    }

    static func partialProjection(_ tools: [NativeToolDefinition], focused: [NativeToolDefinition],
                                  pairs: [(NativeChatToolCall, NativeJSONValue)],
                                  flag: NativeChatToolCall, call: NativeChatToolCall, keyed: [String: NativeJSONValue]) throws -> Bool {
        func messages(_ pair: (NativeChatToolCall, NativeJSONValue)) throws -> [NativeTaskGenerationMessage] {
            let (action, result) = pair
            let lookup = NativeChatToolCall(id: action.id, name: NativeToolNames.offered(service: serviceName, tool: action.name), arguments: action.arguments)
            return [.init(role: "assistant", content: "", toolCalls: [lookup]),
                    .init(role: "tool", content: try NativeToolLoop.serializedResult(result), toolCallID: lookup.id)]
        }
        let before = try pairs.flatMap(messages)
        var partial = keyed.mapValues { _ in NativeJSONValue.object(["state": .string("on")]) }
        partial[lights[0]] = .object(["friendly_name": .string("Kitchen 1")])
        let missing = NativeJSONValue.object(["data": .object(["states": .object(partial)])])
        let levels = NativeJSONValue.object(["data": .object(["states": .object(keyed)])])
        let omitted = try pairs.dropLast().flatMap(messages) + messages((pairs.last!.0, missing)) + messages((call, levels))
        let text = NativeServiceDisplay.received(request: kitchen, messages: omitted, tools: tools)?.status?.text ?? ""
        print("  missing current reading \(text)")
        try require(text.contains("8 are on") && text.contains("verify the rest"), "Missing readings cannot come from brightness")
        var verified = true
        partial[lights[0]] = .object(["state": .null])
        let bare = NativeJSONValue.object(["data": .object(["states": .object(partial)])])
        for sequence in [[(pairs.last!.0, bare), (call, levels)], [pairs.last!, (call, bare)]] {
            let history = try (Array(pairs.dropLast()) + sequence).flatMap(messages)
            let report = NativeServiceDisplay.received(request: kitchen, messages: history, tools: tools)?.status?.text ?? ""
            print("  bare null member \(report)")
            if !report.contains("8 are on") || !report.contains("verify the rest") { verified = false }
        }
        var negative = keyed.mapValues { _ in NativeJSONValue.object(["state": .string("on")]) }
        for row in [
            ["state": NativeJSONValue.string("on"), "is_group": .bool(false)],
            ["state": .string("on"), "is_group": .bool(true), "member_entity_ids": .array([])],
            ["state": .string("on"), "is_group": .bool(true), "attributes": .object(["entity_id": .array([])])]
        ] {
            negative["light.room"] = .object(row)
            let contrary = NativeJSONValue.object(["data": .object(["states": .object(negative)])])
            let history = try before + messages((flag, contrary))
            let report = NativeServiceDisplay.received(request: kitchen, messages: history, tools: tools)?.status?.text ?? ""
            print("  contrary group evidence \(report)")
            if report.contains("9 individual lights") || !report.contains("verify") { verified = false }
        }
        for (key, value) in [("is_group", NativeJSONValue.bool(false)), ("member_entity_ids", .array([])),
                             ("attributes.entity_id", .array([])), ("is_group", .bool(true)), ("state", .null)] {
            let id = key == "state" ? lights[0] : "light.room"
            let row = key == "attributes.entity_id" ? ["attributes": NativeJSONValue.object(["entity_id": value])] : [key: value]
            var comparison: String?
            for direct in [false, true] {
                let target = direct ? NativeJSONValue.string(id) : .array([.string(id)])
                let request = NativeChatToolCall(id: "metadata", name: read, arguments: try NativeToolLoop.serializedResult(
                    .object(["entity_id": target, "fields": .array([.string(key)])])))
                let data = direct ? NativeJSONValue.object(row) : .object(["states": .object([id: .object(row)])])
                let body = NativeJSONValue.object(["data": data])
                let history = try before + messages((request, body))
                let report = NativeServiceDisplay.received(request: kitchen, messages: history, tools: tools)?.status?.text ?? ""
                var evidence = NativeServiceEvidence()
                _ = evidence.prepare([NativeChatMessage(role: "user", content: kitchen)], offered: focused)
                for (action, response) in pairs + [(request, body)] {
                    let name = NativeToolNames.offered(service: serviceName, tool: action.name)
                    guard let tool = focused.first(where: { $0.name == name }) else { return false }
                    evidence.observe(tool, value: response, arguments: NativeToolActivityText.fields(action.arguments) ?? [:])
                }
                let shown = evidence.shown("10 lights are on.", activities: [])
                print("  projected \(key) \(value) direct \(direct) ordinary \(shown) companion \(report)")
                if let comparison, comparison != shown { verified = false }
                comparison = shown
                if value == .null {
                    if !report.contains("8 are on") || !report.contains("verify the rest") { verified = false }
                } else if value == .bool(true) {
                    if !report.contains("9 individual lights") || !report.contains("Kitchen group is on") { verified = false }
                } else if report.contains("9 individual lights") || !report.contains("verify") { verified = false }
            }
        }
        for state in [NativeJSONValue.null, .string("unavailable"), .string("off")] {
            var rows = keyed
            rows[lights[0]] = .object(["attributes": keyed[lights[0]]!.field("attributes"), "state": state])
            let body = NativeJSONValue.object(["data": .object(["states": .object(rows)])])
            let history = try before + messages((call, body))
            let answer = NativeServiceDisplay.received(request: kitchen, messages: history, tools: tools)?.status?.text ?? ""
            print("  projected state \(state) \(answer)")
            try require(answer.contains("8 are on") && answer.contains("Kitchen group is on") &&
                        (state == .string("off") ? answer.contains("1 is off") : answer.contains("verify the rest")),
                        "An explicit unknown stays unknown and the latest reading wins")
        }
        return verified
    }

    static func selectedMetadata(_ tools: [NativeToolDefinition], focused: [NativeToolDefinition],
                                 readings: NativeJSONValue, purpose: NativeJSONValue) async throws -> Bool {
        let states = NativeChatToolCall(id: "readings", name: read, arguments: #"{"entity_id":["climate.east","climate.west"]}"#)
        let model = NativeChatToolCall(id: "model", name: read, arguments: #"{"entity_id":["climate.west"],"fields":"attributes.model"}"#)
        let use = NativeChatToolCall(id: "use", name: read, arguments: #"{"entity_id":["climate.east"],"fields":"attributes.purpose"}"#)
        let product = "Green Box reads 23.5 °C. This is a Nursery vent controller."
        let described = "Office Green Box reads 22.5 °C. This is for a greenhouse fan."
        let unsupported = "Green Box reads 23.5 °C. This is for a greenhouse fan."
        let wrong = "Office Green Box reads 22.5 °C. This is a Nursery vent controller."
        let text = [product, described, unsupported, wrong].joined(separator: "\n")
        var verified = true
        let directModel = NativeChatToolCall(id: "model", name: read, arguments: #"{"entity_id":"climate.west","fields":"attributes.model"}"#)
        let directUse = NativeChatToolCall(id: "use", name: read, arguments: #"{"entity_id":"climate.east","fields":"attributes.purpose"}"#)
        for hosted in [false, true] {
            for pair in [(model, use), (directModel, directUse)] {
                let path = [[states], [pair.0], [pair.1]]
                let displayed = try await projectedReport(tools, .reported(1_048_576), house, path, text, hosted: hosted)
                print("  projected descriptions delegated \(hosted) direct \(pair.0.arguments == directModel.arguments) \(displayed)")
                if !displayed.contains(product) || !displayed.contains(described) || displayed.contains(unsupported) || displayed.contains(wrong) ||
                    displayed.components(separatedBy: "22.5").count != 3 || displayed.components(separatedBy: "23.5").count != 3 { verified = false }
            }
        }
        let name = NativeToolNames.offered(service: serviceName, tool: read)
        if try !metadataScope(tools, focused: focused, readings: readings, name: name) { verified = false }
        let reading = NativeChatToolCall(id: "reading", name: name, arguments: #"{"entity_id":"climate.office"}"#)
        let details = NativeChatToolCall(id: "details", name: name, arguments: #"{"entity_id":["climate.office"],"fields":"attributes.model"}"#)
        let info = #"{"data":{"states":{"climate.office":{"attributes":{"model":"Nursery vent controller"}}}}}"#
        let answer = #"{"data":{"entity_id":"climate.office","state":"heat","attributes":{"current_temperature":21,"temperature_unit":"°C"}}}"#
        let unit = NativeChatToolCall(id: "unit", name: name,
            arguments: #"{"entity_id":["climate.office"],"fields":["attributes.model","attributes.temperature_unit"]}"#)
        let unitOnly = #"{"data":{"states":{"climate.office":{"attributes":{"model":"Nursery vent controller","temperature_unit":"°F"}}}}}"#
        let status = NativeChatToolCall(id: "mode", name: name,
            arguments: #"{"entity_id":["climate.office"],"fields":["state","attributes.model"]}"#)
        let mode = #"{"data":{"states":{"climate.office":{"state":"heat","attributes":{"model":"Nursery vent controller"}}}}}"#
        let directory = NativeChatToolCall(id: "directory", name: NativeToolNames.offered(service: serviceName, tool: search),
            arguments: #"{"domain_filter":"climate"}"#)
        let listed = #"{"entities":[{"entity_id":"climate.office","state":"heat","attributes":{"unit_of_measurement":"°F"}}]}"#
        let newer = NativeChatToolCall(id: "later", name: name, arguments: reading.arguments)
        let positive = #"{"data":{"entity_id":"climate.office","state":"heat","attributes":{"current_temperature":68,"temperature_unit":"°F"}}}"#
        typealias Step = (NativeChatToolCall, String)
        func check(_ sequence: [Step], _ expected: String) throws -> Bool {
            let steps = sequence.flatMap { call, value -> [NativeTaskGenerationMessage] in
                [.init(role: "assistant", content: "", toolCalls: [call]), .init(role: "tool", content: value, toolCallID: call.id)]
            }
            let display = NativeServiceDisplay.received(request: office, messages: steps, tools: tools)
            var evidence = NativeServiceEvidence()
            _ = evidence.prepare([NativeChatMessage(role: "user", content: office)], offered: focused)
            for (action, payload) in sequence {
                guard let tool = focused.first(where: { $0.name == action.name }) else { return false }
                let value = try NativeJSONValue.readJSON(Data(payload.utf8))
                evidence.observe(tool, value: value, arguments: NativeToolActivityText.fields(action.arguments) ?? [:])
            }
            let draft = "The thermostat reads 99 °C."
            let shown = display?.shown(draft, activities: []) ?? ""
            let plain = evidence.shown(draft, activities: [])
            print("  measurement \(sequence.map { $0.0.id }) expecting \(expected) \(shown) | \(plain)")
            return shown == plain && shown.contains(expected) && !shown.contains("21 °F")
        }
        if try !check([(details, info)], "verify") { verified = false }
        for projected in [(details, info), (unit, unitOnly), (status, mode), (directory, listed)] {
            for unavailable in ["unavailable", "unknown", "heat"] {
                let prior = (reading, answer.replacingOccurrences(of: "heat", with: unavailable))
                for sequence in [[prior, projected], [projected, prior]] {
                    if try !check(sequence, unavailable == "heat" ? "21 °C" : "verify") { verified = false }
                    if try !check(sequence + [(newer, positive)], "68 °F") { verified = false }
                }
            }
        }
        for unavailable in ["unavailable", "unknown"] {
            for (action, payload) in [(status, mode), (directory, listed)] {
                let sequence = [(reading, answer), (action, payload.replacingOccurrences(of: "heat", with: unavailable))]
                if try !check(sequence, "verify") { verified = false }
                if try !check(sequence + [(newer, positive)], "68 °F") { verified = false }
            }
        }
        for direct in [false, true] {
            let id = direct ? #""climate.office""# : #"["climate.office"]"#
            let kind = direct ? "direct" : "keyed"
            let device = NativeChatToolCall(id: "\(kind) description", name: name,
                arguments: #"{"entity_id":\#(id),"fields":["attributes.model"]}"#)
            let modelOnly = direct ? #"{"data":{"attributes":{"model":"Nursery vent controller"}}}"# : info
            if try !check([(reading, answer), (device, modelOnly)], "21 °C") { verified = false }
            let empty = #"{"attributes":{"current_temperature":null}}"#
            let explicitNull = direct ? #"{"data":\#(empty)}"# : #"{"data":{"states":{"climate.office":\#(empty)}}}"#
            for fields in [#""fields":["attributes.current_temperature"]"#, #""attribute_keys":["current_temperature"]"#] {
                let measure = NativeChatToolCall(id: "\(kind) null", name: name, arguments: #"{"entity_id":\#(id),\#(fields)}"#)
                let sequence = [(reading, answer), (measure, explicitNull)]
                if try !check(sequence, "verify") { verified = false }
                if try !check(sequence + [(status, mode)], "verify") { verified = false }
                if try !check(sequence + [(newer, positive)], "68 °F") { verified = false }
            }
        }
        var separate = NativeServiceDisplay()
        for row in NativeServiceEvidence.Entity.records(readings) { separate.observe(row, source: "first") }
        for row in NativeServiceEvidence.Entity.records(purpose) { separate.observe(row, source: "other") }
        let distinct = separate.shown(described, activities: [])
        print("  separate service metadata \(distinct)")
        return verified && !distinct.contains("greenhouse fan") && distinct.contains("22.5")
    }

    static func metadataScope(_ tools: [NativeToolDefinition], focused: [NativeToolDefinition],
                              readings: NativeJSONValue, name: String) throws -> Bool {
        guard let tool = focused.first(where: { $0.name == name }) else { return false }
        let list = NativeChatToolCall(id: "list", name: name, arguments: #"{"entity_id":["climate.east","climate.west"]}"#)
        let model = #"{"attributes":{"model":"Nursery vent controller"}}"#
        let single = #"{"entity_id":"climate.west","fields":"attributes.model"}"#
        let purpose = #"{"entity_id":"climate.east","fields":"attributes.purpose"}"#
        let direct = #"{"data":\#(model)}"#
        let purposeOnly = #"{"data":{"attributes":{"purpose":"greenhouse fan"}}}"#
        let identified = "Green Box reads 23.5 °C. This is a Nursery vent controller."
        let described = "Office Green Box reads 22.5 °C. This is for a greenhouse fan."
        let multiple = #"{"entity_id":["climate.east","climate.west"],"fields":"attributes.model"}"#
        var verified = true
        for (arguments, payload, expected) in [
            (single, direct, true), (purpose, purposeOnly, true),
            (single, #"{"content":{"content":[{"type":"text","text":"{\"data\":{\"attributes\":{\"model\":\"Nursery vent controller\"}}}"}]}}"#, true),
            (single, #"{"success":false,"data":\#(model)}"#, false),
            (single, #"{"data":{"isError":true,"attributes":{"model":"Nursery vent controller"}}}"#, false),
            (single, #"{"error":"Not found","data":\#(model)}"#, false),
            (single, #"{"data":[\#(model),\#(model)]}"#, false),
            (single, #"{"data":{"entity_id":"climate.east","attributes":{"model":"Nursery vent controller"}}}"#, false),
            (single, #"{"data":{"entity_id":"climate.east","result":\#(model)} }"#, false),
            (single, #"{"data":{"attributes":{"model":false}}}"#, false),
            (single, #"{"data":{"attributes":{"model":"Nursery vent controller"},"entities":[]}}"#, false),
            (single, #"{"data":{"model":"Nursery vent controller"}}"#, false),
            (single, #"{"model":"Nursery vent controller","data":{}}"#, false),
            (multiple, direct, false)
        ] {
            let call = NativeChatToolCall(id: "details", name: name, arguments: arguments)
            let steps: [NativeTaskGenerationMessage] = [
                .init(role: "assistant", content: "", toolCalls: [list]),
                .init(role: "tool", content: try NativeToolLoop.serializedResult(readings), toolCallID: list.id),
                .init(role: "assistant", content: "", toolCalls: [call]),
                .init(role: "tool", content: payload, toolCallID: call.id)
            ]
            let draft = arguments == purpose ? described : identified
            let answer = NativeServiceDisplay.received(request: house, messages: steps, tools: tools)?.shown(draft, activities: [])
            var evidence = NativeServiceEvidence()
            _ = evidence.prepare([NativeChatMessage(role: "user", content: house)], offered: focused)
            evidence.observe(tool, value: readings, arguments: try tool.validatedArguments(list.arguments))
            evidence.observe(tool, value: try NativeJSONValue.readJSON(Data(payload.utf8)), arguments: try tool.validatedArguments(arguments))
            let plain = evidence.shown(draft, activities: [])
            print("  direct metadata expected \(expected) ordinary \(plain) companion \(answer ?? "")")
            if answer != plain || (plain == draft) != expected || !plain.contains("°C") { verified = false }
        }
        return verified
    }

    static func contextualUse(_ tools: [NativeToolDefinition]) async throws -> Bool {
        let window = NativeModelWindow.reported(1_048_576)
        let list = NativeChatToolCall(id: "directory", name: search, arguments: #"{"domain_filter":"climate"}"#)
        let states = NativeChatToolCall(id: "readings", name: read,
            arguments: #"{"entity_id":["climate.office","climate.main","climate.east","climate.west"]}"#)
        let path = [[list], [states]]
        let first = #"There’s a different device, an "Office Green Box" controller reading 22.5 °C, but that’s for a greenhouse/fan, not the room."#
        let second = "- **Green Box** - active, 23.5 °C, heating (checked recently). Like the office one, this is a greenhouse fan controller, not a room thermostat."
        let punctuation = String(Unicode.Scalar(8212)!)
        let note = #"Note: There's a separate, similarly-named device \#(punctuation) an "Office Green Box" controller reading 22.5 °C \#(punctuation) but that's for a greenhouse/fan, not the room."#
        let other = "- **Office Green Box** - active, 22.5 °C, heating. This is a greenhouse fan controller, not a room thermostat."
        let verified = "- **Greenhouse switch** - heating. This is a greenhouse fan controller."
        let unrelated = "The hallway lookup failed."
        let answer = [current, second, verified, other, unrelated].joined(separator: "\n")
        let three = try await projectedReport(tools, window, office, path, observation + "\n\n" + note, hosted: false)
        let mixed = try await projectedReport(tools, window, house, path, answer, hosted: true)
        let one = try await projectedReport(tools, window, office, path, observation + "\n\n" + first, hosted: true)
        let two = try await projectedReport(tools, window, house, path, current + "\n\n" + second, hosted: true)
        print("  separate device context \(three.replacingOccurrences(of: punctuation, with: "-")) | \(mixed)")
        print("  connected uses \(one) | \(two)")
        let comparison = "Green Box (unlike Greenhouse switch) reads 23.5 °C. This is a greenhouse fan controller."
        let appointment = "Green Box reads 23.5 °C and the meeting is set for Monday. It’s for a separate project."
        let broken = second.replacingOccurrences(of: ". Like", with: ".\nLike")
        let joined = [current, broken, comparison, verified, appointment, unrelated].joined(separator: "\n")
        let tank = "Green Box reads 23.5 °C. Like the office one, this is a water tank thermostat, not a room thermostat."
        let parentheses = "Green Box (23.5 °C, heating). This is a water heater, not a room thermostat."
        let product = "Green Box reads 23.5 °C. This is a Nursery vent controller."
        let use = "Green Box reads 23.5 °C. This is for a Nursery vent controller."
        let caution = "Its reading looks high for the room."
        let described = "Office Green Box reports 22.5 ° in heat mode. This is a green box unit, not a room thermostat - and its reading looks high for the room."
        let label = "Green Box is a Nursery vent controller."
        let context = [current, verified, tank, parentheses, product, use, described, label, unrelated].joined(separator: "\n")
        var bound = true
        for hosted in [false, true] {
            let devices = try await projectedReport(tools, window, house, path, context, hosted: hosted)
            print("  device roles delegated \(hosted) \(devices)")
            if !devices.contains(current) || !devices.contains(verified) || !devices.contains(unrelated) || !devices.contains(product) ||
                !devices.contains("Green Box (23.5 °C, heating).") || !devices.contains("Office Green Box reports 22.5 ° in heat mode.") ||
                !devices.contains(caution) || !devices.contains(label) || devices.components(separatedBy: "23.5").count != 5 ||
                ["water tank", "water heater", "not a room", "green box unit", "for a Nursery"].contains(where: devices.contains) {
                bound = false
            }
            let reply = try await projectedReport(tools, window, house, path, joined, hosted: hosted)
            print("  contextual references delegated \(hosted) \(reply)")
            if !reply.contains(current) || !reply.contains(appointment) || !reply.contains(verified) || !reply.contains(unrelated) ||
                !reply.contains("Green Box (unlike Greenhouse switch) reads 23.5 °C.") ||
                reply.components(separatedBy: "23.5").count != 4 || reply.components(separatedBy: "greenhouse fan").count != 2 ||
                reply.contains("not a room thermostat") { bound = false }
        }
        return bound && one.contains(observation) && one.contains("22.5") && two.contains(current) && two.contains("23.5") &&
            three.contains(observation) && three.contains("22.5") && mixed.contains(current) && mixed.contains(unrelated) &&
            mixed.contains(verified) && mixed.contains("22.5") && mixed.contains("23.5") &&
            mixed.components(separatedBy: "greenhouse").count == 2 && !mixed.contains("not a room") &&
            [one, two, three].allSatisfy { !$0.contains("greenhouse") && !$0.contains("not a room") && !$0.contains("not the room") }
    }

    static func shortFollowup(_ original: [NativeToolDefinition]) async throws -> Bool {
        let prompt = "Use the same service as before to check the thermostat for the rest of the house. Read the current temperature, not the target. "
        let assignment = String((prompt + String(repeating: "Keep each setting separate from the actual reading. ", count: 8)).prefix(465))
        let name = NativeToolNames.offered(service: serviceName, tool: read)
        let schemas = NativeToolAdapter.offered(original, for: .handedOffWork).schemas
        let size = try nativeTaskEncoded(schemas).count
        var adjusted = original
        let first = adjusted[0].schema
        adjusted[0].servicePrompt = NativeToolSchema(name: first.name,
            description: first.description + String(repeating: "x", count: max(0, 46_576 - size)), parameters: first.parameters)
        let tools = adjusted
        let offered = NativeToolAdapter.offered(tools, for: .handedOffWork).schemas
        let answer = current
        let binding = NativeTaskAdmissionBinding(id: "selected", admissionBase: URL(string: "https://provider.test/v1")!,
                                                 enrollmentDigest: "digest", contextTokens: 32_768)
        func prepare(_ words: String, brief: String) throws -> NativeCompanionHarness {
            var harness = try NativeCompanionHarness(rules: [:]) { messages in
                if messages.last?.content.hasPrefix("Read part") == true { return .text(brief) }
                if messages.last?.content.hasPrefix("Summarize the completed work") == true { return .text("Read the main thermostat.") }
                if NativeCompanionScriptedModel.toolResults(messages).isEmpty {
                    return NativeCompanionScriptedModel.call(name, #"{"entity_id":"climate.main"}"#)
                }
                return .text(answer)
            }
            harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: "readings", tools: tools) }
            let dot = try NativeCompanionTaskPayload(assignment: assignment, mode: "manual", said: words, readsMessage: true).answeringInReply()
            let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: binding)
            _ = try harness.store.create(workerType: "companion", payload: nativeTaskEncoded(payload), idempotencyKey: UUID().uuidString)
            return harness
        }
        let notes = String(repeating: "Read the main thermostat. ", count: 40)
        let harness = try prepare(house, brief: notes)
        let record = try await NativeTheseusSelftest.settle(harness)
        let firstRequest = harness.model.allRequests.first ?? []
        let sent = harness.model.allOffered.first ?? []
        let actual = offered.filter { sent.contains($0.name) }
        let wire = try NativeTaskGenerationJob.wireBytes(firstRequest, tools: actual.isEmpty ? nil : actual)
        let page = firstRequest.last?.content.hasPrefix("Read part") == true
        let schemaBytes = try nativeTaskEncoded(offered).count
        let tokens = NativeTheseusWorker.requestTokens(firstRequest, tools: actual.isEmpty ? nil : actual)
        print("  connected short \(assignment.utf8.count) bytes, \(offered.count) tools \(schemaBytes) bytes, planned \(page), sent \(sent.count) tools, wire \(wire), tokens \(tokens), state \(record.state)")
        guard record.state == .completed else { return false }
        let report = try harness.result(record)["report"] as? String
        let saved = try NativeTheseusWorker.restored(record.checkpoint)
        let firstText = firstRequest.map(\.content).joined(separator: " ")
        let shown = try NativeTheseusSelftest.shown(harness, record, assignment: assignment)
        let delivered = NativeTaskDelivery.resultMessage(reference: shown.reference, snapshot: shown.snapshot, scheduled: false)
        let reopened = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        let restored = NativeTaskDelivery.resultMessage(reference: shown.reference, snapshot: reopened, scheduled: false)
        let budget = NativeToolResultBudget.promptRoom(32_768, binding.outputTokens)
        try require(delivered?.text.hasSuffix(answer) == true && delivered?.text == restored?.text &&
                    restored?.nativeEnvelope.speechInput.contains(NativeSpokenText.clean(answer)) == true &&
                    reopened.result?.report == report && saved.assignmentProgress == nil && saved.effects.isEmpty &&
                    firstText.contains(NativeAskedRequest.wordsLead) && NativeRulePrompt.requestBytes(firstRequest) + schemaBytes <= budget,
                    "A short request fits with the full tool list and delivers the reading once")
        var retry = try prepare(house, brief: notes)
        retry.environment.currentWindow = { _, _ in 8_192 }
        let held = try await NativeTheseusSelftest.settle(retry)
        print("  reduced window \(held.state) planning attempts \(retry.model.allRequests.count)")
        try require(held.state == .needsDecision && retry.model.allOffered.first?.isEmpty == true &&
                    retry.model.allRequests.first?.last?.content.hasPrefix("Read part") == true,
                    "A smaller current window still checks one page before work")
        retry.environment.currentWindow = { _, _ in 32_768 }
        try retry.reply(held, "retry")
        let finished = try await NativeTheseusSelftest.settle(retry)
        try require(finished.state == .completed && NativeTheseusWorker.restored(finished.checkpoint).calls == 1 &&
                    retry.result(finished)["report"] as? String == answer, "Retry uses the current budget and reads only once")
        let large = try prepare(house + String(repeating: " Read only. ", count: 2_000), brief: "Keep this read-only.")
        let part = try await NativeTheseusSelftest.step(large)
        let next = try await NativeTheseusSelftest.step(large)
        let stopped = try large.store.cancel(next.id)
        try require(part.state == .queued && next.state == .queued && stopped.state == .canceled &&
                    NativeTheseusWorker.restored(next.checkpoint).assignmentProgress?.reviewed == 2 &&
                    large.model.allOffered.allSatisfy(\.isEmpty), "A long request keeps reviewed pages and honors Stop before any lookup")
        print("  follow-up retry \(finished.state) oversized \(stopped.state) after two pages")
        return report == answer && !page && firstText.contains(house) && firstText.contains(assignment) &&
            actual.count == 76 && Set(sent) == Set(offered.map(\.name)) && saved.calls == 1 && tokens <= 16_384 &&
            wire <= NativeTaskGenerationBudget.forWorker("companion", binding: binding).maximumBytes
    }
}
