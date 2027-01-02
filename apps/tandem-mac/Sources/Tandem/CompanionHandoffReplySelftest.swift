import Foundation

extension CompanionAskedWorkFixture {
    enum GuideStart { case corrected, replacement, redirect, separate }

    static func matchesNote(_ message: Message?, expected: String, answer: String) -> Bool {
        guard let message, let work = ReplyWorkModel.work(message) else { return false }
        let earlier = work.parts.compactMap { part -> String? in
            if case .said(_, let words) = part { return words }
            return nil
        }
        let expanded = (earlier + [work.answer]).joined(separator: ReplyWorkModel.separator)
        return expanded == expected && work.answer == answer && message.text == expected &&
            message.nativeEnvelope.spokenText == expected && message.nativeEnvelope.speechInput == NativeSpokenText.clean(expected) &&
            work.stretches.flatMap { $0 } == message.toolActivities
    }

    static func revisedDocument(_ way: NativeCompanionPromiseFixture.Way, reply: String? = nil, keeping warning: String? = nil,
                                blanks: [String] = [], start: GuideStart = .corrected, before: String = "",
                                receipt: String = "I’ve started revising the document.") async throws -> String? {
        typealias Talk = CompanionAskedWorkTransport
        typealias Delivery = NativeTaskDeliverySelftest
        let require = NativeTaskFixture.require
        let initial = "Start a document. Draft a guide for new campers with four sections on tents, packing, water and departure. Do not send it anywhere."
        let correction = start == .corrected || start == .redirect
            ? "Change the camping guide in progress to address experienced hikers. Add a water filter check. Keep all four original sections. Draft only."
            : "Stop the current beginner guide and start one replacement document for experienced hikers instead. Keep the same four sections on tents, packing, water and departure. Add a water filter check. Draft only. Do not send it anywhere."
        let name = "Camping Guide for Experienced Hikers: Tents, Packing, Water (incl. Filter Check), Departure"
        let sections = ["Four original sections kept: Tents, Packing, Water, Departure", "Add a water filter check for experienced hikers."] + blanks
        let boundary = "Draft only: no delivery to any recipient"
        let first = Talk.call(NativeTaskTools.toolName, NativeDocumentQuestionsSelftest.titled("New camper guide", initial))
        let proposed: [String: NativeJSONValue] = [
            "title": .string(name), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument),
            "objective": .string("Revise the camping guide for experienced hikers. Keep all four sections. Add a water filter check. Draft only."),
            "deliverables": .array((sections + ["Add beginner notes where useful.", boundary]).map(NativeJSONValue.string))
        ]
        let accepted: [String: NativeJSONValue] = [
            "title": .string(name), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument), "worker_type": .string("document"),
            "objective": .string("Revise the in-progress camping guide for experienced hikers. Keep all four original sections, including a water filter check. Draft only."),
            "deliverables": .array((sections + [boundary]).map(NativeJSONValue.string))
        ]
        let draft = reply ?? "Done, I've reworked the guide for experienced hikers, keeping the four original sections and adding a water filter check, with the draft staying in your Library and going nowhere else."
        let invalid = Talk.call(NativeTaskTools.toolName, proposed)
        let revision = start == .redirect ? [
            "worker_type": .string("document"), "title": .string("Experienced Hikers Camping Guide"),
            "objective": .string("Draft a guide written for experienced hikers preparing for a camping trip. Draft only. Do not send or share it anywhere."),
            "deliverables": .array(["Tents", "Packing", "Water, including a water filter check", "Departure"].map(NativeJSONValue.string)),
            NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)
        ] : NativeDocumentQuestionsSelftest.titled("Experienced hiker guide",
            "Write a guide for experienced hikers covering tents, packing, water and departure. Add a water filter check. Draft only. Do not send it anywhere.")
        let replacement = Talk.call(NativeTaskTools.toolName, start == .corrected ? accepted : revision)
        let test = try harness { user, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.confirmPrompt {
                if start == .separate, messages.last?.content.contains("Replace the unfinished document") == true {
                    return Talk.say(NativeDocumentQuestionsSelftest.notAuthorized)
                }
                return Talk.say(NativeDocumentQuestionsSelftest.authorized)
            }
            if user.contains(correction) {
                if !Talk.answered(messages) {
                    return NativeChatStreamSnapshot(content: before, toolCalls: [start == .corrected ? invalid : replacement], finishReason: "tool_calls")
                }
                if messages.last?.content.contains("invalid_arguments") == true { return Talk.hand([replacement]) }
                return Talk.say(draft)
            }
            return Talk.answered(messages) ? Talk.say("I’ve started the draft.") : Talk.hand([first])
        }
        defer { test.store.conversationTurnLoop?.cancel() }
        test.store.chatComparison = NativeChatComparison(arguments: way == .direct ? ["Tandem"] : ["Tandem", "--compare-chat"])
        let chat = try NativeDocumentQuestionsSelftest.focusedChat(test)
        let original = try await send(test, initial, conversationID: chat, typed: true)
        let answer = try await send(test, correction, conversationID: chat, typed: true)
        let activity = answer.toolActivities
        let records = try references(test)
        guard let old = records.first(where: { $0.origin.assistantMessageID == original.id }),
              let new = records.first(where: { $0.origin.assistantMessageID == answer.id }), let remote = new.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("The original and replacement are recorded in \(way): \(activity)")
        }
        let shown = Delivery.shownReply(test.store, new.origin)
        let attempts = start == .corrected ? [invalid.id, replacement.id] : [replacement.id]
        try require(test.posts.count == 2 && records.count == 2 && new.isActiveDraft && new.deliveryState == .accepted &&
                    new.snapshot?.state == .running && activity.map(\.id) == attempts && activity.last.flatMap(NativeTaskTools.outcome) == .started,
                    "Only one accepted start for the new guide in \(way)")
        if start == .corrected {
            try require(activity[0].state == .failed && activity[0].result?.contains("Missing required field 'worker_type'") == true &&
                        new.request.deliverables.contains(boundary), "Both attempts and draft instructions stay in activity in \(way)")
        } else {
            try require(new.request.objective == revision["objective"]?.stringValue, "The draft instructions stay in the new assignment")
        }
        let progress = "I'm building the Experienced Hiker Guide as a fresh draft with the water filter check built in"
        let note = start == .redirect ? progress + ". I’m incorporating both requested changes. Both versions will arrive here." :
            progress + ", and I've left the beginner guide where it was rather than pulling it."
        let expectedNote = start == .separate ? note : progress + (start == .redirect ? ". I’m incorporating both requested changes." : ".")
        var posted = [NativeTaskDeliveredPost]()
        if start != .corrected {
            let later = Date().addingTimeInterval(NativeTaskLineRules.spacingSeconds + 10)
            let working = try Delivery.snapshot(new, remote: remote, state: "running",
                checkpoint: ["note": ["text": note, "at": later.timeIntervalSince1970]])
            _ = try test.repository.projectTask(id: new.id, snapshot: working)
            posted = try test.repository.deliverTaskMessages(id: new.id, now: later)
            let repeated = try test.repository.deliverTaskMessages(id: new.id, now: later)
            let saved = try test.repository.taskProjection(id: new.id)?.snapshot?.checkpoint.note?.text
            try require(posted.count == 1 && repeated.isEmpty && saved == note,
                        "One update with the original checkpoint in \(way)")
        }
        if start == .separate {
            let expected = before + ReplyWorkModel.separator + draft
            try require(old.isActiveDraft && old.replacedBy == nil && new.origin.replacingDraft == nil &&
                        matchesNote(answer, expected: expected, answer: draft) && posted.first?.message.text == note,
                        "A separate start preserves the earlier warning and progress in \(way)")
            return nil
        }
        try require(old.revoked == true && old.cancelRequested && old.replacedBy == new.id && new.origin.replacingDraft == old.id,
                    "Only the new draft continues in \(way)")
        let report = "# Camping Guide\n\nTents\n\nPacking\n\nWater filter check\n\nDeparture"
        let finished = try Delivery.snapshot(new, remote: remote, state: "completed",
            result: ["kind": "document_report", "query": new.request.objective, "report": report, "sources": []])
        _ = try test.repository.projectTask(id: new.id, snapshot: finished)
        let end = (posted.first?.message.createdAt ?? Date()).addingTimeInterval(1)
        _ = try test.repository.deliverTaskMessages(id: new.id, now: end)
        NativeDocumentQuestionsSelftest.drop(test)
        let again = try NativeDocumentQuestionsSelftest.reopen(test)
        defer { again.store.conversationTurnLoop?.cancel() }
        again.store.loadMessagesIfNeeded(chat)
        let reopened = Delivery.shownReply(again.store, new.origin)
        let deliveries = try Delivery.delivered(again.repository, chat)
        let results = deliveries.filter { $0.delivery?.isResult == true }
        let updates = deliveries.filter { $0.contentType == .deliveredLine }
        try require(try again.repository.deliverTaskMessages(id: new.id).isEmpty && again.repository.deliverTaskMessages(id: old.id).isEmpty &&
                    results.count == 1 && results.first?.delivery?.referenceID == new.id.uuidString && Delivery.hasDocument(results.first) &&
                    reopened?.toolActivities == activity && test.posts.count == 2, "Exactly one result survives reopening in \(way)")
        let expected = [warning, receipt].compactMap { $0 }.joined(separator: ReplyWorkModel.separator)
        let visible = before == warning ? receipt : expected
        let noteMatches = updates.count == posted.count && (updates + posted.map(\.message)).allSatisfy {
            $0.text == expectedNote && $0.nativeEnvelope.spokenText == expectedNote && $0.delivery?.referenceID == new.id.uuidString
        }
        if !noteMatches || answer.spokenText != expected || ![answer, shown, reopened].allSatisfy({ matchesNote($0, expected: expected, answer: visible) }) {
            return "\(way) expected \(expected) for \(before) / \(draft). Saved \(answer.text), spoken \(answer.spokenText ?? ""), shown \(shown?.text ?? ""), reopened \(reopened?.text ?? ""), progress \(updates.map(\.text))"
        }
        if !before.isEmpty {
            let proposals = attempts.count == 1 ? "one proposal" : "two proposals"
            print("  \(way) guide saved, spoken, expanded and reopened with \(proposals) and one result. \(answer.text) \(updates.map(\.text))")
        }
        if reply != nil { return nil }
        var record = NativeToolTurnRecord()
        record.ran(activity[1].id, activity[1].title, change: true)
        let checked = NativeCompanionHandoff.revisionStart(activity, record: record, draft: new)
        try require(checked == replacement.id && NativeCompanionHandoff.revisionStart(activity, record: record, draft: old) == nil,
                    "Only the accepted revision matches the start")
        let failed = activity[0]
        func repairs(_ proposal: NativeToolActivity, asked: String, revision: String?) -> Bool {
            NativeCompanionHandoff.correctedStarts([proposal, activity[1]], record: record, revision: revision, asked: asked)[proposal.id] != nil
        }
        try require(repairs(failed, asked: correction, revision: checked) && !repairs(failed, asked: correction, revision: nil) &&
                    !repairs(failed, asked: correction + " Include beginner notes.", revision: checked),
                    "A changed proposal needs an accepted revision and must still cover the request")
        var different = failed
        different.request = failed.request.replacingOccurrences(of: name, with: "Trip checklist")
        try require(!repairs(different, asked: correction, revision: checked), "Leave a separate rejected draft unresolved")
        print("  \(way) revision: both attempts saved, original retired, one active replacement, one document after reopening. \(answer.text)")
        let warning = "The campsite is still unconfirmed."
        let other = "I updated the map."
        let rules = "I changed the instructions for the guide."
        let examples = [
            ("I’ve reworked the guide, but the campsite is still unconfirmed.", warning),
            ("The guide has already been rewritten. " + other, other),
            ("The guide is complete and ready to download. " + warning, warning),
            ("I updated the map and revised the guide.", other),
            ("I revised the guide. I updated the map file.", "I updated the map file."),
            ("I revised the guide. The trail document was not saved.", "The trail document was not saved."),
            ("I saved the camping guide PDF file in your Library. The map PDF failed.", "The map PDF failed."),
            ("The camping guide draft is done. The trail document draft was not saved.", "The trail document draft was not saved."),
            ("The camping guide map file was not updated. I revised the guide.", "The camping guide map file was not updated."),
            ("The map for the camping guide PDF is ready. The guide draft is ready.", "The map for the camping guide PDF is ready."),
            ("The latest version of the camping guide PDF is ready. " + other, other),
            ("I updated the instructions for the guide. The guide is complete.", "I updated the instructions for the guide."),
            ("The map for the guide was not saved. I revised the guide.", "The map for the guide was not saved."),
            ("The request to book a campsite failed. The guide is ready.", "The request to book a campsite failed."),
            ("For the trip, I saved your guide. The map file was not updated.", "The map file was not updated."),
            ("The latest draft of the guide is complete. " + rules, rules),
            ("I saved the updated version of the camping guide to your Library. " + other, other),
            ("The guide is complete. " + warning + " I haven’t sent anything.", warning + " I haven’t sent anything."),
            ("I saved the guide. " + other + " I couldn’t open the itinerary.", other + " I couldn’t open the itinerary."),
            ("I revised the guide and sending the email failed.", "Sending the email failed."),
            ("I revised the guide, keeping its sections and adding a checklist. " + rules, rules),
            ("I finished revising the guide. " + rules, rules),
            ("I couldn’t confirm the dates but rewrote the guide.", "I couldn’t confirm the dates.")
        ]
        var failures = examples.compactMap { source, retained -> String? in
            let result = NativeCompanionHandoff.documentReply(source, documents: [accepted], outcome: expected)
            return result == retained + "\n\n" + expected ? nil : "Retain \(retained) in \(source). Got \(result)."
        }
        let saved = new.request.deliverables
        for (items, matches) in [
            ([" \n"] + saved.map { " " + $0 + "\t" } + [""], true),
            (Array(saved.reversed()), false),
            (saved.map { $0.uppercased() }, false),
            (saved + ["Write an additional letter."], false)
        ] {
            var edited = activity[1]
            var changed = accepted
            changed["deliverables"] = .array(items.map(NativeJSONValue.string))
            edited.request = try NativeToolLoop.serializedResult(.object(changed))
            let id = NativeCompanionHandoff.revisionStart([edited], record: record, draft: new)
            if (id == edited.id) != matches { failures.append("Expected matching saved items \(matches) for \(items)") }
        }
        for (request, change, covered) in [(correction + " Include beginner notes.", "Include beginner notes.", true),
                                          (correction + " Include beginner notes.", "Include beginner notes and do not send anything.", true),
                                          (correction + " Include beginner notes.", "Do not send anything and include beginner notes.", true),
                                          (correction + " Include beginner notes.", "Do not include beginner notes.", false),
                                          (correction, "Omit the water filter check.", false),
                                          (correction, "Omit the beginner notes and the water filter check.", false),
                                          (correction, "The water filter check should not be included.", false)] {
            var changed = activity[1]
            var contrary = accepted
            contrary["objective"] = .string(new.request.objective + " " + change)
            changed.request = try NativeToolLoop.serializedResult(.object(contrary))
            let repaired = NativeCompanionHandoff.correctedStarts([failed, changed], record: record, revision: checked, asked: request)
            if repaired.isEmpty == covered { failures.append("Expected coverage \(covered) for \(change)") }
        }
        return failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    static func rewordedStart(_ way: NativeCompanionPromiseFixture.Way, distinct: Bool) async throws -> String? {
        typealias Talk = CompanionAskedWorkTransport
        typealias Delivery = NativeTaskDeliverySelftest
        let require = NativeTaskFixture.require
        let earlier = "Could you check my local weather? I have not specified a location. Do not use device location or guess the city."
        let question = "Use Riverton, Oregon as the test city. Get the current weather there. Do not use device location."
        let extra = distinct ? " Also report the road closures." : ""
        let first = earlier + "\nTest city provided by the user: Riverton, Oregon. Get the current weather conditions there. Do not use device location." + extra
        let work = "Check the current weather conditions in Riverton, Oregon for the user. Test city chosen by the user; do not use device location or guess any other city."
        let fields: [String: NativeJSONValue] = ["title": .string("Current weather in Riverton, Oregon"), "objective": .string(first),
                                                    NativeTaskTools.placeKey: .string(NativeTaskTools.inReply)]
        let invalid = Talk.call(NativeTaskTools.toolName, fields)
        let accepted = Talk.call(NativeTaskTools.toolName, fields.merging([
            "worker_type": .string(NativeTaskTools.generalWorkerType), "objective": .string(work)
        ]) { _, new in new })
        let test = try harness { user, messages, _ in
            if messages.first?.content == NativeReplyMatch.claimPrompt { return Talk.say(#"{"claims":true}"#) }
            if messages.first?.content == NativeReplyMatch.sentencesPrompt { return Talk.say(#"{"supported":[2],"unsupported":[0,1]}"#) }
            if NativeCompanionClaim.isJudge(messages.first?.content) { return Talk.say(NativeRequestAuthorizer.plainClaim(messages)) }
            if !user.contains(question) { return Talk.say("Which city should I check?") }
            if !Talk.answered(messages) { return Talk.hand([invalid]) }
            if messages.last?.content.contains("invalid_arguments") == true { return Talk.hand([accepted]) }
            return Talk.say("Done.")
        }
        test.transport.scriptJudge()
        defer { test.store.conversationTurnLoop?.cancel() }
        test.store.chatComparison = NativeChatComparison(arguments: way == .direct ? ["Tandem"] : ["Tandem", "--compare-chat"])
        _ = try await send(test, earlier, typed: true)
        let saved = try await send(test, question, typed: true)
        let records = try references(test)
        let attempts = saved.toolActivities
        guard let record = records.first, let remote = record.remoteTaskID else {
            throw NativeTaskFixture.Failure.assertion("The corrected lookup starts in \(way)")
        }
        try require(test.posts.count == 1 && records.count == 1 && record.deliveryState == .accepted &&
                    record.request.dot?.said == question && record.request.dot?.assignment == work &&
                    attempts.map(\.id) == [invalid.id, accepted.id] && attempts[0].state == .failed &&
                    attempts[0].result?.contains("Missing required field 'worker_type'") == true &&
                    NativeTaskTools.outcome(attempts[1]) == .started, "Keep both proposals and one confirmed lookup")
        let shown = Delivery.shownReply(test.store, record.origin)
        let now = Date().addingTimeInterval(NativeTaskLineRules.spacingSeconds + 12)
        let update = "The weather service timed out. I’m trying again."
        let running = try Delivery.snapshot(record, remote: remote, state: "running",
                                             checkpoint: ["note": ["text": update, "at": now.timeIntervalSince1970]])
        _ = try test.repository.projectTask(id: record.id, snapshot: running)
        let posted = try test.repository.deliverTaskMessages(id: record.id, now: now)
        let report = "It is cloudy in Riverton."
        let finished = try Delivery.snapshot(record, remote: remote, state: "completed",
            result: ["kind": "companion_report", "query": work, "report": report, "sources": []])
        _ = try test.repository.projectTask(id: record.id, snapshot: finished)
        _ = try test.repository.deliverTaskMessages(id: record.id, now: now.addingTimeInterval(3))
        NativeDocumentQuestionsSelftest.drop(test)
        let again = try NativeDocumentQuestionsSelftest.reopen(test)
        defer { again.store.conversationTurnLoop?.cancel() }
        again.store.loadMessagesIfNeeded(test.threadID)
        let reopened = Delivery.shownReply(again.store, record.origin)
        let results = try Delivery.delivered(again.repository, test.threadID).filter { $0.delivery?.isResult == true }
        try require(try again.repository.deliverTaskMessages(id: record.id).isEmpty && posted.map(\.message.text) == [update] &&
                    results.count == 1 && results[0].text.contains(report) && reopened?.toolActivities == attempts,
                    "One progress update and one result survive reopening in \(way)")
        let start = NativeCompanionHandoff.progress
        let expected = distinct ? NativeReplyMatch.line(["Start work"]) + "\n\n" + start + "\n" + NativeCompanionHandoff.failed : start
        guard [saved, shown, reopened].allSatisfy({ matchesNote($0, expected: expected, answer: expected) }) else {
            return "An accepted lookup has one acknowledgment in \(way): \(saved.text)"
        }
        if distinct { return nil }
        try rewordedScope(attempts, question: question, earlier: earlier)
        return nil
    }

    static func rewordedScope(_ attempts: [NativeToolActivity], question: String, earlier: String) throws {
        let require = NativeTaskFixture.require
        let proposal = attempts[0]
        let accepted = attempts[1]
        var record = NativeToolTurnRecord()
        func repaired(_ pair: [NativeToolActivity], request: String? = nil, prior: String? = nil) -> Bool {
            NativeCompanionHandoff.correctedStarts(pair, record: record, asked: request ?? question, earlier: prior ?? earlier)[proposal.id] != nil
        }
        func changed(_ item: NativeToolActivity, _ objective: String, title: String? = nil) throws -> NativeToolActivity {
            var copy = item
            guard var fields = NativeToolActivityText.fields(item.request) else {
                throw NativeTaskFixture.Failure.assertion("A request has an objective")
            }
            fields["objective"] = .string(objective)
            if let title { fields["title"] = .string(title) }
            copy.request = try NativeToolLoop.serializedResult(.object(fields))
            return copy
        }
        try require(!repaired(attempts), "A reply needs evidence of a start")
        record.ran(accepted.id, accepted.title, change: true)
        try require(repaired(attempts), "The accepted assignment carries the request and its restrictions")
        try require(!repaired([proposal]) && !repaired(attempts, prior: "Look up the weather tomorrow.") &&
                    !repaired(attempts, request: question.replacingOccurrences(of: "Riverton", with: "South Riverton")),
                    "The current and quoted questions must both match")
        var pending = accepted
        pending.result = try NativeToolLoop.serializedResult(.object(["started": .bool(false), "message": .string(NativeTaskTools.startTheRest)]))
        try require(!repaired([proposal, pending]), "Saving a request does not confirm it started")
        let town = "Weather for Lake Vista"
        let input = "Please check the weather in Lake Vista."
        let simple = try changed(proposal, "Get the current weather for Lake Vista.", title: town)
        let concise = try changed(accepted, "Look up Lake Vista weather.", title: town)
        try require(repaired([simple, concise], request: input), "A single line can name the same lookup in another order")
        for (place, other) in [("Winston-Salem, North Carolina", "Salem, North Carolina"),
                               ("St. Louis, Missouri", "St. Charles, Missouri"),
                               ("St. John’s, Newfoundland", "St. Anthony, Newfoundland")] {
            let title = "Current weather in " + place
            func named(_ item: NativeToolActivity, _ location: String) throws -> NativeToolActivity {
                guard let body = NativeToolActivityText.fields(item.request)?["objective"]?.stringValue else {
                    throw NativeTaskFixture.Failure.assertion("The lookup names a place")
                }
                return try changed(item, body.replacingOccurrences(of: "Riverton, Oregon", with: location), title: title)
            }
            let request = question.replacingOccurrences(of: "Riverton, Oregon", with: place)
            let same = try named(proposal, place)
            let start = try named(accepted, place)
            let different = try named(accepted, other)
            let separate = try named(proposal, other)
            try require(repaired([same, start], request: request) && !repaired([same, different], request: request) &&
                        !repaired([separate, start], request: request), "A shared title cannot change the city in \(place)")
            let direct = "Check the weather in \(place)."
            let lookup = try changed(proposal, "Look up \(place) weather.", title: title)
            let check = try changed(accepted, "Get the current weather for \(place).", title: title)
            try require(repaired([lookup, check], request: direct), "Keep the complete name in \(place)")
        }
        let thresholds = [
            ("Do not include temperatures below -5°C.", "Do not include temperatures below 5°C."),
            ("Do not report temperatures < 32°F.", "Do not report temperatures > 32°F."),
            ("Do not report temperatures ≥ 2.5°C.", "Do not report temperatures ≤ 2.5°C."),
            ("Do not include temperatures below −5°C.", "Do not include temperatures below +5°C.")
        ]
        for (limit, different) in thresholds {
            let request = input + " " + limit
            let base = "Get the current weather for Lake Vista. "
            let same = try changed(proposal, base + limit, title: town)
            let other = try changed(proposal, base + different, title: town)
            let start = try changed(accepted, request, title: town)
            try require(repaired([same, start], request: request) && !repaired([other, start], request: request),
                        "Keep the sign and direction of \(limit)")
        }
        let limit = " Do not use device location."
        let initial = "Can you check my local weather?" + limit
        let quoted = try changed(proposal, initial + " Check weather conditions in Lake Vista.", title: town)
        let corrected = try changed(accepted, "Get current weather for Lake Vista." + limit, title: town)
        try require(repaired([quoted, corrected], request: input + limit, prior: initial) &&
                    !repaired([quoted, concise], request: input + limit, prior: initial),
                    "An earlier question can be quoted on the same line, keeping the location restriction")
        let fresh = "Check the fresh weather reading for Lake Vista."
        let asked = try changed(proposal, fresh, title: town)
        let reuse = try changed(accepted, "Get the previous weather reading for Lake Vista.", title: town)
        try require(!repaired([asked, reuse], request: fresh), "An earlier reading cannot replace a fresh lookup")
        guard let work = NativeToolActivityText.fields(accepted.request)?["objective"]?.stringValue else {
            throw NativeTaskFixture.Failure.assertion("The accepted assignment has a goal")
        }
        for (old, new) in [("Riverton", "South Riverton"), ("Oregon", "Maine"), ("current", "tomorrow's"),
                           ("current", "fresh"), ("current weather", "previous weather"), ("weather conditions", "weather alerts"),
                           ("weather conditions", "weather conditions and send a message"), ("do not use", "use"),
                           ("guess any other city", "guess any other city or open the map"), ("Check the current", "Share the current"),
                           ("for the user.", "for the user. Include the humidity.")] {
            let different = try changed(accepted, work.replacingOccurrences(of: old, with: new))
            try require(work.contains(old) && !repaired([proposal, different]), "A new requirement stays separate: \(new)")
        }
        var moved = accepted
        moved.request = accepted.request.replacingOccurrences(of: NativeTaskTools.inReply, with: NativeTaskTools.asDocument)
        try require(!repaired([proposal, moved]), "Another destination is separate work")
        var other = proposal
        other.request = proposal.request.replacingOccurrences(of: "conditions there", with: "conditions there in two hours")
        try require(!repaired([other, accepted]), "Keep the warning for an independent earlier instruction")
    }

    static func correctedStarts() async throws {
        var failures = [String]()
        for way in NativeCompanionPromiseFixture.Way.allCases {
            for distinct in [false, true] {
                if let problem = try await rewordedStart(way, distinct: distinct) { failures.append(problem) }
            }
            let warning = "The map file was not updated."
            let permit = "The request for a campsite permit failed."
            let examples: [(String?, String?)] = [
                (nil, nil),
                ("The camping guide for experienced hikers is complete.", nil),
                ("The camping guide for experienced hikers has been saved.", nil),
                ("I revised the guide. " + warning, warning),
                ("I’ve reworked the four-section camping guide. " + permit, permit),
                ("I saved the camping guide in your Library.", nil),
                ("I saved it to your Library. " + warning, warning),
                ("The revised version of the camping guide is ready.", nil),
                ("The camping guide draft has been saved.", nil),
                ("I’ve completed the guide PDF. " + warning, warning),
                ("For your trip, the guide is ready. " + permit, permit),
                ("I can confirm the guide is complete.", nil)
            ]
            for (draft, kept) in examples {
                if let problem = try await revisedDocument(way, reply: draft, keeping: kept) { failures.append(problem) }
            }
            if let problem = try await revisedDocument(way, reply: "Done.", blanks: ["  \n\t"]) { failures.append(problem) }
            let preface = "I can't modify the draft that's already running, but I can start a fresh one with the revised scope, and the original will still deliver the beginner version here for comparison."
            let details = "I've started a revised guide aimed at experienced hikers, with the water filter check folded into the water section and all four original sections kept"
            let promise = details + "; both drafts will arrive here, and neither will be sent anywhere."
            let accurate = details + ". The draft won’t be sent anywhere."
            if let problem = try await revisedDocument(way, reply: promise, start: .redirect, before: preface, receipt: accurate) {
                failures.append(problem)
            }
            if let problem = try await revisedDocument(way, reply: promise, start: .separate, before: preface) { failures.append(problem) }
            let independent = "The separate permit draft may still arrive."
            let start = "I've started the revised guide for experienced hikers."
            if let problem = try await revisedDocument(way, reply: start + " You’ll receive both versions here. " + independent,
                    start: .redirect, before: "I couldn't revise the old guide.", receipt: start + " " + independent) {
                failures.append(problem)
            }
            let otherPair = "The map and permit are ready. Both will arrive here."
            for (pair, remainder) in [("You will receive both the old and the new draft.", ""), ("Both will arrive here.", ""),
                                      ("It will arrive here.", " It will arrive here."), (otherPair, " " + otherPair)] {
                if let problem = try await revisedDocument(way, reply: start + " " + pair, start: .redirect, receipt: start + remainder) {
                    failures.append(problem)
                }
            }
            let permits = "I couldn't stop the two permit drafts."
            let caution = "Both drafts may still arrive. Neither will be shared."
            for pair in ["The map and permit are ready. Both documents will arrive here.", permits + " " + caution,
                         permits + " Both may still arrive. Neither will be shared."] {
                let answer = start + " " + pair
                if let problem = try await revisedDocument(way, reply: answer, start: .redirect, receipt: answer) { failures.append(problem) }
            }
            if let problem = try await revisedDocument(way, reply: caution + " " + start, keeping: permits,
                    start: .redirect, before: permits, receipt: caution + " " + start) {
                failures.append(problem)
            }
            let arriving = " Both drafts will arrive here."
            for wrong in ["The revised guide is complete with both requested changes.", "The guide was completed two minutes ago."] {
                if let problem = try await revisedDocument(way, reply: wrong + arriving, start: .redirect) { failures.append(problem) }
            }
            let update = "I’m incorporating both requested changes."
            if let problem = try await revisedDocument(way, reply: update + arriving + " " + start,
                    start: .redirect, receipt: update + " " + start) { failures.append(problem) }
            let writing = "I've started writing the revised guide for experienced hikers."
            if let problem = try await revisedDocument(way, reply: writing + " The first draft will also arrive.",
                    start: .redirect, before: "The old draft and its replacement will be delivered.", receipt: writing) {
                failures.append(problem)
            }
            for unrelated in ["I’ve started a new request for the parking permit.", "I’ve started a revised guide for the fishing team."] {
                if let problem = try await revisedDocument(way, reply: unrelated, keeping: unrelated, start: .redirect, before: preface) {
                    failures.append(problem)
                }
            }
            for fishing in ["I’ve started a revised guide for the fishing team in Oregon.", "I’ve started a revised guide for experienced fishers."] {
                for (answer, accepted) in [(fishing, fishing + ReplyWorkModel.separator + "I’ve started revising the document."),
                                           (fishing + " " + start, fishing + " " + start), (start + " " + fishing, start + " " + fishing)] {
                    if let problem = try await revisedDocument(way, reply: answer, start: .redirect, before: preface, receipt: accepted) {
                        failures.append(problem)
                    }
                }
            }
            let both = details + "; both will arrive here, and neither will be sent anywhere."
            let lead = String(start.dropLast())
            let pending = lead + ", which is still being written."
            let kept = lead + ", with the map already saved in your Library."
            for (answer, accepted) in [(lead + ", with the completed document already saved in your Library.", start),
                                       (lead + ", which means both drafts will arrive here.", start),
                                       (lead + ", which has already been completed.", start),
                                       (both, accurate), (pending, pending), (kept, kept)] {
                if let problem = try await revisedDocument(way, reply: answer, start: .redirect, before: preface, receipt: accepted) {
                    failures.append(problem)
                }
            }
            let stopped = "I can't stop the first draft from here. I don't have a way to cancel it, so it may still arrive. I'll start the replacement guide for experienced hikers now."
            let plan = "I'll draft the experienced-hiker guide with the four sections plus the water filter check, as a draft only."
            let booking = "I couldn’t cancel the campsite reservation."
            let expected = "The map may still arrive."
            let denied = "I can't stop the first draft."
            let canceled = "I stopped the first draft."
            let warningAfterStart = "It may still arrive."
            let changes: [(GuideStart, String, String, String?)] = [
                (.replacement, stopped, plan, plan),
                (.corrected, stopped, "Done.", nil),
                (.replacement, denied, warningAfterStart, nil),
                (.corrected, denied, warningAfterStart, nil),
                (.replacement, canceled, warningAfterStart, canceled),
                (.replacement, denied + " " + booking, warningAfterStart, booking + "\n\n" + warningAfterStart),
                (.replacement, booking, "Done.", booking),
                (.replacement, "I cannot stop the first guide, but the map may still arrive.", "Done.", expected),
                (.replacement, booking + " The original document might still be delivered.", "Done.", booking),
                (.replacement, "The new camper guide could not be stopped. It might still show up.", "Done.", nil),
                (.replacement, "", "I can’t cancel the current beginner guide. " + booking, booking),
                (.separate, stopped, plan, nil)
            ]
            for (start, before, reply, kept) in changes {
                if let problem = try await revisedDocument(way, reply: reply, keeping: kept, start: start, before: before) { failures.append(problem) }
            }
        }
        let progress = "I'm drafting the water filter section."
        let caution = "I couldn't cancel the campsite reservation."
        let negative = "The original draft won't be delivered."
        let permit = "I couldn’t stop the first draft of the permit. It may still arrive."
        let map = "I left the trail map where it was."
        let included = "I kept the beginner guide's checklist intact."
        let corrected = "Stop the current beginner guide and start a new one."
        let separatePair = "The map and permit are ready. Both documents will arrive here."
        let bothPermits = "I couldn't stop the two permit drafts. Both drafts may still arrive. Neither will be shared."
        let bothPermitsShort = "I couldn't stop the two permit drafts. Both may still arrive. Neither will be shared."
        let notes = [
            ("I can't stop the first draft. You may still get it. " + progress, progress),
            ("I stopped the first draft. It may still arrive. " + progress, "I stopped the first draft. " + progress),
            (caution + " It may still appear.", caution + " It may still appear."),
            ("The prior guide might still arrive, but I couldn't cancel the campsite reservation.", caution),
            ("I haven't pulled the beginner guide. " + progress, progress),
            ("I left the first draft alone and added a filter check.", "I added a filter check."),
            ("I'm drafting the water filter section, but the old guide might still come through.", progress),
            ("I'm drafting the water filter section, and I've left the original draft in place.", progress),
            (map + " The original draft might still arrive.", map),
            (permit, permit),
            (negative, negative),
            (progress + " Both drafts will be delivered.", progress),
            ("I’m incorporating both requested changes. Both drafts will arrive here.", "I’m incorporating both requested changes."),
            ("Two minutes have passed. Both drafts will arrive here.", "Two minutes have passed."),
            ("I’m adding two notes to the drafts. Both drafts will arrive here.", "I’m adding two notes to the drafts."),
            ("The two checks are included. Both drafts will arrive here.", "The two checks are included."),
            ("Both requested changes are ready. Both drafts will arrive here.", "Both requested changes are ready."),
            ("The two edits are ready. Both drafts will arrive here.", "The two edits are ready."),
            ("The map and permit are complete. Both documents will arrive.", "The map and permit are complete. Both documents will arrive."),
            (separatePair, separatePair),
            (bothPermits, bothPermits),
            (bothPermitsShort, bothPermitsShort),
            (progress + " You’ll receive the original guide, too.", progress),
            ("I can’t modify the already-running draft. " + progress, progress),
            ("Both versions to be delivered here.", ""),
            ("You’ll get both guides here. " + progress, progress),
            ("The old draft is still running. " + progress, progress),
            ("The original guide will deliver a separate copy. " + progress, progress),
            ("Both fishing guides may still arrive.", "Both fishing guides may still arrive."),
            ("The two drafts of the permit will arrive.", "The two drafts of the permit will arrive."),
            ("I can’t edit the permit that’s running.", "I can’t edit the permit that’s running."),
            ("The other draft should still arrive.", "The other draft should still arrive."),
            ("The old and new guides will both arrive, but the trail permit is ready.", "The trail permit is ready."),
            ("Both the original and the replacement will be delivered.", ""),
            ("Both versions are on the way. Neither will be shared.", "The draft won’t be shared."),
            ("You will receive both versions for the permit.", "You will receive both versions for the permit."),
            ("Your separate fishing guide will still arrive.", "Your separate fishing guide will still arrive."),
            (included, included),
            (progress + " The map should still arrive.", progress + " The map should still arrive."),
            ("I couldn't cancel the first guide. " + caution, caution),
            ("I stopped the first draft. " + progress, "I stopped the first draft. " + progress)
        ]
        for (note, expectedNote) in notes {
            var previous = NativeCompanionHandoff.RetiredDraft(title: "New camper guide", request: corrected)
            let kept = previous.checked(note)
            if kept != expectedNote { failures.append("Keep \(expectedNote) in \(note). Got \(kept).") }
        }
        let permitRequest = "Replace the camping guide with a guide for experienced hikers and cancel the old permit draft."
        let notice = "I couldn't cancel the permit draft. It may still arrive."
        var previous = NativeCompanionHandoff.RetiredDraft(title: "New camper guide", request: permitRequest)
        let retained = previous.checked(notice)
        if retained != notice { failures.append("Keep the independent permit warning. Got \(retained).") }
        let fishing = "I couldn't cancel the fishing guide. It may still arrive."
        let inProgress = "Change the camping guide in progress to address experienced hikers."
        let more = "Stop the current beginner guide and start one replacement for experienced hikers. Also cancel the fishing guide."
        let updated = "Change the new camper guide to address experienced hikers and cancel the fishing guide."
        let left = "I've left the beginner guide where it was rather than pulling it."
        for (name, request, words, kept) in [
            ("New camper guide", updated, fishing, fishing),
            ("New camper guide", more, progress + " " + left + " " + fishing, progress + " " + fishing),
            ("New camper guide", more, fishing + " " + left, fishing),
            ("The New Camper Guide", inProgress, "I couldn't cancel The New Camper Guide. It may still arrive.", ""),
            ("The New Camper Guide", inProgress, "I couldn't cancel New Camper Guide. It may still arrive.", ""),
            ("First Aid Guide", inProgress, "I couldn't cancel the First Aid Guide. It may still arrive.", ""),
            ("First Aid Guide", inProgress, "I couldn't cancel First Aid Guide. It may still arrive.", "")
        ] {
            var subject = NativeCompanionHandoff.RetiredDraft(title: name, request: request)
            let reply = subject.checked(words)
            if reply != kept { failures.append("For \(name) in \(request), expected \(kept) from \(words). Got \(reply).") }
        }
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
            (document, original, "I saved the checklist in your Library.", started),
            (document, original, "The revised version of the checklist is ready.", started),
            (document, original, "Your Trip checklist PDF is ready.", started),
            (document, original, "The Trip checklist draft has been saved, but the tickets are still unconfirmed.", tickets),
            (document, original, "For your trip, the checklist is ready.", started),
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
