import Foundation

@MainActor
enum NativeServiceEvidenceSelftest {
    typealias Fixture = NativeToolEvalHomeAssistant
    typealias Calls = NativeToolNamesSelftest
    static let require = NativeTaskFixture.require
    static let search = "find_entities"
    static let bulk = "get_state"
    static let memberQuestion = "Which individual lights are on in the Gallery group? Check each member."
    static let question = "Which devices have problems right now?"
    static let group = #"""
        {"content":[],"structuredContent":{"success":true,"entities":[
        {"entity_id":"light.gallery","friendly_name":"Gallery","state":"on","is_group":true,
        "member_entity_ids":["light.first","light.second","light.third","light.fourth"]},
        {"entity_id":"light.gallery_annex","friendly_name":"Gallery Annex","state":"off"}]}}
        """#
    static let mixed = #"""
        {"structuredContent":{"data":{"states":{
        "light.first":{"state":"on","attributes":{"friendly_name":"Corner lamp"}},
        "light.second":{"state":"off","attributes":{"friendly_name":"Ceiling"}},
        "light.third":{"state":"on","attributes":{"friendly_name":"Desk"}},
        "light.fourth":{"state":"off","attributes":{"friendly_name":"Doorway"}}}}}}
        """#
    static let partial = #"""
        {"structuredContent":{"data":{"states":{"light.first":{"state":"on","attributes":{"friendly_name":"Corner lamp"}}},
        "error_count":3,"errors":{"light.second":"no reading"}}}}
        """#
    static let devices = #"""
        {"structuredContent":{"entities":[
        {"entity_id":"cleaner.west","friendly_name":"West","state":"docked"},
        {"entity_id":"image.west_map","friendly_name":"West map","state":"unavailable"},
        {"entity_id":"cleaner.west_annex","friendly_name":"West Annex","state":"unavailable"},
        {"entity_id":"camera.side","friendly_name":"Side camera","state":"recording"},
        {"entity_id":"switch.side_audio","friendly_name":"Side audio","state":"unavailable"}]}}
        """#

    static func service(_ response: String, bulkResponse: String = mixed) async throws -> (NativeMCPManager, NativeToolEvalHomeConnection) {
        let field = NativeJSONValue.object(["anyOf": .array([Fixture.string, Fixture.strings])])
        let tools = [Fixture.tool(search, "Find by name", Fixture.schema([:]), read: true),
                     Fixture.tool(bulk, "Read current states", Fixture.schema(["entity_id": field], required: ["entity_id"]), read: true)]
        let connection = NativeToolEvalHomeConnection(tools: tools) { name, fields in
            if name == "find_entities" { return Fixture.text(response) }
            guard fields["entity_id"]?.piArray?.compactMap(\.piString) == ["light.first", "light.second", "light.third", "light.fourth"] else {
                return Fixture.text("Wrong members", failed: true)
            }
            return Fixture.text(bulkResponse)
        }
        let server = try NativeMCPServerConfiguration(id: Fixture.serverID, name: "Device Studio", endpoint: Fixture.endpoint,
                                                       readTools: [search, bulk], actTools: [], scopes: ["focused"])
        let manager = NativeMCPManager(servers: [server], enabled: Set(tools.map { server.toolID($0.name) }), factory: { _ in connection })
        await manager.connect(server.id)
        try require(manager.authority.definitions(scope: "focused").count == 2, "Both fixture reads are enabled")
        return (manager, connection)
    }

    static func runLoop(_ manager: NativeMCPManager, question: String, rounds: [[NativeChatStreamSnapshot]],
                        history: [NativeChatMessage] = [], judge: @escaping NativeRequestAuthorizer.Transport)
        async throws -> (NativeToolTurnSnapshot, ScriptedNativeToolTransport) {
        let definitions = manager.authority.definitions(scope: "focused")
        let transport = ScriptedNativeToolTransport(rounds: rounds)
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: definitions),
                                  promise: NativeCompanionPromiseCheck(assignment: question, judge: judge))
            .refreshing { ("Current rules", 13) }
        var last: NativeToolTurnSnapshot?
        let messages = [NativeChatMessage(role: "system", content: "Initial rules")] + history + [NativeChatMessage(role: "user", content: question)]
        for try await update in loop.stream(messages: messages, model: "fixture", enabledToolIDs: Set(definitions.map(\.id))) { last = update }
        guard let last else { throw NativeTaskFixture.Failure.assertion("The conversation finishes") }
        return (last, transport)
    }

    static func run() async throws {
        try await members()
        try await status()
        try await limits()
        try await declined()
    }

    static func members() async throws {
        for result in [mixed, partial] {
            let (manager, connection) = try await service(group, bulkResponse: result)
            let reply = result == mixed ? "light.gallery has light.first and light.third on. light.second and light.fourth are off."
                : "light.first is on. I couldn't check the other three."
            let (last, transport) = try await runLoop(manager, question: memberQuestion, rounds: [
                Calls.step([("find", search, "{}")]), Calls.say(reply)
            ]) { messages in messages.first?.content.contains("every member") == true ? "yes" : "no" }
            try require(connection.count(bulk) == 1 && last.activities.count == 2 && last.activities.allSatisfy { $0.state == .succeeded && $0.reads == true },
                        "A named group gets one authorized read for its four members")
            try require(transport.histories.last?.last?.content.contains("Corner lamp") == true && last.activities.last?.round == 2,
                        "The model sees the bulk result within the normal rounds")
            let expected = result == mixed ? "Gallery has Corner lamp and Desk on. Ceiling and Doorway are off."
                : "Corner lamp is on. I couldn't check the other three."
            try require(last.content == expected, "Member states are independent and partial findings survive: \(last.content)")
        }
    }

    static func status() async throws {
        let (manager, connection) = try await service(devices)
        let address = [10, 42, 0, 5].map(String.init).joined(separator: ".")
        let (last, transport) = try await runLoop(manager, question: question, rounds: [
            Calls.step([("now", search, "{}")]), Calls.say("The West cleaner and Side camera are offline."),
            Calls.say("cleaner.west is docked. image.west_map and cleaner.west_annex are unavailable. camera.side is recording at \(address).")
        ]) { messages in
            let data = messages.last?.content ?? ""
            return data.contains("docked") && data.contains("recording") && data.contains("image.west_map") ? "yes" : "no"
        }
        try require(transport.histories.count == 3 && last.content.contains("West is docked") && last.content.contains("West map and West Annex")
                    && last.content.contains("Side camera is recording") && !last.content.contains(address), "The answer distinguishes primary, auxiliary and similarly named devices: \(last.content)")
        let history = [
            NativeChatMessage(role: "user", content: question),
            NativeChatMessage(role: "assistant", content: "", toolCalls: [NativeChatToolCall(id: "before", name: last.activities[0].name, arguments: "{}")]),
            NativeChatMessage(role: "tool", content: "West was offline.", toolCallID: "before"),
            NativeChatMessage(role: "assistant", content: "West was offline."),
            NativeChatMessage(role: "user", content: "Thanks"), NativeChatMessage(role: "assistant", content: "You're welcome.")
        ]
        let (fresh, retried) = try await runLoop(manager, question: question, rounds: [
            Calls.say("West is still offline."), Calls.step([("next", search, "{}")]), Calls.say("West is docked now.")
        ], history: history) { _ in "no" }
        try require(connection.count(search) == 2 && fresh.content == "West is docked now." && retried.histories.count == 3
                    && retried.histories.allSatisfy { $0.first?.content.hasPrefix("Current rules\n\n" + NativeServiceEvidence.guidance) == true }
                    && retried.histories[1].first?.content.contains(NativeServiceEvidence.refresh) == true,
                    "A repeat after another exchange needs a new read")
        let recap = "What did you find earlier? Use the earlier findings."
        let earlier = [NativeChatMessage(role: "user", content: recap)] + history.dropFirst()
        let (past, previous) = try await runLoop(manager, question: recap, rounds: [Calls.say("West was offline then.")], history: earlier) {
            $0.first?.content.contains("earlier findings") == true ? "yes" : #"{"kind":"outcome"}"#
        }
        try require(past.activities.isEmpty && previous.histories.count == 1 && connection.count(search) == 2, "A repeated historical question remains a recap")
    }

    static func limits() async throws {
        let (manager, connection) = try await service(group)
        let offered = manager.authority.definitions(scope: "focused")
        guard let find = offered.first(where: { $0.name.hasSuffix(search) }), let read = offered.first(where: { $0.name.hasSuffix(bulk) }) else {
            throw NativeTaskFixture.Failure.assertion("The fixture exposes both reads")
        }
        var evidence = NativeServiceEvidence()
        evidence.observe(find, value: Fixture.text(group))
        var other = read
        other.serviceID = "another"
        var write = read
        write.effect = .write
        let yes = NativeCompanionPromiseCheck(assignment: memberQuestion, judge: { _ in "yes" })
        for choices in [[find], [other], [write], [read, read]] {
            let call = try await evidence.groupCall(offered: choices, promise: yes)
            try require(call == nil, "Missing, other-service, change and ambiguous tools never qualify")
        }
        for target in ["Galleryette", "Gallery Annex"] {
            let similar = NativeCompanionPromiseCheck(assignment: "Check each member of \(target)", judge: { _ in "yes" })
            let call = try await evidence.groupCall(offered: [read], promise: similar)
            try require(call == nil, "A similarly named target cannot trigger another group's check")
        }
        let (_, transport) = try await runLoop(manager, question: "Is the Gallery group on?", rounds: [
            Calls.step([("group", search, "{}")]), Calls.say("The group is on.")
        ]) { _ in "no" }
        try require(connection.count(bulk) == 0 && transport.histories.count == 2, "A group-only question runs no extra read")
    }

    static func declined() async throws {
        let (manager, connection) = try await Calls.connected()
        let mark = NativeAskFirstMark()
        mark.set()
        let transport = ScriptedNativeToolTransport(rounds: [Calls.step([("decline", "HassTurnOff", #"{"name":"Gallery"}"#)]), Calls.say("Nothing changed.")])
        let definitions = manager.authority.definitions(scope: "focused")
        let loop = NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: definitions), confirm: { _ in false }).askingFirst(mark)
        var last: NativeToolTurnSnapshot?
        for try await update in loop.stream(messages: [NativeChatMessage(role: "user", content: "Turn off Gallery")],
                                            model: "fixture", enabledToolIDs: Set(definitions.map(\.id))) { last = update }
        let row = ReplyWorkModel.rows(last?.activities ?? []).first
        try require(row?.line == "Turn off \"Gallery\"" && row?.problem == "You declined this." && connection.count("HassTurnOff") == 0,
                    "A declined change has a plain label and makes no service call: \(String(describing: row))")
    }
}
