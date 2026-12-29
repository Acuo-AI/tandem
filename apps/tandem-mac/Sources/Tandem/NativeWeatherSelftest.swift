import Foundation

enum NativeWeatherSelftest {
    static func run() async throws {
        try await NativeWeatherLiveCheckSelftest.run()
        func require(_ value: Bool, _ message: String) throws {
            guard value else { throw NativeToolError.failed(message) }
        }
        try require(NativeWeatherPlace.area(city: "Springfield, IL", region: nil) == "Springfield, IL"
                    && NativeWeatherPlace.area(city: "  ", region: nil) == nil && NativeWeatherPlace.area(city: nil, region: nil) == nil
                    && NativeWeatherPlace.area(city: "Lyon", region: "Lyon") == "Lyon",
                    "The current location is named by its city, never a street, and falls back to no name")
        try require(NativeWeatherPlace.currentLocation == "Current location", "With no city, the place reads Current location")
        try require(NativeWeatherAttributionView.markHeight <= 13,
                    "The Apple Weather mark is sized to the caption beside it")
        let fixture = report()
        let absent = NativeWeatherSource(available: { false }, fetch: { _ in fixture })
        try require(NativeWeatherTools.definitions(source: absent).isEmpty, "Weather is absent without a signed capability")
        try require(NativeWeatherTools.descriptor(available: false).isEmpty, "Unavailable weather has no settings entry")
        let source = NativeWeatherSource(available: { true }, fetch: { request in
            guard request.place != nil else { throw NativeWeatherFailure.placeNeeded }
            return fixture
        })
        let tool = NativeWeatherTools.definitions(source: source)[0]
        try require(NativeToolRegistry.rejection(tool) == nil, "Weather schema and example must pass the shipped contract")
        try require(tool.effect == .read && tool.confirmation == .none, "Weather needs no per-call confirmation")
        let defaults = try NativeWeatherRequest([:])
        try require(defaults.place == nil && defaults.days == 1, "Weather defaults to current location and today")
        let request = try tool.validatedArguments("{\"place\":\"Paris, France\",\"days\":3}")
        let result = try await tool.execute(request)
        try require(result == fixture.json(), "Weather preserves typed values, units, forecasts and attribution")
        for invalid in ["{\"days\":0}", "{\"days\":11}", "{\"days\":1.5}", "{\"place\":\"\"}", "{\"place\":\"a\\nb\"}", "{\"unknown\":true}"] {
            do {
                let values = try tool.validatedArguments(invalid)
                _ = try NativeWeatherRequest(values)
                throw NativeToolError.failed("Invalid weather arguments were accepted")
            } catch NativeToolError.invalidArguments { }
        }
        do {
            _ = try await tool.execute([:])
            throw NativeToolError.failed("Denied current location should ask for a place")
        } catch NativeWeatherFailure.placeNeeded { }
        _ = try await tool.execute(["place": .string("Paris, France")])
        let failed = NativeWeatherTools.definitions(source: NativeWeatherSource(available: { true }, fetch: { _ in throw URLError(.notConnectedToInternet) }))[0]
        do {
            _ = try await failed.execute([:])
            throw NativeToolError.failed("Weather failure should not create conditions")
        } catch NativeWeatherFailure.unavailable { }
        let us = NativeWeatherUnits(locale: Locale(identifier: "en_US"))
        let uk = NativeWeatherUnits(locale: Locale(identifier: "en_GB"))
        let fr = NativeWeatherUnits(locale: Locale(identifier: "fr_FR"))
        try require(us.temperatureSymbol == "°F" && us.speedSymbol == "mph", "US weather uses Fahrenheit and miles per hour")
        try require(uk.temperatureSymbol == "°C" && uk.speedSymbol == "mph", "UK weather uses Celsius and miles per hour")
        try require(fr.temperatureSymbol == "°C" && fr.speedSymbol == "km/h", "Metric weather uses Celsius and kilometers per hour")
        try require(abs(us.temperature(Measurement(value: 0, unit: .celsius)) - 32) < 0.001, "Temperature conversion is deterministic")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let raw = String(decoding: try encoder.encode(fixture), as: UTF8.self)
        let activity = NativeToolActivity(id: "weather-fixture", toolID: tool.id, name: tool.name, title: tool.title, round: 1,
            request: "{}", result: raw, state: .succeeded, confirmationRequired: false)
        try require(NativeWeatherAttribution.report(in: [activity]) == fixture, "Weather attribution survives the stored tool activity")
        try require(!NativeCompanionWorker.allowsTool(tool.id, unattended: true, typedRequest: "Check weather")
                    && !NativeCompanionWorker.allowsTool(tool.id, unattended: false, typedRequest: "")
                    && NativeCompanionWorker.allowsTool(tool.id, unattended: false, typedRequest: "Check weather"),
                    "Weather is limited to explicit manual work")
        var checkpoint = NativeCompanionCheckpoint()
        _ = checkpoint.numbered(result, definition: tool)
        let restored = try JSONDecoder().decode(NativeCompanionCheckpoint.self, from: checkpoint.encoded())
        let finished = try NativeCompanionWorker.report(restored, assignment: "Check weather", text: "It is clear.")
        let decoded = try JSONDecoder().decode(NativeResearchTaskResult.self, from: finished.result!)
        try require(decoded.weatherResult != nil, "Delegated weather preserves attribution separately from generated prose")
        var delivered = activity
        delivered.result = decoded.weatherResult
        try require(NativeWeatherAttribution.report(in: [delivered]) == fixture, "Saved delegated weather keeps unmodified alerts and attribution")
        var failedActivity = activity
        failedActivity.state = .failed
        try require(NativeWeatherAttribution.report(in: [failedActivity]) == nil, "Failed weather cannot surface fabricated attribution")
        try require(NativeWeatherAttribution.allowed(URL(string: "https://weatherkit.apple.com/legal")!), "Apple attribution is allowed")
        for url in ["http://weatherkit.apple.com/legal", "https://apple.com.example/legal", "file:///tmp/weather", "https://user@weatherkit.apple.com/legal"] {
            try require(!NativeWeatherAttribution.allowed(URL(string: url)!), "Weather attribution refuses unexpected destinations")
        }
    }

    static func report(place: String = "Paris, France", wind: Double = 10) -> NativeWeatherReport {
        NativeWeatherReport(place: place, observedAt: Date(timeIntervalSince1970: 1_800_000_000), condition: "Clear",
            temperature: 8, feelsLike: 7, temperatureUnit: "°C", wind: wind, windUnit: "km/h", rainChance: 0.2,
            days: [.init(date: "2027-01-15", condition: "Clear", high: 10, low: 5, rainChance: 0.2)],
            alerts: [.init(headline: "Wind warning", source: "Example weather agency", url: URL(string: "https://weatherkit.apple.com/alert")!)],
            attribution: .init(legalURL: URL(string: "https://weatherkit.apple.com/legal")!,
                lightMarkURL: URL(string: "https://weatherkit.apple.com/light.png")!, darkMarkURL: URL(string: "https://weatherkit.apple.com/dark.png")!))
    }
}

extension NativeWeatherSelftest {
    @MainActor
    static func recoveredRead() async throws {
        for theseus in [true, false] {
            try await cityRead(theseus: theseus)
            try await cityRead(theseus: theseus, first: #"{"place":"Portland, Maine"}"#, finished: false)
        }
        try await cityRead(first: #"{"place":"Portland, Oregon","days":3}"#, finished: false)
        try await cityRead(first: #"{"place":"Portland, Oregon, Canada"}"#, finished: false)
        try await cityRead(first: "{}", finished: false)
        try await cityRead(first: #"{"place":"Portland, Oregon, United States"}"#)
        try await cityRead(first: #"{"place":"PORTLAND, Oregon, USA"}"#)
        try await cityRead(first: #"{"place":"Portland, Oregon, US"}"#)
        try await cityRead(declined: true, finished: false)
        try await cityRead(first: #"{"place":"Portland, Oregon, United States","days":1}"#, declined: true, finished: false)
        try await cityRead(grouped: true, finished: false)
        try await cityRead(missing: true, finished: false)
        try await cityRead(stop: true, finished: false)
        try incompleteReceipts()
    }

    private static func incompleteReceipts() throws {
        let fixture = report(place: "Portland")
        let source = NativeWeatherSource(available: { true }, fetch: { _ in fixture })
        let tool = NativeWeatherTools.definitions(source: source)[0]
        let arguments: [String: NativeJSONValue] = ["place": .string("Portland, Oregon"), "days": .number(2)]
        guard let lookup = NativeWeatherLookup(tool, arguments) else { throw NativeToolError.failed("Missing weather lookup") }
        var checkpoint = NativeCompanionCheckpoint()
        checkpoint.note(action: lookup.action, tool.title, "not done", reason: NativeHandedOffGate.unsure.reason)
        _ = checkpoint.numbered(.object(["place": .string("Portland")]), definition: tool, arguments: arguments)
        try NativeTaskFixture.require(checkpoint.leftUndone && checkpoint.weatherResult == nil, "Malformed weather cannot clear a failed check")
        _ = checkpoint.numbered(try fixture.json(), definition: tool, arguments: arguments)
        try NativeTaskFixture.require(checkpoint.leftUndone, "One day does not prove a two-day forecast")
        let other = report(place: "Portland, Maine")
        let today: [String: NativeJSONValue] = ["place": .string("Portland, Oregon")]
        try NativeTaskFixture.require(NativeWeatherLookup(tool, today)?.confirmed(by: other).isEmpty == true,
                                      "A receipt for a different state cannot clear the requested city")
    }

    @MainActor
    private static func cityRead(theseus: Bool = true, first: String = #"{"place":"Portland, Oregon","days":1}"#,
                                 declined: Bool = false, grouped: Bool = false, missing: Bool = false, stop: Bool = false, finished: Bool = true) async throws {
        let require = NativeTaskFixture.require
        let question = "Get the current weather for Portland, Oregon. Do not use device location."
        let second = #"{"place":"Portland, Oregon, United States","days":1}"#
        let reply = missing ? "I couldn't check the weather." : "Portland is clear at 8°C."
        let calls = NativeChatRulesCounter()
        let reads = NativeChatRulesCounter()
        let rig = try NativeHandedOffFixture.rig(rules: [:], ordinals: theseus, script: { _ in
            calls.hit()
            let n = calls.count
            if grouped && n == 1 {
                return NativeHandedOffFixture.completion([
                    .init(id: "skipped", name: NativeWeatherTools.toolName, arguments: second),
                    .init(id: "invalid", name: NativeWeatherTools.toolName, arguments: #"{"place":"London","days":"many"}"#),
                ])
            }
            if n > 3 { return .text(reply) }
            return NativeCompanionScriptedModel.call(NativeWeatherTools.toolName, n == 3 ? second : first, id: "weather-\(n)")
        }, check: { _ in
            let decision: NativeRefusalDecision = declined ? .ruledOut : .unclear
            return .text(NativeRequestAuthorizer.refusalCheckReply(calls.count == 3 ? .notRuledOut : decision))
        })
        rig.harness.model.match { _ in #"{"claims": true}"# }
        let fixture = report(place: "Portland", wind: 12.123456789012345)
        let tools = NativeWeatherTools.definitions(source: NativeWeatherSource(available: { true }, fetch: { request in
            reads.hit()
            guard request.place == "Portland, Oregon, United States", !missing else { throw NativeWeatherFailure.unavailable }
            return fixture
        }))
        let thread = rig.harness.thread
        var environment = rig.harness.environment
        environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: thread.current, tools: tools) }
        let id = try NativeHandedOffFixture.create(rig, said: question, refusals: NativeCarriedRefusals(items: ["use device location"]), assignment: question)
        let log = NativeHandedOffDriverLog()
        if theseus {
            for _ in 0..<(grouped ? 2 : 4) { _ = try await NativeTheseusSelftest.handedOffStep(environment, rig.model, log) }
            let saved = try NativeTheseusWorker.restored(environment.tasks.get(id).checkpoint)
            try require(saved.effects.filter(\.undone).count == 2 && reads.count == 0, "The two unsuccessful weather proposals never dispatch")
            environment.restrictionCache = NativeRequestRestrictionCache()
            if stop {
                let stopped = try environment.tasks.cancel(id)
                try require(stopped.state == .canceled && stopped.result == nil && reads.count == 0, "Stopping before the weather retry leaves no result")
                return
            }
        }
        let record = try await theseus ? NativeTheseusSelftest.handedOffSettle(environment, rig.model, log)
                                       : NativeHandedOffFixture.settle(rig, environment: environment)
        let reopened = try NativeTaskStore(database: environment.tasks.database).get(id)
        let result = try JSONDecoder().decode(NativeResearchTaskResult.self, from: reopened.result ?? Data())
        let message = try NativeCompanionPromiseFixture.deliveredMessage(reopened)
        try require(record.state == .completed && reads.count == 1 && (result.weatherResult != nil) == !missing,
                    "Only the checked proposal may return weather: \(first) \(declined) \(missing), \(reads.count) reads, \(rig.model.checkAsked.count) checks, \(record.state)")
        try require((message?.delivery?.finished == true) == finished && result.report.contains("Not run:") != finished,
                    "Only matching weather resolves unchecked proposals: \(first), \(result.report)")
        if grouped {
            let effects = try NativeTheseusWorker.restored(reopened.checkpoint).effects
            try require(effects.first?.settled == true && effects.filter(\.undone).count == 1,
                        "The exact retry resolves the skipped weather lookup and leaves the invalid sibling open")
        }
        if finished {
            try require(result.report == reply && message?.text.contains(reply) == true && rig.harness.model.matchCalls.isEmpty
                        && NativeWeatherAttribution.report(in: message?.toolActivities ?? []) == fixture,
                        "The receipt-backed weather answer reaches chat without a false correction")
        }
        try require(try NativeCompanionPromiseFixture.delivered(rig.harness, reopened) == 1, "Weather delivers once after restart")
    }
}
