import Foundation

@MainActor
enum NativeServiceContextSelftest {
    typealias Fixture = NativeToolEvalHomeAssistant
    typealias Calls = NativeToolNamesSelftest
    static let require = NativeTaskFixture.require
    static let office = "What temperature does the office thermostat show right now?"
    static let house = "What about the one for the rest of the house?"
    static let kitchen = "Are the kitchen lights on?"
    static let serviceName = "Building directory"
    static let read = "get_state"
    static let find = "lookup_channel_2"
    static let write = "set_channel"
    static let current = "The main thermostat is set to heat and currently reads 19.5 °C."
    static let invented = "The other two controllers are probably enclosure heaters."
    static let instructions = String(repeating: "a", count: 4_026)

    static func catalog() -> [NativeMCPDiscoveredTool] {
        let text = "Use a key from the directory for this value. Leave it out if unknown. A missing value is not a reading. "
        return (0..<76).map { index in
            let name = index == 0 ? read : index == 1 ? write : "lookup_channel_\(index)"
            let purpose = index == 0 ? "Read current device states." : index == 1 ? "Change a device channel." : "Look up channel \(index)."
            var properties: [String: NativeJSONValue] = [:]
            let count = index < 5 ? 30 : index == 5 ? 3 : 6
            for n in 0..<count {
                let key = n == 0 ? "entity_id" : n == 1 ? "description" : "selection_\(n)"
                var fields: [String: NativeJSONValue] = ["title": .string(key), "description": .string(text + text)]
                if n == 0 {
                    fields["type"] = .string("string")
                    fields["minLength"] = .number(1)
                } else if n <= 3 || (n == 4 && index < 20) {
                    fields["anyOf"] = .array([Fixture.string, .object(["type": .string("null")])])
                    fields["default"] = .null
                } else if n == 5 || n == 6 {
                    fields["anyOf"] = .array([Fixture.strings, .object(["type": .string("null")])])
                } else {
                    fields["type"] = .string("string")
                    if index < 5 { fields["enum"] = .array([.string("low"), .string("high")]) }
                }
                properties[key] = .object(fields)
            }
            return Fixture.tool(name, purpose + "\n\n" + String(repeating: text, count: 18),
                                Fixture.schema(properties, required: ["entity_id"]), read: index != 1)
        }
    }

    nonisolated static func response(_ arguments: [String: NativeJSONValue]) -> NativeJSONValue {
        switch arguments["entity_id"]?.stringValue {
        case "climate.office":
            return Fixture.text(#"{"data":{"entity_id":"climate.office","state":"heat","attributes":{"friendly_name":"Office","current_temperature":21,"temperature":18,"temperature_unit":"°C"}}}"#)
        case "climate":
            return Fixture.text(#"{"entities":[{"entity_id":"climate.office","attributes":{"current_temperature":21,"temperature_unit":"°C"}},{"entity_id":"climate.main","friendly_name":"Main thermostat"}],"details":"\#(String(repeating: "x", count: 3_900))"}"#)
        case "climate.main":
            return Fixture.text(#"""
                {"data":{"states":{
                "climate.main":{"state":"heat","attributes":{"friendly_name":"Main thermostat","current_temperature":19.5,"temperature":18,"temperature_unit":"°C"}},
                "climate.first":{"state":"idle","attributes":{"friendly_name":"Controller A"}},
                "climate.second":{"state":"idle","attributes":{"friendly_name":"Controller B"}}}},"details":"\#(String(repeating: "x", count: 8_500))"}
                """#)
        case "light.kitchen":
            let members = (1...9).map { "light.kitchen_\($0)" }
            let lamps = members.enumerated().map { i, id in
                NativeJSONValue.object(["entity_id": .string(id), "state": .string(i < 3 ? "on" : "off")])
            }
            let group = NativeJSONValue.object(["entity_id": .string("light.kitchen"), "state": .string("on"),
                                                 "member_entity_ids": .array(members.map(NativeJSONValue.string))])
            let data = NativeJSONValue.object(["entities": .array([group] + lamps)])
            return Fixture.text((try? NativeToolLoop.serializedResult(data)) ?? "")
        default:
            return Fixture.text("Unavailable", failed: true)
        }
    }

    static func run() async throws {
        try await readingContext()
        try await selection()
        try await directoryReadings()
        try await projectedReadings()
        try await readingSource()
        try await serviceAnswers()
        try await longRead()
        let records = catalog()
        let server = try NativeMCPServerConfiguration(id: Fixture.serverID, name: serviceName, endpoint: Fixture.endpoint,
            readTools: Set(records.map(\.name)).subtracting([write]), actTools: [write], scopes: ["focused", IntegrationsText.ownWorkScope])
        let connection = NativeToolEvalHomeConnection(tools: records) { _, arguments in response(arguments) }
        let manager = NativeMCPManager(servers: [server], enabled: Set(records.map { server.toolID($0.name) }), factory: { _ in connection })
        await manager.connect(server.id)
        let direct = manager.authority.definitions(scope: "focused")
        let delegated = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let schemas = direct.map(\.schema)
        let original = direct.map { NativeToolSchema(name: $0.name, description: $0.description, parameters: $0.parameters) }
        try require(direct.count == 76 && delegated.map(\.schema) == schemas && original.map(\.name) == schemas.map(\.name),
                    "Both requests retain every distinct service tool")
        let window = NativeModelWindow.ceiling(32_768)
        let messages = [NativeChatMessage(role: "system", content: instructions), NativeChatMessage(role: "user", content: office)]
        let before = NativeChatBudget.measure(messages, schemas: original, window: window, outputTokens: nil)
        let after = NativeChatBudget.measure(messages, schemas: schemas, window: window, outputTokens: nil)
        do {
            _ = try NativeHistoryFit.prepare(messages, required: [], rules: 0) {
                NativeChatBudget.measure($0, schemas: original, window: window, outputTokens: nil)
            }
            throw NativeTaskFixture.Failure.assertion("A full catalog cannot fit the configured window")
        } catch NativeChatClient.ClientError.server(let reason) {
            try require(reason == NativeHistoryFit.tooLarge, "Reproduce the required messages failure before the first read")
        }
        let worker = [NativeTaskGenerationMessage(role: "system", content: messages[0].content),
                      NativeTaskGenerationMessage(role: "user", content: String(repeating: "b", count: 442))]
        let reserve = NativeTheseusWorker.defaultOutputTokens(contextTokens: window.tokens)
        let previous = NativeTheseusWorker.requestTokens(worker, tools: original)
        let proposed = NativeTheseusWorker.requestTokens(worker, tools: schemas)
        let wire = try [original, schemas].map { try JSONSerialization.data(withJSONObject: $0.map(\.requestObject), options: [.withoutEscapingSlashes]).count }
        print("  connected Chat Completions tool array, bytes \(wire[0]) to \(wire[1])")
        print("  connected request, required bytes \(before.used - before.tools), tool bytes \(before.tools) to \(after.tools), room \(before.room ?? 0), packaged \(try nativeTaskEncoded(original).count) to \(try nativeTaskEncoded(schemas).count), delegated estimate \(previous) to \(proposed) of \(window.tokens - reserve)")
        try require(before.over && !after.over && previous > window.tokens - reserve && proposed < window.tokens - reserve,
                    "The full catalog exceeds both small windows and all the same calls now fit")
        guard let lookup = direct.first(where: { $0.id == server.toolID(read) }),
              let change = direct.first(where: { $0.id == server.toolID(write) }) else {
            throw NativeTaskFixture.Failure.assertion("Missing connected tools")
        }
        let fields = lookup.schema.parameters.field("properties")
        try require(lookup.schema.description.contains("Read current device states") && change.schema.description.contains("Change a device channel")
                    && fields.field("description").field("type").arrayValue == [.string("string"), .string("null")]
                    && fields.field("entity_id").field("minLength") == .number(1)
                    && lookup.parameters == records[0].inputSchema && change.parameters == records[1].inputSchema,
                    "Keep purpose, constraints and user fields while validating against the original")
        let arguments = try lookup.validatedArguments(#"{"entity_id":"light.kitchen","description":null}"#)
        try require(arguments["description"] == .null &&
                    (try? lookup.validatedArguments(#"{"entity_id":""}"#)) == nil &&
                    (try? lookup.validatedArguments(#"{"entity_id":"light.kitchen","selection_8":"medium"}"#)) == nil &&
                    (try? lookup.validatedArguments(#"{"entity_id":"light.kitchen","extra":true}"#)) == nil,
                    "Keep nullable inputs and reject invalid or extra values")
        try require(change.effect == .write && change.action == .serviceChanges &&
                    ChatStore.ruled(change, rules: NativeRuleSource(), store: nil, conversationID: "c", requestText: "").confirmationFor?(arguments) == true,
                    "The existing rules still require approval for a change")
        let (small, _) = try await NativeServiceEvidenceSelftest.service("{}")
        try require(small.authority.definitions(scope: "focused").allSatisfy { $0.schema.description == $0.description && $0.schema.parameters == $0.parameters },
                    "Keep the full descriptions when the service fits")
        try claims(lookup)
        for setting in [window, .reported(1_048_576)] {
            try await chat(direct, window: setting)
            try await companion(delegated, window: setting)
        }
        try require(connection.count(read) == 16 && connection.count(find) == 4 && connection.count(write) == 0,
                    "Each question makes one state read, each house follow-up also finds the thermostat, and nothing changes")
    }

    static let questions = [(office, "climate.office", "The office reads 21 °C."),
                            (house, "climate.main", current),
                            (kitchen, "light.kitchen", "Three lights are on and six are off."),
                            (kitchen, "light.kitchen", "Three lights are on and six are off.")]

    static func chat(_ definitions: [NativeToolDefinition], window: NativeModelWindow) async throws {
        var history: [NativeChatMessage] = []
        for (index, item) in questions.enumerated() {
            let (question, id, answer) = item
            if index == 3 { history = [] }
            history.append(NativeChatMessage(role: "user", content: question))
            let draft = question == house ? answer + " " + invented : answer
            var rounds = [Calls.step([("lookup", read, #"{"entity_id":"\#(id)"}"#)]), Calls.say(draft)]
            if question == house { rounds.insert(Calls.step([("find", find, #"{"entity_id":"climate"}"#)]), at: 0) }
            let transport = ScriptedNativeToolTransport(rounds: rounds)
            let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: definitions),
                                      window: { window }, promise: NativeCompanionPromiseCheck(assignment: question, judge: { _ in "no" }))
                .preserving([]) { _ in }
            var last: NativeToolTurnSnapshot?
            for try await update in loop.stream(messages: [NativeChatMessage(role: "system", content: instructions)] + history,
                                                model: "fixture", enabledToolIDs: Set(definitions.map(\.id))) { last = update }
            try require(last?.content == answer && last?.activities.count == rounds.count - 1 && last?.activities.last?.result?.contains(id) == true &&
                        transport.schemas.count == rounds.count && transport.schemas.allSatisfy { $0.count == 76 },
                        "Chat retains the verified reading and original receipt for \(question) at \(window.tokens): \(last?.content ?? "")")
            history.append(NativeChatMessage(role: "assistant", content: answer))
        }
    }

    static func companion(_ definitions: [NativeToolDefinition], window: NativeModelWindow) async throws {
        let name = NativeToolNames.offered(service: serviceName, tool: read)
        let directory = NativeToolNames.offered(service: serviceName, tool: find)
        for (question, id, answer) in questions {
            let draft = question == house ? answer + " " + invented : answer
            let locate = question == house
            var harness = try NativeCompanionHarness(rules: [:]) { messages in
                let results = messages.filter { $0.role == "tool" }
                if messages.last?.content.hasPrefix("Summarize the completed work") == true {
                    return .text(results.first?.content.contains("21") == true ? "Office 21 °C. Found the main thermostat." : "Missing reading.")
                }
                if locate && results.isEmpty {
                    return NativeCompanionScriptedModel.call(directory, #"{"entity_id":"climate"}"#, id: "directory")
                }
                if results.last?.content.contains(id) == true && (!locate || results.last?.content.contains("19.5") == true) { return .text(draft) }
                return NativeCompanionScriptedModel.call(name, #"{"entity_id":"\#(id)"}"#)
            }
            harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: "readings", tools: definitions) }
            let assignment = question == house ? question + "\nThe previous question was about the office thermostat." : question
            let dot = try NativeCompanionTaskPayload(assignment: assignment, mode: "manual", said: question).answeringInReply()
            let binding = NativeTaskAdmissionBinding(id: "selected", admissionBase: URL(string: "https://provider.test/v1")!,
                                                     enrollmentDigest: "digest", contextTokens: window.tokens)
            let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: binding)
            _ = try harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(nativeTaskEncoded(payload)), idempotencyKey: UUID().uuidString)
            let record = try await NativeTheseusSelftest.settle(harness)
            let report = try harness.result(record)["report"] as? String
            let shown = try NativeTheseusSelftest.shown(harness, record, assignment: assignment)
            let delivered = NativeTaskDelivery.resultMessage(reference: shown.reference, snapshot: shown.snapshot, scheduled: false)
            let compacted = harness.model.allRequests.contains { $0.last?.content.hasPrefix("Summarize the completed work") == true }
            try require(report == answer && delivered?.text.hasSuffix(answer) == true
                        && harness.model.allOffered.count == (locate ? (compacted ? 4 : 3) : 2)
                        && harness.model.allOffered.allSatisfy { $0.count == definitions.count },
                        "The companion saves and delivers the verified reading for \(question) at \(window.tokens): \(report ?? "") / \(delivered?.text ?? "")")
            if locate {
                let final = harness.model.allRequests.last ?? []
                let results = harness.model.allRequests.flatMap { $0 }.filter { $0.role == "tool" }
                let resultBytes = Set(results.map(\.content)).map { $0.utf8.count }.sorted()
                let sizes = harness.model.allRequests.map { NativeTheseusWorker.requestTokens($0, tools: definitions.map(\.schema)) }
                print("  connected companion \(window.tokens), reads \(resultBytes), compaction \(compacted), estimated inputs \(sizes)")
                try require(resultBytes.count == 2 && resultBytes.reduce(0, +) >= 12_944 &&
                            sizes.allSatisfy { $0 <= window.tokens - NativeTheseusWorker.defaultOutputTokens(contextTokens: window.tokens) } &&
                            final.contains { $0.role == "tool" && $0.content.contains("19.5") } &&
                            final.contains { $0.content.contains(compacted ? "Office 21 °C" : "climate.office") },
                            "Both reads fit and the direct reading survives any history summary")
            }
        }
    }

    static func claims(_ lookup: NativeToolDefinition) throws {
        var display = NativeServiceDisplay()
        let directory = try NativeJSONValue.readJSON(Data(#"""
            {"entities":[
              {"entity_id":"climate.control","state":"heat","attributes":{"friendly_name":"Alpha Controller A","current_temperature":71,"temperature_unit":"°F"}},
              {"entity_id":"climate.other","state":"heat","attributes":{"friendly_name":"Alpha Controller B","current_temperature":72,"temperature_unit":"°F"}}
            ]}
            """#.utf8))
        for entity in NativeServiceEvidence.Entity.records(directory) { display.observe(entity) }
        let unsupported = #"The other devices aren’t house thermostats: the two "Alpha" controllers (71 °F and 72 °F) are enclosure/reptile heaters, and the rest are fans."#
        let mixed = display.shown(current + "\n\n" + unsupported, activities: [])
        try require(mixed == current + "\n\n" + unsupported.replacingOccurrences(of: "are enclosure/reptile heaters", with: "appear in the readings"),
                    "Keep verified readings without guessing what a controller operates")
        let text = try NativeToolLoop.serializedResult(directory)
        let envelope = NativeJSONValue.object(["content": .object(["structuredContent": directory, "content": Fixture.text(text).field("content")])])
        let call = NativeChatToolCall(id: "lookup", name: lookup.name, arguments: #"{"entity_id":"climate.control"}"#)
        let pair: [NativeTaskGenerationMessage] = [.init(role: "assistant", content: "", toolCalls: [call]),
                                                   .init(role: "tool", content: try NativeToolLoop.serializedResult(envelope), toolCallID: call.id)]
        let seen = NativeServiceDisplay.received(request: house, messages: pair, tools: [lookup])
        try require(seen?.shown(current + "\n\n" + unsupported, activities: []) == mixed,
                    "Check a service listing that supplies the same reading as structured data and text")
        let uncertain = "I couldn’t confirm what those controllers heat."
        let literal = "~~~\n\(invented)\n~~~"
        try require(display.shown(current + " Alpha Controller A powers the aquarium pump.", activities: []) == current
                    && display.shown(uncertain, activities: []) == uncertain && display.shown(literal, activities: []) == literal,
                    "Keep honest uncertainty and code intact while excluding other unsupported uses")
        let explicit = try NativeJSONValue.readJSON(Data(#"{"entity_id":"climate.control","state":"heat","attributes":{"friendly_name":"Controller A","current_temperature":68,"temperature_unit":"°F","controlled_device":"aquarium pump"}}"#.utf8))
        for entity in NativeServiceEvidence.Entity.records(explicit) { display.observe(entity) }
        let supported = "Controller A powers the aquarium pump."
        try require(display.shown(supported, activities: []) == supported, "Keep a purpose the service explicitly reports")
        let separate = try NativeJSONValue.readJSON(Data(#"""
            {"states":{
              "climate.other":{"attributes":{"friendly_name":"Controller B","current_temperature":75,"temperature_unit":"°F","controlled_device":"boiler"}},
              "climate.office":{"attributes":{"friendly_name":"Office"}}
            }}
            """#.utf8))
        for entity in NativeServiceEvidence.Entity.records(separate) { display.observe(entity) }
        let both = "Controller A controls the aquarium pump and Controller B controls the boiler."
        let swapped = "Controller A controls the boiler and Controller B controls the aquarium pump."
        let negative = display.shown(swapped, activities: [])
        try require(display.shown(both, activities: []) == both && !negative.contains("boiler") && !negative.contains("aquarium"),
                    "Associate each device with its own purpose in a combined sentence")
        let measured = "The two controllers (68 °F, 75 °F) are reptile heaters."
        try require(display.shown(measured, activities: []) == "The two controllers (68 °F, 75 °F) appear in the readings.",
                    "A list of readings supplies no evidence of what the equipment heats")
        for temperatures in ["(68 °F, 75 °F)", "(68.0 °F and 75.0 °F)", "at 68 °F and 75 °F"] {
            let after = "The two controllers are reptile heaters \(temperatures)."
            try require(display.shown(after, activities: []) == "The two controllers appear in the readings \(temperatures).",
                        "Keep the temperatures even when they follow the unsupported use")
        }
        let independent = "The main thermostat reads 19.5 °C and "
        try require(display.shown(independent + "Controller A controls the boiler.", activities: []) == independent + "Controller A appears in the readings." &&
                    display.shown(independent + "Controller B (68 °F) controls the aquarium pump.", activities: []) == independent + "I couldn’t verify those controller details.",
                    "The independent temperature is not part of a later equipment claim")
        let subjects = ["Controller A and Controller B", "Controller B and Controller A",
                        "Controller A (68 °F) and Controller B", "Controller A and Controller B (75 °F)",
                        "Controller A (68 °F) and Controller B (75 °F)", "Controller B (75 °F) and Controller A (68 °F)",
                        "Controller A (68 °F)   and    Controller B (75 °F)"]
        for subject in subjects {
            for purpose in ["boiler", "aquarium pump"] {
                let shared = "\(subject) control the \(purpose)."
                try require(display.shown(shared, activities: []) == "\(subject) appear in the readings.",
                            "A joint claim needs evidence for both named controllers")
            }
        }
        let measuredFacts = "Controller A (68 °F) controls the aquarium pump and Controller B (75 °F) controls the boiler."
        try require(display.shown(measuredFacts, activities: []) == measuredFacts, "Confirm measured subjects in separate clauses")
        let missing = "Controller C (68 °F) and Controller B (75 °F) control the boiler."
        try require(display.shown(missing, activities: []) == "Controller B reads 75 °F. I couldn’t verify the other controller details.",
                    "Keep the verified reading without asserting that an absent controller was seen")
        for invalid in ["Controller A (75 °F) and Controller B control the boiler.",
                        "Controller A and Controller B (68 °F) control the boiler.",
                        "Controller A (75 °F) and Controller B (68 °F) control the boiler.",
                        "The two controllers are reptile heaters (68.2 °F and 75.8 °F)."] {
            try require(display.shown(invalid, activities: []) == "I couldn’t verify those controller details.",
                        "A replacement cannot confirm mismatched or undocumented measurements")
        }
        let matching = try NativeJSONValue.readJSON(Data(#"{"entity_id":"climate.other","attributes":{"friendly_name":"Controller B","current_temperature":75,"temperature_unit":"°F","controlled_device":"aquarium pump"}}"#.utf8))
        for entity in NativeServiceEvidence.Entity.records(matching) { display.observe(entity) }
        for subject in subjects {
            let joint = "\(subject) control the aquarium pump."
            try require(display.shown(joint, activities: []) == joint, "Keep a jointly confirmed use")
        }
        let location = try NativeJSONValue.readJSON(Data(#"{"entity_id":"climate.main","state":"heat","attributes":{"friendly_name":"Main thermostat for the rest of the house"}}"#.utf8))
        for entity in NativeServiceEvidence.Entity.records(location) { display.observe(entity) }
        let quoted = "You asked, “Are these controllers for the greenhouse?” You said, \"The controllers are aquarium heaters.\""
        for sentence in ["The main thermostat is for the rest of the house.", quoted,
                         "The office forecast is for rain.", current, "The thermostat is in heat mode with a target of 19.5 °C.",
                         "The weather forecast is for showers.", "The main thermostat is set to heat, but the forecast is for rain.",
                         "The controllers are idle.", "The fans are for ventilation."] {
            try require(display.shown(sentence, activities: []) == sentence, "Keep grounded readings and unrelated text: \(sentence)")
        }
        let qualified = "I don’t know about the garage, but the two controllers are storage heaters."
        try require(display.shown(qualified, activities: []) == "I don’t know about the garage, but the two controllers appear in the readings.",
                    "Uncertainty about another subject does not support a later guess")
    }
}
