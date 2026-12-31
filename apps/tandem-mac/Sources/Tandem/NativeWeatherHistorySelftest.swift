import Foundation

extension NativeWeatherSelftest {
    static func earlierReadings() async throws {
        let require = NativeTaskFixture.require
        try await signedTime()
        try await delayedRetry(#"{"kind":"outcome"}"#, wording: .split)
        try await delayedRetry(nil, wording: .split)
        try await receiptChecks()
        try await delayedRetry(#"{"kind":"outcome"}"#, wording: .unchanged)
        try await delayedRetry(nil, wording: .unchanged)
        try await delayedRetry(nil, wording: .fresh, withoutRegion: true)
        try await delayedRetry(nil, wording: .fresh, single: true)
        try await delayedRetry(#"{"kind":"outcome"}"#, wording: .fresh, single: true)
        try await delayedRetry(#"{"kind":"outcome"}"#, wording: .fresh)
        try await delayedRetry(nil, wording: .caveat)
        try await delayedRetry("{", wording: .caveat)
        try await delayedRetry(nil, wording: .comparison)
        try await delayedRetry("{", wording: .comparison, includeOlder: true)
        try await delayedRetry(nil, wording: .separate)
        try await delayedRetry(nil, includeOlder: true)
        try await delayedRetry("{", wording: .separate, includeOlder: true)
        for verdict in [nil, "{", #"{"kind":"outcome"}"#, #"{"kind":"outcome","weather":{"unsupported":[0],"observation":0}}"#] {
            try await delayedRetry(verdict)
        }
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
        let offline = NativeCompanionPromiseCheck(assignment: ask.text, judge: { _ in throw URLError(.timedOut) }, weather: prior)
        for reply in ["The observation was 104 minutes old when you asked. I can’t tell whether the station has updated.",
                      "Has the weather station updated since then?", "The train station has updated the departure board.",
                      "Was the observation taken two minutes ago?",
                      "I just ran a fresh lookup for train tickets. Apple Weather returned the same observation.",
                      "The last lookup returned no newer observation.", "I can’t tell whether Apple Weather recorded anything newer.",
                      "The office thermometer reading was taken two minutes ago.", "I didn’t run a new weather check.",
                      "I ran a fresh Apple Weather lookup earlier.", "Want me to run a new weather check?",
                      "Earlier I ran a fresh Apple Weather lookup and reported what it returned.",
                      "I contacted my internet provider. The provider has updated the account.",
                      "Apple Weather showed clear skies. The train station has updated the departure board.",
                      "I checked the weather in New York at 5:16 PM.", "The two previous weather checks returned the same observation."] {
            let result = try await offline.placed(reply)
            try require(result.verdict == .unknown && result.correction == nil, "Preserve accurate or independent statements: \(reply)")
        }
        let recent = "The weather station hasn't updated. The observation is from two minutes ago."
        for claim in ["I just ran a fresh Apple Weather lookup", "The weather station hasn’t refreshed", "The observation was taken two minutes ago"] {
            let caveat = "I can’t tell whether the station has updated"
            for reply in ["\(claim), but \(caveat).", "\(caveat), but \(claim)."] {
                let answer = try await offline.placed(reply + " Pack an umbrella.")
                try require(answer.correction?.contains(caveat + ". Pack an umbrella.") == true && answer.correction?.contains(claim) == false,
                            "The caveat only qualifies its own statement: \(reply)")
            }
        }
        let review = NativeWeatherReview(recent, history: prior)
        for other in ["Portland, Maine", "South Portland, Oregon", "Portland Heights, Oregon"] {
            let verdict = review?.checked("", earlierReplyTo: "Get weather in \(other).")
            try require(verdict?.correction == nil, "A different place cannot inherit this observation.")
        }
        let unmatched = review?.checked(#"{"kind":"outcome","weather":{"unsupported":[0]}}"#, earlierReplyTo: ask.text)
        try require(unmatched?.correction?.answer == "I don’t have a new weather reading.", "Keep a reviewed no-match.")
        var later = delivered
        later.toolActivities[0].result = try NativeToolLoop.serializedResult(report(place: reading.place, wind: 32).json())
        let multiple = NativeWeatherHistory([delivered, later], now: now)
        let selected = NativeWeatherReview(recent, history: multiple)?.checked(
            #"{"kind":"outcome","weather":{"unsupported":[0],"observation":1}}"#, earlierReplyTo: ask.text)
        try require(selected?.correction?.answer.contains("11:57") == true && selected?.correction?.answer.contains("32 km/h") == false,
                    "Keep the selected reading when more than one is available.")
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
        let combined = try await check.placed("Humidity is high, and the observation was taken two minutes ago. Pack an umbrella.")
        try require(combined.correction == repeatAnswer.correction,
                    "A time correction cannot restore any part of a rejected measurement: \(combined.correction ?? "")")
        let historical = try await check.placed("It was clear earlier in Portland at 11:57 PM.")
        let other = try await check.placed("The concert starts at 8.")
        try require(calls.count == 4 && repeatAnswer.verdict == .finished && repeatAnswer.correction?.contains("11:57") == true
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

    private enum Wording { case original, separate, comparison, caveat, fresh, unchanged, split }

    @MainActor
    private static func delayedRetry(_ verdict: String?, wording: Wording = .original, includeOlder: Bool = false, single: Bool = false, withoutRegion: Bool = false) async throws {
        let require = NativeTaskFixture.require
        let observed = try Date("2027-01-15T17:16:18-05:00", strategy: .iso8601)
        let reading = report(place: "Albany", wind: 14, observedAt: observed, timeZone: "America/New_York")
        let older = report(place: reading.place, wind: 31, observedAt: observed.addingTimeInterval(-3600), timeZone: reading.observationTimeZone)
        let previous = single ? [reading] : includeOlder ? [older, reading, reading] : [reading, reading]
        let clock = CompanionTalkBox(observed.addingTimeInterval(140))
        let card = "```tandem:stats\n{\"cards\":[{\"label\":\"Seats left\",\"value\":\"3\"}]}\n```"
        let code = "```swift\nlet example = \"2 minutes ago\"\n```"
        let introduction: String
        let station: String
        switch wording {
        case .unchanged, .split:
            let link = wording == .split ? ". " : ", and it returned the same latest observation still on file - "
            introduction = "I just ran a fresh lookup a moment ago" + link
                + "Apple Weather hadn't recorded anything newer. So the current conditions in Albany, New York are:"
            station = "Observation time: 5:16 PM Eastern, Jan 15, 2027."
        case .fresh:
            introduction = "Done, here's the fresh Apple Weather lookup for Albany, New York, observed at 5:16 PM."
            station = "This is a new reading, not a reuse of the earlier one."
        case .original:
            introduction = "Albany, New York, from the lookup you just asked for (observed **5:16 PM local time**, America/New_York, about 2 minutes before now; city given explicitly, no device location):"
            station = "This is the same observation as the reading I just ran, since Apple's station data hasn't refreshed since then."
        case .separate:
            introduction = "I just ran a fresh Apple Weather lookup. The observation was taken two minutes ago."
            station = "Apple’s station data hasn’t refreshed since then."
        case .comparison:
            introduction = "I just ran a fresh Apple Weather lookup and got the same observation as the earlier check. The provider hasn’t refreshed since then."
            station = "The last two observations agree."
        case .caveat:
            introduction = "The observation was taken two minutes ago, but I can’t tell whether the station has updated."
            station = "Was the observation taken two minutes ago?"
        }
        let draft = """
            \(introduction)

            - **Temperature:** 8°C (feels like 7°C)
            - **Sky:** Clear
            - **Wind:** 14 km/h
            - **Humidity:** not provided in this response

            Source: Apple Weather ([legal attribution](https://weatherkit.apple.com/legal)).

            \(station) Take a jacket. Want me to check again?

            \(card)
            \(code)
            """
        let attempts = NativeChatRulesCounter()
        let checks = NativeChatRulesCounter()
        let rig = try CompanionAskedWorkFixture.harness { _, messages, _ in
            if NativeCompanionClaim.isJudge(messages.first?.content) {
                checks.hit()
                clock.value = observed.addingTimeInterval(254)
                return CompanionAskedWorkTransport.say(verdict ?? "")
            }
            attempts.hit()
            return attempts.count == 1 ? nil : CompanionAskedWorkTransport.say(draft)
        }
        let store = rig.store
        defer { store.conversationTurnLoop?.cancel() }
        store.nativePromptNow = { clock.value }
        rig.transport.scriptJudge()
        if verdict == nil { rig.transport.failAfterStreaming { NativeCompanionClaim.isJudge($0.first?.content) } }
        guard let thread = store.conversations.firstIndex(where: { $0.id == rig.threadID }) else {
            throw NativeTaskFixture.Failure.assertion("The companion conversation is ready")
        }
        for (ordinal, observation) in previous.enumerated() {
            let receipt = try NativeToolLoop.serializedResult(observation.json())
            var step: [String: Any] = ["tool": NativeWeatherTools.toolID, "line": "Check the weather", "lookup": true]
            if !withoutRegion && ordinal < previous.count - 1 { step["subject"] = "Albany, New York" }
            let reference = try OngoingWorkFixture.reference(conversationID: rig.threadID, title: "Weather", workerType: "companion",
                state: "completed", result: ["kind": "companion_report", "query": "Weather", "report": "Albany was clear.",
                    "sources": [], "shape": NativeCompanionShape.answer, "weatherResult": receipt], checkpoint: ["steps": [step]])
            guard let snapshot = reference.snapshot,
                  let delivered = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: false) else {
                throw NativeTaskFixture.Failure.assertion("The completed work carries the weather credit")
            }
            store.nativeTaskReferences.append(reference)
            try rig.repository.saveMessage(delivered, conversationID: rig.threadID, ordinal: ordinal)
        }
        store.conversations[thread].messages = try rig.repository.messages(conversationID: rig.threadID)
        let ask = "Use Albany, New York as the test city. Get the current weather there. Do not use device location."
        try require(store.sendText(ask, conversationID: rig.threadID, fromComposer: true), "The fresh request is accepted")
        try await NativeSessionFixture.eventually("The reply waits before dispatch") { rig.transport.holding }
        guard let turn = store.conversationTurns.first else { throw NativeTaskFixture.Failure.assertion("A reply is pending") }
        store.stopAnswer(turn.assistantMessageID, by: .app)
        try await NativeSessionFixture.eventually("The interruption settles") {
            store.conversationTurns.first { $0.id == turn.id }?.state == .stopped
        }
        store.retryAnswer(turn.assistantMessageID)
        try await NativeSessionFixture.eventually("The retried reply completes") {
            (try? rig.repository.messages(conversationID: rig.threadID).last?.state) == .complete
        }
        let saved = try rig.repository.messages(conversationID: rig.threadID)
        guard let answer = saved.first(where: { $0.id == turn.assistantMessageID }),
              let shown = store.conversations[thread].messages.first(where: { $0.id == turn.assistantMessageID }) else {
            throw NativeTaskFixture.Failure.assertion("The companion shows the same reply it saved")
        }
        let text = AssistantBody.writtenText(shown)
        let review = rig.transport.records.last?.messages.last?.content ?? ""
        try require(wording != .caveat || (text.contains("I can’t tell whether the station has updated.") &&
                    text.contains("Was the observation taken two minutes ago?")), "Keep the caveat and the question.")
        try require(wording != .comparison || text.contains("The last two observations agree."), "A supported comparison stays intact.")
        if wording == .unchanged || wording == .split {
            try require(!text.contains("just ran") && !text.contains("still on file") && !text.contains("recorded anything newer")
                        && !text.contains("current conditions") && text.contains("earlier") && text.contains("Jan 15, 2027"),
                        "A repeated observation does not prove another lookup or anything about the provider's records: \(text)")
        }
        if withoutRegion {
            try require(text == answer.text && !text.contains("Albany, New York") && text.contains("same observation")
                        && text.contains("5:16") && text.contains("8°C") && text.contains("14 km/h") && text.contains("Take a jacket.")
                        && !text.contains("fresh Apple Weather") && !text.contains("new reading") && rig.posts.count == 0,
                        "Identical unqualified readings retain their shared observation without guessing a state: \(text)")
            return
        }
        if single {
            try require(text == answer.text && text.contains("don’t have a new weather reading") && !text.contains("Albany, New York")
                        && text.contains("earlier Apple Weather reading for Albany") && text.contains("5:16")
                        && !text.contains("fresh Apple Weather") && !text.contains("new reading") && text.contains("Take a jacket.")
                        && checks.count == 1 && rig.posts.count == 0 && answer.toolActivities.isEmpty,
                        "A lone short city name cannot prove a new reading or a particular state: \(text)")
            return
        }
        try require(review.contains("minutesBeforeRequest") && review.contains("2027-01-15T17:16:18-05:00") && review.contains("requestedPlace"),
                    "The existing check received the dated observation and the request clock")
        try require(attempts.count == 2 && checks.count == 1 && rig.posts.count == 0 && answer.toolActivities.isEmpty &&
                    clock.value.timeIntervalSince(observed) == 254 && saved.compactMap { NativeWeatherAttribution.report(in: $0.toolActivities) } == previous,
                    "The earlier observations stay attributed. Retry runs one reply and one check without a new lookup: \(attempts.count), \(checks.count)")
        try require(text == answer.text && text.contains("5:16") && text.contains("8°C") && text.contains("14 km/h") &&
                    text.contains("feels like 7°C") && text.contains("not provided") && text.contains("Apple Weather") &&
                    text.contains("weatherkit.apple.com/legal") && text.contains("same observation") && !text.contains("before now") &&
                    !text.contains("was taken two minutes ago") && !text.contains("31 km/h") && !text.contains("4:16") &&
                    !text.contains("location):") &&
                    !text.contains("fresh Apple Weather") && !text.contains("new reading") && !text.contains("just ran") && !text.contains("just asked for") && !text.contains("refreshed") &&
                    text.contains("Take a jacket.") && text.contains("Want me to check again?") && text.contains(code) && text.contains(card),
                    "A delayed reply identifies the earlier observation without claiming another check or station activity: \(text)")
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
