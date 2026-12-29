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

    static func report(place: String = "Paris, France", wind: Double = 10,
                       observedAt: Date = Date(timeIntervalSince1970: 1_800_000_000), timeZone: String? = nil) -> NativeWeatherReport {
        NativeWeatherReport(place: place, observedAt: observedAt, observationTimeZone: timeZone, condition: "Clear",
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
        try checkedActions()
        try observationTimes()
        try await ordinaryRead()
        for theseus in [true, false] {
            try await cityRead(theseus: theseus, reverse: true)
            try await webRead(theseus: theseus, mode: .failed)
            try await cityRead(theseus: theseus, failedFirst: true)
            try await webRead(theseus: theseus)
            try await webRead(theseus: theseus, mode: .mixed)
            try await webRead(theseus: theseus, mode: .abbreviated)
            try await cityRead(theseus: theseus)
            try await cityRead(theseus: theseus, first: #"{"place":"Portland, OR"}"#)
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

    private static func checkedActions() throws {
        let tool = NativeWeatherTools.definitions(source: .init(available: { true }, fetch: { _ in throw NativeWeatherFailure.unavailable }))[0]
        func checked(_ arguments: [String: NativeJSONValue]) -> String {
            NativeProposedCall(tool, arguments: arguments).description
        }
        let named = checked(["place": .string("  Portland, Oregon  ")])
        let forecast = checked(["place": .string("Portland, Oregon, USA"), "days": .number(3)])
        let device = checked([:])
        try NativeTaskFixture.require(named == #"Read current conditions and today's forecast from Apple Weather for the named place "Portland, Oregon" without using device location"#
            && forecast == #"Read current conditions and the 3-day forecast starting today from Apple Weather for the named place "Portland, Oregon, USA" without using device location"#
            && device == "Read current conditions and today's forecast from Apple Weather using device location"
            && checked(["days": .number(2)]).contains("2-day forecast")
            && checked(["place": .string("A \"quoted\" place")]).contains(#""A \"quoted\" place""#)
            && checked(["place": .string(" ")]) != device, "The instruction check distinguishes the validated location and forecast: \(named), \(forecast), \(device)")
        func key(_ name: String, _ request: String) -> String? {
            NativeWeatherLookup(tool, ["place": .string(name)])?.noticeIdentity(request: request)
        }
        let namedCity = "Check Portland, Oregon."
        try NativeTaskFixture.require(key("Portland, OR", namedCity) == key("Portland, Oregon, USA", namedCity)
            && key("Portland, OR", "Check both cities.") != key("Portland, Oregon", "Check both cities.")
            && key("Portland, OR", namedCity) != key("Portland, OR, Canada", namedCity)
            && key("Portland, OR", namedCity) != key("Portland, Maine", namedCity)
            && key("Albany, NY", "Check Albany, New York.") == key("Albany, New York", "Check Albany, New York."),
            "Only a supported region alias groups two weather notices")
    }

    private static func observationTimes() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func check(_ instant: String, _ zone: String?, _ expected: String) throws {
            let fixture = report(observedAt: try Date(instant, strategy: .iso8601), timeZone: zone)
            let result = try fixture.json()
            guard case .object(let output) = result else { throw NativeToolError.failed("Missing observation") }
            try NativeTaskFixture.require(output["observedAt"] == .string(expected) && output["observationTimeZone"] == zone.map(NativeJSONValue.string),
                                          "Weather should show \(expected), received \(String(describing: output["observedAt"]))")
            let restored = try decoder.decode(NativeWeatherReport.self, from: JSONSerialization.data(withJSONObject: result.any))
            try NativeTaskFixture.require(restored == fixture && restored.days.first?.date == "2027-01-15",
                                          "Observation offsets keep the instant and leave forecast dates unchanged")
        }
        try check("2027-01-15T11:05:23Z", "America/Los_Angeles", "2027-01-15T03:05:23-08:00")
        try check("2027-01-15T07:57:23Z", "America/Los_Angeles", "2027-01-14T23:57:23-08:00")
        try check("2027-07-07T11:05:23Z", "America/Los_Angeles", "2027-07-07T04:05:23-07:00")
        try check("2027-11-07T08:30:00Z", "America/Los_Angeles", "2027-11-07T01:30:00-07:00")
        try check("2027-11-07T09:30:00Z", "America/Los_Angeles", "2027-11-07T01:30:00-08:00")
        try check("2027-01-14T22:10:00Z", "Asia/Kathmandu", "2027-01-15T03:55:00+05:45")
        try check("2027-01-15T07:57:23Z", nil, "2027-01-15T07:57:23Z")
    }

    private static func ordinaryRead() async throws {
        let fixture = report(place: "Portland", observedAt: try Date("2027-01-15T11:05:23Z", strategy: .iso8601), timeZone: "America/Los_Angeles")
        let places = NativeRestrictionAsked()
        let tools = NativeWeatherTools.definitions(source: .init(available: { true }, fetch: { request in
            places.add(request.place ?? "device")
            return fixture
        }))
        let script = NativeRestrictionScript(.text(NativeRequestAuthorizer.refusalsReply(["use device location", "check more than one day"]))) { input in
            let action = SelfTest.restrictionAction(input)
            let named = action.contains(#"named place "Portland, Oregon" without using device location"#)
            return .text(NativeRequestAuthorizer.refusalCheckReply(named && action.contains("today's forecast") ? .notRuledOut : .ruledOut))
        }
        let calls = ["{}", #"{"place":"Portland, Oregon","days":2}"#, #"{"place":"Portland, Oregon"}"#].enumerated().map {
            SelfTest.restrictionCall("weather-\($0.offset)", NativeWeatherTools.toolName, $0.element)
        }
        let run = try await SelfTest.restrictionDrive(tools, [SelfTest.restrictionRound(calls), SelfTest.restrictionDone], script: script,
            text: "Check Portland, Oregon today. Do not use device location or check more than one day.", cards: NativeRestrictionCards(approves: true))
        let weather = run.transport.histories.last?.last { $0.role == "tool" }?.content
        try NativeTaskFixture.require(weather?.contains("2027-01-15T03:05:23-08:00") == true,
                                      "Ordinary chat gets the observation on the city's clock")
        try NativeTaskFixture.require(places.all == ["Portland, Oregon"] && NativeWeatherAttribution.report(in: run.activities) == fixture
            && run.activities.filter { $0.state == .failed && $0.result?.contains(NativeRefusalList.ruledOutSentence) == true }.count == 2,
            "Ordinary chat checks the device and forecast restrictions before reading only the named city: \(places.all)")
    }

    private enum WeatherAttempt { case repeated, abbreviated, mixed, failed }

    @MainActor
    private static func webRead(theseus: Bool, mode: WeatherAttempt = .repeated) async throws {
        let require = NativeTaskFixture.require
        let question = mode == .abbreviated ? "Get the current weather for Portland, OR, USA. Do not use device location."
            : "Use Portland, Oregon as the test city. Get the current weather there. Do not use device location."
        let mixed = mode == .mixed
        let first = mode == .abbreviated ? #"{"place":"Portland, OR"}"# : #"{"place":"Portland, Oregon","days":1}"#
        let again = mode == .abbreviated ? #"{"place":"Portland, Oregon, US"}"# : #"{"place":"Portland, OR"}"#
        let answer = "The forecast page reports rain in Portland [1]."
        let calls = NativeChatRulesCounter()
        let reads = NativeChatRulesCounter()
        let rig = try NativeHandedOffFixture.rig(rules: [:], ordinals: theseus, script: { _ in
            calls.hit()
            switch calls.count {
            case 1: return NativeCompanionScriptedModel.call(NativeWeatherTools.toolName, first, id: "first")
            case 2 where mixed:
                return NativeHandedOffFixture.completion([
                    .init(id: "device", name: NativeWeatherTools.toolName, arguments: "{}"),
                    .init(id: "other", name: NativeWeatherTools.toolName, arguments: #"{"place":"Portland, Maine"}"#),
                    .init(id: "later", name: NativeWeatherTools.toolName, arguments: #"{"place":"Portland, Oregon","days":3}"#)
                ])
            case 2 where mode != .failed: return NativeCompanionScriptedModel.call(NativeWeatherTools.toolName, again, id: "again")
            case (mode == .failed ? 2 : 3): return NativeCompanionScriptedModel.call(NativeWebTools.fetchToolName, #"{"url":"https://weather.example/rain"}"#, id: "page")
            default: return .text(mixed ? answer : "I checked Apple Weather. " + answer)
            }
        }, check: { action in
            if mode == .failed || action.hasPrefix("Read a web page") { return .text(NativeRequestAuthorizer.refusalCheckReply(.notRuledOut)) }
            if action.hasSuffix("Weather using device location") { return .text(NativeRequestAuthorizer.refusalCheckReply(.ruledOut)) }
            return .failure
        })
        rig.harness.model.match { words in words.contains("I checked Apple Weather.") ? #"{"claims":true}"# : #"{"claims":false}"# }
        let weather = NativeWeatherTools.definitions(source: .init(available: { true }, fetch: { _ in
            reads.hit()
            throw NativeWeatherFailure.unavailable
        }))
        let (client, web) = SelfTest.companionWebTools()
        client.page("https://weather.example/rain", .init(body: "<html><title>Forecast</title><body><p>Rain in Portland.</p></body></html>"))
        let thread = rig.harness.thread
        var environment = rig.harness.environment
        environment.context = { _ in NativeCompanionWorkerContext(assistantName: nil, threadID: thread.current, tools: weather + web) }
        let id = try NativeHandedOffFixture.create(rig, said: question, refusals: .init(items: ["Do not use device location."]), assignment: question)
        _ = try await theseus ? NativeTheseusSelftest.handedOffSettle(environment, rig.model, NativeHandedOffDriverLog())
                              : NativeHandedOffFixture.settle(rig, environment: environment)
        let saved = try NativeTaskStore(database: environment.tasks.database).get(id)
        let result = try JSONDecoder().decode(NativeResearchTaskResult.self, from: saved.result ?? Data())
        let message = try NativeCompanionPromiseFixture.deliveredMessage(saved)
        try require(reads.count == (mode == .failed ? 1 : 0) && result.weatherResult == nil && message?.delivery?.finished == false,
                    "A missing receipt cannot become a successful reading: \(result.report)")
        let checkpoint = try NativeTheseusWorker.restored(saved.checkpoint)
        if mode == .failed {
            try require(checkpoint.effects.filter(\.undone).map(\.outcome) == ["failed"] && !result.report.contains("Not run:")
                        && result.report.components(separatedBy: "Apple Weather").count == 2,
                        "The answer reports one failed dispatch: \(result.report)")
        } else {
            let count = mixed ? 4 : 1
            try require(checkpoint.effects.filter(\.undone).count == (mixed ? 4 : 2)
                        && result.report.components(separatedBy: "Not run:").count == count + 1 && result.report.contains(NativeHandedOffGate.unsure.reason)
                        && message?.text.components(separatedBy: "Not run:").count == count + 1,
                        "The saved attempts keep one visible explanation per unresolved lookup: \(result.report)")
        }
        try require(result.report.contains(answer) && !result.report.contains("I checked Apple Weather.") && result.sources.map(\.url) == ["https://weather.example/rain"],
                    "The validated web answer keeps its citation and makes no native success claim: \(result.report)")
        let checks = rig.model.checkAsked.map { SelfTest.restrictionAction($0.messages.last?.content ?? "") }
        try require(rig.harness.model.matchCalls.first?.contains("Read web page [1]") == true,
                    "The reply check sees the actual page read separately from the missing native lookup")
        if mixed {
            try require(result.report.contains("Portland, Maine") && result.report.contains("3 days") && result.report.contains("using device location")
                        && result.report.contains(NativeHandedOffGate.ruledOut.reason),
                        "The other place, period and device refusal stay visible: \(result.report)")
        } else if mode == .repeated {
            try require(checks.filter { $0.contains(#""Portland, Oregon""#) }.count == 3 && checks.filter { $0.contains(#""Portland, OR""#) }.count == 3,
                        "The instruction checker sees each named city on every attempt: \(checks)")
        }
        try require(try NativeCompanionPromiseFixture.delivered(rig.harness, saved) == 1, "A web result and incomplete weather check deliver once")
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
        guard let foreign = NativeWeatherLookup(tool, ["place": .string("Portland, Oregon, Canada")]) else {
            throw NativeToolError.failed("Missing weather lookup")
        }
        try NativeTaskFixture.require(foreign.confirmed(by: fixture, request: "Check Portland, Oregon.") == [foreign.action],
                                      "A foreign country cannot clear the requested US city by dropping its country")
    }

    @MainActor
    private static func cityRead(theseus: Bool = true, first: String = #"{"place":"Portland, Oregon","days":1}"#,
                                 declined: Bool = false, grouped: Bool = false, missing: Bool = false, stop: Bool = false,
                                 reverse: Bool = false, failedFirst: Bool = false, finished: Bool = true) async throws {
        let require = NativeTaskFixture.require
        let question = "Get the current weather for Portland, Oregon. Do not use device location."
            + (reverse ? " Include the local observation date and time." : "")
        let second = reverse ? #"{"place":"Portland, OR, US","days":1}"# : #"{"place":"Portland, Oregon, United States","days":1}"#
        let reply = missing ? "I couldn't check the weather." : "Portland is clear at 8°C."
            + (reverse ? " Observed January 14 at 11:57 PM PST." : "")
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
            return .text(NativeRequestAuthorizer.refusalCheckReply(calls.count == 3 || failedFirst ? .notRuledOut : decision))
        })
        rig.harness.model.match { _ in #"{"claims": true}"# }
        let fixture = report(place: reverse ? "Portland, Oregon" : "Portland", wind: 12.123456789012345,
                             observedAt: try Date("2027-01-15T07:57:23Z", strategy: .iso8601), timeZone: "America/Los_Angeles")
        let tools = NativeWeatherTools.definitions(source: NativeWeatherSource(available: { true }, fetch: { request in
            reads.hit()
            guard request.place == (reverse ? "Portland, OR, US" : "Portland, Oregon, United States"), !missing else { throw NativeWeatherFailure.unavailable }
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
            try require(saved.effects.filter(\.undone).count == 2 && reads.count == (failedFirst ? 2 : 0), "Only the authorized attempts dispatch")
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
        try require(record.state == .completed && reads.count == (failedFirst ? 3 : 1) && (result.weatherResult != nil) == !missing,
                    "Only the checked proposal may return weather: \(first) \(declined) \(missing), \(reads.count) reads, \(rig.model.checkAsked.count) checks, \(record.state)")
        try require((message?.delivery?.finished == true) == finished && result.report.contains("Not run:") == (!finished && !missing),
                    "Only matching weather resolves unchecked proposals: \(first), \(result.report)")
        if !finished && !grouped && !missing {
            try require(result.report.components(separatedBy: "Not run:").count == 2
                        && result.report.contains(declined ? NativeHandedOffGate.ruledOut.reason : NativeHandedOffGate.unsure.reason),
                        "An unresolved or explicitly refused read has one explanation: \(result.report)")
        }
        if grouped {
            let effects = try NativeTheseusWorker.restored(reopened.checkpoint).effects
            try require(effects.first?.settled == true && effects.filter(\.undone).count == 1,
                        "The exact retry resolves the skipped weather lookup and leaves the invalid sibling open")
        }
        if finished {
            let stamp = "2027-01-14T23:57:23-08:00"
            let shown = rig.model.work.allRequests.joined().contains { $0.role == "tool" && $0.content.contains(stamp) }
            try require(shown && result.weatherResult?.contains(stamp) == true, "The companion receives and saves the local observation before midnight")
            try require(result.report == reply && message?.text.contains(reply) == true && rig.harness.model.matchCalls.isEmpty
                        && NativeWeatherAttribution.report(in: message?.toolActivities ?? []) == fixture,
                        "The receipt-backed weather answer reaches chat without a false correction")
        }
        try require(try NativeCompanionPromiseFixture.delivered(rig.harness, reopened) == 1, "Weather delivers once after restart")
    }
}
