import Foundation

extension NativeServiceContextSelftest {
    static func serviceAnswers() async throws {
        var catalog = longerCatalog()
        var fields = catalog[2].inputSchema.field("properties").objectValue ?? [:]
        fields["area_filter"] = Fixture.string
        catalog[2] = Fixture.tool(search, catalog[2].description, Fixture.schema(fields, required: []), read: true)
        let server = try NativeMCPServerConfiguration(id: Fixture.serverID, name: serviceName, endpoint: Fixture.endpoint,
            readTools: Set(catalog.map(\.name)).subtracting([write]), actTools: [write], scopes: ["focused", IntegrationsText.ownWorkScope])
        let units = (1...9).map { "light.kitchen_\($0)" }
        let rows = (["light.kitchen_center"] + units).enumerated().map { index, id in
            NativeJSONValue.object(["entity_id": .string(id), "domain": .string("light"), "state": .string("off"),
                                    "friendly_name": .string("Kitchen \(index)"), "name": .string("Kitchen \(index)")])
        }
        let directory = try response(["entities": .array(rows)], bytes: 1800, envelope: 4050)
        let narrower = try response(["entities": .array(Array(rows.dropFirst()))], bytes: 1500, envelope: 3400)
        var group = rows[0].objectValue ?? [:]
        group["member_entity_ids"] = .array(units.map(NativeJSONValue.string))
        let grouped = try response(["entities": .array([.object(group)] + rows.dropFirst())], bytes: 1900, envelope: 4200)
        var missing = rows[1].objectValue ?? [:]
        missing["state"] = .string("unavailable")
        let partial = try response(["entities": .array([.object(missing), rows[2]])], bytes: 300, envelope: 900)
        let climate = try NativeJSONValue.readJSON(Data(#"""
            {"structuredContent":{"data":{"states":{
                "climate.office":{"attributes":{"friendly_name":"Office","current_temperature":21.6,"temperature_unit":"°C"}},
                "climate.second":{"attributes":{"friendly_name":"Office A","current_temperature":68.5,"temperature":74,"temperature_unit":"°F"}}
            }}}}
            """#.utf8))
        let connection = NativeToolEvalHomeConnection(tools: catalog) { name, fields in
            if name == "list_floors_areas" { return Fixture.text("Kitchen is downstairs.") }
            if name == "get_state", fields["entity_id"] == .string("climate.office") { return climate }
            if name == "get_state", fields["entity_id"] == .string("light.kitchen_center") { return grouped }
            if name == "get_state", fields["entity_id"] == .string("light.kitchen") { return response(fields) }
            if name == "search" {
                if fields["query"] == .string("subset") { return partial }
                return fields["area_filter"] == .string("kitchen") ? narrower : directory
            }
            return Fixture.text("No reading", failed: true)
        }
        let manager = NativeMCPManager(servers: [server], enabled: Set(catalog.map { server.toolID($0.name) }), factory: { _ in connection })
        await manager.connect(server.id)
        let direct = manager.authority.definitions(scope: "focused")
        let delegated = manager.authority.definitions(scope: IntegrationsText.ownWorkScope)
        let list = NativeChatToolCall(id: "directory", name: search, arguments: #"{"domain_filter":"light","query":"kitchen"}"#)
        let room = NativeChatToolCall(id: "state", name: read, arguments: #"{"entity_id":"climate.office"}"#)
        let members = NativeChatToolCall(id: "narrow", name: search, arguments: #"{"domain_filter":"light","area_filter":"kitchen"}"#)
        let confirmed = NativeChatToolCall(id: "details", name: read, arguments: #"{"entity_id":"light.kitchen_center"}"#)
        let mixed = NativeChatToolCall(id: "split", name: read, arguments: #"{"entity_id":"light.kitchen"}"#)
        let subset = NativeChatToolCall(id: "subset", name: search, arguments: #"{"domain_filter":"light","query":"subset"}"#)
        let invalid = NativeChatToolCall(id: "invalid", name: search, arguments: #"{"domain_filter":"light","include_state":true}"#)
        let failed = NativeChatToolCall(id: "failed", name: read, arguments: #"{"entity_id":"light.unknown"}"#)
        let path = [[list, NativeChatToolCall(id: "areas", name: areas, arguments: "{}")], [invalid], [failed], [members]]
        let noChanges = "Nothing was changed on this read-only check."
        let state = "No, the kitchen lights are all off. Every one of the 9 light entities in the kitchen is off."
        let reading = "There’s also a second climate entity Office A showing 68.5°F, that appears to be a separate aquarium controller rather than the room thermostat."
        let other = "There’s also a separate Office A device reading 68.5 °F, but that appears to be for the office’s aquarium rather than the room."
        let ordinary = "I found 10 kitchen lights (Kitchen 0, Kitchen 1 and others) and every one is currently off."
        let companion = "All ten lights in the kitchen (including Kitchen 1 and Kitchen 2) are currently off."
        let small = NativeModelWindow.ceiling(32_768)
        let automatic = NativeModelWindow.reported(1_048_576)
        let chatLights = try await singleRead(direct, window: small, request: kitchen, call: list, draft: ordinary, result: directory)
        let reportLights = try await readReport(delegated, window: small, request: kitchen, path: [[list]], draft: companion)
        let chatClimate = try await singleRead(direct, window: automatic, request: office, call: room, draft: observation + " " + reading, result: climate)
        let reportClimate = try await readReport(delegated, window: automatic, request: office, path: [[room]], draft: observation + " " + other)
        let listOfStates = (1...9).map { "Kitchen \($0) is off." }.joined(separator: "\n")
        let report = try await readReport(delegated, window: small, request: kitchen, path: path,
                                          draft: [state, listOfStates, noChanges].joined(separator: "\n\n"))
        print("  connected all off \(chatLights) | \(reportLights)")
        print("  connected controller \(chatClimate) | \(reportClimate)")
        print("  connected mixed lookups \(report)")
        for line in [chatLights, reportLights] {
            try require(line.contains("matching entries") && line.contains("off") && line.contains("group") &&
                        line.contains("Kitchen 1"), "Keep the all-off finding without claiming a physical count from search matches")
        }
        for line in [chatClimate, reportClimate] {
            try require(line.contains(observation) && line.contains("68.5") && !line.contains("aquarium") && !line.contains("appears"),
                        "Keep each observed temperature without attributing an unsupported use")
        }
        try require(report.contains("All 10 matching entries are off.") && report.contains("Not run: Search in ") &&
                    report.contains(noChanges) && !report.contains("turned on"),
                    "Keep the answer from successful reads alongside the unavailable lookup")
        let physical = try await singleRead(direct, window: small, request: kitchen, call: confirmed, draft: ordinary, result: grouped)
        let verified = try await readReport(delegated, window: automatic, request: kitchen, path: [[confirmed]], draft: companion)
        try require(physical.contains("9 kitchen lights") && physical.contains("every one is currently off") &&
                    verified.contains("nine lights in the kitchen") && verified.contains("currently off"),
                    "Count actual members even when a group has the same state")
        let doubt = try await readReport(delegated, window: small, request: kitchen, path: path,
                                         draft: "Nothing was changed. I couldn't verify whether the kitchen lights are on.")
        let porch = "Are the porch lights on?"
        let wrongRoom = "All ten lights in the porch are off."
        let away = try await singleRead(direct, window: small, request: porch, call: confirmed, draft: wrongRoom, result: grouped)
        let awayReport = try await readReport(delegated, window: small, request: porch, path: [[confirmed]], draft: wrongRoom)
        let pronounFree = "Office A at 68.5°F appears to be an aquarium controller."
        let second = try await singleRead(direct, window: automatic, request: office, call: room, draft: observation + " " + pronounFree, result: climate)
        let secondReport = try await readReport(delegated, window: automatic, request: office, path: [[room]], draft: observation + " " + pronounFree)
        print("  connected uncertainty \(doubt) other room \(away) | \(awayReport) members \(physical) | \(verified) role \(second) | \(secondReport)")
        try require(doubt.contains("All 10 matching entries are off.") && doubt.contains("Not run: Search in ") && !doubt.contains("whether"),
                    "Uncertainty about the requested state cannot replace a verified reading")
        try require([away, awayReport].allSatisfy { $0 == "I couldn’t verify the porch count." }, "Do not apply kitchen membership to a porch total")
        try require(physical.contains("Kitchen 1") && !physical.contains("Kitchen 0"), "Only list actual members in a corrected count")
        try require([second, secondReport].allSatisfy { $0.contains(observation) && $0.contains("68.5°F") && !$0.contains("aquarium") },
                    "Keep the reading without a speculative purpose whether or not a pronoun follows the value")
        let followUp = kitchen + " Check Home Assistant now. Give just the count of individual lights that are on and off. One sentence, no device IDs. Read only."
        let bothRooms = kitchen + " " + porch
        let stale = "Nothing was changed. The kitchen lights are on."
        var directoryCounts = NativeServiceCounts()
        var groupCounts = NativeServiceCounts()
        for row in NativeServiceEvidence.Entity.records(directory) { directoryCounts.observe(row, source: "directory") }
        for row in NativeServiceEvidence.Entity.records(grouped) { groupCounts.observe(row, source: "directory") }
        print("  connected count instruction \(directoryCounts.status(for: followUp)?.text ?? "missing") grouped \(groupCounts.status(for: followUp)?.text ?? "missing")")
        print("  connected inconsistent \(directoryCounts.status(for: kitchen)?.includingAnswer(stale) ?? "missing") second room \(groupCounts.checked(wrongRoom, request: bothRooms))")
        let mismatch = try await readReport(delegated, window: small, request: kitchen, path: path, draft: stale)
        let both = try await singleRead(direct, window: small, request: bothRooms, call: confirmed, draft: wrongRoom, result: grouped)
        let bothReport = try await readReport(delegated, window: small, request: bothRooms, path: [[confirmed]], draft: wrongRoom)
        let groupedCount = try await readReport(delegated, window: small, request: followUp, path: [[confirmed], [invalid]], draft: noChanges)
        let listedCount = try await readReport(delegated, window: small, request: followUp, path: path, draft: noChanges)
        try require(listedCount.contains("All 10 matching entries are off.") && groupedCount.contains("All 9 individual lights are off.") &&
                    [listedCount, groupedCount].allSatisfy { $0.contains("Not run: Search in ") },
                    "A follow-up count instruction applies to the preceding question")
        try require(mismatch.contains("All 10 matching entries are off.") && mismatch.contains("Nothing was changed.") &&
                    !mismatch.contains("lights are on") && mismatch.contains("Not run: Search in "),
                    "A contradictory state cannot remain alongside the verified answer")
        try require(both == away && bothReport == awayReport, "When two rooms are named, evidence stays with its own room")
        let combined = "All ten kitchen lights are off. " + wrongRoom
        try require(groupCounts.checked(combined, request: bothRooms) == "All nine kitchen lights are off. I couldn’t verify the porch count.",
                    "Keep the verified room while qualifying the other")
        let entities = "All 10 light entities in the kitchen are currently off."
        let labeled = "All ten lights in the kitchen (including the group) are off."
        for draft in [entities, labeled] {
            let preserved = try await singleRead(direct, window: automatic, request: kitchen, call: confirmed, draft: draft, result: grouped)
            try require(preserved == draft, "Keep a total expressly counting the group")
        }
        let unavailable = try await readReport(delegated, window: small, request: kitchen, path: [[invalid], [failed]], draft: state + " " + noChanges)
        try require(!unavailable.contains("off") && unavailable.contains("Not run"), "A failed lookup cannot supply a state")
        let some = try await readReport(delegated, window: small, request: kitchen, path: [[subset], [invalid]], draft: state + " " + noChanges)
        try require(some.contains("1 is off") && some.contains("verify the rest") && !some.contains("All"),
                    "Keep a partial reading without assuming the missing state")
        let incomplete = try await readReport(delegated, window: small, request: kitchen, path: [[subset], [invalid]],
                                              draft: "Nothing was changed. All kitchen lights are off.")
        let incorrect = try await readReport(delegated, window: small, request: kitchen, path: path,
                                             draft: "Nothing was changed. All ten kitchen lights are on.")
        let split = try await readReport(delegated, window: small, request: kitchen, path: [[mixed], [invalid]],
                                        draft: "Nothing was changed. All 9 kitchen lights are on. The porch light is on.")
        try require(incomplete.contains("1 is off") && incomplete.contains("verify the rest") && !incomplete.contains("All kitchen"),
                    "Do not state that every light has a known reading when one is missing")
        try require(incorrect.contains("All 10 matching entries are off.") && !incorrect.contains("lights are on"),
                    "A numbered assertion cannot reverse the known state")
        try require(split.contains("3 are on and 6 are off") && split.contains("The porch light is on.") && !split.contains("lights are on"),
                    "Do not present a mixed reading as unanimous or discard a different room's reading")
        try require([incomplete, incorrect, split].allSatisfy { $0.contains("Nothing was changed.") && $0.contains("Not run: Search in ") },
                    "Keep independent clauses and notices next to every corrected answer")
        let summary = directoryCounts.status(for: kitchen)
        let correct = "All 10 matching entries are off. I couldn’t verify which entries were groups."
        let independent = "The porch light is on."
        for conflicting in ["All ten kitchen lights are on as of 8:30 AM.", "Three kitchen lights are off.", "9 on, 1 off.", "The kitchen lights are switched on.",
                            "All kitchen lights have been on since 8:30 AM.",
                            "As of 8:30 AM, every light in the kitchen is on.", "I found nine matching entries in the kitchen."] {
            try require(summary?.includingAnswer(conflicting) == correct, "Use only the verified aggregate and no invented time")
        }
        for combination in ["The kitchen lights are on, but the porch light is on.", "The porch light is on and the kitchen lights are on.",
                            "The porch light is on. The kitchen lights are on."] {
            try require(summary?.includingAnswer(combination) == correct + "\n\n" + independent,
                        "Keep independent observations in the same sentence or a separate one")
        }
        for kept in ["Kitchen 4 is off.", "Porch 4 is on.", "Kitchen light 4 is on.", "The lights are on in the porch.",
                     "The timer at 9 is off.", "The lookup failed.", "I couldn't turn off the lights."] {
            try require(summary?.includingAnswer(kept).contains(kept) == true, "An independent reading or failed change remains distinct")
        }
        for draft in ["Kitchen 4 is on.", "Kitchen 4 is off."] {
            let named = try await readReport(delegated, window: small, request: kitchen, path: path,
                                             draft: "Nothing was changed. " + draft + " Porch 4 is on.")
            try require(named.contains(correct) && named.contains("Kitchen 4 is off.") && !named.contains("Kitchen 4 is on.") &&
                        named.contains("Porch 4 is on.") && named.contains("Not run: Search in "),
                        "Keep exact numbered names with their verified state and preserve independent readings")
        }
        for join in [". A", ", but a", " and a"] {
            let failure = try await readReport(delegated, window: small, request: kitchen, path: path,
                                               draft: "Nothing was changed. The kitchen lights are off" + join + " separate state lookup failed.")
            try require(failure.contains(correct) && failure.contains("A separate state lookup failed.") &&
                        failure.contains("Nothing was changed.") && failure.contains("Not run: Search in "),
                        "A failed reading remains visible next to a separate successful reading and an invalid request")
        }
        let unrelated = try await readReport(delegated, window: small, request: "Are the porch lights on?",
                                            path: [[confirmed], [invalid]], draft: state + " " + noChanges)
        try require(!unrelated.contains("off") && !unrelated.contains("Kitchen"), "Readings from another area do not answer the question")
        let separate = try await readReport(delegated, window: small, request: kitchen + " Switch on the porch light.",
                                            path: [[confirmed], [invalid]], draft: state + " I switched the porch light on.", change: true)
        try require(separate.contains("All 9 individual lights are off.") && !separate.contains("I switched"),
                    "Do not infer a successful change from a separate reading")
        let reversed = groupCounts.status(for: "Switch on the porch light. " + kitchen)
        let unrelatedState = "The timer at 9 is off."
        let coverage = reversed?.includingAnswer(unrelatedState)
        try require(coverage?.contains("9 individual lights are off") == true && coverage?.contains(unrelatedState) == true,
                    "A separate status in the reply cannot substitute for the requested light reading")
        var supported = NativeServiceDisplay()
        let purpose = try NativeJSONValue.readJSON(Data(#"""
            {"entity_id":"climate.second","attributes":{"friendly_name":"Office A","current_temperature":68.5,"temperature_unit":"°F","purpose":"aquarium controller"}}
            """#.utf8))
        for row in NativeServiceEvidence.Entity.records(purpose) { supported.observe(row) }
        let actual = "Office A reading 68.5 °F, which appears to be an aquarium controller."
        try require(supported.shown(actual, activities: []) == actual && supported.shown(pronounFree, activities: []) == pronounFree, "Keep the function explicitly stated for a separate controller")
        try require(connection.count(write) == 0, "No change was made during the reading checks")
    }

    static func singleRead(_ tools: [NativeToolDefinition], window: NativeModelWindow, request: String,
                           call: NativeChatToolCall, draft: String, result: NativeJSONValue) async throws -> String {
        let transport = ScriptedNativeToolTransport(rounds: [Calls.step([(call.id, call.name, call.arguments)]), Calls.say(draft)])
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: tools), window: { window },
                                  promise: .init(assignment: request, judge: { _ in "no" })).preserving([]) { _ in }
        var last: NativeToolTurnSnapshot?
        for try await update in loop.stream(messages: [.init(role: "user", content: request)], model: "fixture", enabledToolIDs: Set(tools.map(\.id))) {
            last = update
        }
        let saved = try NativeJSONValue.readJSON(Data((last?.activities.first?.result ?? "").utf8)).field("content")
        try require(last?.activities.count == 1 && saved == result, "Keep the original connected result")
        return last?.content ?? ""
    }

    static func readReport(_ tools: [NativeToolDefinition], window: NativeModelWindow, request: String,
                           path: [[NativeChatToolCall]], draft: String, change: Bool = false) async throws -> String {
        let calls = path.map { group in group.map { NativeChatToolCall(id: $0.id, name: NativeToolNames.offered(service: serviceName, tool: $0.name), arguments: $0.arguments) } }
        var harness = try NativeCompanionHarness(rules: [:]) { messages in
            if messages.last?.content.hasPrefix("Summarize the completed work") == true { return .text("Checked the directory.") }
            let last = messages.last(where: { $0.role == "tool" })?.toolCallID
            let next = calls.firstIndex(where: { $0.last?.id == last }).map { $0 + 1 } ?? 0
            guard calls.indices.contains(next) else { return .text(draft) }
            return NativeTaskGenerationCompletion(content: "", toolCalls: calls[next], finishReason: "tool_calls")
        }
        harness.model.match { payload in
            let reply = NativeToolActivityText.fields(payload)?["reply"]?.stringValue ?? ""
            return reply.hasPrefix("Nothing was changed") ? #"{"claims":false}"# : #"{"claims":true}"#
        }
        if change {
            harness.model.classifier { .text(#"{"keep":false,"results":[{"kind":"action","target":"porch light"}]}"#) }
        }
        harness.environment.context = { _ in NativeCompanionWorkerContext(assistantName: "Ada", threadID: "readings", tools: tools) }
        let dot = try NativeCompanionTaskPayload(assignment: request, mode: "manual", said: request).answeringInReply()
        let binding = NativeTaskAdmissionBinding(id: "selected", admissionBase: URL(string: "https://provider.test/v1")!,
                                                 enrollmentDigest: "digest", contextTokens: window.tokens)
        let payload = NativeResearchTaskPayload(request: try NativeResearchTaskRequest(dot: dot), nativeBinding: binding)
        _ = try harness.store.create(workerType: "companion", payload: try NativeTaskStore.canonical(nativeTaskEncoded(payload)), idempotencyKey: UUID().uuidString)
        let record = try await NativeTheseusSelftest.settle(harness)
        let report = try harness.result(record)["report"] as? String ?? ""
        let shown = try NativeTheseusSelftest.shown(harness, record, assignment: request)
        let delivered = NativeTaskDelivery.resultMessage(reference: shown.reference, snapshot: shown.snapshot, scheduled: false)
        let checkpoint = try NativeTheseusWorker.restored(record.checkpoint)
        let steps = (checkpoint.steps ?? []).filter { $0.lookup == true }
        print("  connected saved \(report) shown \(delivered?.text ?? "") reads \(steps.count) outcomes \(checkpoint.effects.map(\.outcome))")
        let reopened = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        let restored = NativeTaskDelivery.resultMessage(reference: shown.reference, snapshot: reopened, scheduled: false)
        try require(delivered?.text == restored?.text && reopened.result?.report == report,
                    "Reopening preserves the original answer and warnings without repeating the lookup")
        if change {
            let result = shown.snapshot.result
            try require(result?.verification?.first?.status == .uncertain && result?.verificationNote.map { delivered?.text.contains($0) == true } == true &&
                        restored?.text.contains("All 9 individual lights are off.") == true && restored?.text.contains("Not run: Search in ") == true &&
                        restored?.text.contains("porch light") == true && restored?.text.contains("I switched") == false,
                        "The unverified change remains unconfirmed in the saved result and the visible answer")
        } else {
            try require(!report.isEmpty && delivered?.text.hasSuffix(report) == true, "The saved reading appears in the reply")
        }
        let effects = try harness.effects(record.id)
        try require(effects.isEmpty, "Reading results cannot create changes")
        if path.count == 4 {
            let review = NativeToolActivityText.fields(harness.model.matchCalls.first ?? "")?["done"]?.arrayValue
            try require(review?.contains(where: { $0.stringValue?.contains("All 10 matching entries are off.") == true }) == true,
                        "The review sees successful readings alongside the failed request")
            try require(steps.count == 3 && checkpoint.effects.map(\.outcome) == [NativeToolRepair.neverRanOutcome],
                        "An invalid proposal and a failed read have no successful lookup")
        }
        return report
    }
}
