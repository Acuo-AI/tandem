import Foundation

extension NativeWeatherSelftest {
    static func earlierReadings() async throws {
        let require = NativeTaskFixture.require
        let reference = UUID().uuidString
        let stamp = "2027-01-14T23:57:23-08:00"
        let observed = try Date(stamp, strategy: .iso8601)
        let reading = report(place: "Portland, Oregon", observedAt: observed, timeZone: "America/Los_Angeles")
        let receipt = try NativeToolLoop.serializedResult(reading.json())
        let attribution = NativeToolActivity(id: reference + "-weather", toolID: NativeWeatherTools.toolID,
            name: NativeWeatherTools.toolName, title: "Check the weather", round: 1, request: "{}",
            result: receipt, state: .succeeded, confirmationRequired: false)
        var delivered = Message(role: .assistant, text: "It was clear.", toolActivities: [attribution])
        delivered.contentType = .deliveredResult
        delivered.delivery = NativeDeliveredMessage(referenceID: reference, kind: NativeDeliveredMessage.result, title: "", finished: false)
        let ask = Message(role: .user, text: "Get the current weather in Portland, Oregon without using my location.")
        let saved = try JSONEncoder().encode(NativeTurnHistoryMessage.snapshot([delivered], current: ask))
        let snapshot = try JSONDecoder().decode([NativeTurnHistoryMessage].self, from: saved)
        let restored = snapshot.map(\.message)
        for messages in [[delivered, ask], restored] {
            let history = NativeChatHistoryBuilder.build(messages: messages, systemPrompt: "")
            let summary = NativeChatCompactor.rendered(history)
            try require(history.flatMap(\.toolCalls).isEmpty && !history.contains { $0.role == "tool" }
                        && summary.contains(stamp) && summary.contains(reading.place) && summary.contains("Apple Weather"),
                        "A delivered observation is dated evidence of separate work, never a foreground location call")
        }
        try require(NativeWeatherAttribution.report(in: delivered.toolActivities) == reading, "History preserves the visible credit")
        for arguments in ["{}", #"{"place":"Portland, Oregon"}"#] {
            var direct = attribution
            direct.request = arguments
            let ordinary = NativeTurnHistoryMessage(Message(role: .assistant, text: "Clear.", toolActivities: [direct])).message
            let history = NativeChatHistoryBuilder.build(messages: [ordinary], systemPrompt: "")
            try require(history.first?.toolCalls.first?.arguments == arguments && history.first?.toolCalls.first?.id == direct.id
                        && history.dropFirst().first?.content == receipt, "A real foreground exchange survives with its original arguments")
        }
        let now = observed.addingTimeInterval(104 * 60)
        var changed = delivered
        changed.text = "A revised answer."
        let excluded = NativeWeatherHistory.settled([delivered], snapshot: [NativeTurnHistoryMessage(ask)], current: ask.id)
        let revised = NativeWeatherHistory.settled([changed], snapshot: snapshot, current: ask.id)
        let settled = NativeWeatherHistory.settled([delivered], snapshot: snapshot, current: ask.id)
        try require(excluded.isEmpty && revised.isEmpty && settled.count == 1, "Only unchanged results from the captured history count")
        var legacy = delivered
        legacy.delivery = nil
        legacy.text = NativeTaskDelivery.modelText(delivered.text)
        let recovered = NativeWeatherHistory.restoring([legacy], from: [delivered][...])
        try require(recovered.first?.toolActivities.isEmpty == true && recovered.first?.text.contains(stamp) == true,
                    "The original delivery identity also repairs a previously saved pending turn")
        guard let prior = NativeWeatherHistory(settled, now: now) else { throw NativeToolError.failed("Missing earlier weather") }
        try require(prior.evidence.contains(stamp) && prior.evidence.contains(#""minutesBeforeRequest":104"#)
                    && prior.evidence.contains("delivered result from separate work") && !prior.evidence.contains("humidity")
                    && NativeCompanionClaim.earlier([delivered]).isEmpty, "A recap carries the measured facts across the date boundary")
        let compact = NativeChatCompactor.inserting(NativeCompanionCompaction.summary("Earlier weather in Portland."),
            into: [.init(role: "system", content: "Answer the question."), .init(role: "user", content: ask.text)])
        func measure(_ messages: [NativeChatMessage]) -> NativeChatBudget {
            NativeChatBudget.measure(messages, window: .reported(4096), outputTokens: 512)
        }
        let fit = NativeHistoryFit(history: compact, budget: measure(compact), missing: [UUID()])
        let kept = prior.including(in: fit, request: ask.text, attempted: false, measure: measure)
        let otherTopic = prior.including(in: fit, request: "Explain sourdough starters.", attempted: false, measure: measure)
        let tight = prior.including(in: fit, request: ask.text, attempted: true) {
            NativeChatBudget.measure($0, window: .reported(256), outputTokens: 128)
        }
        try require(kept.history.first?.content.contains(stamp) == true && kept.budget == measure(kept.history) && !kept.budget.over
                    && kept.missing == fit.missing && kept.history.dropFirst() == compact.dropFirst()
                    && otherTopic.history == compact && tight.history == compact,
                    "Dated observations survive compaction within the measured budget without displacing other topics")
        let calls = NativeChatRulesCounter()
        let check = NativeCompanionPromiseCheck(assignment: ask.text, judge: { messages in
            calls.hit()
            guard let input = messages.last?.content, input.contains(stamp), input.contains("rainChance"),
                  messages.first?.content.contains("humidity") == true else { return "" }
            return input.contains("Humidity is high") ? #"{"kind":"outcome","weather":{"unsupported":[0],"observation":0}}"#
                : #"{"kind":"outcome"}"#
        }, weather: prior)
        let repeatAnswer = try await check.placed("Humidity is high. Pack an umbrella.")
        let historical = try await check.placed("It was clear earlier in Portland at 11:57 PM.")
        let other = try await check.placed("The concert starts at 8.")
        try require(calls.count == 3 && repeatAnswer.verdict == .finished && repeatAnswer.correction?.contains("11:57") == true
                    && repeatAnswer.correction?.contains("8°C") == true && repeatAnswer.correction?.contains("Pack an umbrella.") == true
                    && repeatAnswer.correction?.contains("Humidity") == false && historical.correction == nil && other.correction == nil,
                    "The existing reply check corrects an unmeasured fact while keeping independent advice and honest recaps")
        let code = "```swift\nlet current = 12\n```"
        let mixed = """
            This was less than an hour ago.
            ```tandem:stats
            {"cards":[{"label":"Current weather","value":"8°C"},{"label":"Tickets","value":"2"}]}
            ```
            \(code)
            """
        let caveat = "I couldn't check again. The earlier observation was clear."
        calls.reset()
        let match = NativeReplyMatch(asked: ask.text, done: [], notDone: ["Check the weather failed"],
            line: "I couldn't check the weather.", ask: { messages in
                calls.hit()
                guard let input = messages.last?.content, input.contains(stamp), input.contains("minutesBeforeRequest"),
                      !input.contains("let current") else { return nil }
                return input.contains("Current weather") ? #"{"claims":false,"weather":{"unsupported":[0,1],"observation":0}}"#
                    : #"{"claims":false}"#
            })
        let corrected = try await match.checkedAfterFailure(mixed, weather: prior)
        let honest = try await match.checkedAfterFailure(caveat, weather: prior)
        let display = String(mixed.drop(while: { !$0.isNewline }))
        let cardOnly = try await match.checkedAfterFailure(display, weather: prior)
        try require(cardOnly.contains("11:57") && !cardOnly.contains("Current weather") && cardOnly.contains(code)
                    && cardOnly.contains("Tickets") && cardOnly.contains(match.line) && calls.count == 2,
                    "A display by itself can repeat a measured value without a fresh call or another model check")
        let separate = display.replacingOccurrences(of: "Current weather", with: "Current fridge temperature")
        let office = display.replacingOccurrences(of: "Current weather", with: "Current office temperature")
        let dated = display.replacingOccurrences(of: "Current weather", with: "Earlier weather at 11:57 PM")
        let subtitled = display.replacingOccurrences(of: #""Current weather""#, with: #""Current weather","sub":"Observed yesterday""#)
        let otherCity = display.replacingOccurrences(of: "Current weather", with: "Current weather in Seattle")
        for independent in [separate, office, dated, subtitled, otherCity] {
            let retained = try await match.checkedAfterFailure(independent, weather: prior)
            try require(retained.contains(independent) && calls.count == 2,
                        "Identical values in an unrelated card or a dated recap are untouched: \(retained)")
        }
        try await shorterPlace(delivered, now: now, observed: observed, ask: ask.text, attribution: reading.attribution)
        try require(calls.count == 2 && honest == caveat && corrected.contains(code) && corrected.contains("11:57")
                    && !corrected.contains("Current weather") && !corrected.contains("less than an hour")
                    && TandemBlocks.segments(corrected).contains { if case .stats(_, let cards) = $0 { return cards.map(\.label) == ["Tickets"] }; return false },
                    "A failed direct attempt cannot refresh a card or change the clock. Independent cards, code and caveats survive: \(corrected)")
        var declined = delivered
        declined.toolActivities[0].state = .failed
        try require(NativeWeatherHistory([declined], now: now) == nil, "An unsuccessful read contributes no evidence")
        declined.delivery = nil
        declined.toolActivities[0].result = #"{"not_run":true}"#
        let attempted = NativeChatHistoryBuilder.build(messages: [declined], systemPrompt: "")
        try require(attempted.first?.toolCalls.first?.name == NativeWeatherTools.toolName
                    && NativeChatCompactor.rendered(attempted).contains("did not run"), "A real unsuccessful proposal stays unsuccessful in a summary")
    }

    private static func shorterPlace(_ delivered: Message, now: Date, observed: Date, ask: String, attribution: NativeWeatherReport.Attribution) async throws {
        let require = NativeTaskFixture.require
        let source = NativeWeatherReport(place: "Portland", observedAt: observed, observationTimeZone: "America/Los_Angeles",
            condition: "Rain", temperature: 46.4, feelsLike: 42, temperatureUnit: "°F", wind: 6, windUnit: "mph",
            rainChance: 1, days: [], alerts: [], attribution: attribution)
        var saved = delivered
        saved.toolActivities[0].result = try NativeToolLoop.serializedResult(source.json())
        let prior = NativeWeatherHistory([saved], now: now)
        let calls = NativeChatRulesCounter()
        let failure = "I couldn't check the weather directly."
        let match = NativeReplyMatch(asked: ask, done: [], notDone: ["Check the weather failed"], line: failure, ask: { messages in
            calls.hit()
            if messages.first?.content == NativeReplyMatch.sentencesPrompt { return #"{"supported":[1],"unsupported":[0]}"# }
            return #"{"claims":true,"weather":{"unsupported":[1],"observation":0}}"#
        })
        let current = #"{"label":"Current weather in Portland, Oregon","value":"46°F"}"#
        let humidity = #"{"label":"Current humidity","value":"100%"}"#
        let rain = #"{"label":"Current (rain)","value":"46°F","sub":"feels like 42°F"}"#
        let fridge = #"{"label":"Fridge","value":"46°F"}"#
        let located = #"{"label":"Current weather","value":"46°F","sub":"Portland, Oregon"}"#
        let moisture = #"{"label":"Current humidity","value":"100%","sub":"Portland, Oregon"}"#
        let temperature = #"{"label":"Current temperature","value":"46°F","sub":"Portland, Oregon"}"#
        let wind = #"{"label":"Current wind speed","value":"6 mph","sub":"Portland, Oregon"}"#
        let apparent = #"{"label":"Current feels like","value":"42°F","sub":"Portland, Oregon"}"#
        var direct = saved
        direct.delivery = nil
        direct.toolActivities[0].request = #"{"place":"Portland, Oregon"}"#
        let named = NativeWeatherHistory([direct], now: now)
        let east = NativeReplyMatch(asked: ask.replacingOccurrences(of: "Oregon", with: "Maine"), done: [], notDone: match.notDone,
                                    line: failure, ask: match.ask)
        for card in [current, located] {
            let display = "```tandem:stats\n{\"cards\":[" + card.replacingOccurrences(of: "Oregon", with: "Maine") + "]}\n```"
            let independent = try await match.checkedAfterFailure(display, weather: named)
            try require(independent == display, "A different city stays independent in either label or subtitle")
            for source in [prior, named] {
                let failed = try await east.checkedAfterFailure(display, weather: source)
                try require(failed == failure && calls.count == 0, "A different state cannot inherit weather from a matching city prefix: \(failed)")
            }
        }
        for cards in [[located], [moisture], [current], [humidity], [current, humidity], [rain, humidity, fridge],
                      [temperature, wind], [temperature, wind, humidity, apparent, fridge]] {
            let display = "```tandem:stats\n{\"cards\":[" + cards.joined(separator: ",") + "]}\n```"
            let answer = try await match.checkedAfterFailure(display, weather: named)
            try require(answer.contains("11:57") && answer.contains("Portland") && answer.contains(failure)
                        && !answer.contains("Current") && !answer.contains("100%") && calls.count == 0
                        && answer.contains("Fridge") == cards.contains(fridge), "Only the dated reading is supported after a failed attempt: \(answer)")
            let ambiguous = try await match.checkedAfterFailure(display, weather: prior)
            try require(ambiguous.contains(failure) && !ambiguous.contains("Current") && !ambiguous.contains("11:57")
                        && ambiguous.contains("Fridge") == cards.contains(fridge), "A short place alone cannot establish the state: \(ambiguous)")
        }
        let claims = "I successfully ran the lookup. Humidity is high."
        for extra in ["", " Take a coat."] {
            let settled = try await match.checkedAfterFailure(claims + extra, weather: named)
            try require(!settled.contains("successfully") && !settled.contains("Humidity") && settled.contains("11:57")
                        && settled.contains(failure) && settled.contains("Take a coat.") == !extra.isEmpty,
                        "After correcting the reading, the independent success claim still needs review: \(settled)")
        }
        try require(calls.count == 3, "The same failed-action reviews check the remaining claims without an extra weather pass")
    }
}
