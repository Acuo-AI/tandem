import Foundation
import os

extension NativeServiceContextSelftest {
    static func selection() async throws {
        var inventory = longerCatalog()
        let fields = NativeJSONValue.object(["anyOf": .array([Fixture.string, Fixture.strings])])
        let length = NativeJSONValue.object(["type": .string("integer")])
        for (index, additions) in [
            (0, ["fields": fields]),
            (3, ["fields": fields]),
            (2, ["device_class_filter": fields, "area_filter": Fixture.string, "limit": length, "offset": length,
                 "include_hidden": NativeJSONValue.object(["type": .string("boolean")]),
                 "include_disabled": NativeJSONValue.object(["type": .string("boolean")]), "per_domain_limit": length,
                 "group_by_domain": NativeJSONValue.object(["type": .string("boolean")]),
                 "fields": fields, "domain_filter": NativeJSONValue.object(["anyOf": .array([Fixture.string, .object(["type": .string("null")])])])])
        ] {
            let previous = inventory[index]
            var properties = previous.inputSchema.field("properties").objectValue ?? [:]
            properties.merge(additions) { _, added in added }
            let input = Fixture.schema(properties, required: index == 0 ? ["entity_id"] : [])
            inventory[index] = Fixture.tool(previous.name, previous.description, input, read: true)
        }
        let server = try NativeMCPServerConfiguration(id: Fixture.serverID, name: serviceName, endpoint: Fixture.endpoint,
            readTools: Set(inventory.map(\.name)).subtracting([write]), actTools: [write], scopes: ["focused", IntegrationsText.ownWorkScope])
        let empty = try response(["success": .bool(true), "count": .number(0), "entities": .array([])], bytes: 185, envelope: 440)
        let room = NativeJSONValue.object(["entity_id": .string("climate.room"), "friendly_name": .string("Office"), "state": .string("heat")])
        let twin = NativeJSONValue.object(["entity_id": .string("climate.second"), "name": .string("Office"), "state": .string("cool")])
        let longer = NativeJSONValue.object(["entity_id": .string("climate.office"), "friendly_name": .string("Office Garden"), "state": .string("heat")])
        let directory = try response(["entities": .array([longer, room])], bytes: 250, envelope: 600)
        let duplicate = try response(["entities": .array([room, twin])], bytes: 250, envelope: 600)
        let partial = try response(["entities": .array([room]), "has_more": .bool(true)], bytes: 250, envelope: 600)
        let truncated = try response(["entities": .array([room]), "truncated": .bool(true)], bytes: 250, envelope: 600)
        let measured = try response(["data": .object(["state": .string("heat"), "attributes": .object([
            "current_temperature": .number(21.6), "temperature_unit": .string("°C"), "temperature": .number(23)])])],
                                   bytes: 220, envelope: 520)
        let nearby = (0..<25).map { index in
            NativeJSONValue.object(["entity_id": .string("sensor.room_\(index)"), "name": .string("Room \(index)"), "state": .string("19")])
        }
        let sensors = try response(["entities": .array(nearby)], bytes: 2_300, envelope: 5_000)
        let lighting = try lightRecords()
        let trace = OSAllocatedUnfairLock(initialState: "solo")
        let connection = NativeToolEvalHomeConnection(tools: inventory) { name, fields in
            let scenario = trace.withLock { $0 }
            if name == "search", fields["domain_filter"] == .string("light") {
                switch scenario {
                case "absent": return lighting[10]
                case "absentExtra": return lighting[11]
                case "mixed": return lighting[12]
                case "mixedExtra": return lighting[13]
                case "groups": return lighting[15]
                default: break
                }
                if ["expanded", "area"].contains(scenario) && (fields["query"] == .string("kitchen") || fields["area_filter"] == .string("kitchen")) {
                    return lighting[9]
                }
                if fields["group_by_domain"] == .bool(true) { return lighting[5] }
                if fields["area_filter"] == .string("kitchen") { return lighting[7] }
                return lighting[0]
            }
            if name == "list_floors_areas" { return fields["fields"] == nil ? lighting[6] : lighting[3] }
            if name == "get_state" {
                if fields["entity_id"] == .string("light.room") { return lighting[1] }
                if fields["entity_id"]?.arrayValue != nil {
                    if scenario.hasPrefix("mixed") { return lighting[14] }
                    if fields["fields"]?.arrayValue?.count == 3 { return lighting[8] }
                    return fields["fields"] == .string("state") ? lighting[2] : lighting[4]
                }
                if fields["entity_id"] == .string("climate.room") { return measured }
            }
            if name == "search", fields["domain_filter"] == .string("sensor") { return sensors }
            guard name == "search", fields["domain_filter"] == .string("climate"), fields["area_filter"] == nil,
                  fields["device_class_filter"] == nil, fields["query"] == .string("office") else { return empty }
            if fields["limit"] == .number(3) { return truncated }
            if fields["limit"] == .number(2) { return duplicate }
            if fields["limit"] == .number(1) { return partial }
            return directory
        }
        let manager = NativeMCPManager(servers: [server], enabled: Set(inventory.map { server.toolID($0.name) }), factory: { _ in connection })
        await manager.connect(server.id)
        let tools = manager.authority.definitions(scope: "focused")
        let workers = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let first = NativeChatToolCall(id: "both", name: search,
            arguments: #"{"area_filter":"Office","device_class_filter":["temperature"],"domain_filter":"[\"climate\", \"sensor\"]"}"#)
        let second = NativeChatToolCall(id: "single", name: search, arguments: #"{"domain_filter":"[\"climate\"]","limit":25}"#)
        let third = NativeChatToolCall(id: "other", name: search,
            arguments: #"{"domain_filter":"sensor","device_class_filter":["temperature"],"limit":25}"#)
        let missing = "I couldn't find that thermostat."
        var valid = true
        for hosted in [false, true] {
            let host = hosted ? try NativeTheseusRuntimePaths.worker() : nil
            let window = NativeModelWindow.ceiling(32_768)
            for path in [[first], [second], [first, second, third]] {
                let start = connection.count(read)
                let chat = try await temperatureTurn(tools, window, office, [path[0]], missing, worker: host, then: path.dropFirst().map { [$0] })
                let report = try await projectedReport(workers, window, office, path.map { [$0] }, missing, hosted: hosted)
                print("  thermostat domains \(path.map(\.id)) hosted \(hosted) \(chat.activities.map(\.request)) \(chat.content) | \(report)")
                if chat.content.contains("21.6 °C") { try savedDirectoryReply(chat, expected: "The thermostat reads 21.6 °C.") }
                let corrected = chat.activities.dropFirst().first.flatMap { NativeToolActivityText.fields($0.request) }
                if !chat.content.contains("21.6 °C") || report != chat.content || connection.count(read) != start + 2 ||
                    corrected?["area_filter"] != nil || corrected?["domain_filter"] != .string("climate") || corrected?["query"] != .string("office") ||
                    (path[0].id == second.id && corrected?["limit"] != .number(25)) { valid = false }
            }
        }
        let window = NativeModelWindow.ceiling(32_768)
        let start = connection.count(read)
        for limit in ["1", "2", "3"] {
            let narrowed = NativeChatToolCall(id: second.id, name: search, arguments: second.arguments.replacingOccurrences(of: "25", with: limit))
            let chat = try await temperatureTurn(tools, window, office, [narrowed], missing)
            let worker = try await projectedReport(workers, window, office, [[narrowed]], missing, hosted: true)
            print("  thermostat scope \(limit) \(chat.content) | \(worker)")
            if chat.activities.count != 2 || [chat.content, worker].contains(where: { $0 == missing || $0.contains("21.6") }) { valid = false }
        }
        for request in ["What temperature does the South Office thermostat show?", "Check Office and Annex thermostats.", "List the sensors."] {
            let result = try await temperatureTurn(tools, window, request, [first], missing)
            try require(result.activities.count == 1, "Keep explicit scope and unrelated searches")
        }
        if connection.count(read) != start { valid = false }
        let deniedStart = connection.count(read)
        let scoped = try await temperatureTurn(tools, window, "What temperature does the thermostat in the office show?", [first], missing)
        try require(scoped.activities.count == 2 && scoped.activities.last?.request.contains("area_filter") == true &&
                    !scoped.content.contains("21.6"), "An explicit area stays part of the request")
        let plain = NativeChatToolCall(id: "empty", name: search, arguments: #"{"domain_filter":"climate","area_filter":"Office"}"#)
        let unrelated = NativeChatToolCall(id: "unrelated", name: search, arguments: #"{"domain_filter":"[\"climate\",\"switch\"]"}"#)
        let otherClass = NativeChatToolCall(id: "class", name: search, arguments: #"{"domain_filter":"[\"climate\"]","device_class_filter":["humidity"]}"#)
        for probe in [plain, unrelated, otherClass] {
            let reply = try await temperatureTurn(tools, window, office, [probe], missing)
            try require(reply.activities.count == 1 && reply.content == missing, "Keep valid empty area results and unrelated devices")
        }
        let asks = tools.map { definition in
            var copy = definition
            if NativeToolNames.toolPart(copy.name) == read { copy.confirmationFor = { _ in true } }
            return copy
        }
        let denied = try await temperatureTurn(asks, window, office, [first], missing)
        let lost = tools.map { definition in
            var copy = definition
            if NativeToolNames.toolPart(copy.name) == read { copy.readingSource = "another service" }
            return copy
        }
        let unavailable = try await temperatureTurn(lost, window, office, [first], missing)
        if denied.activities.last.map(NativeToolActivityText.isDeclined) != true ||
            denied.content.contains("21.6") || unavailable.activities.count != 1 { valid = false }
        do {
            _ = try await temperatureTurn(tools, window, office, [second], missing,
                                          stop: tools.first(where: { NativeToolNames.toolPart($0.name) == read })?.id)
            throw NativeTaskFixture.Failure.assertion("Stop should prevent the corrected state read")
        } catch is CancellationError {}
        try require(deniedStart == connection.count(read), "Unmatched, denied and stopped requests skip the state read")
        let projected = NativeChatToolCall(id: "projected", name: search,
            arguments: #"{"query":"kitchen light","domain_filter":"light","fields":["state","attributes.friendly_name"]}"#)
        for hosted in [false, true] {
            let host = hosted ? try NativeTheseusRuntimePaths.worker() : nil
            let draft = "All ten kitchen lights are on."
            let known = try await temperatureTurn(tools, window, kitchen, [projected], draft, worker: host)
            let qualified = try await temperatureTurn(tools.filter { $0.name != NativeToolNames.offered(service: serviceName, tool: read) },
                                                       window, kitchen, [projected], draft, worker: host)
            let all = try await projectedReport(workers, window, kitchen, [[projected]], draft, hosted: hosted)
            let some = try await projectedReport(workers.filter { $0.name != NativeToolNames.offered(service: serviceName, tool: read) },
                                                  window, kitchen, [[projected]], draft, hosted: hosted)
            print("  light projection \(hosted) \(known.content) | \(qualified.content)")
            if !known.content.contains("9 individual lights") || !qualified.content.contains("10 matching entries") ||
                !qualified.content.contains("couldn’t verify") || known.content != all || qualified.content != some { valid = false }
        }
        try lightingControls(workers, responses: lighting)
        let lightingOK = try await repeatedLighting(workers, trace: trace)
        let startOK = try await recordedStarts()
        print("  temperature and projection \(valid) lighting \(lightingOK) prior deliveries \(startOK)")
        try require(valid && lightingOK && startOK && connection.count(write) == 0, "A verified reading, complete coverage and an honest start")
        await manager.disconnect(server.id)
    }
}

extension NativeServiceContextSelftest {
    static func lightRecords() throws -> [NativeJSONValue] {
        let entries = (["light.room"] + lights).enumerated().map { index, id in
            NativeJSONValue.object(["entity_id": .string(id), "state": .string("on"),
                                    "friendly_name": .string(index == 0 ? "Kitchen" : "Kitchen \(index)")])
        }
        let group = NativeJSONValue.object(["entity_id": .string("light.room"), "state": .string("on"),
                                            "attributes": .object(["entity_id": .array(lights.map(NativeJSONValue.string))])])
        let states = Dictionary(uniqueKeysWithValues: lights.map { ($0, NativeJSONValue.object(["state": .string("on")])) })
        let short = states.filter { $0.key != lights.last }
        let identified = Dictionary(uniqueKeysWithValues: lights.enumerated().map { index, id in
            (id, NativeJSONValue.object(["state": .string("on"), "last_changed": .string("2026-12-30"),
                                         "attributes": .object(["friendly_name": .string("Kitchen \(index + 1)")])]))
        })
        let pendant = NativeJSONValue.object(["entity_id": .string("light.extra"), "state": .string("off"), "friendly_name": .string("Kitchen pendant")])
        let grouped = NativeJSONValue.object(["light": .object(["entities": .array(entries)])])
        let absent = Array(entries.dropLast())
        var mixed = absent
        var subset = short
        for index in [1, 3] {
            let id = lights[index - 1]
            mixed[index] = .object(["entity_id": .string(id), "state": .string("off"), "friendly_name": .string("Kitchen \(index)")])
            subset[id] = .object(["state": .string("off")])
        }
        let second = NativeJSONValue.object(["entity_id": .string("light.table"), "state": .string("off"),
                                             "friendly_name": .string("Kitchen table"), "is_group": .bool(true)])
        return try [
            response(["entities": .array(entries)], bytes: 2_090, envelope: 4_512),
            response(["data": group], bytes: 1_650, envelope: 3_518),
            response(["data": .object(["states": .object(states)])], bytes: 820, envelope: 1_852),
            response(["areas": .array([.string("Kitchen")])], bytes: 2_400, envelope: 4_950),
            response(["data": .object(["states": .object(short)])], bytes: 820, envelope: 1_852),
            response(["count": .number(10), "entities": .array(entries), "domain_stats": grouped], bytes: 3_400, envelope: 7_292),
            response(["areas": .array([.string("Kitchen")])], bytes: 5_710, envelope: 11_825),
            response(["entities": .array(Array(entries.dropFirst()))], bytes: 1_790, envelope: 3_822),
            response(["data": .object(["states": .object(identified)])], bytes: 1_290, envelope: 2_824),
            response(["entities": .array(entries + [pendant])], bytes: 2_090, envelope: 4_512),
            response(["entities": .array(absent)], bytes: 2_090, envelope: 4_512),
            response(["entities": .array(absent + [pendant])], bytes: 2_090, envelope: 4_512),
            response(["entities": .array(mixed)], bytes: 2_090, envelope: 4_512),
            response(["entities": .array(mixed + [pendant])], bytes: 2_090, envelope: 4_512),
            response(["data": .object(["states": .object(subset)])], bytes: 820, envelope: 1_852),
            response(["entities": .array(absent + [second])], bytes: 2_090, envelope: 4_512)
        ]
    }

    static func lightingControls(_ tools: [NativeToolDefinition], responses: [NativeJSONValue]) throws {
        func lookup(_ id: String, _ service: String, _ arguments: String) -> NativeChatToolCall {
            NativeChatToolCall(id: id, name: NativeToolNames.offered(service: serviceName, tool: service), arguments: arguments)
        }
        let first = lookup("directory", search, #"{"domain_filter":"light","query":"kitchen light"}"#)
        let group = lookup("group", read, #"{"entity_id":"light.room"}"#)
        let ids = NativeJSONValue.array(lights.map(NativeJSONValue.string))
        let members = lookup("members", read, try NativeToolLoop.serializedResult(.object(["entity_id": ids, "fields": .string("state")])))
        let again = lookup("more", search, first.arguments)
        let elsewhere = lookup("other", search, #"{"domain_filter":"light","query":"entry"}"#)
        let places = lookup("rooms", areas, "{}")
        let level = lookup("one", read, #"{"entity_id":"light.unit_1","fields":"brightness"}"#)
        var messages = [NativeTaskGenerationMessage]()
        var evidence = NativeCompanionCheckpoint()
        for (call, response) in zip([first, group, members], responses) {
            guard let tool = tools.first(where: { $0.name == call.name }) else { throw NativeTaskFixture.Failure.assertion("A declared reading") }
            evidence.stepped(tool, try tool.validatedArguments(call.arguments))
            messages.append(.init(role: "assistant", content: "", toolCalls: [call]))
            let content = try NativeToolLoop.serializedResult(.object(["content": response]))
            messages.append(.init(role: "tool", content: content, toolCallID: call.id))
        }
        let steps = evidence.steps ?? []
        func verified(_ text: String, _ calls: [NativeChatToolCall], _ history: [NativeTaskGenerationMessage],
                      _ recorded: [NativeRunStep], _ offered: [NativeToolDefinition]) -> String? {
            NativeServiceDisplay.received(request: text, messages: history, tools: tools)?
                .completeLighting(insteadOf: calls, tools: offered, steps: recorded)
        }
        let complete = verified(kitchen, [again], messages, steps, tools)
        try require(complete?.contains("9 individual lights") == true && complete?.contains("Kitchen 9") == true,
                    "Membership, all current states and a repeated request agree")
        for calls in [[elsewhere], [again, elsewhere], [places], [again, places], [again, level]] {
            try require(verified(kitchen, calls, messages, steps, tools) == nil, "Keep useful, independent or mixed lookups")
        }
        let other = tools.map { original in
            var tool = original
            tool.readingSource = "different"
            return tool
        }
        for asked in [kitchen + " Include disabled lights.", kitchen + " Format as JSON.", kitchen + " Also check the entry.",
                      "Were the kitchen lights on last night?", "Show kitchen light history.", kitchen + " Use the listed IDs."] {
            try require(verified(asked, [again], messages, steps, tools) == nil, "Respect the complete request: \(asked)")
        }
        var page = responses[0].field("structuredContent").objectValue ?? [:]
        page["has_more"] = .bool(true)
        var partial = messages
        partial[1] = .init(role: "tool", content: try NativeToolLoop.serializedResult(.object(["content": .object(["structuredContent": .object(page)])])),
                           toolCallID: first.id)
        var withNote = messages
        var envelope = responses[2].objectValue ?? [:]
        envelope["content"] = .array([.object(["type": .string("text"), "text": .string("One lookup failed.")])])
        let noted = try NativeToolLoop.serializedResult(.object(["content": .object(envelope)]))
        withNote[5] = .init(role: "tool", content: noted, toolCallID: members.id)
        try require(verified(kitchen, [again], withNote, steps, tools) == nil, "Keep distinct notices from the service")
        try require(verified(kitchen, [again], partial, steps, tools) == nil && verified(kitchen, [again], messages, steps, other) == nil &&
                    verified(kitchen, [again], messages, Array(steps.dropLast()), tools) == nil &&
                    verified(kitchen, [again], Array(messages.dropLast()), steps, tools) == nil,
                    "A partial page, changed connection or absent member receipt needs the normal completion path")
    }

    static func repeatedLighting(_ tools: [NativeToolDefinition], trace: OSAllocatedUnfairLock<String>) async throws -> Bool {
        let ids = lights.map(NativeJSONValue.string)
        let query = #"{"domain_filter":"light","query":"kitchen","include_hidden":true,"include_disabled":true,"per_domain_limit":50}"#
        var valid = true
        for scenario in ["solo", "incomplete", "sequence", "automatic", "identical", "missing", "expanded", "area",
                         "absent", "absentExtra", "mixed", "mixedExtra", "groups"] {
            trace.withLock { $0 = scenario }
            let mixed = scenario.hasPrefix("mixed")
            let partial = mixed || scenario.hasPrefix("absent") || scenario == "groups"
            let repeated = partial || scenario == "identical" || scenario == "missing"
            let carried = scenario == "sequence"
            let fields: NativeJSONValue = carried ? .array([.string("state"), .string("attributes.friendly_name"), .string("last_changed")]) :
                partial || ["incomplete", "missing"].contains(scenario) ? .array([.string("state")]) : .string("state")
            let selection = try NativeToolLoop.serializedResult(.object(["entity_id": .array(ids), "fields": fields]))
            let first = carried ? #"{"domain_filter":"light","query":"kitchen","group_by_domain":true}"# : #"{"domain_filter":"light","query":"kitchen light"}"#
            var steps = [[("directory", search, first)]]
            if carried {
                steps += [[("areas", areas, "{}")], [("area", search, #"{"domain_filter":"light","area_filter":"kitchen"}"#)]]
            }
            steps += [
                [("group", read, #"{"entity_id":"light.room"}"#)],
                [("members", read, selection)]
            ]
            if repeated {
                steps.append([("repeat", search, first)])
            } else if scenario == "area" {
                steps.append([("byroom", search, #"{"domain_filter":"light","area_filter":"kitchen"}"#)])
            } else if !carried {
                steps += [
                    [("repeat", search, query), ("areas", areas, #"{"fields":"area"}"#)],
                    [("places", areas, "{}")],
                    [("area", search, #"{"domain_filter":"light","area_filter":"kitchen","include_hidden":true,"include_disabled":true}"#)]
                ]
            }
            let path = steps.map { group in group.map { NativeChatToolCall(id: $0.0, name: NativeToolNames.offered(service: serviceName, tool: $0.1), arguments: $0.2) } }
            let rounds = NativeChatRulesCounter()
            var harness = try NativeCompanionHarness(rules: [:]) { messages in
                if messages.last?.content.hasPrefix("Summarize the completed work") == true { return .text("Checked the kitchen lights.") }
                let index = rounds.count
                rounds.hit()
                guard path.indices.contains(index) else { return .text("The kitchen lights are on.") }
                return .init(content: "", toolCalls: path[index], finishReason: "tool_calls")
            }
            harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: "readings", tools: tools) }
            let dot = try NativeCompanionTaskPayload(assignment: kitchen, mode: "manual", said: kitchen).answeringInReply()
            let binding = NativeTaskAdmissionBinding(id: "selected", admissionBase: URL(string: "https://provider.test/v1")!,
                                                     enrollmentDigest: "digest", contextTokens: scenario == "automatic" ? 1_048_576 : 32_768)
            let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: binding)
            _ = try harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(nativeTaskEncoded(payload)), idempotencyKey: UUID().uuidString)
            let before = Date()
            let task = try await NativeTheseusSelftest.settle(harness)
            let checkpoint = try NativeTheseusWorker.restored(task.checkpoint)
            let report = try harness.result(task)["report"] as? String ?? ""
            let saved = try JSONDecoder().decode(NativeTaskSnapshot.self, from: task.snapshotJSON())
            let shown = try NativeTheseusSelftest.shown(harness, task, assignment: kitchen)
            let posted = NativeTaskDelivery.resultMessage(reference: shown.reference, snapshot: saved, scheduled: false)
            let effects = try harness.effects(task.id)
            try require(posted?.text.hasSuffix(report) == true && saved.result?.report == report &&
                        posted?.nativeEnvelope.speechInput.contains(NativeSpokenText.clean(report)) == true && effects.isEmpty,
                        "Only the saved, verified answer is delivered, with its list of lights and no changes")
            let requests = harness.model.allRequests
            let summaries = requests.count(where: { $0.last?.content.hasPrefix("Summarize the completed work") == true })
            let elapsed = Date().timeIntervalSince(before)
            print("  light coverage \(scenario), \(requests.count) requests, \(checkpoint.calls) calls, \(summaries) summaries, \(elapsed)s \(report)")
            let expected = carried ? 5 : scenario == "identical" ? 3 : repeated || scenario == "area" ? 4 : 7
            if checkpoint.calls != expected { valid = false }
            let additional = ["expanded", "area"].contains(scenario) || scenario.hasSuffix("Extra")
            if additional || partial {
                let listed = report.components(separatedBy: "\n").filter { $0.hasPrefix("Members ") }.joined()
                let total = partial ? 8 : 9
                if !report.contains("Kitchen group is on.") || !(1...total).allSatisfy({ listed.contains("Kitchen " + String($0)) }) ||
                    listed.contains("Kitchen,") || listed.contains("Kitchen pendant") || report.contains("which entries were groups") { valid = false }
                if partial {
                    let tally = mixed ? "Of the 9 members, 6 are on and 2 are off." : "Of the 9 members, 8 are on."
                    if !report.contains(tally) || !report.contains("couldn’t verify one member") ||
                        report.contains("All 9 members") || listed.contains("Kitchen 9") { valid = false }
                    if mixed && !listed.contains("Members off: Kitchen 1 and Kitchen 3.") { valid = false }
                } else if !report.contains("All 9 members are on.") { valid = false }
                if additional {
                    if !report.contains("One other match is off.") || !report.contains("Other matches off: Kitchen pendant.") ||
                        !report.contains("whether that match is a group") { valid = false }
                } else if report.contains("other match") { valid = false }
                if scenario == "groups" {
                    let distinct = "The Kitchen group is on. Of the 9 members, 8 are on. I couldn’t verify one member’s state. The Kitchen table group is off."
                    if !report.contains(distinct) || !report.contains("verify the members of the Kitchen table group") ||
                        listed.contains("Kitchen table") { valid = false }
                }
            } else if !report.contains("9 individual lights") || !report.contains("group is on") {
                valid = false
            }
            if scenario == "identical" && (summaries > 2 || requests.count > 6) { valid = false }
            if scenario == "automatic" && summaries != 0 { valid = false }
        }
        return valid
    }

    static func recordedStarts() async throws -> Bool {
        typealias Talk = CompanionAskedWorkTransport
        typealias Work = CompanionAskedWorkFixture
        typealias Delivery = NativeTaskDeliverySelftest
        let started = "I’ve started checking the kitchen lights and will let you know what they show."
        let invented = NativeTaskDelivery.modelText("Two kitchen lights are off: light.fake_one and light.fake_two.")
        let readings = [(office, observation), (house, current), (kitchen, "Nine kitchen lights are on. The kitchen group is on.")]
        var valid = true
        let other = "A separate lookup failed."
        let drafts = [(started + "\n\n" + invented, started),
                      (started + " " + invented + "\n\n" + other, started + "\n\n" + other),
                      (started + "\n\n- " + invented + "\n\n" + other, started + "\n\n" + other)]
        for way in NativeCompanionPromiseFixture.Way.allCases {
            for (draft, expected) in drafts {
                let test = try Work.harness { user, messages, _ in
                    if !Talk.answered(messages) {
                        let start = Talk.general("Check the connected service. " + user, place: NativeTaskTools.inReply)
                        return Talk.hand(user.contains("kitchen") && draft.contains(other) ? [Talk.call("notes_lookup", [:]), start] : [start])
                    }
                    return Talk.say(user.contains("kitchen") ? draft : "I’ll check the temperature.")
                }
                defer { test.store.conversationTurnLoop?.cancel() }
                test.store.chatComparison = NativeChatComparison(arguments: way == .direct ? ["Tandem"] : ["Tandem", "--compare-chat"])
                var replies = [Message]()
                for (question, reading) in readings {
                    let answer = try await Work.send(test, question, typed: true)
                    replies.append(answer)
                    guard let reference = try Work.references(test).first(where: { $0.origin.assistantMessageID == answer.id }),
                          let remote = reference.remoteTaskID else { throw NativeTaskFixture.Failure.assertion("An accepted reading for \(question): \(answer.text)") }
                    let report = try NativeCompanionWorker.report(NativeCompanionCheckpoint(), assignment: reference.request.objective,
                                                                   text: reading, keep: false, inReply: true)
                    let data = try JSONSerialization.jsonObject(with: report.result ?? Data()) as? [String: Any]
                    let done = try Delivery.snapshot(reference, remote: remote, state: "completed", result: data)
                    _ = try test.repository.projectTask(id: reference.id, snapshot: done)
                    test.store.deliverNativeTasks(conversationID: test.threadID)
                }
                let rows = try test.repository.messages(conversationID: test.threadID)
                let history = NativeTurnHistoryMessage.snapshot(rows, current: Message(role: .user, text: "Thanks."))
                let earlier = test.transport.records.filter { $0.user == kitchen }.first?.messages ?? []
                guard let user = rows.last(where: { $0.role == .user })?.id else { return false }
                let prior = NativeTaskDelivery.earlierResults(rows, history: history, current: user)
                let mixed = started + "\n\n" + invented + "\n\n" + other
                let protected = "~~~\n" + invented + "\n~~~"
                let real = prior.keys.first ?? ""
                let actual = NativeTaskDelivery.checkingHistory(started + "\n\n" + real, asked: kitchen, results: prior)
                print("  historical replies \(way): \(prior.count), shown to the model \(earlier.count(where: { $0.content.contains(NativeTaskDelivery.modelLead) }))")
                if prior.count != 2 || prior.keys.contains(where: { key in !earlier.contains { $0.content.contains(key) } }) ||
                    actual != started + "\n\n" + (prior[real] ?? "") ||
                    NativeTaskDelivery.checkingHistory(mixed, asked: kitchen, results: prior) != started + "\n\n" + other ||
                    NativeTaskDelivery.checkingHistory(protected, asked: kitchen, results: prior) != protected ||
                    NativeTaskDelivery.checkingHistory(mixed, asked: "Quote this exactly:\n" + invented, results: prior) != mixed { valid = false }
                let shown = test.store.conversations.first { $0.id == test.threadID }?.messages.first { $0.id == replies.last?.id }
                NativeDocumentQuestionsSelftest.drop(test)
                let again = try NativeDocumentQuestionsSelftest.reopen(test)
                defer { again.store.conversationTurnLoop?.cancel() }
                again.store.loadMessagesIfNeeded(test.threadID)
                let restored = again.store.conversations.first { $0.id == test.threadID }?.messages.first { $0.id == replies.last?.id }
                print("  earlier results \(way), \(test.posts.count) starts, \(rows.count) rows, \(replies.last?.text ?? "")")
                if draft.contains(other) {
                    try require(replies.last?.toolActivities.contains { $0.name == "notes_lookup" && $0.state != .succeeded } == true,
                                "The separate lookup was unavailable")
                }
                let results = rows.filter { $0.delivery?.isResult == true }
                try require(test.posts.count == 3 && results.count == 3 && zip(results, readings).allSatisfy { $0.text.hasSuffix($1.1) },
                            "Every requested reading has exactly one matching delivery")
                for message in [replies.last, shown, restored] {
                    if message?.text != expected || message.map({ AssistantBody.shownText($0) }) != expected ||
                        message?.nativeEnvelope.speechInput != NativeSpokenText.clean(expected) ||
                        message?.nativeEnvelope.spokenText != expected { valid = false }
                }
                if history.contains(where: { $0.text.contains("fake_one") }) || history.count(where: { $0.text.hasPrefix(NativeTaskDelivery.modelLead) }) != 3 { valid = false }
            }
        }
        return valid
    }
}
