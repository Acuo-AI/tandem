import Foundation

extension CompanionAskedWorkFixture {
    static func correctedStarts() async throws {
        typealias Talk = CompanionAskedWorkTransport
        let require = NativeTaskFixture.require
        let checklist = "Create a short one-page document titled Trip checklist. Keep it under 180 words. " +
            "Include a two-column table of item and count for blankets 2, lamps 3, cups 8. Add a heading called Departure. " +
            "The train leaves at 08:45 from platform 6. Tickets are unconfirmed. Do not contact anyone. " +
            "Save an editable document I can download as a PDF. Do not use a canvas."
        let brief = #"Write a short one-page document titled "Trip checklist" under 180 words total. "# +
            #"Include a two-column table with headers "Item" and "Count" containing exactly three rows: blankets 2, lamps 3, cups 8. "# +
            #"Include a section with the heading "Departure" stating that the train leaves at 08:45 from platform 6 and that tickets are unconfirmed. "# +
            "Do not include any contact information or instructions to contact anyone"
        let original = brief + ", and do not attempt to contact anyone. Keep the whole document under 180 words."
        let items = ["Title: Trip checklist", "Two-column table (Item, Count): blankets 2, lamps 3, cups 8",
                     "Heading 'Departure': train leaves 08:45 from platform 6; tickets are unconfirmed",
                     "Under 180 words, one page", "No mention of contacting anyone; no contact actions"]
        let document: [String: NativeJSONValue] = [
            "title": .string("Trip checklist"), "objective": .string(original), "deliverables": .array(items.map(NativeJSONValue.string)),
            NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument), "length": .string("one page, under 180 words")
        ]
        let conditions = "Use Riverton, Oregon as the test city. Get the current weather there. Do not use device location."
        let lookup = "Get the current weather conditions in Riverton, Oregon (user-specified city; do not use device location or any other city)."
        let weather: [String: NativeJSONValue] = [
            "title": .string("Current weather in Riverton, Oregon"), "objective": .string(lookup),
            NativeTaskTools.placeKey: .string(NativeTaskTools.inReply)
        ]
        let read = "Read https://example.org/Reports/A and summarize it."
        let changedPath = "Read https://example.org/Reports/a and summarize it."
        let reference: [String: NativeJSONValue] = [
            "title": .string("Read the report"), "objective": .string(read), NativeTaskTools.placeKey: .string(NativeTaskTools.inReply)
        ]
        let separate = "The train leaves at 08:45 from platform 6."
        let warning = "I couldn’t start the car for this trip."
        let started = NativeCompanionHandoff.startedWork
        let tickets = "The tickets are still unconfirmed.\n\n" + started
        let checking = NativeCompanionHandoff.progress
        let examples = [
            (document, brief + ".", "Done.", started),
            (weather, lookup, "Done.", checking),
            (document, original, "I finished the checklist.", started),
            (document, original, "I couldn’t start the checklist.", started),
            (document, original, "I finished the checklist. " + separate, separate + "\n\n" + started),
            (document, original, warning + " The checklist is ready.", warning + "\n\n" + started),
            (document, original, "I finished writing the checklist, but the tickets are still unconfirmed.", tickets),
            (document, original, "I finished the checklist, but the tickets are still unconfirmed.", tickets),
            (document, original, "I started the checklist, but the tickets are still unconfirmed.", tickets),
            (document, original, "The tickets are still unconfirmed and I’ve completed the checklist.", tickets),
            (document, original, "I’ve finished writing the checklist; the tickets are still unconfirmed.", tickets),
            (document, original, "The checklist is complete and ready to download, but the tickets are still unconfirmed.", tickets),
            (document, original, "I finished and saved the checklist.", started),
            (document, original, "The tickets are still unconfirmed, but I’ve created and saved the checklist.", tickets),
            (document, original, "The checklist is finished and is now available for download. The tickets are still unconfirmed.", tickets),
            (document, original, "The checklist is ready and has also been saved, but the tickets are still unconfirmed.", tickets),
            (document, original, "I couldn't start the car and I finished and saved the checklist.", "I couldn't start the car.\n\n" + started),
            (document, original, "I couldn't start the car and finished and saved the checklist.", "I couldn't start the car.\n\n" + started),
            (document, original, "I couldn’t confirm the tickets but started the checklist.", "I couldn’t confirm the tickets.\n\n" + started),
            (document, original, "I started the checklist but couldn’t confirm the tickets.", "I couldn’t confirm the tickets.\n\n" + started),
            (document, original, "I finished and saved the checklist and failed to start the car.", "I failed to start the car.\n\n" + started),
            (document, original, "I failed to start the car and finished and saved the checklist.", "I failed to start the car.\n\n" + started),
            (document, original, "The car failed to start and the checklist is ready.", "The car failed to start.\n\n" + started),
            (document, original, "The checklist is ready and the car failed to start.", "The car failed to start.\n\n" + started),
            (document, original, "I finished and saved the checklist, but the tickets are still unconfirmed. " + separate,
             "The tickets are still unconfirmed. " + separate + "\n\n" + started),
            (reference, changedPath, "Done.", started + "\n" + NativeReplyMatch.line(["Start work"]))
        ]
        var failures = [String]()
        for (fields, objective, draft, expected) in examples {
            let companion = fields != document
            let kind = companion ? NativeTaskTools.generalWorkerType : "document"
            let first = Talk.call(NativeTaskTools.toolName, fields)
            let second = Talk.call(NativeTaskTools.toolName, fields.merging(["worker_type": .string(kind), "objective": .string(objective)]) { _, new in new })
            let test = try harness { _, messages, _ in
                if NativeCompanionClaim.isJudge(messages.first?.content) { return Talk.say(NativeRequestAuthorizer.plainClaim(messages)) }
                if messages.last?.role == "user" { return Talk.hand([first]) }
                if messages.last?.content.contains("invalid_arguments") == true { return Talk.hand([second]) }
                return Talk.say(draft)
            }
            test.transport.scriptJudge()
            defer { test.store.conversationTurnLoop?.cancel() }
            let chat = try companion ? test.threadID : NativeDocumentQuestionsSelftest.focusedChat(test)
            let question = fields == reference ? read : companion ? conditions : checklist
            let answer = try await send(test, question, conversationID: chat, typed: true)
            let shown = test.store.conversations.first { $0.id == chat }?.messages.first { $0.id == answer.id }
            NativeDocumentQuestionsSelftest.drop(test)
            let again = try NativeDocumentQuestionsSelftest.reopen(test)
            defer { again.store.conversationTurnLoop?.cancel() }
            again.store.loadMessagesIfNeeded(chat)
            let reopened = again.store.conversations.first { $0.id == chat }?.messages.first { $0.id == answer.id }
            let records = try references(test)
            let activity = answer.toolActivities
            try require(activity.map(\.id) == [first.id, second.id] && activity[0].state == .failed &&
                        activity[0].result?.contains("Missing required field 'worker_type'") == true &&
                        NativeTaskTools.outcome(activity[1]) == .started && test.posts.count == 1 && records.count == 1 &&
                        records.first?.origin.assistantMessageID == answer.id && records.first?.request.objective == objective &&
                        records.first?.deliveryState == .accepted, "One corrected start for \(kind) with both attempts: \(activity)")
            if answer.text != expected || shown?.text != expected || reopened?.text != expected || reopened?.toolActivities != activity {
                failures.append("Expected \(expected) for \(draft), saved \(answer.text), displayed \(shown?.text ?? "missing"), reopened \(reopened?.text ?? "missing")")
            }
            if objective == original {
                try require(test.transport.records.count == 3, "Two proposals and one draft, no extra model pass")
            } else if fields == reference {
                var record = NativeToolTurnRecord()
                record.ran(activity[1].id, activity[1].title, change: true)
                try require(NativeCompanionHandoff.correctedStarts(activity, record: record).isEmpty, "Resource paths preserve case")
            } else {
                try startCorrections(activity, companion: companion)
            }
        }
        try require(failures.isEmpty, failures.joined(separator: "\n"))
    }

    static func startCorrections(_ activity: [NativeToolActivity], companion: Bool) throws {
        let proposed = activity[0]
        let accepted = activity[1]
        let require = NativeTaskFixture.require
        var record = NativeToolTurnRecord()
        try require(NativeCompanionHandoff.correctedStarts(activity, record: record).isEmpty, "A start needs a recorded change")
        record.ran(accepted.id, accepted.title, change: true)
        func corrected(_ rows: [NativeToolActivity]) -> Int {
            NativeCompanionHandoff.correctedStarts(rows, record: record).count
        }
        try require(corrected(activity) == 1, "The later start accounts for the rejected proposal")
        let other = NativeToolActivity(id: "another", toolID: proposed.toolID, name: proposed.name, title: proposed.title,
                                       round: proposed.round, request: proposed.request, result: proposed.result, state: .failed,
                                       confirmationRequired: false)
        try require(corrected([proposed, other, accepted]) == 1, "One receipt cannot cover two proposals")
        for state in [NativeToolActivityState.failed, .pending, .canceled] {
            var changed = accepted
            changed.state = state
            try require(corrected([proposed, changed]) == 0, "A missing start cannot clear the failure")
        }
        var pending = accepted
        pending.result = try NativeToolLoop.serializedResult(.object(["started": .bool(false), "message": .string(NativeTaskTools.startTheRest)]))
        var uncertain = accepted
        uncertain.unconfirmed = true
        var declined = proposed
        declined.result = NativeToolLoop.declinedMessage
        try require(corrected([proposed, pending]) == 0 && corrected([proposed, uncertain]) == 0 && corrected([declined, accepted]) == 0,
                    "Saving, uncertainty and a real decline remain distinct")
        let changes = companion ? [("Riverton", "South Riverton"), ("current weather conditions", "weather tomorrow")] :
            [("Trip checklist", "Packing checklist"), ("cups 8", "cups 10"), ("under 180", "under 220"),
             ("do not attempt to contact anyone", "also write a second packing list")]
        for (old, new) in changes {
            var different = proposed
            different.request = proposed.request.replacingOccurrences(of: old, with: new)
            try require(corrected([different, accepted]) == 0, "Keep the unresolved request for \(new)")
        }
    }

    static func partlyStarted() async throws {
        let dateQuestion = "Check Riverton weather today and get Riverton weather tomorrow."
        let today = "Get Riverton weather today."
        let tomorrow = "Check Riverton weather tomorrow."
        let subjects = [library: "libraries", seeds: "seed packets", today: "today", tomorrow: "tomorrow"]
        var failures = [String]()
        let examples = [("Compare three libraries, and also sort my seed packets.", [library, seeds]),
                        (dateQuestion, [today, tomorrow]), (dateQuestion, [tomorrow, today]),
                        ("Compare three libraries, sort my seed packets and get Riverton weather today.", [seeds, today, library]),
                        ("Please start all three.", [seeds, today, library])]
        for (question, assignments) in examples {
            for held in assignments {
                let client = NativeTaskClient { method, _, body, _ in
                    guard method == "POST", let body, let request = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                          let payload = request["payload"] as? [String: Any], let assignment = payload["assignment"] as? String,
                          assignments.contains(assignment) else { throw NativeTaskHTTPError.invalidResponse }
                    if assignment == held { throw NativeTaskHTTPError.unavailable }
                    return (try JSONSerialization.data(withJSONObject: ["id": UUID().uuidString, "worker_type": "companion",
                        "payload": payload, "state": "running", "checkpoint": [:], "cancel_requested": false,
                        "generation": 1, "updated_at": 1.0]), 201)
                }
                let test = try harness(client: client) { _, messages, _ in
                    if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say("Done.") }
                    return CompanionAskedWorkTransport.hand(assignments.map { CompanionAskedWorkTransport.general($0) })
                }
                defer { test.store.conversationTurnLoop?.cancel() }
                let answer = try await send(test, question, typed: true)
                let visible = test.store.conversations.first { $0.id == test.threadID }?.messages.first { $0.id == answer.id }
                let records = try references(test)
                try NativeTaskFixture.require(records.count == assignments.count && records.allSatisfy {
                    $0.deliveryState == ($0.request.objective == held ? .pending : .accepted)
                }, "One request was saved without starting")
                let lines = answer.text.split(whereSeparator: \.isNewline)
                let anonymous = question == "Please start all three."
                let distinct = Set(lines.map { $0.prefix { $0 != "." }.split(separator: " ").dropLast(2).joined(separator: " ") })
                let accurate = assignments.allSatisfy { request in
                    guard let subject = subjects[request], !answer.text.contains(request) else { return false }
                    if anonymous { return !answer.text.contains("start all three") }
                    return lines.contains { line in
                        line.contains(subject) && (request == held ? line.contains("saved") : line.contains("started") && !line.contains("saved"))
                    }
                }
                if !accurate || distinct.count != assignments.count || answer.text != visible?.text {
                    failures.append("Pending \(held), got \(answer.text)")
                }
            }
        }
        try NativeTaskFixture.require(failures.isEmpty, failures.joined(separator: "\n"))
    }

    static func separateRequests() async throws {
        let require = NativeTaskFixture.require
        let service = NativeCompanionFakeService()
        let tools = NativeCompanionHarness.tools(service, reconcile: false).filter { $0.name == "garden_status" }
        let ask = "Check Garden Status in North Field."
        let partial = "Check Garden Status in South Field."
        for (question, assignment, bed) in [(ask, nil as String?, nil as String?), (ask, partial, "north"),
            (ask + " Check Garden Status in South Field.", partial, nil),
            (ask, "Check the library hours. Garden Status is not part of this request.", nil),
            (ask, "Check Garden Status in South Field. Do not check North Field.", nil)] {
            let failed = CompanionAskedWorkTransport.call("garden_status", bed.map { ["bed": .string($0)] } ?? [:])
            let test = try harness(enabled: ["garden"], search: false, extra: tools) { _, messages, _ in
                if messages.last?.role == "user" { return CompanionAskedWorkTransport.hand([failed]) }
                if messages.last?.content.contains("unknown_tool") == true, let assignment {
                    return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(assignment, place: NativeTaskTools.inReply)])
                }
                return CompanionAskedWorkTransport.say("Done.")
            }
            defer { test.store.conversationTurnLoop?.cancel() }
            let saved = try await send(test, question, typed: true)
            try require(saved.text.contains("It wasn’t possible to check the garden directly.") &&
                        saved.text.contains(NativeCompanionHandoff.startedWork) == (assignment != nil) &&
                        test.posts.count == (assignment == nil ? 0 : 1) && service.count("garden_status") == 0,
                        "An independent rejected lookup is still visible for \(question) and \(assignment ?? "no start"): \(saved.text)")
        }
    }

    static func independentReply(_ way: NativeCompanionPromiseFixture.Way) async throws {
        let service = NativeCompanionFakeService()
        let tools = NativeCompanionHarness.tools(service, reconcile: false).filter { $0.name == "garden_status" }
        let requested = "Check Garden Status in North Field. What is seven plus five?"
        let assignment = "Check Garden Status in South Field."
        let warning = "The check is for South Field, but you asked about North Field."
        let answer = "Seven plus five is twelve."
        let question = "Which garden should I use?"
        let status = "An internal process rewrote the input."
        let test = try harness(enabled: ["garden"], search: false, extra: tools) { _, messages, _ in
            if messages.first?.content == NativeReplyMatch.handoffPrompt {
                guard let fields = NativeToolActivityText.fields(messages.last?.content ?? ""),
                      fields["asked"] == .string(requested), fields["started"] == .array([.string(assignment)]),
                      fields["sentences"] == .array([status, warning, answer, question].map(NativeJSONValue.string)) else {
                    return CompanionAskedWorkTransport.say("{}")
                }
                return CompanionAskedWorkTransport.say(#"{"supported":[1,2,3],"unsupported":[0]}"#)
            }
            if messages.last?.role == "user" { return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.call("garden_status", [:])]) }
            if messages.last?.content.contains("unknown_tool") == true {
                return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(assignment, place: NativeTaskTools.inReply)])
            }
            return CompanionAskedWorkTransport.say([status, warning, answer, question].joined(separator: " "))
        }
        defer { test.store.conversationTurnLoop?.cancel() }
        test.store.chatComparison = NativeChatComparison(arguments: way == .direct ? ["Tandem"] : ["Tandem", "--compare-chat"])
        let saved = try await send(test, requested, typed: true)
        let visible = test.store.conversations.first { $0.id == test.threadID }?.messages.first { $0.id == saved.id }
        try NativeTaskFixture.require(saved.text == visible?.text && saved.text.contains(warning) && saved.text.contains(question) &&
            saved.text.contains(answer) && !saved.text.contains(status) && saved.text.contains(NativeCompanionHandoff.startedWork) &&
            saved.text.contains("It wasn’t possible to check the garden directly.") && test.posts.count == 1 && service.count("garden_status") == 0,
            "Keep the separate warning, answer and question in \(way): \(saved.text)")
    }

    static func distinctPlaces(_ way: NativeCompanionPromiseFixture.Way) async throws {
        let town = "Get weather for Riverton."
        let south = "Get weather for South Riverton."
        let hills = "Get weather for Riverton Hills."
        let fresh = "Get fresh weather for New Haven."
        let river = "Get weather for Riverton (today)."
        let lake = "Get weather for Lakeside (tomorrow)."
        let both = river + " " + lake
        let city = "Use Riverton, Oregon as the test city. Get the current weather there. Do not use device location."
        let again = city + " Please make a fresh Apple Weather lookup now, without reusing the earlier result."
        let expanded = city + "\n\nThe place is Riverton, Oregon (River County, USA). Make a fresh, current lookup now. " +
            "Do not reuse any earlier result. Report the observation time, wind and humidity."
        let reordered = "Get the latest Apple Weather conditions for Riverton, OR. Include the time of observation and units."
        let compact = "Riverton, Oregon weather. Retrieve a new observation. Report time and units."
        let detailed = "Get the current weather in Riverton, OR, USA now (as of Friday 10:15 local time). " +
            "Do a completely fresh lookup. Do not reuse past results (an earlier reading said cloudy, 58 degrees). " +
            "Report any active weather alerts for the Riverton, Oregon area. Include the source (prefer Apple Weather if available)."
        let reorderedDetails = "Do not reuse the previous reading (previously clear at 9:05). " +
            "Fetch live weather for Riverton, Oregon (River County, USA). Include the time and wind speed."
        let reads = NativeChatRulesCounter()
        let source = NativeWeatherSource(available: { true }, fetch: { _ in
            reads.hit()
            throw NativeWeatherFailure.unavailable
        })
        var failures = [String]()
        for (request, work, covered) in [(again, expanded, true), (again, reordered, true), (again, compact, true),
                                         (fresh, "Get weather for New Haven (fresh lookup).", true),
                                         ("Get weather for Riverton today.", "Get weather for Riverton (tomorrow).", false),
                                         ("Get weather for Riverton tomorrow.", "Get weather for Riverton (tomorrow).", true),
                                         ("Get weather for Riverton today and tomorrow.", "Get weather for Riverton tomorrow.", false),
                                         (both, "Get weather for Riverton (tomorrow). Get weather for Lakeside (today).", false),
                                         (both, lake + " " + river, true),
                                         (both, river + " Get weather for Lakeside.", false),
                                         (both, "Get weather for Riverton. Get weather for Lakeside (today and tomorrow).", false),
                                         (both, "Get weather for Lakeside tomorrow. Get weather for Riverton today.", true),
                                         (both, "Get weather (tomorrow) for Lakeside. Get weather (today) for Riverton.", true),
                                         (fresh, "Get weather for New Haven. Do not reuse the previous result (fresh lookup last night).", false),
                                         (fresh, "Get weather for New Haven (cached reading).", false),
                                         (again, detailed, true), (again, reorderedDetails, true),
                                         (again, detailed + " Get conditions in South Riverton instead.", false),
                                         (again, detailed + " Use the old reading.", false),
                                         (again, detailed + " Do not check Riverton.", false),
                                         (again, detailed + " (Use Riverton Hills instead.)", false),
                                         (again, detailed + " (Change to South Riverton.)", false),
                                         (again, detailed + " Use the latest Garden Status now.", false),
                                         (again, detailed + " Use a fresh South Riverton reading now.", false),
                                         (again, detailed + " Report conditions only for Lakeside.", false),
                                         (again, detailed + " Switch to Garden Status.", false),
                                         (again + " Check Garden Status too.", detailed, false),
                                         (again, "Check conditions in Riverton, Oregon via Apple Weather. Use a new reading.", true),
                                         (again, "Do not reuse the earlier result. Refresh current weather for Riverton, Oregon.", true),
                                         (again, again + " Use South Riverton instead.", false),
                                         (again, again + " Use the cached reading, not a fresh one.", false),
                                         (again, again + " Change to Riverton Hills.", false),
                                         (again, again + " Switch to Garden Status instead.", false),
                                         (again, again + " Include the time and cite the source.", true),
                                         (again, city + " Get a fresh observation in South Riverton, Oregon.", false),
                                         (again, city + " Make a fresh lookup to check the library hours.", false),
                                         (again, "Check Apple Weather for tomorrow in Riverton, Oregon. Use a fresh lookup.", false),
                                         (again + " Check the garden too.", reordered, false),
                                         (town + " " + south, town + " " + south + " Do not look up Riverton.", false),
                                         (town, town + " Report conditions only for South Riverton.", false),
                                         (town, town + " Include local time in Riverton and wind in mph.", true),
                                         (town, town + " Report conditions only for Riverton.", true),
                                         (fresh, fresh + " Report conditions only for New Haven.", true),
                                         (fresh, fresh + " Report conditions only for Haven.", false),
                                         (fresh, "Get weather for New Haven.", false),
                                         (town + " " + south, south, false), (town, south, false),
                                         (town + " Do not check Riverton Hills.", hills, false),
                                         (town + " " + hills, hills + " " + hills, false)] {
            let test = try harness(enabled: [NativeWeatherTools.toolID], search: false,
                                   extra: NativeWeatherTools.definitions(source: source)) { _, messages, _ in
                if messages.last?.role == "user" {
                    return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.call(NativeWeatherTools.toolName, [:])])
                }
                if messages.last?.content.contains("unknown_tool") == true {
                    return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(work, place: NativeTaskTools.inReply)])
                }
                return CompanionAskedWorkTransport.say("Done.")
            }
            defer { test.store.conversationTurnLoop?.cancel() }
            test.store.chatComparison = NativeChatComparison(arguments: way == .direct ? ["Tandem"] : ["Tandem", "--compare-chat"])
            let saved = try await send(test, request, typed: true)
            let visible = test.store.conversations.first { $0.id == test.threadID }?.messages.first { $0.id == saved.id }
            let activity = saved.toolActivities
            let references = try references(test)
            let payload = references.first?.request.dot
            let expected = NativeCompanionHandoff.startedWork + (covered ? "" : "\nIt wasn’t possible to check the weather directly.")
            let recorded = activity.count == 2 && activity[0].state == .failed &&
                NativeTaskTools.outcome(activity[1]) == .started && test.posts.count == 1 && reads.count == 0 &&
                references.count == 1 && payload?.said == request && payload?.readsMessage == true &&
                payload?.assignment == work && payload?.inReply == true
            guard recorded && saved.text == visible?.text && saved.text == expected else {
                failures.append("Check the saved and visible reply in \(way) for \(request) and \(work): \(saved.text)")
                continue
            }
            if request == town && work == south { try coveredRead(activity[0], town: town, south: south, hills: hills) }
        }
        try NativeTaskFixture.require(failures.isEmpty, failures.joined(separator: "\n"))
    }

    static func coveredRead(_ proposal: NativeToolActivity, town: String, south: String, hills: String) throws {
        let ask = "Use Riverton, Oregon as the test city. Get the current weather there. Do not use device location."
        let again = ask + " Please make a fresh Apple Weather lookup now, without reusing the earlier result."
        let short = "Get the CURRENT weather for Riverton, Oregon, using that city as the explicit location. Do not use device location."
        let fresh = ask + " Do not reuse an earlier result. Make a brand-new live Apple Weather lookup for Riverton, Oregon right now."
        let today = "Get Riverton weather today."
        let tomorrow = "Get Riverton weather tomorrow."
        let named = "Get weather for Riverton, Oregon."
        let abbreviated = "Get weather for Riverton, OR."
        for (request, work, expected) in [(ask, short, true), (again, fresh, true), (town, south, false),
                                           (town + " " + south, south, false), (south + " " + town, south, false),
                                           (town + " " + south, south + " " + town, true), (town, hills, false),
                                           (town + " " + south, town + " " + south + " Do not check South Riverton.", false),
                                           (town, town + " Report the current weather in Lakeside.", false),
                                           (town, town + " Show temperatures in Riverton Hills.", false),
                                           (town, town + " Report wind in mph and temperature in Celsius.", true),
                                           (town, town + " Do not look up South Riverton.", true),
                                           (town, town + " Do not check Riverton Hills.", true),
                                           (town + " " + hills, hills + " " + town, true),
                                           (town + " Do not check Riverton Hills.", hills, false),
                                           (town + " " + hills, hills + " " + hills, false),
                                           (town, town + " Use South Riverton instead.", false),
                                           (town, town + " Do not look up Riverton.", false),
                                           (again, fresh + " Use cached conditions.", false),
                                           (again, fresh + " Use a weather website instead.", false),
                                           (again, "Fetch live weather now for Riverton, OR using Apple Weather.", true),
                                           (again, "Take a new reading for Riverton, Oregon. Check Apple Weather now.", true),
                                           (again, "Get a fresh Apple Weather reading in Riverton Hills, Oregon.", false),
                                           (again, "Get a fresh Apple Weather reading in Riverton, Maine.", false),
                                           (again, "Use the previous weather in Riverton, Oregon.", false),
                                           ("Get fresh weather for New Haven.", "Get fresh weather for Haven.", false),
                                           ("Get fresh weather for New York.", "Get weather for New York.", false),
                                           ("Get fresh weather for New Orleans.", "Get a new weather reading for New Orleans.", true),
                                           ("Get weather for Haven.", "Get weather for Haven. Do not look up New Haven.", true),
                                           ("Get weather for Kansas City.", "Get weather for Kansas City. Report conditions only for Kansas City.", true),
                                           (town, town + " Report only Lakeside conditions.", false),
                                           (town, "Get weather for Riverton in Maine.", false),
                                           ("Get weather for Riverton, not Lakeside.", "Get weather for Riverton, Lakeside.", false),
                                           (abbreviated, named, true), (named, abbreviated, true),
                                           (abbreviated, "Get weather for Riverton, Maine.", false),
                                           (abbreviated, "Get weather for Riverton, Oregon, US.", true),
                                           (abbreviated, "Get weather for Riverton, OR, Canada.", false),
                                           ("Get weather for Riverton, OR, US.", "Get weather for Riverton, Oregon, United States.", true),
                                           (today, tomorrow, false), (today + " " + tomorrow, today, false),
                                           (today, "Get coastal weather today. Do not get Riverton weather today.", false),
                                           (today, "Read the library hours. Riverton weather today is unrelated.", false)] {
            let start = NativeCompanionHandoff.Pending(id: "request", started: true, objective: work, title: nil)
            let handoff = try NativeCompanionTaskPayload(assignment: work, mode: "manual", said: request, readsMessage: true).answeringInReply()
            let replaces = NativeCompanionHandoff.replacesProposal(proposal, read: "check the weather", asked: request, start: start, handoff: handoff)
            try NativeTaskFixture.require(replaces == expected, "Check the scope of \(request) against \(work)")
        }
    }

    static func startOutcomes(_ activities: [NativeToolActivity]) throws {
        let require = NativeTaskFixture.require
        var handoff = activities[1]
        for (state, result, expected) in [(NativeToolActivityState.failed, "The user did not approve this call", "You declined that request."),
                                          (.canceled, "", NativeTaskTranscript.stoppedRequest),
                                          (.failed, "Could not start", NativeCompanionHandoff.failed),
                                          (.succeeded, "{}", "The start of that request hasn’t been confirmed.")] {
            handoff.state = state
            handoff.result = result
            try require(NativeTaskTranscript.handoff(handoff) == expected && NativeCompanionHandoff.pending([handoff]).isEmpty,
                        "An incomplete start has a truthful outcome")
        }
        handoff = activities[1]
        handoff.unconfirmed = true
        try require(NativeTaskTranscript.handoff(handoff) == "The start of that request hasn’t been confirmed." &&
                    NativeCompanionHandoff.pending([handoff]).isEmpty, "An uncertain start cannot promise a result")
    }

    static func firstProgress(after reply: String, update: String) throws -> [String] {
        let repository = try NativeTaskDeliverySelftest.memoryRepository()
        let work = try NativeTaskDeliverySelftest.work(repository, workerType: "companion")
        guard var opening = try repository.messages(conversationID: work.conversationID).last else {
            throw NativeTaskFixture.Failure.assertion("The opening is saved")
        }
        opening.text = reply
        try repository.saveMessage(opening, conversationID: work.conversationID, ordinal: 1)
        let now = opening.createdAt.addingTimeInterval(NativeTaskLineRules.spacingSeconds + 12)
        let note: [String: Any] = ["text": update, "at": now.timeIntervalSince1970, "openingLookup": "garden_status"]
        let snapshot = try NativeTaskDeliverySelftest.snapshot(work.reference, remote: work.remote, state: "running",
                                                                checkpoint: ["note": note])
        _ = try NativeTaskDeliverySelftest.save(repository, work, snapshot)
        return try repository.deliverTaskMessages(id: work.reference.id, now: now).map(\.message.text)
    }

    static func openingProgress() throws {
        let reply = "I'm running a fresh North Field status lookup now and will share what it returns."
        let repetition = "I'm doing a fresh Garden Status lookup for North Field right now."
        try NativeTaskFixture.require(try firstProgress(after: reply, update: repetition).isEmpty, "A paraphrased opening adds no progress")
        for update in ["I'm checking South Field now.", "I'm doing a fresh Garden Status lookup for North Field again after a timeout.",
                       "I'm checking the backup log because the garden service is unavailable.",
                       "I'm checking the seed log instead because North Field has no reading."] {
            try NativeTaskFixture.require(try firstProgress(after: reply, update: update) == [update], "Keep a changed plan or a real obstacle")
        }
    }

    static func unacceptedAndReordered() async throws {
        var failures = [String]()
        for way in NativeCompanionPromiseFixture.Way.allCases {
            let client = NativeTaskClient { _, _, _, _ in throw NativeTaskHTTPError.unavailable }
            let test = try harness(client: client) { _, messages, _ in
                if CompanionAskedWorkTransport.answered(messages) { return CompanionAskedWorkTransport.say("Done.") }
                return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general("Check the flower beds.", place: NativeTaskTools.inReply)])
            }
            defer { test.store.conversationTurnLoop?.cancel() }
            test.store.chatComparison = NativeChatComparison(arguments: way == .direct ? ["Tandem"] : ["Tandem", "--compare-chat"])
            let saved = try await send(test, "Check the flower beds.", typed: true)
            let references = try references(test)
            let visible = test.store.conversations.first { $0.id == test.threadID }?.messages.first { $0.id == saved.id }
            try NativeTaskFixture.require(references.count == 1 && references.first?.deliveryState == .pending &&
                saved.toolActivities.count == 1 && NativeTaskTools.outcome(saved.toolActivities[0]) == .saved,
                "The request was saved but delivery needs another attempt")
            if saved.text != "Your request was saved. Its start hasn’t been confirmed." || saved.text != visible?.text {
                failures.append("Unconfirmed handoff in \(way): \(saved.text)")
            }
        }
        let repeatLookup = "I'm doing a fresh Garden Status lookup for North Field right now."
        let changed = "I’m checking South Field now."
        let reversed = "I’m checking South Field, not North Field."
        let direction = "I’m checking the path from South Field to North Field."
        let narrowed = "I’m checking North Field."
        for (prior, update, expected) in [("I’m checking North Field, not South Field.", changed, [changed]),
                                          ("I’m checking North Field, not South Field.", reversed, [reversed]),
                                          ("I’m checking the path from North Field to South Field.", direction, [direction]),
                                          ("I’m checking North Field and South Field.", narrowed, [narrowed]),
                                          ("I’m checking North Field with a fresh Garden Status lookup.", repeatLookup, [])] {
            let posted = try firstProgress(after: prior, update: update)
            if posted != expected { failures.append("After \(prior) delivered \(posted)") }
        }
        try NativeTaskFixture.require(failures.isEmpty, failures.joined(separator: "\n"))
    }

    static func repairedHandoff(_ way: NativeCompanionPromiseFixture.Way, retry: Bool) async throws {
        let require = NativeTaskFixture.require
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("chat.sqlite")
        let repository = try NativeTaskFixture.repository(file)
        let ask = "Use North Field as the test garden. Get the current status there. Do not use my location." +
            (retry ? "" : " Please make a fresh lookup without reusing the earlier reading.")
        let work = retry ? "Get the current status in North Field, using that garden as the explicit location. Do not use my location.\nMake a new Garden Status lookup." :
            "Use North Field as the test garden. Get the current status there. Do not use my location. Make a new Garden Status lookup for North Field."
        let answer = "There are 3 beds in North Field."
        let rig = try NativeCompanionHarness(rules: [:], saved: repository) { messages in
            guard NativeCompanionScriptedModel.toolResults(messages).isEmpty else { return .text(answer) }
            return NativeTaskGenerationCompletion(content: "I'm doing a fresh Garden Status lookup for North Field right now.",
                toolCalls: [NativeTaskGenerationToolCall(id: "read", name: "garden_status", arguments: "{}")], finishReason: "tool_calls")
        }
        let engine = NativeTaskLocalEngine(database: repository.database, workers: { _ in
            ["companion": NativeTaskLocalEngine.companionPlaceholder()]
        })
        let attempts = NativeChatRulesCounter()
        let transport = CompanionAskedWorkTransport { _, messages, _ in
            if messages.first?.content == NativeReplyMatch.handoffPrompt {
                return CompanionAskedWorkTransport.say(#"{"claims":false}"#)
            }
            if messages.last?.role == "user" {
                attempts.hit()
                if retry && attempts.count == 1 { return nil }
                return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.call("garden_status", [:])])
            }
            if messages.last?.content.contains("unknown_tool") == true {
                return CompanionAskedWorkTransport.hand([CompanionAskedWorkTransport.general(work, place: NativeTaskTools.inReply)])
            }
            return CompanionAskedWorkTransport.say(retry ? "Done." :
                "It started, but the request seems damaged. I see instructions to reply in one sentence. I thought the assignment said \"")
        }
        let tools = NativeCompanionHarness.tools(rig.service, reconcile: false).filter { $0.name == "garden_status" }
        let store = ChatStore(tandemAPI: TandemAPIClient(base: NativeTaskLocalEngine.identity.base),
            nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
            nativeEnabledToolIDs: ["garden"], nativeToolRegistry: NativeToolRegistry(definitions: tools),
            nativeTaskClient: engine.client, nativeSearchAvailable: { false }, artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.chatComparison = NativeChatComparison(arguments: way == .direct ? ["Tandem"] : ["Tandem", "--compare-chat"])
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureCompanionThread()
        guard let thread = store.companionThreadID else { throw NativeTaskFixture.Failure.assertion("A companion is ready") }
        rig.thread.replace(thread)
        try require(store.sendText(ask, conversationID: thread, fromComposer: true), "The request is accepted")
        try await NativeSessionFixture.eventually("The request is recorded") { !store.conversationTurns.isEmpty }
        guard let turn = store.conversationTurns.first else { throw NativeTaskFixture.Failure.assertion("A reply is pending") }
        if retry {
            try await NativeSessionFixture.eventually("The reply pauses before dispatch") { transport.holding }
            store.stopAnswer(turn.assistantMessageID, by: .app)
            try await NativeSessionFixture.eventually("The reply stops") {
                store.conversationTurns.first { $0.id == turn.id }?.state == .stopped
            }
            try require(try repository.taskReferences(conversationID: nil).isEmpty, "The interruption started no work")
            store.retryAnswer(turn.assistantMessageID)
        }
        try await NativeSessionFixture.eventually("The opening reply completes") {
            (try? repository.messages(conversationID: thread).first { $0.id == turn.assistantMessageID }?.state) == .complete
        }
        let references = try repository.taskReferences(conversationID: nil)
        guard let reference = references.first,
              let saved = try repository.messages(conversationID: thread).first(where: { $0.id == turn.assistantMessageID }),
              let visible = store.conversations.first(where: { $0.id == thread })?.messages.first(where: { $0.id == saved.id }) else {
            throw NativeTaskFixture.Failure.assertion("The request was saved and displayed")
        }
        let activity = saved.toolActivities
        try require(references.count == 1 && attempts.count == (retry ? 2 : 1) && rig.service.count("garden_status") == 0 &&
                    reference.request.dot?.assignment == work &&
                    activity.map(\.name) == ["garden_status", NativeTaskTools.toolName] && activity[0].state == .failed &&
                    activity[0].result?.contains("unknown_tool") == true && NativeTaskTools.outcome(activity[1]) == .started,
                    "The rejected proposal and one real start are recorded in order, attempts \(attempts.count), assignments \(references.count)")
        guard let payload = NativeCompanionHandoff.accepted(in: references, for: turn), payload == reference.request.dot,
              let start = NativeCompanionHandoff.pending(activity).first else {
            throw NativeTaskFixture.Failure.assertion("The accepted request belongs to this turn")
        }
        let different = NativeCompanionHandoff.Pending(id: start.id, started: true, objective: ask, title: nil)
        try require(!NativeCompanionHandoff.replacesProposal(activity[0], read: "check the garden", asked: work, start: start, handoff: payload) &&
                    !NativeCompanionHandoff.replacesProposal(activity[0], read: "check the garden", asked: ask, start: different, handoff: payload),
                    "The accepted work must carry the original request and match the proposed assignment")
        var pending = reference
        pending.deliveryState = .pending
        var canceled = reference
        canceled.cancelRequested = true
        try require(NativeCompanionHandoff.accepted(in: [pending], for: turn) == nil &&
                    NativeCompanionHandoff.accepted(in: [canceled], for: turn) == nil &&
                    NativeCompanionHandoff.accepted(in: references + [pending], for: turn) == nil,
                    "Pending, canceled or split work does not replace an unavailable read")
        let checks = transport.records.filter { $0.messages.first?.content == NativeReplyMatch.handoffPrompt }
        try require(checks.count == (retry ? 0 : 1), "One sentence review replaces the draft check for a nonempty reply")
        try require(saved.text == NativeCompanionHandoff.startedWork && saved.text == visible.text &&
                    NativeTaskTranscript.showsCompanionMessage(visible, awaitingDecision: false) &&
                    NativeTaskTranscript.visibleActivities(in: visible, companionThread: true).isEmpty,
                    "The reply acknowledges the verified start in \(way) with retry \(retry): \(saved.text)")
        try startOutcomes(activity)
        let requests = NativeCompanionSavedRequests()
        let first = try await way == .theseus ? NativeCompanionRelaunchSelftest.step(rig, requests) : rig.step()
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: first.snapshotJSON())
        try require(snapshot.checkpoint.note?.openingLookup == "garden_status", "The first note belongs to a single read in \(way)")
        let record = try await way == .theseus ? NativeCompanionRelaunchSelftest.settle(rig, requests) : rig.runUntilSettled()
        try RuntimeBehaviorFixture.project(repository, reference, record)
        let reopened = try NativeTaskFixture.repository(file)
        try require(try reopened.deliverTaskMessages(id: reference.id).isEmpty, "Reopening delivers nothing twice")
        let results = try RuntimeBehaviorFixture.results(reopened, reference)
        let original = try reopened.messages(conversationID: thread).first { $0.id == saved.id }
        try require(rig.service.count("garden_status") == 1 && results.map(\.text) == [answer] && original?.text == saved.text &&
                    original?.toolActivities == activity, "One read and one answer survive reopening with their original evidence")
    }
}
