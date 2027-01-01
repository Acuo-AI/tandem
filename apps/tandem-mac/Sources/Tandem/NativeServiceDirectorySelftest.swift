import Foundation

extension NativeServiceContextSelftest {
    static func directoryReadings() async throws {
        var catalog = longerCatalog()
        let climate: [String: NativeJSONValue] = [
            "query": Fixture.string, "domain_filter": Fixture.string, "area_filter": Fixture.string,
            "fields": Fixture.strings, "limit": .object(["type": .string("integer")]), "offset": .object(["type": .string("integer")])
        ]
        let detail: [String: NativeJSONValue] = [
            "domains": Fixture.strings, "detail_level": Fixture.string, "include_entity_id": .object(["type": .string("boolean")]),
            "include_state": .object(["type": .string("boolean")])
        ]
        for (index, name, additions) in [(2, "ha_search", climate), (3, "ha_list_floors_areas", ["fields": Fixture.strings]), (4, "ha_get_overview", detail)] {
            var properties = catalog[index].inputSchema.field("properties").objectValue ?? [:]
            properties.merge(additions) { _, added in added }
            catalog[index] = Fixture.tool(name, catalog[index].description, Fixture.schema(properties), read: true)
        }
        catalog[5] = Fixture.tool("ha_get_entity", "Read an entry.", Fixture.schema(["entity_id": Fixture.string], required: ["entity_id"]), read: true)
        let server = try NativeMCPServerConfiguration(id: Fixture.serverID, name: serviceName, endpoint: Fixture.endpoint,
            readTools: Set(catalog.map(\.name)).subtracting([write]), actTools: [write], scopes: ["focused", IntegrationsText.ownWorkScope])
        let projection = "The selected fields are not top-level keys. Available keys include entities."
        let empty = try response(["success": .bool(true), "count": .number(0),
                                  "warnings": .array([.string("Unknown area"), .string(projection)])], bytes: 160, envelope: 460)
        let missing = try response(["success": .bool(true), "count": .number(8), "warnings": .array([.string(projection)])],
                                   bytes: 160, envelope: 460)
        let omitted = try response(["success": .bool(true), "count": .number(1), "entity_total_matches": .number(2),
                                   "entity_has_more": .bool(true)], bytes: 150, envelope: 410)
        let floor = try response(["success": .bool(true), "warnings": .array([.string("No name key.")])], bytes: 90, envelope: 260)
        let summary = try response(["domain_stats": .object(["climate": .object(["entities": .array([
            .object(["entity_id": .string("climate.attic"), "name": .string("Attic"), "state": .string("heat")])
        ])])])], bytes: 11_313, envelope: 23_000)
        let row = NativeJSONValue.object(["entity_id": .string("climate.zone_2"), "friendly_name": .string("Studio"), "state": .string("heat")])
        let listed = NativeJSONValue.object(["entity_id": .string("climate.zone_2"), "friendly_name": .string("Studio"),
                                             "attributes": .object(["current_temperature": .number(29)])])
        let twin = NativeJSONValue.object(["entity_id": .string("climate.zone_3"), "friendly_name": .string("Studio"), "state": .string("heat")])
        let found = try response(["success": .bool(true), "count": .number(1), "entities": .array([row])], bytes: 170, envelope: 440)
        let other = NativeJSONValue.object(["entity_id": .string("climate.zone_4"), "friendly_name": .string("Studio Bedroom"), "state": .string("heat")])
        let extra = NativeJSONValue.object(["entity_id": .string("climate.zone_5"), "friendly_name": .string("Studio Loft"), "state": .string("heat")])
        let page = try response(["success": .bool(true), "entities": .array([other]), "has_more": .bool(true)], bytes: 180, envelope: 440)
        let pair = try response(["entities": .array([row, other])], bytes: 225, envelope: 480)
        let all = try response(["entities": .array([row, other, extra]), "count": .number(3), "has_more": .bool(false)], bytes: 330, envelope: 770)
        let hidden = try response(["success": .bool(true), "count": .number(1), "has_more": .bool(true)], bytes: 120, envelope: 350)
        let ending = try response(["success": .bool(true), "count": .number(1)], bytes: 120, envelope: 350)
        let full = try response(["success": .bool(true), "count": .number(2), "entity_total_matches": .number(2),
                                "entity_has_more": .bool(false), "entities": .array([row, other])], bytes: 300, envelope: 720)
        let firstPage = try response(["entities": .array([row])], bytes: 135, envelope: 420)
        let ambiguous = try response(["success": .bool(true), "count": .number(2), "entities": .array([row, twin])], bytes: 240, envelope: 560)
        let partial = try response(["success": .bool(true), "count": .number(1), "has_more": .bool(true), "entities": .array([row])],
                                   bytes: 190, envelope: 460)
        let stale = try response(["success": .bool(true), "count": .number(1), "entities": .array([listed])], bytes: 210, envelope: 480)
        let none = try response(["success": .bool(true), "count": .number(0), "entities": .array([])], bytes: 100, envelope: 300)
        let measured = try response(["data": .object(["entity_id": .string("climate.zone_2"), "state": .string("heat"),
            "attributes": .object(["current_temperature": .number(20.25), "temperature_unit": .string("°C"), "temperature": .number(23)])])],
                                    bytes: 220, envelope: 520)
        let controllers = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"states":{
              "climate.main":{"state":"heat","attributes":{"friendly_name":"Main thermostat","current_temperature":19.5,"temperature_unit":"°C"}},
              "climate.first":{"state":"heat","attributes":{"friendly_name":"Garden A","current_temperature":27,"temperature_unit":"°C","target_temp_low":25,"target_temp_high":30}},
              "climate.second":{"state":"heat","attributes":{"friendly_name":"Studio Garden A","current_temperature":26,"temperature_unit":"°C","target_temp_low":25,"target_temp_high":30}},
              "climate.fourth":{"state":"heat","attributes":{"friendly_name":"Studio Garden B","current_temperature":27,"target_temp_low":25,"target_temp_high":30}},
              "climate.third":{"state":"heat","attributes":{"friendly_name":"Garden B","current_temperature":28,"temperature_unit":"°C","target_temp_low":25,"target_temp_high":30,"purpose":"Garden heater controller"}}
            }}}}
            """#.utf8))
        let connection = NativeToolEvalHomeConnection(tools: catalog) { name, arguments in
            switch name {
            case "ha_list_floors_areas": return floor
            case "ha_get_overview": return summary
            case "ha_search":
                if arguments["area_filter"] != nil { return empty }
                if arguments["offset"] == .number(1) {
                    guard let fields = arguments["fields"]?.arrayValue else { return page }
                    return fields.contains(.string("has_more")) ? hidden : ending
                }
                if arguments["limit"] == .number(2), arguments["fields"] == .array([.string("entities")]) { return pair }
                if arguments["limit"] == .number(10) { return all }
                if arguments["limit"] == .number(1) {
                    return arguments["fields"]?.arrayValue?.contains(.string("entity_id")) == true ? omitted : firstPage
                }
                if arguments["fields"]?.arrayValue?.contains(.string("entity_id")) == true {
                    return arguments["limit"] == .number(7) ? none : missing
                }
                if arguments["limit"] == .number(2) { return ambiguous }
                if arguments["limit"] == .number(3) { return Fixture.text("Directory unavailable.", failed: true) }
                if arguments["limit"] == .number(4) { return none }
                if arguments["limit"] == .number(5) { return partial }
                if arguments["limit"] == .number(6) { return stale }
                if arguments["limit"] == .number(9) { return full }
                return found
            case "get_state":
                if arguments["entity_id"] == .string("climate.main") { return controllers }
                if arguments["entity_id"] == .string("climate.zone_2") { return measured }
                fallthrough
            default: return Fixture.text("Missing entry.", failed: true)
            }
        }
        let manager = NativeMCPManager(servers: [server], enabled: Set(catalog.map { server.toolID($0.name) }), factory: { _ in connection })
        await manager.connect(server.id)
        let tools = manager.authority.definitions(scope: "focused")
        let workerTools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let request = "What temperature does the studio thermostat show right now?"
        let history = [NativeChatMessage(role: "user", content: request), NativeChatMessage(role: "assistant", content: "20.25 °C.")]
        let badArea = NativeChatToolCall(id: "scoped", name: "ha_search",
            arguments: #"{"area_filter":"Living Studio","domain_filter":"climate","fields":["entity_id","state","attributes","area","name"]}"#)
        let spaces = NativeChatToolCall(id: "spaces", name: "ha_list_floors_areas", arguments: #"{"fields":["name"]}"#)
        let projected = NativeChatToolCall(id: "projected", name: "ha_search",
            arguments: #"{"domain_filter":"climate","limit":50,"fields":["entity_id","state","attributes","area","name"]}"#)
        let invalid = NativeChatToolCall(id: "invalid", name: "ha_get_entity", arguments: #"{"domain":"climate"}"#)
        let overview = NativeChatToolCall(id: "overview", name: "ha_get_overview",
            arguments: #"{"domains":["climate"],"include_entity_id":true,"include_state":true,"detail_level":"full"}"#)
        let main = NativeChatToolCall(id: "house", name: read, arguments: #"{"entity_id":"climate.main"}"#)
        let intent = "I'll check the thermostat reading."
        let warning = "A separate state lookup failed."
        let lines = [
            "- **Garden A** – 27 °C, heat mode, target 25–30 °C",
            "- **Studio Garden A** – 26 °C, heat mode, target 25–30 °C",
            "- **Garden B** – 28 °C, heat mode, target 25–30 °C (appears to be a Garden/heater controller)"
        ]
        let draft = [current, lines[0] + " (appears to be a Garden/heater controller)",
                     lines[1] + " (also a Garden controller, despite the name)", lines[2], warning].joined(separator: "\n")
        let expected = ([current] + lines + [warning]).joined(separator: "\n")
        for window in [NativeModelWindow.ceiling(32_768), .reported(1_048_576)] {
            for hosted in [false, true] {
                let host = hosted ? try NativeTheseusRuntimePaths.worker() : nil
                let ordinary = try await temperatureTurn(tools, window, request, [badArea, spaces], intent,
                                                         worker: host, then: [[projected], [invalid, overview]])
                let countOnly = try await temperatureTurn(tools, window, request, [projected], intent, worker: host)
                let companion = try await projectedReport(workerTools, window, request, [[projected]], intent, hosted: hosted)
                let reported = try await projectedReport(workerTools, window, house, [[main]], draft, hosted: hosted)
                let shown = try await temperatureTurn(tools, window, house, [main], draft, after: history, worker: host)
                print("  projected directory \(window.tokens) hosted \(hosted) \(ordinary.activities.map(\.request)) \(ordinary.content)")
                print("  count alone \(countOnly.activities.map(\.request)) \(countOnly.content) | \(companion)")
                print("  controller details \(shown.content) | \(reported)")
                try require([ordinary.content, countOnly.content, companion].allSatisfy { $0.contains("20.25 °C") && !$0.contains(intent) },
                            "Resolve an omitted directory to the requested thermostat on both surfaces")
                let corrected = NativeChatToolCall(id: "corrected", name: projected.name,
                    arguments: #"{"domain_filter":"climate","limit":50,"query":"studio"}"#)
                try require(countOnly.activities.count == 3 &&
                            NativeToolActivityText.fields(countOnly.activities[1].request) == NativeToolActivityText.fields(corrected.arguments) &&
                            countOnly.activities.last?.request == #"{"entity_id":"climate.zone_2"}"#,
                            "Keep the domain and limit and verify the requested place once")
                try savedDirectoryReply(countOnly, expected: "The thermostat reads 20.25 °C.")
                try savedDirectoryReply(shown, expected: expected)
                try require(reported == expected && shown.content == expected,
                            "Keep readings and warnings while checking the purpose against each device")
            }
        }
        try await combinedReadings(tools, workerTools, connection, request: request, history: history, projected: projected, main: main)
        try await directoryControls(tools, workerTools, connection, request: request, projected: projected, area: badArea)
        try require(connection.count(write) == 0, "The thermostat and directory checks only read")
        await manager.disconnect(server.id)
    }

    static func combinedReadings(_ tools: [NativeToolDefinition], _ workerTools: [NativeToolDefinition], _ connection: NativeToolEvalHomeConnection,
                                 request: String, history: [NativeChatMessage], projected: NativeChatToolCall, main: NativeChatToolCall) async throws {
        let short = NativeChatToolCall(id: "short", name: projected.name,
            arguments: #"{"domain_filter":"climate","fields":["entities"],"query":"studio","limit":5}"#)
        let last = NativeChatToolCall(id: "page", name: projected.name,
            arguments: #"{"domain_filter":"climate","fields":["entities"],"query":"studio","offset":3}"#)
        let omitted = NativeChatToolCall(id: "first", name: projected.name,
            arguments: #"{"domain_filter":"climate","query":"studio","limit":1,"fields":["entity_id","count","entity_total_matches","entity_has_more"]}"#)
        let extra = NativeChatToolCall(id: "area", name: projected.name,
            arguments: #"{"domain_filter":"climate","area_filter":"Living Studio","limit":1,"fields":["entity_id"]}"#)
        let one = NativeChatToolCall(id: "single", name: projected.name,
            arguments: #"{"domain_filter":"climate","query":"studio","limit":1}"#)
        let full = NativeChatToolCall(id: "full", name: projected.name,
            arguments: #"{"domain_filter":"climate","query":"studio","limit":9}"#)
        let pair = NativeChatToolCall(id: "pair", name: projected.name,
            arguments: #"{"domain_filter":"climate","query":"studio","limit":2,"fields":["entities"]}"#)
        let middle = NativeChatToolCall(id: "middle", name: projected.name,
            arguments: #"{"domain_filter":"climate","query":"studio","offset":1,"limit":1}"#)
        let hidden = NativeChatToolCall(id: "hidden", name: projected.name,
            arguments: #"{"domain_filter":"climate","query":"studio","offset":1,"limit":1,"fields":["entity_id","count","has_more"]}"#)
        let ending = NativeChatToolCall(id: "ending", name: projected.name,
            arguments: #"{"domain_filter":"climate","query":"studio","offset":1,"limit":1,"fields":["entity_id","count"]}"#)
        let all = NativeChatToolCall(id: "all", name: projected.name,
            arguments: #"{"domain_filter":"climate","query":"studio","limit":10}"#)
        let window = NativeModelWindow.ceiling(32_768)
        let stale = "It’s 23 °C."
        let claim = " (appears to be a Garden/heater controller)"
        let joined = "Garden B: 28 °C, Garden A: 27 °C"
        let reversed = "Garden A: 27 °C, Garden B: 28 °C"
        let unit = "- **Studio Garden B**: 27 (unit not reported), heat mode, target 25–30"
        let failure = "A separate state lookup failed."
        let settings = unit.replacingOccurrences(of: "target 25–30", with: "target: 25 – 30")
        let unknown = "Garden B: 28 °C, Garden C: 27 °C"
        let heating = "Garden B: 28 °C, Garden A: heat mode, target: 25 – 30"
        let supported = "Garden A: 27 °C, Garden B: heat mode, target: 25 – 30"
        let lines = [joined, reversed, unit, settings, unknown, heating, supported]
        let draft = ([current] + lines.map { $0 + claim } + [failure]).joined(separator: "\n")
        let expected = [current, joined, reversed + claim, unit, settings, unknown, heating, supported + claim, failure].joined(separator: "\n")
        var verified = true
        for hosted in [false, true] {
            let host = hosted ? try NativeTheseusRuntimePaths.worker() : nil
            for page in [short, last, omitted] {
                let reads = connection.count(read)
                let single = page.id == omitted.id
                let ordinary = try await temperatureTurn(tools, window, request, single ? [page] : [projected, page], stale, worker: host)
                let worker = try await projectedReport(workerTools, window, request, single ? [[page]] : [[projected], [page]], stale, hosted: hosted)
                print("  incomplete directory \(page.id) hosted \(hosted) \(connection.count(read) - reads) reads \(ordinary.content) | \(worker)")
                if reads != connection.count(read) || !ordinary.content.contains("verify") || !worker.contains("verify") { verified = false }
            }
            let searches: [([NativeChatToolCall], Bool)] = [
                ([projected, omitted, one], false), ([extra, omitted], false), ([one, omitted], false), ([omitted, one, full], true),
                ([projected, pair, middle], false), ([projected, middle, pair], false), ([projected, pair, hidden], false),
                ([projected, one, ending], false), ([projected, pair, ending], true),
                ([projected, middle, all], true), ([projected, hidden, all], true)
            ]
            for (path, complete) in searches {
                let reads = connection.count(read)
                let ordinary = try await temperatureTurn(tools, window, request, path, stale, worker: host)
                let worker = try await projectedReport(workerTools, window, request, [path], stale, hosted: hosted)
                print("  combined search \(path.map(\.id)) hosted \(hosted) \(connection.count(read) - reads) reads \(ordinary.content) | \(worker)")
                let answers = [ordinary.content, worker]
                if complete {
                    if connection.count(read) != reads + 2 || !answers.allSatisfy({ $0.contains("20.25 °C") }) { verified = false }
                } else if connection.count(read) != reads || !answers.allSatisfy({ $0.contains("verify") && !$0.contains("23") }) {
                    verified = false
                }
            }
            let ordinary = try await temperatureTurn(tools, window, house, [main], draft, after: history, worker: host)
            let worker = try await projectedReport(workerTools, window, house, [[main]], draft, hosted: hosted)
            print("  combined readings hosted \(hosted) \(ordinary.content) | \(worker)")
            if ordinary.content == expected { try savedDirectoryReply(ordinary, expected: expected) }
            if ordinary.content != expected || worker != expected { verified = false }
        }
        try require(verified, "A page cannot prove uniqueness and each device needs its own evidence, with or without a unit")
    }

    static func savedDirectoryReply(_ turn: NativeToolTurnSnapshot, expected: String) throws {
        let repository = try LocalChatRepository(inMemory: true)
        try repository.saveConversation(Conversation(id: "directory", title: "Readings", messages: [], updatedAt: Date()))
        var reply = Message.assistant(from: turn.content)
        reply.toolActivities = turn.activities
        try repository.saveMessage(reply, conversationID: "directory", ordinal: 0)
        let restored = try repository.messages(conversationID: "directory")
        try require(restored.count == 1 && restored.first?.text == expected && restored.first?.toolActivities == turn.activities &&
                    AssistantBody.shownText(restored[0]) == expected && restored.first?.nativeEnvelope.speechInput == NativeSpokenText.clean(expected),
                    "The reading and full record survive saving and agree with the displayed and spoken answer")
    }

    static func directoryControls(_ tools: [NativeToolDefinition], _ workerTools: [NativeToolDefinition], _ connection: NativeToolEvalHomeConnection,
                                  request: String, projected: NativeChatToolCall, area: NativeChatToolCall) async throws {
        let window = NativeModelWindow.ceiling(32_768)
        let noReading = "I couldn’t verify the current temperature from that thermostat."
        let similar = NativeChatToolCall(id: "similar", name: projected.name, arguments: projected.arguments.replacingOccurrences(of: "50", with: "2"))
        let failure = NativeChatToolCall(id: "failure", name: projected.name, arguments: projected.arguments.replacingOccurrences(of: "50", with: "3"))
        let incomplete = NativeChatToolCall(id: "incomplete", name: projected.name, arguments: projected.arguments.replacingOccurrences(of: "50", with: "4"))
        let paged = NativeChatToolCall(id: "paged", name: projected.name, arguments: projected.arguments.replacingOccurrences(of: "50", with: "5"))
        let listed = NativeChatToolCall(id: "listed", name: projected.name, arguments: projected.arguments.replacingOccurrences(of: "50", with: "6"))
        let none = NativeChatToolCall(id: "none", name: projected.name, arguments: #"{"domain_filter":"climate","query":"studio","fields":["entity_id"],"limit":7}"#)
        let proper = NativeChatToolCall(id: "proper", name: projected.name, arguments: #"{"domain_filter":"climate","fields":["entities"],"query":"studio"}"#)
        let directly = try await temperatureTurn(tools, window, request, [proper], noReading)
        let fromArea = try await temperatureTurn(tools, window, request, [area], noReading)
        try require(directly.activities.count == 2 && NativeToolActivityText.fields(directly.activities[0].request) == NativeToolActivityText.fields(proper.arguments) &&
                    fromArea.activities.count == 3 && [directly, fromArea].allSatisfy { $0.content.contains("20.25 °C") },
                    "Keep a valid selection intact and search the requested place after a spurious extra qualifier")
        let fromList = try await temperatureTurn(tools, window, request, [listed], "It reads 29 °C.")
        let onWorker = try await projectedReport(workerTools, window, request, [[listed]], "It reads 29 °C.", hosted: true)
        try require(fromList.activities.count == 3 && fromList.content.contains("20.25 °C") && onWorker == fromList.content,
                    "A value in the listing does not replace a direct reading")
        let initial = connection.count(read)
        let choice = "Which Studio thermostat should I check?"
        let ambiguous = try await temperatureTurn(tools, window, request, [similar], choice)
        let worker = try await projectedReport(workerTools, window, request, [[similar]], choice, hosted: true)
        let stale = "It’s 23 °C."
        let failed = try await temperatureTurn(tools, window, request, [failure], stale)
        let empty = try await temperatureTurn(tools, window, request, [incomplete], stale)
        let unknown = try await projectedReport(workerTools, window, request, [[incomplete]], stale, hosted: true)
        let unfinished = try await temperatureTurn(tools, window, request, [paged], stale)
        let unconfirmed = try await projectedReport(workerTools, window, request, [[paged]], stale, hosted: true)
        let absent = try await temperatureTurn(tools, window, request, [none], noReading)
        print("  missing entries \(failed.content) | \(empty.content) | \(unknown)")
        try require(failed.activities.count == 2 && failed.activities.last?.state == .failed && empty.activities.count == 2 &&
                    [failed.content, empty.content, unknown, unfinished.content, unconfirmed].allSatisfy { $0.contains("verify") && !$0.contains("23") },
                    "An unsuccessful or empty directory can't confirm a reading")
        let sub = try await temperatureTurn(tools, window, "What temperature does the living studio thermostat show?", [area], noReading)
        let separate = try await temperatureTurn(tools, window, "Check the studio and attic thermostats.", [projected], noReading)
        let restricted = try await temperatureTurn(tools, window, request + " Use only the selected fields.", [projected], noReading)
        let unrelated = try await temperatureTurn(tools, window, "List the heating modes.", [projected], "Heat and cool.")
        let disabled = tools.filter { NativeToolNames.toolPart($0.name) != read }
        let unavailable = try await temperatureTurn(disabled, window, request, [projected], noReading)
        try require(ambiguous.content == choice && worker == choice && ambiguous.activities.count == 2,
                    "Ask when the directory contains the same name twice")
        try require([absent, sub, separate, restricted, unrelated, unavailable].allSatisfy { $0.activities.count == 1 } &&
                    unrelated.content == "Heat and cool.", "Leave true zero matches, explicit scope and other questions alone")
        let asks = tools.map { original in
            var tool = original
            if NativeToolNames.toolPart(tool.name) == read { tool.confirmationFor = { _ in true } }
            return tool
        }
        let declined = try await temperatureTurn(asks, window, request, [projected], noReading)
        try require(declined.activities.count == 3 && declined.activities.last.map(NativeToolActivityText.isDeclined) == true &&
                    !declined.content.contains("20.25"), "Decline prevents the direct read")
        do {
            _ = try await temperatureTurn(tools, window, request, [projected], noReading,
                                          stop: tools.first(where: { NativeToolNames.toolPart($0.name) == read })?.id)
            throw NativeTaskFixture.Failure.assertion("Stop should cancel the corrected lookup")
        } catch is CancellationError {}
        try require(connection.count(read) == initial, "No state read after an ambiguous, stopped or unavailable lookup")
        print("  directory recheck exact, empty, scope, disabled, ambiguous, declined and stopped OK")
    }
}
