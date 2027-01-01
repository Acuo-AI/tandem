import Foundation

extension NativeServiceContextSelftest {
    static func readingSource() async throws {
        let catalog = longerCatalog()
        let server = try NativeMCPServerConfiguration(id: Fixture.serverID, name: serviceName, endpoint: Fixture.endpoint,
            readTools: Set(catalog.map(\.name)).subtracting([write]), actTools: [write], scopes: ["focused", IntegrationsText.ownWorkScope])
        let modes = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"success":true,"entities":[
                {"entity_id":"climate.studio","friendly_name":"Studio","state":"heat"},
                {"entity_id":"climate.studio_blue_controller","friendly_name":"Studio Blue Controller","state":"cool"}
            ]}}
            """#.utf8))
        let broad = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"success":true,"entities":[
                {"entity_id":"climate.studio","friendly_name":"Studio","state":"heat"},
                {"entity_id":"climate.studio_blue_controller","friendly_name":"Studio Blue Controller","state":"cool"},
                {"entity_id":"climate.studio_a","friendly_name":"Studio A","state":"heat"},
                {"entity_id":"climate.home","friendly_name":"Home","state":"cool"}
            ]}}
            """#.utf8))
        let empty = try NativeJSONValue.readJSON(Data(#"{"structuredContent":{"success":true,"entities":[]}}"#.utf8))
        let detail = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"entity_id":"climate.studio","state":"heat",
                "attributes":{"friendly_name":"Studio","current_temperature":22.7,"temperature_unit":"°C","temperature":25}}}}
            """#.utf8))
        let main = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"entity_id":"climate.home","state":"cool",
                "attributes":{"friendly_name":"Home","current_temperature":69.5,"temperature_unit":"°F","temperature":64}}}}
            """#.utf8))
        let control = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"entity_id":"climate.studio_blue_controller","state":"cool",
                "attributes":{"friendly_name":"Studio Blue Controller","current_temperature":76.4,"temperature_unit":"°F","temperature":74}}}}
            """#.utf8))
        let sensor = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"entity_id":"sensor.studio","state":"15.9",
                "attributes":{"friendly_name":"Studio sensor","unit_of_measurement":"°C"}}}}
            """#.utf8))
        let adjoining = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"entity_id":"climate.studio_a","state":"heat",
                "attributes":{"friendly_name":"Studio A","current_temperature":18.5,"temperature_unit":"°C"}}}}
            """#.utf8))
        let names = (0...9).map { index in
            NativeJSONValue.object(["entity_id": .string("light.kitchen_\(index)"), "friendly_name": .string("Kitchen \(index)"), "state": .string("on")])
        }
        let directory = try response(["entities": .array(names)], bytes: 1500, envelope: 3600)
        let confirmed = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"entity_id":"climate.controller","state":"cool",
                "attributes":{"friendly_name":"Controller A","current_temperature":75,"temperature_unit":"°F","controlled_device":"aquarium pump"}}}}
            """#.utf8))
        let ambiguity = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"entities":[{"entity_id":"climate.loft_a","name":"Loft","state":"heat"},
                                                {"entity_id":"climate.loft_b","name":"Loft","state":"cool"}]}}
            """#.utf8))
        let mode = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"entities":[{"entity_id":"climate.garage","name":"Garage","state":"cool"}]}}
            """#.utf8))
        let setting = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"entity_id":"climate.garage","state":"cool",
                "attributes":{"friendly_name":"Garage","temperature_unit":"°C","temperature":25}}}}
            """#.utf8))
        var group = names[0].objectValue ?? [:]
        group["member_entity_ids"] = .array(names.dropFirst().map { $0.field("entity_id") })
        let members = try response(["entities": .array([.object(group)] + names.dropFirst())], bytes: 1800, envelope: 4200)
        let connection = NativeToolEvalHomeConnection(tools: catalog) { name, fields in
            if name == "list_floors_areas" { return Fixture.text("Overview shortened. No temperatures listed.") }
            if name == "search" {
                if fields["query"] == .string("garage") { return mode }
                if fields["query"] == .string("loft") { return ambiguity }
                if fields["domain_filter"] == .string("light") { return directory }
                if fields["domain_filter"] == .string("sensor") { return sensor }
                if fields["query"] == .string("temperature") { return Fixture.text("The selected filter value is invalid.", failed: true) }
                if fields["query"] == .string("studio thermostat") { return empty }
                if fields["query"] == .string("studio") { return modes }
                return broad
            }
            switch fields["entity_id"]?.stringValue {
            case "climate.garage": return setting
            case "climate.controller": return confirmed
            case "light.kitchen_0": return members
            case "light.kitchen": return response(fields)
            case "sensor.studio": return sensor
            case "climate.studio_a": return adjoining
            case "climate.studio": return detail
            case "climate.home": return main
            case "climate.studio_blue_controller": return control
            default: return Fixture.text("Unknown device", failed: true)
            }
        }
        let manager = NativeMCPManager(servers: [server], enabled: Set(catalog.map { server.toolID($0.name) }), factory: { _ in connection })
        await manager.connect(server.id)
        let direct = manager.authority.definitions(scope: "focused")
        let delegated = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let request = "What temperature does the studio thermostat show right now?"
        let answer = "The studio thermostat reads 22.7 °C."
        let list = NativeChatToolCall(id: "list", name: search, arguments: #"{"query":"studio","domain_filter":"climate"}"#)
        let compound = NativeChatToolCall(id: "compound", name: search, arguments: #"{"query":"studio thermostat","domain_filter":"climate"}"#)
        let rejected = NativeChatToolCall(id: "rejected", name: search, arguments: #"{"query":"temperature","domain_filter":"thermostat"}"#)
        let invalid = NativeChatToolCall(id: "invalid", name: search, arguments: #"{"query":"temperature","include_state":true}"#)
        let overview = NativeChatToolCall(id: "overview", name: areas, arguments: "{}")
        let nearby = NativeChatToolCall(id: "nearby", name: read, arguments: #"{"entity_id":"sensor.studio"}"#)
        let studio = NativeChatToolCall(id: "studio", name: read, arguments: #"{"entity_id":"climate.studio"}"#)
        let device = NativeChatToolCall(id: "device", name: read, arguments: #"{"entity_id":"climate.studio_blue_controller"}"#)
        let small = NativeModelWindow.ceiling(32_768)
        let automatic = NativeModelWindow.reported(1_048_576)
        let history = [NativeChatMessage(role: "user", content: request), NativeChatMessage(role: "assistant", content: answer)]
        let unavailable = "I could only find the mode. No temperature was available."
        let other = "The Studio sensor reads 15.9 °C."
        let malformed = try await temperatureTurn(direct, small, request, [invalid, overview], unavailable)
        let failed = try await temperatureTurn(direct, small, request, [rejected, overview], unavailable)
        let missed = try await temperatureTurn(direct, automatic, request, [compound], other)
        let listed = try await temperatureTurn(direct, small, request, [list, overview], unavailable)
        let follow = try await temperatureTurn(direct, automatic, house, [nearby], other, after: history)
        let claim = #"There's a second climate entity named "Studio Blue Controller" showing 76.4 °F, but that appears to be a Blue controller (likely for an aquarium or similar) rather than the room thermostat."#
        let purpose = try await readReport(delegated, window: automatic, request: request, path: [[list], [studio, device]], draft: answer + " " + claim)
        let lights = NativeChatToolCall(id: "lights", name: search, arguments: #"{"domain_filter":"light","query":"kitchen"}"#)
        let all = #"Yes, all 10 lights with "Kitchen" in their name are currently on: Kitchen 0, Kitchen 1 through Kitchen 9."#
        let count = try await singleRead(direct, window: small, request: kitchen, call: lights, draft: all, result: directory)
        let shown = try await readReport(delegated, window: small, request: kitchen, path: [[lights]], draft: all)
        print("  connected service rejection \(failed.activities.map(\.state)) and invalid filter \(malformed.activities.map(\.state))")
        print("  connected recovered \(failed.content) | \(missed.content) | \(listed.content) | \(follow.content)")
        print("  connected named matches \(count) | controller \(purpose)")
        for turn in [malformed, failed, missed, listed] {
            let receipt = try NativeJSONValue.readJSON(Data((turn.activities.last?.result ?? "").utf8)).field("content")
            print("  connected corrected \(turn.content) source \(turn.activities.last?.request ?? "") intact \(receipt == detail)")
            try require(turn.content.contains("22.7 °C") && !turn.content.contains("15.9") && !turn.content.contains("25") &&
                        turn.activities.last?.request.contains("climate.studio") == true &&
                        receipt == detail,
                        "Use a measured reading from the exact thermostat after a missed filter or a mode-only listing")
        }
        try require(failed.activities.first?.state == .failed && failed.activities.count == 4 && missed.activities.count == 3 &&
                    listed.activities.count == 3, "Keep the unavailable attempt alongside the completed reads without another loop")
        try require(follow.content.contains("69.5 °F") && !follow.content.contains("15.9") &&
                    follow.activities.last?.request.contains("climate.home") == true, "Keep the device kind on a room follow-up")
        try require(purpose.contains(answer) && purpose.contains("76.4") && !purpose.contains("aquarium") && !purpose.contains("appears"),
                    "A controller name and temperature cannot establish a purpose")
        for text in [count, shown] {
            try require(text.contains("matching entries") && text.contains("on") && text.contains("group") && text.contains("Kitchen 1"),
                        "Name matches are entries until membership is verified")
        }
        let measured = try await temperatureTurn(direct, small, "What does the studio sensor show?", [nearby], other, after: history)
        try require(measured.activities.count == 1 && measured.content == other && connection.count(write) == 0, "Leave explicit sensor reads alone")
        let hosted = try await temperatureTurn(direct, small, request, [rejected, overview], unavailable, worker: NativeTheseusRuntimePaths.worker())
        try require(hosted.content == failed.content && hosted.activities.map(\.request) == failed.activities.map(\.request) &&
                    hosted.activities.map(\.state) == failed.activities.map(\.state), "Resolve the same reading on both chat routes")
        let selected = try await temperatureTurn(direct, automatic, request, [compound], "The nearby sensor reads 22.7 °C.", worker: NativeTheseusRuntimePaths.worker())
        try require(selected.content == missed.content && selected.activities.last?.request == missed.activities.last?.request &&
                    selected.activities.count == 3, "The same value from a different instrument cannot stand in for the requested reading")
        let selectedHome = try await temperatureTurn(direct, automatic, house, [nearby], other, after: history, worker: NativeTheseusRuntimePaths.worker())
        try require(selectedHome.content == follow.content && selectedHome.activities.count == 3 &&
                    selectedHome.activities.last?.request == follow.activities.last?.request,
                    "Keep the thermostat as the subject of the next question in the same conversation")
        print("  connected source check \(small.tokens) direct and hosted \(hosted.content), \(automatic.tokens) direct and hosted \(selected.content) then \(selectedHome.content)")
        let known = NativeChatToolCall(id: "known", name: read, arguments: #"{"entity_id":"climate.controller"}"#)
        let supported = "Controller A controls the aquarium pump."
        let purposeRead = try await readReport(delegated, window: automatic, request: request, path: [[studio, known]], draft: answer + " " + supported)
        try require(purposeRead == answer + " " + supported, "Keep a purpose explicitly supplied by the connected service")
        let path = [[studio, device, known]]
        let paired = answer + " Studio Blue Controller reads 76.4 °F. Controller A reads 75 °F."
        let reversed = answer + " Studio Blue Controller reads 75 °F. Controller A reads 76.4 °F."
        let conflict = answer + " Studio Blue Controller is in cool mode. The studio thermostat reads 76.4 °F."
        let consistent = try await readReport(delegated, window: small, request: request, path: path, draft: paired)
        let crossed = try await readReport(delegated, window: small, request: request, path: path, draft: reversed)
        let duplicate = try await readReport(delegated, window: small, request: request, path: path, draft: conflict)
        let sent = try await temperatureTurn(direct, small, request, [studio, device, known], reversed)
        print("  paired readings \(consistent) | \(crossed) | \(duplicate) | \(sent.content)")
        try require(consistent == paired && crossed == paired && sent.content == paired &&
                    duplicate == answer + " Studio Blue Controller is in cool mode.",
                    "Keep each reported temperature with its own device even when another has the reported value")
        let written = paired.replacingOccurrences(of: "°F", with: "degrees Fahrenheit")
        let swapped = reversed.replacingOccurrences(of: "°F", with: "degrees Fahrenheit")
        let inconsistent = conflict.replacingOccurrences(of: "°F", with: "degrees Fahrenheit")
        let preserved = try await readReport(delegated, window: small, request: request, path: path, draft: written)
        let reordered = try await readReport(delegated, window: small, request: request, path: path, draft: swapped)
        let removed = try await readReport(delegated, window: small, request: request, path: path, draft: inconsistent)
        let checked = try await temperatureTurn(direct, small, request, [list], inconsistent)
        print("  written units \(preserved) | \(reordered) | \(removed) | \(checked.content)")
        let failure = "A separate state lookup failed for the unknown light."
        let unavailableLight = NativeChatToolCall(id: "unavailable", name: read, arguments: #"{"entity_id":"light.unknown"}"#)
        var partialReports = [String]()
        for space in [" ", "\n\n"] {
            let report = try await readReport(delegated, window: small, request: request, path: path + [[unavailableLight]],
                                              draft: reversed + space + failure)
            let chat = try await temperatureTurn(direct, small, request, path[0], reversed + space + failure, then: [[unavailableLight]])
            print("  corrected notices \(report) | \(chat.content)")
            partialReports += [report, chat.content]
        }
        try require(preserved == written && reordered == written && removed == duplicate && checked.content == duplicate,
                    "Written temperature units keep each measurement with its instrument")
        try require(partialReports.allSatisfy { $0.contains(paired) && $0.components(separatedBy: failure).count == 2 },
                    "One warning survives when the same line or a separate line needs a correction")
        let grouped = NativeChatToolCall(id: "members", name: read, arguments: #"{"entity_id":"light.kitchen_0"}"#)
        let allConfirmed = try await singleRead(direct, window: automatic, request: kitchen, call: grouped, draft: all, result: members)
        try require(allConfirmed.contains("9 individual lights and 1 group") && allConfirmed.contains("on") && allConfirmed.contains("Kitchen 0"),
                    "Identify the group when the membership accompanies a listing by name")
        let clarify = "Which of the two thermostats should I check?"
        let loft = NativeChatToolCall(id: "loft", name: search, arguments: #"{"query":"loft","domain_filter":"climate"}"#)
        let choice = try await temperatureTurn(direct, small, "What temperature is the loft thermostat reading?", [loft], clarify)
        try require(choice.activities.count == 1 && choice.content == clarify, "An ambiguous name needs a choice")
        let garage = NativeChatToolCall(id: "garage", name: search, arguments: #"{"query":"garage","domain_filter":"climate"}"#)
        let compoundSensor = NativeChatToolCall(id: "sensors", name: search, arguments: #"{"domain_filter":"sensor","query":"studio"}"#)
        let sensorOnly = try await temperatureTurn(direct, small, request, [compoundSensor], other)
        let repeated = try await temperatureTurn(direct, small, request, [compoundSensor], other, flag: true)
        let retry = try await temperatureTurn(direct, automatic, request, [compoundSensor], other, worker: NativeTheseusRuntimePaths.worker(), flag: true)
        let requestedSensor = try await temperatureTurn(direct, small, "What temperature does the nearby studio sensor show right now?", [compoundSensor], other)
        for host in [nil, try NativeTheseusRuntimePaths.worker()] {
            let directory = try await temperatureTurn(direct, small, request, [compoundSensor], other, worker: host, flag: true, directory: true)
            let cooperative = try await temperatureTurn(direct, automatic, request, [compoundSensor], other,
                                                        worker: host, flag: true, directory: true, direct: true)
            print("  connected proposed directory hosted \(host != nil) \(directory.activities.map(\.round)) \(directory.content), proposed state \(cooperative.activities.map(\.id)) \(cooperative.content)")
            try require(directory.activities.map(\.round) == [1, 3, 4] && directory.activities[1].id == "list" &&
                        directory.activities.last?.request == missed.activities.last?.request && directory.content == missed.content &&
                        cooperative.activities.map(\.id) == ["sensors", "list", "measured"] && cooperative.content == missed.content,
                        "Use the returned directory regardless of the call identifier and keep a proposed state read exactly once")
        }
        let wrongLabel = try await temperatureTurn(direct, small, request, [rejected, overview], "The Studio A thermostat reads 22.7 °C.")
        let wrongHouse = try await temperatureTurn(direct, automatic, house, [nearby], "The Studio thermostat reads 69.5 °F.", after: history)
        let matching = try await temperatureTurn(direct, small, request, [rejected, overview], answer)
        let matchingHome = "The Home thermostat reads 69.5 °F."
        let supportedHouse = try await temperatureTurn(direct, automatic, house, [nearby], matchingHome, after: history)
        print("  connected labels \(wrongLabel.content) | \(wrongHouse.content) | \(matching.content) | \(supportedHouse.content)")
        print("  connected positive review \(repeated.activities.map(\.round)) \(repeated.content)")
        try require(requestedSensor.content == other && requestedSensor.activities.count == 1,
                    "A nearby sensor is still available when the person requests it")
        try require(retry.content == missed.content && retry.activities.map(\.round) == [1, 3, 4] &&
                    retry.activities.last?.request == missed.activities.last?.request, "The hosted route retains the same corrected order")
        try require(wrongLabel.content == failed.content && wrongHouse.content == follow.content &&
                    matching.content == answer && supportedHouse.content == matchingHome,
                    "Keep a reading attached to the exact thermostat")
        try require(repeated.content == missed.content && repeated.activities.map(\.round) == [1, 3, 4] &&
                    repeated.activities.last?.request == missed.activities.last?.request,
                    "A repeated sensor draft cannot consume the last state read")
        let adjacent = try await temperatureTurn(direct, small, "What temperature does the Studio A thermostat show right now?", [rejected, overview], unavailable)
        let discovered = try await temperatureTurn(direct, small, "What temperature does the Studio A thermostat show right now?", [list], unavailable)
        let absent = try await temperatureTurn(direct, small, "What temperature does the Studio B thermostat show right now?", [list], unavailable)
        let humidity = try await temperatureTurn(direct, small, "What about the one for humidity?", [nearby], "No humidity.", after: history)
        let worded = try await temperatureTurn(direct, small, "What temperature is the garage thermostat reading?", [garage],
                                               "The garage thermostat reads 25 degrees Celsius.")
        let contradictory = try await temperatureTurn(direct, automatic, request, [compound],
            "The Studio Blue Controller reads 22.7 °C. The studio thermostat reads 25 °C.")
        let aside = #"There's a second climate entity named "Studio Blue Controller" showing 76.4 °F (likely for an aquarium or similar) rather than the room thermostat."#
        let separateUse = try await readReport(delegated, window: automatic, request: request, path: [[list], [studio, device]], draft: answer + " " + aside)
        let parenthesis = "Controller A controls the aquarium pump (used for circulation)."
        let verified = try await readReport(delegated, window: automatic, request: request, path: [[studio, known]], draft: answer + " " + parenthesis)
        let mixed = NativeChatToolCall(id: "mixed", name: read, arguments: #"{"entity_id":"light.kitchen"}"#)
        let excluded = #"Four individual lights with "Kitchen" in their name are on and six are off, excluding the group."#
        let corrected = excluded.replacingOccurrences(of: "Four", with: "Three")
        let split = try await readReport(delegated, window: small, request: kitchen, path: [[mixed]], draft: excluded)
        let ordinary = try await singleRead(direct, window: automatic, request: kitchen, call: mixed, draft: excluded,
                                            result: response(["entity_id": .string("light.kitchen")]))
        print("  connected exact \(discovered.content) | absent \(absent.content) | humidity reads \(humidity.activities.count) | verified \(verified) | mixed \(ordinary)")
        print("  connected sensor search \(sensorOnly.content) | named \(adjacent.content) | no reading \(worded.content) | conflict \(contradictory.content) | aside \(separateUse)")
        let requests = discovered.activities.filter { $0.toolID == server.toolID(read) }
        try require(discovered.content.contains("18.5 °C") && requests.count == 1 && requests.first?.request == #"{"entity_id":"climate.studio_a"}"#,
                    "Use only the exact room when the narrower search missed it")
        try require(!absent.activities.contains { $0.toolID == server.toolID(read) } && absent.content == unavailable && humidity.activities.count == 1,
                    "Do not read the other room or look for a thermometer when the question changed")
        try require(verified == answer + " " + supported, "Keep the confirmed use without a guess alongside it")
        try require(split == corrected && ordinary == corrected, "Keep verified members separate in mixed counts by name")
        try require(sensorOnly.content == missed.content && sensorOnly.activities.last?.request == missed.activities.last?.request,
                    "A sensor directory cannot replace the requested thermostat")
        try require(adjacent.content.contains("18.5 °C") && adjacent.activities.last?.request.contains("climate.studio_a") == true,
                    "A letter belongs to the room name")
        try require(!worded.content.contains("25") && worded.content.contains("couldn’t verify"), "Missing current temperature is not the setting")
        try require(contradictory.content == missed.content, "Another device with the same reading cannot verify a wrong thermostat value")
        try require(separateUse.contains(answer) && separateUse.contains("76.4") && !separateUse.contains("aquarium"),
                    "A parenthetical guess needs the same evidence as a direct claim")
        let missing = try await temperatureTurn(direct, small, "What temperature is the garage thermostat reading?", [garage],
                                                "The garage thermostat reads 25 °C.")
        try require(missing.activities.count == 2 && !missing.content.contains("25") && missing.content.contains("couldn’t verify"),
                    "A setting and operating mode are not a current measurement")
        let unrelated = try await temperatureTurn(direct, automatic, "List the studio’s heating modes.", [list], "Heating and cooling.")
        try require(unrelated.activities.count == 1 && unrelated.content == "Heating and cooling.", "Leave a directory question alone")
        let separate = try await temperatureTurn(direct, small, "What about humidity?", [nearby], "I don’t see humidity.", after: history)
        try require(separate.activities.count == 1 && separate.content == "I don’t see humidity.", "A different question does not start a thermostat search")
        let limited = direct.filter { $0.name != NativeToolNames.offered(service: serviceName, tool: read) }
        let noRead = try await temperatureTurn(limited, small, request, [list], unavailable)
        try require(noRead.activities.count == 1 && noRead.content == unavailable, "Never restore a disabled read")
        let countBefore = connection.count(read)
        let approval = direct.map { original in
            var tool = original
            if tool.id == server.toolID(read) { tool.confirmationFor = { _ in true } }
            return tool
        }
        let declined = try await temperatureTurn(approval, small, request, [list], unavailable)
        try require(declined.activities.count == 2 && declined.activities.last?.state == .failed && connection.count(read) == countBefore,
                    "The ordinary permission decision still applies to a direct read")
        do {
            _ = try await temperatureTurn(direct, small, request, [list], unavailable, stop: server.toolID(read))
            throw NativeTaskFixture.Failure.assertion("Cancellation must stop the direct read")
        } catch is CancellationError {}
        try require(connection.count(read) == countBefore && connection.count(write) == 0, "Stop before dispatch leaves no extra work")
        print("  connected controls \(allConfirmed) | \(choice.content) | \(missing.content) | supported use, unrelated, disabled, declined and stopped checks passed")
        await manager.disconnect(server.id)
    }

    static func temperatureTurn(_ tools: [NativeToolDefinition], _ window: NativeModelWindow, _ request: String, _ proposals: [NativeChatToolCall],
                                _ draft: String, after history: [NativeChatMessage] = [], worker: NativeHostWorker? = nil,
                                stop: String? = nil, flag: Bool = false, directory: Bool = false, direct: Bool = false,
                                then later: [[NativeChatToolCall]] = []) async throws -> NativeToolTurnSnapshot {
        let recovery = directory ? Calls.step([("list", search, #"{"domain_filter":"climate"}"#)]) : Calls.say(draft)
        let final = direct ? Calls.step([("measured", read, #"{"entity_id":"climate.studio"}"#)]) : Calls.say(draft)
        let rounds = ([proposals] + later).map { [NativeChatStreamSnapshot(content: "", toolCalls: $0, finishReason: "tool_calls")] }
        let transport = ScriptedNativeToolTransport(rounds: rounds + [Calls.say(draft), recovery, final, Calls.say(draft)])
        let repository = try LocalChatRepository(inMemory: true)
        let adapter = worker.map { NativeHostChat(run: NativeHostRun($0), conversation: "readings", turn: UUID().uuidString,
            attempt: "first", input: request, ledger: NativeEffectLedgerStore(database: repository.database)) }
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: tools), willExecute: { $0.toolID != stop }, window: { window },
                                  promise: .init(assignment: request, judge: { messages in
                                      let input = messages.last?.content ?? ""
                                      return flag && messages.first?.content.contains("different kind") == true &&
                                          input.contains("sensor.studio") && !input.contains("climate.studio") ? "yes" : "no"
                                  })).preserving([]) { _ in }.comparing(adapter)
        var last: NativeToolTurnSnapshot?
        for try await update in loop.stream(messages: history + [.init(role: "user", content: request)], model: "fixture", enabledToolIDs: Set(tools.map(\.id))) {
            last = update
        }
        guard let last else { throw NativeTaskFixture.Failure.assertion("Expected the thermostat answer") }
        let restored = try JSONDecoder().decode([NativeToolActivity].self, from: JSONEncoder().encode(last.activities))
        try require(restored == last.activities && last.activities.allSatisfy { $0.round <= NativeToolLoop.maximumRounds },
                    "Reopening preserves each activity within the original budget")
        return last
    }
}
