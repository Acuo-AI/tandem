import Foundation

extension NativeServiceContextSelftest {
    static func projectedReadings() async throws {
        var catalog = longerCatalog()
        var fields = catalog[0].inputSchema.field("properties").objectValue ?? [:]
        fields["fields"] = Fixture.strings
        fields["attribute_keys"] = Fixture.strings
        catalog[0] = Fixture.tool(read, catalog[0].description, Fixture.schema(fields, required: ["entity_id"]), read: true)
        var filters = catalog[2].inputSchema.field("properties").objectValue ?? [:]
        filters["area_filter"] = Fixture.string
        filters["device_class_filter"] = .object(["anyOf": .array([Fixture.string, Fixture.strings])])
        catalog[2] = Fixture.tool(search, catalog[2].description, Fixture.schema(filters, required: []), read: true)
        catalog.append(Fixture.tool("get_entity", "Read a directory entry.", Fixture.schema(["entity_id": Fixture.string], required: ["entity_id"]), read: true))
        let server = try NativeMCPServerConfiguration(id: Fixture.serverID, name: serviceName, endpoint: Fixture.endpoint,
            readTools: Set(catalog.map(\.name)).subtracting([write]), actTools: [write], scopes: ["focused", IntegrationsText.ownWorkScope])
        let labels = ["Studio", "Studio Lamp", "Studio Bar Left", "Studio Bar Right"] + (1...6).map { "Studio \($0)" }
        let rows = labels.enumerated().map { index, name in
            let id = "light." + name.lowercased().replacingOccurrences(of: " ", with: "_")
            return NativeJSONValue.object(["entity_id": .string(id), "domain": .string("light"), "name": .string(name),
                                           "friendly_name": .string(name), "state": .string(index < 2 ? "on" : "off")])
        }
        var plural = rows[0].objectValue ?? [:]
        plural["name"] = .string("Studio Lights")
        plural["friendly_name"] = .string("Studio Lights")
        let alternate = try response(["entities": .array([.object(plural)] + rows.dropFirst())], bytes: 1950, envelope: 4100)
        let directory = try response(["entities": .array(rows)], bytes: 1950, envelope: 4100)
        let members = rows.dropFirst().map { $0.field("entity_id") }
        let group = try response(["data": .object(["state": .string("on"), "attributes": .object(["entity_id": .array(members)])])],
                                 bytes: 420, envelope: 1150)
        let projected = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"state":"heat_cool","attributes":{"current_temperature":19.75,"temperature":null,"hvac_action":"idle"}}}}
            """#.utf8))
        let detail = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"entity_id":"climate.studio","state":"heat","attributes":{"current_temperature":19.75,"temperature_unit":"°C"}}}}
            """#.utf8))
        let modes = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"entities":[{"entity_id":"climate.studio","name":"Studio","state":"heat"}]}}
            """#.utf8))
        let missing = try NativeJSONValue.readJSON(Data(#"{"data":{"state":"heat","attributes":{"temperature":24}}}"#.utf8))
        let wrong = try NativeJSONValue.readJSON(Data(#"{"data":{"entity_id":"climate.hall","attributes":{"current_temperature":12}}}"#.utf8))
        let alias = try NativeJSONValue.readJSON(Data(#"{"data":{"entity_id":"climate.hall","friendly_name":"Studio","attributes":{"current_temperature":12}}}"#.utf8))
        let absent = try NativeJSONValue.readJSON(Data(#"{"entities":[{"entity_id":"climate.studio","name":"Studio","state":"unavailable"}]}"#.utf8))
        let similar = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"entities":[{"entity_id":"climate.studio","name":"Studio","state":"heat"},
                                                {"entity_id":"climate.north","name":"Studio","state":"cool"}]}}
            """#.utf8))
        let sensor = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"entities":[{"entity_id":"sensor.studio_air","name":"Studio air","state":"16.5"}]}}
            """#.utf8))
        let connection = NativeToolEvalHomeConnection(tools: catalog) { name, arguments in
            if name == "list_floors_areas" { return Fixture.text("Studio is upstairs.") }
            if name == "search" {
                if arguments["query"] == .string("studio lights") { return alternate }
                if arguments["query"] == .string("all") { return similar }
                if arguments["query"] == .string("refresh") { return absent }
                if arguments["domain_filter"] == .string("light") { return directory }
                if arguments["domain_filter"] == .string("climate") { return modes }
                return sensor
            }
            if name == "get_state", arguments["entity_id"] == .string("climate.studio") {
                if arguments["attribute_keys"] == .array([.string("current_temperature"), .string("friendly_name")]) { return alias }
                if arguments["attribute_keys"] == .array([.string("temperature")]) { return missing }
                if arguments["attribute_keys"] == .array([.string("current_temperature")]) { return wrong }
                return arguments["fields"] != nil ? projected : detail
            }
            if name == "get_state", arguments["entity_id"] == .string("light.studio") { return group }
            return Fixture.text("No reading.", failed: true)
        }
        let manager = NativeMCPManager(servers: [server], enabled: Set(catalog.map { server.toolID($0.name) }), factory: { _ in connection })
        await manager.connect(server.id)
        let tools = manager.authority.definitions(scope: "focused")
        let workerTools = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let temperature = "What temperature does the studio thermostat show right now?"
        let lightRequest = "Are the studio lights on?"
        let other = "The nearby Studio air sensor reads 16.5 °C."
        let broad = NativeChatToolCall(id: "broad", name: search, arguments: #"{"query":"studio thermostat temperature"}"#)
        let overview = NativeChatToolCall(id: "overview", name: areas, arguments: "{}")
        let area = NativeChatToolCall(id: "filtered", name: search, arguments: #"{"area_filter":"studio","device_class_filter":"temperature"}"#)
        let filtered = NativeChatToolCall(id: "class", name: search, arguments: #"{"area_filter":"studio","device_class_filter":["temperature"]}"#)
        let invalid = NativeChatToolCall(id: "invalid", name: "get_entity", arguments: #"{"name":"studio"}"#)
        let limited = NativeChatToolCall(id: "projected", name: read, arguments: #"{"entity_id":"climate.studio","fields":["state","attributes"],"attribute_keys":["current_temperature","temperature","humidity","hvac_action"]}"#)
        let lights = NativeChatToolCall(id: "lighting", name: search, arguments: #"{"domain_filter":"light","query":"studio"}"#)
        let claimed = "The Studio thermostat currently reads **19.75 °F**. It is idle."
        let list = """
            Yes, 2 of the Studio lights are on:

            - **Studio Lamp**, on
            - **Studio** (the main Studio light), on

            Off: Studio Bar Left, Studio Bar Right, and Studio 1 to 6.
            """
        let summary = """
            Yes, partially. Of the 10 Studio lights I found:

            - **On:** Studio and Studio Lamp (2 lights)
            - **Off:** Studio 1 through Studio 6, plus Studio Bar Left and Studio Bar Right (8 lights)

            The main Studio light and the Studio Lamp are on right now, while the rest are off.
            """
        for window in [NativeModelWindow.ceiling(32_768), .reported(1_048_576)] {
            for hosted in [true, false] {
                let host = hosted ? try NativeTheseusRuntimePaths.worker() : nil
                let reading = try await temperatureTurn(tools, window, temperature, [broad], other, worker: host, then: [[overview], [hosted ? filtered : area]])
                let report = try await projectedReport(workerTools, window, temperature, [[invalid], [limited]], claimed, hosted: hosted)
                let direct = try await temperatureTurn(tools, window, lightRequest, [lights], list, worker: host)
                let worker = try await projectedReport(workerTools, window, lightRequest, [[lights]], summary, hosted: hosted)
                print("  service projection \(window.tokens) hosted \(hosted), ordinary partial \(reading.isPartial) \(reading.activities.map(\.request)) \(reading.content), companion \(report)")
                print("  membership ordinary \(direct.activities.map(\.request)) \(direct.content), companion \(worker)")
                try require(reading.content.contains("19.75 °C") && !reading.content.contains("16.5") &&
                            reading.activities.count(where: { $0.request.contains("climate.studio") }) == 1 && !reading.isPartial, "Resolve an area search to the requested thermostat")
                try require(report.contains("19.75") && !report.contains("°") && report.contains("Not run:"),
                            "Retain a unitless measurement alongside a different invalid request")
                for text in [direct.content, worker] {
                    try require(text.contains("9 individual lights") && text.contains("1 is on") && text.contains("8 are off") &&
                                text.contains("Studio Lamp") && text.contains("Studio Bar Left") && text.contains("group is on"),
                                "Read membership and count individual lights exactly once")
                }
            }
        }
        let small = NativeModelWindow.ceiling(32_768)
        let directState = NativeChatToolCall(id: "state", name: read, arguments: #"{"entity_id":"light.studio"}"#)
        let afterArea = try await temperatureTurn(tools, small, temperature, [overview], other, then: [[area]])
        let sensorOnly = try await temperatureTurn(tools, small, "What temperature does the Studio air sensor show?", [area], other)
        let explicit = try await temperatureTurn(tools, small, lightRequest, [lights], summary, then: [[directState]])
        try require(afterArea.content.contains("19.75 °C") && afterArea.activities.last?.request.contains("climate.studio") == true &&
                    sensorOnly.activities.count == 1 && sensorOnly.content == other, "Follow an area filter only for the instrument requested")
        try require(explicit.activities.map(\.id) == ["lighting", "state"] && explicit.content.contains("9 individual lights"),
                    "Keep a proposed state read once")
        let queried = try await temperatureTurn(tools, small, temperature, [overview], other, then: [[filtered]])
        let unrelated = NativeChatToolCall(id: "other", name: search, arguments: #"{"area_filter":"studio","device_class_filter":["humidity"]}"#)
        let humidity = try await temperatureTurn(tools, small, temperature, [overview], other, then: [[unrelated]])
        let climate = NativeChatToolCall(id: "modes", name: search, arguments: #"{"domain_filter":"climate","query":"studio"}"#)
        let refresh = NativeChatToolCall(id: "refresh", name: search, arguments: #"{"domain_filter":"climate","query":"refresh"}"#)
        let targetOnly = NativeChatToolCall(id: "target", name: read, arguments: #"{"entity_id":"climate.studio","attribute_keys":["temperature"]}"#)
        let mismatch = NativeChatToolCall(id: "wrong", name: read, arguments: #"{"entity_id":"climate.studio","attribute_keys":["current_temperature"]}"#)
        let later = NativeChatToolCall(id: "later", name: search, arguments: #"{"domain_filter":"light","area_filter":"studio"}"#)
        let named = NativeChatToolCall(id: "named", name: search, arguments: #"{"domain_filter":"light","query":"studio lights"}"#)
        let failed = NativeChatToolCall(id: "failed", name: read, arguments: #"{"entity_id":"light.unknown"}"#)
        let partial = "Nothing was changed. The studio lights are off, but a separate state lookup failed."
        let restored = try await projectedReport(workerTools, small, temperature, [[invalid], [limited], [climate]], claimed, hosted: true)
        let unknown = try await projectedReport(workerTools, small, temperature, [[limited], [refresh]], claimed, hosted: true)
        let thermostat = try await projectedReport(workerTools, small, temperature, [[targetOnly]], claimed, hosted: true)
        let crossed = try await projectedReport(workerTools, small, temperature, [[mismatch]], claimed, hosted: true)
        let readings = try await projectedReport(workerTools, small, lightRequest, [[lights], [directState], [later]], summary, hosted: true)
        let warnings = try await projectedReport(workerTools, small, lightRequest, [[lights], [invalid], [failed], [later]], partial, hosted: true)
        let labeled = try await temperatureTurn(tools, small, lightRequest, [named], list)
        print("  class filter \(queried.content), humidity \(humidity.activities.count), modes \(restored)")
        print("  unavailable \(unknown), missing \(thermostat), other \(crossed)")
        print("  later list \(readings), separate failures \(warnings), alternate name \(labeled.content)")
        let counting = "How many of the Studio lights are on?"
        let unknownLabel = NativeChatToolCall(id: "alias", name: read, arguments: #"{"entity_id":"climate.studio","attribute_keys":["current_temperature","friendly_name"]}"#)
        let withUnit = NativeChatToolCall(id: "full", name: read, arguments: #"{"entity_id":"climate.studio"}"#)
        let setting = try await projectedReport(workerTools, small, temperature, [[targetOnly]], "Current temperature: **24**.", hosted: true)
        let aliasReport = try await projectedReport(workerTools, small, temperature, [[unknownLabel]], claimed, hosted: true)
        let measured = "The Studio thermostat reads 19.75 °C."
        let scale = try await projectedReport(workerTools, small, temperature, [[withUnit]], measured, hosted: true)
        let aliasChat = try await temperatureTurn(tools, small, temperature, [unknownLabel], claimed)
        let lookup = "Nothing was changed. The studio lights are off, but a separate state lookup for the unknown light failed."
        let specific = try await projectedReport(workerTools, small, lightRequest, [[lights], [invalid], [failed], [later]], lookup, hosted: true)
        let countRead = try await temperatureTurn(tools, small, counting, [lights], list)
        let countKnown = try await projectedReport(workerTools, small, counting, [[lights], [directState]], list, hosted: true)
        let countWorker = try await projectedReport(workerTools, small, counting, [[lights]], list, hosted: true)
        print("  bare setting \(setting), conflicting identifiers \(aliasReport) | \(aliasChat.content), with unit \(scale)")
        print("  named failure \(specific)")
        print("  count question \(countRead.content) | \(countKnown) | \(countWorker)")
        try require([setting, aliasReport, aliasChat.content].allSatisfy { $0.contains("verify") && !$0.contains(where: \.isNumber) } &&
                    scale == measured, "Reject even bare numbers and conflicting identifiers with a matching display name")
        try require(specific.contains("A separate state lookup for the unknown light failed.") && specific.contains("Nothing was changed.") &&
                    specific.contains("Not run:") && specific.contains("10 matching entries"), "Keep a named lookup failure alongside a different skipped step")
        try require(countRead.activities.count == 2 && [countRead.content, countKnown, countWorker].allSatisfy {
                        $0.contains("9 individual lights") && $0.contains("1 is on") && $0.contains("8 are off") && $0.contains("group is on")
                    }, "A count question checks membership or uses the existing verified members")
        let sameNames = NativeChatToolCall(id: "similar", name: search, arguments: #"{"domain_filter":"climate","query":"all"}"#)
        let clarify = "Which of the two thermostats should I check?"
        let notice = "Not confirmed: the separate state lookup for the unknown light."
        let delayed = "A separate state lookup failed for the unknown light."
        var units = [String]()
        var choices = [String]()
        for hosted in [true, false] {
            let host = hosted ? try NativeTheseusRuntimePaths.worker() : nil
            let issue = try await projectedReport(workerTools, small, temperature, [[invalid], [withUnit]], measured, hosted: hosted)
            let incorrect = try await projectedReport(workerTools, small, temperature, [[withUnit]], claimed, hosted: hosted)
            let ordinary = try await temperatureTurn(tools, small, temperature, [withUnit], claimed, worker: host)
            let choice = try await projectedReport(workerTools, small, temperature, [[sameNames], [limited]], clarify, hosted: hosted)
            let ordinaryChoice = try await temperatureTurn(tools, small, temperature, [sameNames], clarify, worker: host, then: [[limited]])
            print("  scales \(hosted) rejected then measured \(issue), wrong scale \(incorrect) | \(ordinary.content)")
            print("  same names \(choice) | \(ordinaryChoice.content)")
            units += [issue, incorrect, ordinary.content]
            choices += [choice, ordinaryChoice.content]
        }
        let warningPath = [[lights], [invalid], [failed], [later]]
        let independent = try await projectedReport(workerTools, small, lightRequest, warningPath, "Nothing was changed.\n" + notice, hosted: true)
        let ordered = try await projectedReport(workerTools, small, lightRequest, warningPath, "Nothing was changed. " + delayed, hosted: true)
        print("  two notices \(independent), reordered failure \(ordered)")
        try require(units.allSatisfy { $0.contains("19.75 °C") && !$0.contains("°F") } &&
                    units.filter { $0.contains("Not run:") }.count == 2, "Keep the measured unit through unrelated rejected requests")
        try require(choices.allSatisfy { $0 == clarify }, "A model’s choice of one device cannot resolve two matching names")
        try require(independent.components(separatedBy: notice).count == 2 && ordered.contains(delayed) &&
                    [independent, ordered].allSatisfy { $0.contains("Nothing was changed.") && $0.contains("Not run:") &&
                        $0.contains("10 matching entries") }, "Separate failures and uncertainty survive the recorded outcome")
        var independentFailures = true
        for hosted in [true, false] {
            let host = hosted ? try NativeTheseusRuntimePaths.worker() : nil
            for remaining in [notice, delayed] {
                let draft = measured + "\n\n" + remaining
                let recovery = try await temperatureTurn(tools, small, temperature, [climate], draft, worker: host, then: [[failed]])
                print("  ordinary notice \(hosted) \(recovery.content)")
                if !recovery.content.contains("19.75 °C") || recovery.content.components(separatedBy: remaining).count != 2 ||
                    recovery.activities.count != 3 || recovery.activities.last?.state != .failed { independentFailures = false }
            }
        }
        let prior = connection.count(read)
        let include = "Are the Studio lights on? Count the group too."
        let both = "2 on, 8 off."
        let inclusive = try await temperatureTurn(tools, small, include, [lights], both)
        let otherRoom = try await temperatureTurn(tools, small, "Are the porch lights on?", [lights], "No matching lights.")
        let forbidden = try await temperatureTurn(tools, small, "Are the studio lights on? Use only the search results.", [lights], list)
        let disabled = tools.filter { $0.id != server.toolID(read) }
        let uncertain = try await temperatureTurn(disabled, small, lightRequest, [lights], list)
        let offline = try await projectedReport(workerTools.filter { $0.id != server.toolID(read) }, small, lightRequest, [[lights]], summary, hosted: true)
        print("  restricted list \(forbidden.content)")
        try require(queried.content.contains("19.75 °C") && queried.activities.last?.request.contains("climate.studio") == true &&
                    humidity.activities.count == 2, "Accept a single temperature class filter without targeting other measurements")
        try require(restored.contains("19.75") && !restored.contains("°") && restored.contains("Not run:") &&
                    readings.contains("9 individual lights") && readings.contains("1 is on"), "A directory overview keeps verified details")
        try require([unknown, thermostat, crossed].allSatisfy { !$0.contains("19.75") && !$0.contains("24") && !$0.contains("12") &&
                        $0.contains("verify") }, "Unavailability, a setting or another instrument cannot confirm a reading")
        try require(warnings.contains("A separate state lookup failed.") && warnings.contains("Nothing was changed.") &&
                    warnings.contains("Not run:") && warnings.contains("10 matching entries"), "Genuine failures stay beside the verified match count")
        try require(labeled.activities.count == 2 && labeled.content.contains("9 individual lights") &&
                    forbidden.content.contains("10 matching entries") && forbidden.content.contains("verify which entries were groups"),
                    "Identify a room by its identifier and qualify matches even when another read is prohibited")
        print("  verified scope \(inclusive.content) | \(otherRoom.activities.count) | no state tool \(uncertain.content)")
        try require(inclusive.activities.count == 1 && inclusive.content == both && otherRoom.activities.count == 1 &&
                    forbidden.activities.count == 1 && [offline, uncertain.content].allSatisfy {
                        $0.contains("10 matching entries") && $0.contains("2 are on") && $0.contains("verify which entries were groups")
                    }, "Respect inclusive and restricted questions without claiming an unverified group")
        let ask = tools.map { original in
            var tool = original
            if tool.id == server.toolID(read) { tool.confirmationFor = { _ in true } }
            return tool
        }
        let denied = try await temperatureTurn(ask, small, lightRequest, [lights], list)
        try require(denied.activities.count == 2 && denied.activities.last?.state == .failed && denied.content.contains("10 matching entries"),
                    "Declining the member check leaves only matching entries")
        do {
            _ = try await temperatureTurn(tools, small, lightRequest, [lights], list, stop: server.toolID(read))
            throw NativeTaskFixture.Failure.assertion("Stop cancels a membership check before dispatch")
        } catch is CancellationError {}
        try require(connection.count(read) == prior, "Decline, Stop and restricted questions have no state read")
        try projectedControls(workerTools, temperature, limited, projected, lights, directory, directState)
        try require(connection.count(write) == 0, "No change needed for readings")
        await manager.disconnect(server.id)
        try require(independentFailures, "Keep the verified reading and each genuine independent failure once")
    }

    static func projectedControls(_ tools: [NativeToolDefinition], _ request: String, _ limited: NativeChatToolCall, _ projected: NativeJSONValue,
                                  _ list: NativeChatToolCall, _ directory: NativeJSONValue, _ group: NativeChatToolCall) throws {
        func pair(_ call: NativeChatToolCall, _ body: NativeJSONValue) throws -> [NativeTaskGenerationMessage] {
            let lookup = NativeChatToolCall(id: call.id, name: NativeToolNames.offered(service: serviceName, tool: call.name), arguments: call.arguments)
            return [.init(role: "assistant", content: "", toolCalls: [lookup]),
                    .init(role: "tool", content: try NativeToolLoop.serializedResult(body), toolCallID: lookup.id)]
        }
        let different = NativeChatToolCall(id: limited.id, name: read, arguments: #"{"entity_id":"climate.studio_a"}"#)
        let two = NativeChatToolCall(id: limited.id, name: read, arguments: #"{"entity_id":["climate.studio","climate.hall"]}"#)
        let failed = NativeJSONValue.object(["isError": .bool(true), "structuredContent": projected.field("structuredContent")])
        let missing = try NativeJSONValue.readJSON(Data(#"{"data":{"state":"heat","attributes":{"temperature":24}}}"#.utf8))
        let wrong = try NativeJSONValue.readJSON(Data(#"{"data":{"entity_id":"climate.hall","attributes":{"current_temperature":12}}}"#.utf8))
        for (call, value) in [(different, projected), (two, projected), (limited, failed), (limited, missing), (limited, wrong)] {
            let view = NativeServiceDisplay.received(request: request, messages: try pair(call, value), tools: tools)
            try require(view?.status == nil, "A wrong, ambiguous, failed or missing reading cannot verify the thermostat")
        }
        let question = "Are the studio lights on?"
        let search = try pair(list, directory)
        for detail in [#"{"data":{"state":"on"}}"#, #"{"data":{"state":"on","attributes":{"entity_id":["light.studio_lamp"]}}}"#] {
            let history = try search + pair(group, NativeJSONValue.readJSON(Data(detail.utf8)))
            let view = NativeServiceDisplay.received(request: question, messages: history, tools: tools)
            try require(view?.status?.text.contains("10 matching entries") == true && view?.membershipCall(tools) == nil,
                        "A matching area name and incomplete membership never verify an individual count")
        }
        print("  projected mismatches, missing data and incomplete group membership OK")
    }

    static func projectedReport(_ tools: [NativeToolDefinition], _ window: NativeModelWindow, _ request: String,
                                _ path: [[NativeChatToolCall]], _ draft: String, hosted: Bool) async throws -> String {
        let calls = path.map { group in group.map { NativeChatToolCall(id: $0.id, name: NativeToolNames.offered(service: serviceName, tool: $0.name), arguments: $0.arguments) } }
        var harness = try NativeCompanionHarness(rules: [:]) { messages in
            if messages.last?.content.hasPrefix("Summarize the completed work") == true { return .text("Checked status.") }
            let last = messages.last(where: { $0.role == "tool" })?.toolCallID
            let next = last == nil ? 0 : calls.firstIndex(where: { $0.last?.id == last }).map { $0 + 1 } ?? calls.count
            guard calls.indices.contains(next) else { return .text(draft) }
            return NativeTaskGenerationCompletion(content: "", toolCalls: calls[next], finishReason: "tool_calls")
        }
        harness.model.match { payload in
            let reply = NativeToolActivityText.fields(payload)?["reply"]?.stringValue ?? ""
            return reply.hasPrefix("Nothing was changed") ? #"{"claims":false}"# : #"{"claims":true}"#
        }
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: "readings", tools: tools) }
        let dot = try NativeCompanionTaskPayload(assignment: request, mode: "manual", said: request).answeringInReply()
        let binding = NativeTaskAdmissionBinding(id: "selected", admissionBase: URL(string: "https://provider.test/v1")!,
                                                 enrollmentDigest: "digest", contextTokens: window.tokens)
        let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: binding)
        _ = try harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(nativeTaskEncoded(payload)), idempotencyKey: UUID().uuidString)
        let record = try await hosted ? NativeTheseusSelftest.settle(harness) : harness.runUntilSettled()
        let report = try harness.result(record)["report"] as? String ?? ""
        let shown = try NativeTheseusSelftest.shown(harness, record, assignment: request)
        let displayed = NativeTaskDelivery.resultMessage(reference: shown.reference, snapshot: shown.snapshot, scheduled: false)
        let reopened = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        let restored = NativeTaskDelivery.resultMessage(reference: shown.reference, snapshot: reopened, scheduled: false)
        let speech = displayed?.nativeEnvelope.speechInput
        let effects = try harness.effects(record.id)
        try require(!report.isEmpty && displayed?.text.hasSuffix(report) == true && restored?.text == displayed?.text &&
                    speech?.contains(NativeSpokenText.clean(report)) == true && restored?.nativeEnvelope.speechInput == speech &&
                    reopened.result?.report == report && effects.isEmpty, "The saved reading and any warnings survive reopen without changes")
        return report
    }
}
