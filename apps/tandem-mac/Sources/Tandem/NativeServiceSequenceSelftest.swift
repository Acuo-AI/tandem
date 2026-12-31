import Foundation

extension NativeServiceContextSelftest {
    static let search = "search"
    static let areas = "list_floors_areas"
    static let observation = "The office thermostat reads 21.6 °C."
    static let lights = (1...9).map { "light.unit_\($0)" }
    static let lampCount = "Three lights are on and six are off."

    static func longerCatalog() -> [NativeMCPDiscoveredTool] {
        var tools = catalog()
        for index in tools.indices where index > 3 {
            let previous = tools[index]
            tools[index] = Fixture.tool(previous.name, "Find a registered channel by unique ID.\n" + previous.description, previous.inputSchema, read: true)
        }
        let keys = NativeJSONValue.object(["anyOf": .array([Fixture.string, Fixture.strings])])
        for (index, name, fields, required) in [
            (0, read, ["entity_id": keys], ["entity_id"]),
            (2, search, ["domain_filter": Fixture.string, "query": Fixture.string], []),
            (3, areas, [:], [])
        ] {
            var properties = tools[index].inputSchema.field("properties").objectValue ?? [:]
            properties["entity_id"] = nil
            properties.merge(fields) { _, value in value }
            tools[index] = Fixture.tool(name, tools[index].description, Fixture.schema(properties, required: required), read: true)
        }
        return tools
    }

    static func response(_ fields: [String: NativeJSONValue], bytes: Int, envelope: Int, plain: String? = nil, note: String? = nil) throws -> NativeJSONValue {
        var body = fields
        body["details"] = .string("")
        let cost = try NativeJSONValue.object(body).sortedJSONData().count
        body["details"] = .string(String(repeating: "x", count: max(0, bytes - cost)))
        let value = NativeJSONValue.object(body)
        let text = try plain ?? NativeToolLoop.serializedResult(value)
        let blocks = [text, note].compactMap { $0 }.map { NativeJSONValue.object(["type": .string("text"), "text": .string($0)]) }
        var fields: [String: NativeJSONValue] = ["structuredContent": value, "content": .array(blocks), "_meta": .object(["label": .string("")])]
        let overhead = try NativeJSONValue.object(fields).sortedJSONData().count
        let label = String(repeating: "\"", count: max(0, envelope - overhead) / 2)
        fields["_meta"] = .object(["label": .string(label)])
        return .object(fields)
    }

    static func longRead() async throws {
        try resultControls()
        let tools = longerCatalog()
        let server = try NativeMCPServerConfiguration(id: Fixture.serverID, name: serviceName, endpoint: Fixture.endpoint,
            readTools: Set(tools.map(\.name)).subtracting([write]), actTools: [write], scopes: ["focused", IntegrationsText.ownWorkScope])
        let results = try longResults()
        let lightKeys = lights.map(NativeJSONValue.string)
        let callWithNote = NativeChatToolCall(id: "note", name: read,
                                              arguments: try NativeToolLoop.serializedResult(.object(["entity_id": .array(Array(lightKeys.reversed()))])))
        var noted = results[7].objectValue ?? [:]
        noted["content"] = .array((results[7].field("content").arrayValue ?? []) +
                                   [.object(["type": .string("text"), "text": .string("One more light is unavailable.")])])
        let withNote = NativeJSONValue.object(noted)
        let east = try response(["data": .object(["entity_id": .string("light.east"), "state": .string("off")])], bytes: 18_500, envelope: 37_888)
        var eastFields = east.objectValue ?? [:]
        eastFields["content"] = .array((east.field("content").arrayValue ?? []) +
                                        [.object(["type": .string("text"), "text": .string("The east wing has a spare light.")])])
        let first = NativeJSONValue.object(eastFields)
        let second = try response(["data": .object(["entity_id": .string("light.west"), "state": .string("on")])], bytes: 8_300, envelope: 16_948)
        let small = try response(["data": .object(["entity_id": .string("light.east"), "state": .string("off")])], bytes: 3_900, envelope: 7_948)
        let large = try response(["data": .object(["entity_id": .string("light.west"), "state": .string("on")])], bytes: 35_000, envelope: 70_864)
        var moreFields = large.objectValue ?? [:]
        moreFields["content"] = .array((large.field("content").arrayValue ?? []) +
                                        [.object(["type": .string("text"), "text": .string("The west light is at 62 percent.")])])
        let more = NativeJSONValue.object(moreFields)
        let connection = NativeToolEvalHomeConnection(tools: tools) { name, fields in
            if name == "get_state", fields["entity_id"] == .array([.string("light.east")]) { return small }
            if name == "get_state", fields["entity_id"] == .array([.string("light.west")]) { return more }
            if name == "get_state", fields["entity_id"] == .array(Array(lightKeys.reversed())) { return withNote }
            if name == "get_state", fields["entity_id"] == .string("light.east") { return first }
            if name == "get_state", fields["entity_id"] == .string("light.west") { return second }
            if name == "search" {
                if fields["query"] == .string("upper") { return results[9] }
                if fields["query"] == .string("lower") { return results[10] }
                if fields["query"] == .string("thermostats") { return results[4] }
                if fields["domain_filter"] == .string("light") { return results[5] }
                if fields["domain_filter"] == .string("sensor") { return results[8] }
                return results[fields["query"] == nil ? 1 : 0]
            }
            if name == "list_floors_areas" { return results[2] }
            if name == "get_state", fields["entity_id"] == .string("light.center") { return results[6] }
            if name == "get_state", fields["entity_id"] == .array(lightKeys) { return results[7] }
            guard name == "get_state", fields["entity_id"] == .array([.string("climate.main"), .string("climate.office")]) else {
                return Fixture.text("Unknown request", failed: true)
            }
            return results[3]
        }
        let manager = NativeMCPManager(servers: [server], enabled: Set(tools.map { server.toolID($0.name) }), factory: { _ in connection })
        await manager.connect(server.id)
        let direct = manager.authority.definitions(scope: "focused")
        let delegated = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let wire = try JSONSerialization.data(withJSONObject: direct.map(\.schema.requestObject), options: [.withoutEscapingSlashes]).count
        print("  connected directory tools \(wire) bytes")
        let path: [[NativeChatToolCall]] = [
            [.init(id: "filter", name: search, arguments: #"{"domain_filter":"climate","query":"office"}"#)],
            [.init(id: "list", name: search, arguments: #"{"domain_filter":"climate"}"#), .init(id: "areas", name: areas, arguments: "{}")],
            [.init(id: "state", name: read, arguments: #"{"entity_id":["climate.main","climate.office"]}"#)]
        ]
        let pair: [[NativeChatToolCall]] = [
            [.init(id: "expanded", name: search, arguments: #"{"domain_filter":"climate","query":"thermostats"}"#), path[1][0]],
            path[2]
        ]
        let pairedNotes: [[NativeChatToolCall]] = [
            [.init(id: "upper", name: search, arguments: #"{"domain_filter":"climate","query":"upper"}"#),
             .init(id: "lower", name: search, arguments: #"{"domain_filter":"climate","query":"lower"}"#)],
            path[2]
        ]
        try workerRoom(delegated, results: [results[9], results[10]])
        let lightCalls: [[NativeChatToolCall]] = [
            [.init(id: "directory", name: search, arguments: #"{"domain_filter":"light","query":"kitchen"}"#)],
            [.init(id: "group", name: read, arguments: #"{"entity_id":"light.center"}"#)],
            [.init(id: "members", name: read, arguments: try NativeToolLoop.serializedResult(.object(["entity_id": .array(lightKeys)])))]
        ]
        for window in [NativeModelWindow.ceiling(32_768), .reported(1_048_576)] {
            try await longCompanion(pairedNotes, delegated, window, [results[9], results[10], results[3]])
            try await longCompanion(pair, delegated, window, [results[4], results[1], results[3]])
            try await longChat(path, direct, window, Array(results.prefix(4)))
            try await longCompanion(path, delegated, window, Array(results.prefix(4)))
            try await longCompanion(lightCalls, delegated, window, Array(results[5...7]))
        }
        try require(connection.count(search) == 18 && connection.count(areas) == 4 && connection.count(read) == 12 && connection.count(write) == 0,
                    "Keep each lookup once with no replay or change")
        try await noteAfterCopy(direct, call: callWithNote, expected: withNote)
        try await laterRead(direct, first: first, second: second)
        try await laterRead(direct, first: small, second: more, lists: true)
        try countControls(results)
        for window in [NativeModelWindow.ceiling(32_768), .reported(1_048_576)] {
            try await longCompanion(lightCalls, delegated, window, Array(results[5...7]),
                                    draft: "Four individual lights are on and six are off.",
                                    expectedReply: "Three individual lights are on and six are off.")
        }
        try await longCompanion([lightCalls[0]], delegated, .ceiling(32_768), [results[5]], draft: "4 on, 6 off.",
                                expectedReply: "Of the 10 matching entries, 4 are on and 6 are off. I couldn’t verify which entries were groups.",
                                asked: "Give just the count of individual lights that are on and off.")
        let labeled = "Kitchen lights: 4 on, 6 off."
        let countQuestion = "Give just the count of individual kitchen lights that are on and off."
        try await longCompanion([lightCalls[0]], delegated, .ceiling(32_768), [results[5]], draft: labeled,
                                expectedReply: "Kitchen lights: Of the 10 matching entries, 4 are on and 6 are off. I couldn’t verify which entries were groups.",
                                asked: countQuestion)
        let comparison = "There are 9 individual lights, not 10 individual lights. Three are on and six are off."
        let scope = "Four lights are on, including the kitchen group. Six are off."
        let split = "10 lights, 9 individual lights and 1 group."
        let inclusive = "Count the kitchen lights including the kitchen group."
        let exclusive = "Count the kitchen lights, not including the kitchen group."
        let membersOnly = "Count individual lights in the kitchen group."
        for (request, draft, reply) in [
            ("Count the kitchen lights including the group. Give only on and off totals.", "4 on, 6 off.", "4 on, 6 off."),
            ("Count the kitchen lights, not including the group.", "4 on, 6 off.", "3 on, 6 off."),
            ("Count the kitchen lights. Don't include the group.", "4 on, 6 off.", "3 on, 6 off."),
            (countQuestion, labeled, "Kitchen lights: 3 on, 6 off."),
            (kitchen, comparison, comparison),
            (kitchen, scope, scope),
            (kitchen, split, split),
            (inclusive, "4 on, 6 off.", "4 on, 6 off."),
            (exclusive, "4 on, 6 off.", "3 on, 6 off."),
            ("Count the kitchen lights and report the group separately.", "4 on, 6 off. The kitchen group is on.", "3 on, 6 off. The kitchen group is on."),
            ("Count the kitchen lights with the group listed separately.", "4 on, 6 off.", "3 on, 6 off."),
            (countQuestion + " Include the group name for reference.", "4 on, 6 off.\nGroup name: Kitchen.", "3 on, 6 off.\nGroup name: Kitchen."),
            (countQuestion + " Include the group status for reference.", "4 on, 6 off.\nGroup status: On.", "3 on, 6 off.\nGroup status: On."),
            (membersOnly, "4 on, 6 off.", "3 on, 6 off.")
        ] {
            try await longCompanion(lightCalls, delegated, .ceiling(32_768), Array(results[5...7]),
                                    draft: draft, expectedReply: reply, asked: request)
        }
        let breakdown = [
            "There are 10 kitchen lights. 1 group and 9 individual lights.",
            "There are 10 kitchen lights. 9 individual lights and 1 group.",
            "Four lights are on. One is the kitchen group and three are individual lights.",
            "Four lights are on. Three are individual lights and one is the kitchen group.",
            "There are 10 lights. One group and nine lights.",
            "Four lights are on. One of those is the kitchen group.",
            "Four lights are on. One of those is the kitchen group (nine members).",
            "Four lights are on. One of those is the group of nine lights.",
            "The kitchen group with nine members is one of those. Four lights are on.",
            "The kitchen group is one of those. Four lights are on.",
            "Four lights are on and six are off. One of the ten lights is the kitchen group.",
            "Four lights are on and six are off. Nine individual lights and one group.",
            "One group and nine individual lights. 6 off, 4 on.",
            "Four lights are on. Six lights are off. One of the ten lights is the kitchen group.",
            "There are 10 kitchen lights. Four lights are on and six are off. Nine individual lights and one group.",
            "One group and nine individual lights. Four lights are on. Six lights are off. There are 10 lights.",
            "Kitchen lights: 4 on, 6 off. One of the ten kitchen lights is the group.",
            "I included the kitchen group. Four lights are on.",
            "Four lights are on. I included the kitchen group."
        ]
        for draft in breakdown {
            try await longCompanion(lightCalls, delegated, .ceiling(32_768), Array(results[5...7]),
                                    draft: draft, expectedReply: draft, asked: kitchen)
        }
        let membership = "The kitchen group has nine members."
        let excess = "Four individual lights are on and six are off."
        let correct = "Three individual lights are on and six are off."
        for (draft, reply) in [
            ("\(membership) \(excess)", "\(membership) \(correct)"),
            ("\(excess) \(membership)", "\(correct) \(membership)"),
            ("\(excess) Nine individual lights and one group.", "\(correct) Nine individual lights and one group."),
            ("Four lights are on. Six lights are off.", "Three lights are on. Six lights are off."),
            ("There are 10 kitchen lights. Four lights are on and six are off.", "There are 9 kitchen lights. Three lights are on and six are off."),
            ("\(membership) Four lights are on.", "\(membership) Three lights are on.")
        ] {
            try await longCompanion(lightCalls, delegated, .ceiling(32_768), Array(results[5...7]),
                                    draft: draft, expectedReply: reply, asked: kitchen)
        }
        let unclear = "I found ten matches. I couldn’t verify how many are individual lights."
        try await longCompanion([lightCalls[0]], delegated, .ceiling(32_768), [results[5]], draft: unclear, expectedReply: unclear)
        try await longCompanion([lightCalls[0]], delegated, .ceiling(32_768), [results[5]],
                                draft: "There are ten individual lights.",
                                expectedReply: "There are ten matching entries. I couldn’t verify which entries were groups.")
        try await correctedLookup(direct, path: lightCalls, question: kitchen, draft: "There are ten individual lights.", answer: lampCount)
        let nearby = NativeChatToolCall(id: "other", name: search, arguments: #"{"domain_filter":"sensor","query":"office"}"#)
        try await correctedLookup(direct, path: [[nearby], [path[1][0]], path[2]], question: office,
                                  draft: "The nearby room sensor reads 16 °C.", answer: observation)
    }

    static func laterRead(_ tools: [NativeToolDefinition], first: NativeJSONValue, second: NativeJSONValue, lists: Bool = false) async throws {
        let calls = try ["east", "west"].map { side in
            let key = NativeJSONValue.string("light." + side)
            let fields = NativeJSONValue.object(["entity_id": lists ? .array([key]) : key])
            return NativeChatToolCall(id: side, name: read, arguments: try NativeToolLoop.serializedResult(fields))
        }
        let detail = lists ? "The west light is at 62 percent." : "The east wing has a spare light."
        let transport = ScriptedNativeToolTransport(rounds: [[.init(content: "", toolCalls: calls, finishReason: "tool_calls")],
                                                             Calls.say("The west light is on. " + detail)])
        let eligible = tools.filter { NativeToolNames.toolPart($0.name) == read }
        let registry = NativeToolRegistry(definitions: eligible)
        let loop = NativeToolLoop(transport: transport, registry: registry, window: { .ceiling(32_768) })
            .preserving([]) { _ in }
        let question = "Check the east and west lights and report any notes."
        let padding = 20_000 - NativeChatBudget.cost(eligible.map(\.schema)) - NativeServiceEvidence.guidance.utf8.count
        let messages = [NativeChatMessage(role: "system", content: String(repeating: "b", count: max(0, padding))),
                        NativeChatMessage(role: "user", content: question)]
        var last: NativeToolTurnSnapshot?
        for try await update in loop.stream(messages: messages, model: "fixture", enabledToolIDs: Set(eligible.map(\.id))) { last = update }
        let stored = last?.activities.compactMap(\.result) ?? []
        let next = transport.histories.last?.filter { $0.role == "tool" } ?? []
        let saved = try stored.map { try NativeJSONValue.readJSON(Data($0.utf8), maximumBytes: NativeMCPSDKConnection.responseBytes).field("content") }
        let visible = try next.map { try NativeJSONValue.readJSON(Data($0.content.utf8), maximumBytes: NativeMCPSDKConnection.responseBytes).field("content") }
        let note = (lists ? next.last : next.first)?.content.contains(detail) == true
        let initial = NativeChatBudget.cost(transport.histories.first ?? []) + NativeChatBudget.cost(eligible.map(\.schema))
        print("  connected later read initial \(initial) saved \(stored.map { $0.utf8.count }) sent \(next.map { $0.content.utf8.count }) note \(note)")
        try require(saved == [first, second] && next.compactMap(\.toolCallID) == ["east", "west"] && note &&
                    visible.map { $0.field("structuredContent") } == saved.map { $0.field("structuredContent") },
                    "Keep both original readings and the separate note from either result")
    }

    static func noteAfterCopy(_ tools: [NativeToolDefinition], call: NativeChatToolCall, expected: NativeJSONValue) async throws {
        let transport = ScriptedNativeToolTransport(rounds: [
            [NativeChatStreamSnapshot(content: "", toolCalls: [call], finishReason: "tool_calls")],
            Calls.say("Three lights are on and six are off. One more light is unavailable.")
        ])
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: tools),
                                  window: { .ceiling(32_768) }, promise: .init(assignment: kitchen, judge: { _ in "no" }))
            .preserving([]) { _ in }
        let messages = [NativeChatMessage(role: "system", content: String(repeating: "b", count: 15_500)),
                        NativeChatMessage(role: "user", content: kitchen)]
        var last: NativeToolTurnSnapshot?
        for try await update in loop.stream(messages: messages, model: "fixture", enabledToolIDs: Set(tools.map(\.id))) { last = update }
        let stored = last?.activities.first?.result ?? ""
        let next = transport.histories.last?.last(where: { $0.role == "tool" })?.content ?? ""
        let saved = try NativeJSONValue.readJSON(Data(stored.utf8)).field("content")
        let visible = try NativeJSONValue.readJSON(Data(next.utf8)).field("content")
        print("  connected note saved \(stored.utf8.count) bytes, next \(next.utf8.count), complete \(saved == expected), note \(next.contains("One more light is unavailable."))")
        try require(last?.activities.count == 1 && saved == expected &&
                    visible.field("structuredContent") == expected.field("structuredContent") &&
                    visible.field("content").arrayValue == expected.field("content").arrayValue.map { Array($0.suffix(1)) },
                    "Keep the original and send the distinct note after an oversized duplicate")
    }

    static func countControls(_ results: [NativeJSONValue]) throws {
        let directory = NativeServiceEvidence.Entity.records(results[5])
        let group = NativeServiceEvidence.Entity.records(results[6])
        let members = NativeServiceEvidence.Entity.records(results[7])
        let wrong = "4 lights are on and 6 are off."
        var counts = NativeServiceCounts()
        for row in group + members { counts.observe(row, source: "first") }
        var swapped = NativeServiceCounts()
        for row in group { swapped.observe(row, source: "first") }
        for row in directory.filter({ $0.id != "light.center" }) + members {
            var values = row.summary.objectValue ?? [:]
            if row.id == "light.unit_3" { values["state"] = .string("off") }
            if row.id == "light.unit_4" { values["state"] = .string("on") }
            for reading in NativeServiceEvidence.Entity.records(.object(values)) { swapped.observe(reading, source: "first") }
        }
        let specific = "Kitchen 4 is on. Kitchen 3 is off."
        let mixed = "Of the switches, four are on. Four lights are on and six are off. Four are on holiday."
        let excluded = "Four individual lights are on and six are off, excluding the group."
        let included = "Four individual lights are on and six are off, including the group."
        let checked = swapped.checked(specific, request: kitchen)
        print("  connected count controls \(checked) \(counts.checked(excluded, request: kitchen)) \(counts.checked(included, request: kitchen))")
        try require(checked == specific && swapped.checked(specific + " " + excluded, request: kitchen) == specific + " Three individual lights are on and six are off, excluding the group." &&
                    counts.checked(included, request: kitchen) == included &&
                    counts.checked(excluded, request: kitchen) == "Three individual lights are on and six are off, excluding the group." &&
                    counts.checked(mixed, request: kitchen) == "Of the switches, four are on. Three lights are on and six are off. Four are on holiday.",
                    "Respect explicit totals, device names and unrelated numbers while correcting individual counts")
        try require(counts.checked(wrong, request: kitchen) == "3 lights are on and 6 are off." &&
                    counts.checked(lampCount, request: kitchen) == lampCount &&
                    counts.checked("I found ten matches including the group.", request: kitchen) == "I found ten matches including the group.",
                    "Count members once and preserve verified counts and explicit group totals")
        let total = "There are 10 lights. That includes the kitchen group."
        let part = "Four lights are on. One of the four kitchen lights is the group."
        let otherTotal = "Four lights are on and six are off. One of the seven lights is the hall group."
        let member = "Four lights are on and six are off. One of those is a member of the kitchen group."
        let before = "I excluded the group. Four lights are on."
        let after = "Four lights are on. I didn't include the group."
        let question = "There are ten individual lights? I counted nine."
        let named = "Four lights are on, not including the kitchen group."
        try require(counts.checked(total, request: kitchen) == total && counts.checked(question, request: kitchen) == question &&
                    counts.checked(part, request: kitchen) == part &&
                    counts.checked(otherTotal, request: kitchen) == "Three lights are on and six are off. One of the seven lights is the hall group." &&
                    counts.checked(member, request: kitchen) == "Three lights are on and six are off. One of those is a member of the kitchen group." &&
                    counts.checked(before, request: kitchen) == "I excluded the group. Three lights are on." &&
                    counts.checked(after, request: kitchen) == "Three lights are on. I didn't include the group." &&
                    counts.checked(named, request: kitchen) == "Three lights are on, not including the kitchen group.",
                    "Preserve a qualified total and a question, and correct an affirmative individual count")
        for (active, expected) in [(0, "No lights are on."), (1, "One light is on.")] {
            var fewer = NativeServiceCounts()
            for row in group { fewer.observe(row, source: "first") }
            for (index, row) in members.enumerated() {
                var state = row.summary.objectValue ?? [:]
                state["state"] = .string(index < active ? "on" : "off")
                for value in NativeServiceEvidence.Entity.records(.object(state)) { fewer.observe(value, source: "first") }
            }
            let draft = active == 0 ? "One light is on." : "Two lights are on."
            try require(fewer.checked(draft, request: kitchen) == expected, "Agree with a corrected zero or one")
        }
        guard var updated = directory.first(where: { $0.id == "light.unit_4" })?.summary.objectValue else {
            throw NativeTaskFixture.Failure.assertion("Missing light observation")
        }
        updated["state"] = .string("on")
        for row in NativeServiceEvidence.Entity.records(.object(updated)) { counts.observe(row, source: "first") }
        try require(counts.checked("4 lights are on and 5 are off.", request: kitchen) == "4 lights are on and 5 are off.",
                    "Prefer the most recent reading for each member")
        var separate = NativeServiceCounts()
        for row in members { separate.observe(row, source: "second") }
        for row in group { separate.observe(row, source: "first") }
        try require(separate.checked(wrong, request: kitchen) == wrong, "Never combine members and a group from different services")
    }

    static func workerRoom(_ tools: [NativeToolDefinition], results: [NativeJSONValue]) throws {
        guard let tool = tools.first(where: { NativeToolNames.toolPart($0.name) == search }) else {
            throw NativeTaskFixture.Failure.assertion("Missing connected lookup")
        }
        let calls = ["upper", "lower"].map { NativeChatToolCall(id: $0, name: tool.name, arguments: "{}") }
        let values = results.map { NativeJSONValue.object(["source": .string("Directory"), "content": $0]) }
        let originals = values.map(NativeEffectProposal.canonicalArguments)
        let copies = originals.compactMap(NativeServiceResults.singleCopy)
        var checkpoint = NativeCompanionCheckpoint()
        checkpoint.transcript = [.init(role: "assistant", content: "", toolCalls: calls),
                                 .init(role: "tool", content: originals[0], toolCallID: calls[0].id)]
        let room = NativeCompanionResultRoom(contextTokens: 32_768, besideBytes: 50_000, serviceReads: [tool.name])
        let ordinary = NativeCompanionWorker.resultLimit(checkpoint, definition: tool, budget: .standard, room: room)
        let saved = NativeCompanionWorker.readResult(values[1], checkpoint: checkpoint, definition: tool, budget: .standard, room: room)
        let stored = NativeCompanionWorker.transcriptBytes(checkpoint)
        let limited = NativeCompanionWorkerBudget(transcriptBytes: stored + NativeResourcePolicy.companionToolReserveBytes + 10_000)
        let short = NativeCompanionWorker.readResult(values[1], checkpoint: checkpoint, definition: tool, budget: limited, room: room)
        var capped = tool
        capped.resultByteBudget = 512
        let held = NativeCompanionWorker.readResult(values[1], checkpoint: checkpoint, definition: capped, budget: .standard, room: room)
        var narrow = room
        narrow.besideBytes = 63_000
        let overflow = NativeCompanionWorker.readResult(values[1], checkpoint: checkpoint, definition: tool, budget: .standard, room: narrow)
        checkpoint.answer(calls[1], saved)
        let sent = NativeCompanionWorker.fitted(checkpoint.transcript, room: room).filter { $0.role == "tool" }
        print("  paired allowance \(ordinary), saved \(saved.utf8.count), sent \(sent.map { $0.content.utf8.count }), limited \(short.utf8.count), cap \(held.utf8.count), overflow \(overflow.utf8.count)")
        try require(copies.count == 2 && ordinary < copies[1].utf8.count && saved == originals[1] &&
                    checkpoint.transcript.filter { $0.role == "tool" }.map(\.content) == originals && sent.map(\.content) == copies &&
                    short.utf8.count <= 10_000 && held.utf8.count <= 512 && overflow.utf8.count < copies[1].utf8.count &&
                    [short, held, overflow].allSatisfy { $0.hasSuffix("[result truncated]") },
                    "Keep both originals only when the saved and model budgets permit it, respecting a tool's own cap")
    }

    static func resultControls() throws {
        let record = NativeJSONValue.object(["active": .bool(true), "value": .number(20.1)])
        let same = #"{"value":20.1, "active":true}"#
        func block(_ text: String) -> NativeJSONValue { .object(["type": .string("text"), "text": .string(text)]) }
        let rest: [NativeJSONValue] = [
            block("See the east wing."), block(#"{"value":20.2,"active":true}"#), block(#"{"value":20.1,"active":1}"#),
            block(#"{"value":35,"value":20.1,"active":true}"#), block(same + " additional information"),
            .object(["type": .string("text"), "text": .string(same), "annotations": .object(["priority": .number(1)])])
        ]
        func receipt(_ items: [NativeJSONValue], error: Bool = false) -> NativeJSONValue {
            .object(["source": .string("Directory"), "content": .object(["structuredContent": record, "isError": .bool(error),
                                                                         "content": .array(items)])])
        }
        let all = [block(same)] + rest
        let full = try NativeToolLoop.serializedResult(receipt(all))
        let failed = try NativeToolLoop.serializedResult(receipt(all, error: true))
        let short = NativeServiceResults.singleCopy(full) ?? ""
        let projected = try NativeJSONValue.readJSON(Data(short.utf8))
        try require(projected == receipt(rest) && NativeServiceResults.singleCopy(short) == nil && NativeServiceResults.singleCopy(failed) == nil,
                    "Preserve errors, annotations and all text that differs from the structured result")
        let call = NativeChatToolCall(id: "record", name: read, arguments: "{}")
        let pair: [NativeTaskGenerationMessage] = [.init(role: "assistant", content: "", toolCalls: [call]),
                                                   .init(role: "tool", content: full, toolCallID: call.id)]
        try require(NativeServiceResults.compact(pair, reads: ["another"]) == pair, "Leave other tools untouched")
        let opening = "Keep the original request."
        let request = [NativeTaskGenerationMessage(role: "system", content: opening)] + pair
        let pending = NativeDelegatedHistory(assignment: office, waiting: pair)
        do {
            _ = try NativeTheseusWorker.current(request, opening: opening, fresh: opening, protected: pending, serviceReads: [read],
                                                tools: nil, contextTokens: 96, outputTokens: 32)
            throw NativeTaskFixture.Failure.assertion("The unique content still exceeds the available room")
        } catch let failure as NativeTaskGenerationFailure {
            try require(failure.code == "input_limit", "Keep the context error for unique content that cannot fit")
        }
    }

    static func longResults() throws -> [NativeJSONValue] {
        let entries = (0..<8).map { index -> NativeJSONValue in
            let id = index == 0 ? "office" : index == 1 ? "main" : "zone\(index)"
            return .object(["domain": .string("climate"), "entity_id": .string("climate." + id),
                            "name": .string(id), "friendly_name": .string(id.capitalized), "state": .string("heat")])
        }
        let floors = (1...40).map { index in
            NativeJSONValue.object(["name": .string("Zone \(index)"), "id": .number(Double(index)),
                                    "floor": .string("Annex"), "additional": .string("Shared")])
        }
        let officeState = try NativeJSONValue.readJSON(Data(#"""
            {"states":{
                "climate.main":{"state":"heat","attributes":{"friendly_name":"Main","current_temperature":19.5,"temperature":21,"temperature_unit":"°C"}},
                "climate.office":{"state":"heat","attributes":{"friendly_name":"Office","current_temperature":21.6,"temperature":18,"temperature_unit":"°C"}}
            }}
            """#.utf8))
        let group = NativeJSONValue.object(["entity_id": .string("light.center"), "state": .string("on"),
                                            "attributes": .object(["entity_id": .array(lights.map(NativeJSONValue.string))])])
        let matches = (["light.center"] + lights).enumerated().map { index, id in
            NativeJSONValue.object(["entity_id": .string(id), "domain": .string("light"), "state": .string(index <= 3 ? "on" : "off"),
                                    "name": .string("Kitchen \(index)"), "friendly_name": .string("Kitchen \(index)")])
        }
        let states = Dictionary(uniqueKeysWithValues: lights.enumerated().map { index, id in
            (id, NativeJSONValue.object(["state": .string(index < 3 ? "on" : "off"), "attributes": .object(["friendly_name": .string("Kitchen \(index + 1)")])]))
        })
        let room = NativeJSONValue.object(["entity_id": .string("sensor.room"), "friendly_name": .string("Room sensor"), "state": .string("16")])
        return try [
            response(["entities": .array([]), "message": .string("No matches")], bytes: 677, envelope: 1_522),
            response(["entities": .array(entries)], bytes: 1_488, envelope: 3_290),
            response(["floors": .array(floors), "orphaned_count": .number(2)], bytes: 5_131, envelope: 9_864,
                     plain: String(repeating: "Annex. ", count: 570) + "The office is upstairs."),
            response(["data": officeState], bytes: 1_933, envelope: 4_254),
            response(["entities": .array(entries)], bytes: 7_100, envelope: 14_658),
            response(["entities": .array(matches)], bytes: 1_810, envelope: 4_050),
            response(["data": group], bytes: 1_920, envelope: 4_160),
            response(["data": .object(["states": .object(states)])], bytes: 7_568, envelope: 16_668),
            response(["entities": .array([room])], bytes: 260, envelope: 660),
            response(["entities": .array(entries)], bytes: 7_100, envelope: 14_658, note: "An office is upstairs."),
            response(["entities": .array(Array(entries.reversed()))], bytes: 7_100, envelope: 14_658, note: "The main thermostat is downstairs.")
        ]
    }

    static func correctedLookup(_ tools: [NativeToolDefinition], path: [[NativeChatToolCall]],
                                question: String, draft: String, answer: String) async throws {
        var rounds = path.map { [NativeChatStreamSnapshot(content: "", toolCalls: $0, finishReason: "tool_calls")] }
        rounds.insert(Calls.say(draft), at: 1)
        let transport = ScriptedNativeToolTransport(rounds: rounds + [Calls.say(answer)])
        let promise = NativeCompanionPromiseCheck(assignment: question, judge: { messages in
            let data = messages.last?.content ?? ""
            let instruction = messages.first?.content ?? ""
            return instruction.contains("counts directory matches") && instruction.contains("different kind") &&
                data.contains("directory_match") && data.contains(draft) ? "yes" : "no"
        })
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: tools),
                                  window: { .ceiling(32_768) }, promise: promise).preserving([]) { _ in }
        var last: NativeToolTurnSnapshot?
        let request = [NativeChatMessage(role: "user", content: question)]
        for try await update in loop.stream(messages: request, model: "fixture", enabledToolIDs: Set(tools.map(\.id))) { last = update }
        try require(last?.content == answer && last?.activities.map(\.id) == path.flatMap { $0 }.map(\.id)
                    && transport.histories.first?.first?.content.contains(NativeServiceEvidence.selectionGuidance) == true,
                    "Correct a directory-only answer using exact states for the requested devices")
    }

    static func longChat(_ path: [[NativeChatToolCall]], _ tools: [NativeToolDefinition],
                         _ window: NativeModelWindow, _ results: [NativeJSONValue]) async throws {
        let rounds = path.map { [NativeChatStreamSnapshot(content: "", toolCalls: $0, finishReason: "tool_calls")] }
        let transport = ScriptedNativeToolTransport(rounds: rounds + [Calls.say(observation)])
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: tools),
                                  window: { window }, promise: .init(assignment: office, judge: { _ in "no" }))
            .preserving([]) { _ in }
        let messages = [NativeChatMessage(role: "system", content: String(repeating: "a", count: 13_500)),
                        NativeChatMessage(role: "user", content: office)]
        var last: NativeToolTurnSnapshot?
        defer {
            let sizes = transport.histories.map { (try? JSONSerialization.data(withJSONObject: $0.map(NativeChatClient.messageObject), options: [.withoutEscapingSlashes]).count) ?? 0 }
            print("  connected long chat \(window.tokens), messages \(sizes), saved results \(last?.activities.map { $0.result?.utf8.count ?? 0 } ?? [])")
        }
        for try await update in loop.stream(messages: messages, model: "fixture", enabledToolIDs: Set(tools.map(\.id))) { last = update }
        let seen = transport.histories.last?.filter { $0.role == "tool" } ?? []
        let saved = try (last?.activities ?? []).map { try NativeJSONValue.readJSON(Data(($0.result ?? "").utf8)).field("content") }
        let unchanged = seen.map(\.content) == last?.activities.compactMap(\.result)
        try require(last?.content == observation && saved == results && transport.schemas.count == 4 &&
                    unchanged == (window.tokens > 32_768) && transport.schemas.allSatisfy { $0.count == 76 } &&
                    seen.compactMap(\.toolCallID) == ["filter", "list", "areas", "state"] &&
                    seen[2].content.contains("The office is upstairs.") && seen[2].content.contains("orphaned_count") &&
                    seen[3].content.contains("21.6"), "Keep distinct area details, the requested temperature and all original receipts")
    }

    static func longCompanion(_ path: [[NativeChatToolCall]], _ tools: [NativeToolDefinition], _ window: NativeModelWindow,
                              _ expected: [NativeJSONValue], draft: String? = nil, expectedReply: String? = nil, asked: String? = nil) async throws {
        let calls = path.map { group in group.map { NativeChatToolCall(id: $0.id, name: NativeToolNames.offered(service: serviceName, tool: $0.name), arguments: $0.arguments) } }
        let paired = path.count == 2
        let counting = path.last?.first?.id == "members"
        let question = asked ?? (path.first?.first?.id == "directory" ? kitchen : paired ? house + " Use the main thermostat." : office)
        let reply = expectedReply ?? (counting ? lampCount : paired ? current : observation)
        var harness = try NativeCompanionHarness(rules: [:]) { messages in
            if messages.last?.content.hasPrefix("Summarize the completed work") == true {
                return .text(counting ? "Checked matching lights and their group." + String(repeating: " Other matches verified.", count: 188)
                                      : "Checked matching climate devices and areas.")
            }
            let result = messages.last(where: { $0.role == "tool" })
            let id = result?.toolCallID
            if id == "members", let result, let value = try? NativeJSONValue.readJSON(Data(result.content.utf8)) {
                let rows = NativeServiceEvidence.Entity.records(value)
                return .text(rows.count(where: { $0.state == "on" }) == 3 && rows.count(where: { $0.state == "off" }) == 6 ? draft ?? reply : "Missing lights.")
            }
            if id == "directory", calls.count == 1, let draft { return .text(draft) }
            if id == "state" { return .text(result?.content.contains(paired ? "19.5" : "21.6") == true ? reply : "Missing reading.") }
            let next = calls.firstIndex(where: { $0.last?.id == id }).map { $0 + 1 } ?? 0
            guard calls.indices.contains(next) else { return .text("Missing response.") }
            return NativeTaskGenerationCompletion(content: "", toolCalls: calls[next], finishReason: "tool_calls")
        }
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: "readings", tools: tools) }
        let dot = try NativeCompanionTaskPayload(assignment: question, mode: "manual", said: question).answeringInReply()
        let binding = NativeTaskAdmissionBinding(id: "selected", admissionBase: URL(string: "https://provider.test/v1")!,
                                                 enrollmentDigest: "digest", contextTokens: window.tokens)
        let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: binding)
        _ = try harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(nativeTaskEncoded(payload)), idempotencyKey: UUID().uuidString)
        let record = try await NativeTheseusSelftest.settle(harness)
        let sizes = harness.model.allRequests.map { NativeTheseusWorker.requestTokens($0, tools: tools.map(\.schema)) }
        let summaries = harness.model.allRequests.indices.filter { harness.model.allRequests[$0].last?.content.hasPrefix("Summarize the completed work") == true }
        print("  connected long companion \(window.tokens), paired \(paired), counts \(counting), state \(record.state), estimated inputs \(sizes), summaries \(summaries.map { sizes[$0] })")
        let report = try harness.result(record)["report"] as? String
        let shown = try NativeTheseusSelftest.shown(harness, record, assignment: question)
        let message = NativeTaskDelivery.resultMessage(reference: shown.reference, snapshot: shown.snapshot, scheduled: false)
        let store = NativeTheseusStateStore(database: harness.repository.database)
        guard let revision = try NativeTheseusWorker.restored(record.checkpoint).historyRevision else {
            throw NativeTaskFixture.Failure.assertion("Missing saved lookup history")
        }
        let history = try JSONDecoder().decode(NativeTheseusHistory.self, from: store.load(revision, taskID: record.id))
        let events = try store.evidence(taskID: record.id, revision: revision, range: 0..<(history.position ?? 0))
        if counting && draft != nil {
            let snapshot = try JSONDecoder().decode(NativeTaskPlainJSON.self, from: store.load(revision, taskID: record.id))
            let checkpoint = try NativeTheseusWorker.restored(record.checkpoint)
            let own = NativeServiceCounts.history([], taskID: record.id, snapshot: snapshot, checkpoint: checkpoint, store: store, tools: tools)
            let other = NativeServiceCounts.history([], taskID: UUID().uuidString, snapshot: snapshot, checkpoint: checkpoint, store: store, tools: tools)
            var separate = checkpoint
            separate.steps = (checkpoint.steps ?? []).map { row in
                var changed = row
                changed.tool = "mcp_unrelated"
                return changed
            }
            let detached = NativeServiceCounts.history([], taskID: record.id, snapshot: snapshot, checkpoint: separate, store: store, tools: tools)
            print("  recovered exact request \(own.compactMap(\.toolCallID)), separate request \(other.count), separate source \(detached.count)")
            try require(own.compactMap(\.toolCallID) == ["directory", "group", "members"] && other.isEmpty && detached.isEmpty, "Keep counts with their own request and service only")
        }
        let receipts = events.filter { $0.value.field("type") == .string("tool/result") }.compactMap {
            $0.value.field("data").field("message").field("content").arrayValue?.first?.field("text").stringValue
        }
        let saved = try receipts.map { try NativeJSONValue.readJSON(Data($0.utf8)).field("content") }
        print("  connected saved results \(receipts.map { $0.utf8.count })")
        if calls[0].first?.id == "upper" {
            let next = harness.model.allRequests.first {
                $0.last?.content.hasPrefix("Summarize the completed work") != true && $0.contains { $0.toolCallID == "lower" }
            } ?? []
            let readings = next.filter { $0.role == "tool" }
            let originals = Array(receipts.prefix(2))
            let projected = window.tokens == 32_768 ? originals.compactMap(NativeServiceResults.singleCopy) : originals
            print("  connected paired prompt \(readings.map { $0.content.utf8.count }), notes \(readings.map { $0.content.contains("stairs.") })")
            try require(readings.compactMap(\.toolCallID) == ["upper", "lower"] && readings.map(\.content) == projected &&
                        readings.first?.content.contains("An office is upstairs.") == true &&
                        readings.last?.content.contains("The main thermostat is downstairs.") == true,
                        "The next ordinary generation must receive both notes and both complete search results")
        }
        if let draft { print("  connected draft \(draft) saved \(report ?? "") shown \(message?.text ?? "")") }
        let source = tools.compactMap(\.readingSource).first ?? ""
        let prompts = try nativeTaskEncoded(harness.model.allRequests)
        let offered = try nativeTaskEncoded(tools.map(\.schema))
        try require(!source.isEmpty && prompts.range(of: Data(source.utf8)) == nil && offered.range(of: Data(source.utf8)) == nil &&
                    report?.contains(source) == false && message?.text.contains(source) == false, "Keep service bindings private")
        try require(report == reply && message?.text.hasSuffix(reply) == true &&
                    saved == expected && (!counting || summaries.count == (window.tokens == 32_768 ? 2 : 0)) &&
                    harness.model.allRequests.first?.first?.content.contains(NativeServiceEvidence.selectionGuidance) == true &&
                    harness.model.allOffered.allSatisfy { $0.count == 76 } &&
                    sizes.allSatisfy { $0 <= window.tokens - NativeTheseusWorker.defaultOutputTokens(contextTokens: window.tokens) },
                    "The companion receives the last reading and saves and delivers one verified answer")
    }
}
