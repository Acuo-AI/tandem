import Foundation

@MainActor
enum NativeInterruptedHistorySelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Interrupted reply kept: " + message) }
    }

    static func step(_ id: String, request: String = "{\"shelf\":\"north\"}", result: String?, state: NativeToolActivityState,
                     unconfirmed: Bool? = nil, round: Int = 1) -> NativeToolActivity {
        var made = NativeToolActivity(id: id, toolID: "shelf", name: "shelf_lookup", title: "Look up a shelf", round: round, request: request,
                                      result: result, state: state, confirmationRequired: false)
        made.unconfirmed = unconfirmed
        return made
    }

    static func stopped(_ text: String, _ steps: [NativeToolActivity]) -> Message {
        var reply = Message(role: .assistant, text: text, toolActivities: steps)
        reply.state = .interrupted
        reply.failure = ReplyStatus.stopped
        return reply
    }

    static func request(_ messages: [Message], current: Message, kept: Set<UUID>, keeps: NativeKeptExchange = .text) -> [NativeChatMessage] {
        let history = NativeTurnHistoryMessage.snapshot(messages, current: current, kept: kept, keeps: keeps)
        return NativeChatHistoryBuilder.build(messages: history.map(\.message), systemPrompt: "Rules.")
    }

    static func paired(_ messages: [NativeChatMessage]) -> Bool {
        var open: [String] = []
        for message in messages {
            if message.role == "assistant", !message.toolCalls.isEmpty {
                guard open.isEmpty else { return false }
                open = message.toolCalls.map(\.id)
            } else if message.role == "tool" {
                guard let id = message.toolCallID, open.first == id else { return false }
                open.removeFirst()
            } else if !open.isEmpty {
                return false
            }
        }
        return open.isEmpty
    }

    static func run() throws {
        try kept()
        try left()
        try shapes()
        try noted()
        try work()
        try later()
        try corrected()
        try marker()
    }

    static func kept() throws {
        let asked = Message(role: .user, text: "How many trays are on the north shelf?")
        let found = step("call-1", result: "{\"trays\":41}", state: .succeeded)
        let reply = stopped("The north shelf has", [found])
        let next = Message(role: .user, text: "What did that lookup return?")
        let sent = request([asked, reply], current: next, kept: [reply.id])
        try require(sent.map(\.role) == ["system", "user", "assistant", "tool", "assistant", "user"],
                    "the next request keeps his message, the call with its result, and the text so far: \(sent.map(\.role))")
        try require(sent[1].content == asked.text && sent[2].toolCalls.map(\.id) == ["call-1"] && sent[3].content == "{\"trays\":41}"
                    && sent[3].toolCallID == "call-1" && sent[4].content == "The north shelf has" && sent[5].content == next.text,
                    "a finished lookup is sent with its real result, and the request ends on his new message")
        try require(paired(sent), "every call sent has exactly one result")
        let today = request([asked, reply], current: next, kept: [])
        try require(today.map(\.role) == ["system", "user"] && today[1].content == next.text, "a reply whose turn isn't marked is left out with its message, as before")
        let companion = request([asked, reply], current: next, kept: [reply.id], keeps: .calls)
        try require(companion.map(\.role) == ["system", "user", "assistant", "tool", "user"] && !companion.contains { $0.content.contains("The north shelf has") },
                    "in the companion conversation the kept exchange has its call and result and no reply text")
        let long = stopped(String(repeating: "Trays and shelves. ", count: 400), [found])
        for ceiling in [600, 2_000, 9_000] {
            let history = NativeTurnHistoryMessage.snapshot([asked, long], current: next, kept: [long.id])
            let trimmed = NativeChatHistoryBuilder.build(messages: history.map(\.message), systemPrompt: "Rules.", contextCeiling: ceiling)
            try require(paired(trimmed) && trimmed.last?.content == next.text, "after trimming to \(ceiling), calls are still paired and the request ends on his message")
        }
    }

    static func left() throws {
        let asked = Message(role: .user, text: "Log the delivery and check the shelf.")
        let next = Message(role: .user, text: "Did that go through?")
        let handed = step("call-2", request: "{\"item\":\"trays\"}", result: "{\"error\":\"Stopped before a result was confirmed\"}", state: .failed, unconfirmed: true)
        let notHanded = step("call-3", result: "{\"error\":\"Stopped before a result was confirmed\"}", state: .failed)
        let half = step("call-4", request: "{\"shelf\":\"nor", result: "{\"error\":\"Stopped before a result was confirmed\"}", state: .failed)
        let unfinished = step("call-5", result: nil, state: .pending)
        let reply = stopped("", [handed, notHanded, half, unfinished])
        let sent = request([asked, reply], current: next, kept: [reply.id])
        let results = sent.filter { $0.role == "tool" }
        try require(sent.first { !$0.toolCalls.isEmpty }?.toolCalls.map(\.id) == ["call-2", "call-3"] && results.map(\.toolCallID) == ["call-2", "call-3"],
                    "a step whose arguments didn't arrive whole and a step with no saved result are not in the request")
        try require(results[0].content.contains("\"" + NativeInterruptedHistory.mark + "\":true") && results[0].content.contains("Stopped before a result was confirmed")
                    && !results[1].content.contains(NativeInterruptedHistory.mark),
                    "a change that was handed over keeps its mark, and one that wasn't is sent as stopped without it")
        try require(results.allSatisfy { !$0.content.lowercased().contains("succeeded") && !$0.content.lowercased().contains("did not run") },
                    "neither is sent as having run or as not having run")
        try require(paired(sent) && sent.last?.content == next.text, "calls stay paired with nothing of the assistant's after them")
        let nothing = stopped("", [])
        let withdrawn = request([asked, nothing], current: next, kept: [nothing.id])
        try require(withdrawn.map(\.role) == ["system", "user"] && withdrawn[1].content == next.text,
                    "a reply saved interrupted with no text and no steps adds nothing to the request")
        let onlyHalf = stopped("", [half, unfinished])
        try require(request([asked, onlyHalf], current: next, kept: [onlyHalf.id]).map(\.role) == ["system", "user"],
                    "and so does one whose only steps can't be sent")
    }

    static func shapes() throws {
        let block = stopped("Here is the first part.\n\n" + NativeToolLoop.unfinishedLead + " I ran out of steps.", [])
        try require(NativeInterruptedHistory.shaped(block, keeps: .text)?.text == "Here is the first part.", "text the app wrote into a reply is not passed on as the assistant's words")
        try require(NativeInterruptedHistory.shaped(block, keeps: .calls) == nil, "with calls only and no steps there is nothing to keep")
        let complete = Message(role: .assistant, text: "Done.")
        try require(NativeInterruptedHistory.shaped(complete, keeps: .text) == nil && NativeInterruptedHistory.shaped(Message(role: .user, text: "hi"), keeps: .text) == nil,
                    "only an interrupted reply is reshaped")
        try require(NativeInterruptedHistory.whole("{}") && NativeInterruptedHistory.whole("{\"a\":[1,2]}") && !NativeInterruptedHistory.whole("{\"a\":")
                    && !NativeInterruptedHistory.whole("[1]") && !NativeInterruptedHistory.whole(""), "arguments count as whole only when they read as one object")
        let plain = step("call-6", result: "It may have been logged.", state: .failed, unconfirmed: true)
        try require(NativeInterruptedHistory.result(plain) == "{\"" + NativeInterruptedHistory.mark + "\":true}", "a saved result that isn't an object still carries the mark")
        let saidNothing = step("call-7", result: "{\"started\":false}", state: .succeeded)
        try require(NativeInterruptedHistory.result(saidNothing) == "{\"started\":false}", "a saved result is passed on exactly as saved, with no claim added")
    }

    static func noted() throws {
        let asked = Message(role: .user, text: "Write the guide.")
        let reply = stopped("Here is the guide. First,", [])
        let next = Message(role: .user, text: "What did I just ask you?")
        let history = NativeTurnHistoryMessage.snapshot([asked, reply], current: next, kept: [reply.id])
        try require(NativeInterruptedHistory.note(history, current: next.id) == NativeInterruptedHistory.stoppedNote + NativeInterruptedHistory.noteTail,
                    "the request after a stopped reply is told the previous reply was stopped before it finished")
        var broke = reply
        broke.failure = "The connection was lost."
        let failed = NativeTurnHistoryMessage.snapshot([asked, broke], current: next, kept: [broke.id])
        try require(NativeInterruptedHistory.note(failed, current: next.id) == NativeInterruptedHistory.failedNote + NativeInterruptedHistory.noteTail, "and after a failed one, that it failed")
        let answered = Message(role: .assistant, text: "You asked for the guide.")
        let later = Message(role: .user, text: "Thanks.")
        let moved = NativeTurnHistoryMessage.snapshot([asked, reply, next, answered], current: later, kept: [reply.id])
        try require(NativeInterruptedHistory.note(moved, current: later.id) == nil && moved.contains { $0.interrupted == .stopped },
                    "once a complete reply follows, the note is gone, while the kept exchange stays in history")
        try require(NativeInterruptedHistory.note(history, current: next.id, directlyAfter: .some(UUID())) == nil
                    && NativeInterruptedHistory.note(history, current: next.id, directlyAfter: .some(nil)) == nil
                    && NativeInterruptedHistory.note(history, current: next.id, directlyAfter: .some(reply.id)) != nil,
                    "when a later exchange was left out of history, the note is not repeated on the request after it")
        var first = step("call-12", result: NativeInterruptedHistory.stoppedWork, state: .succeeded)
        var second = step("call-13", result: NativeInterruptedHistory.askedWork, state: .succeeded)
        first = NativeToolActivity(id: first.id, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
                                   request: first.request, result: first.result, state: .succeeded, confirmationRequired: false)
        second = NativeToolActivity(id: second.id, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
                                    request: second.request, result: second.result, state: .succeeded, confirmationRequired: false)
        let mixed = stopped("", [first, second])
        let split = NativeTurnHistoryMessage.snapshot([asked, mixed], current: next, kept: [mixed.id])
        try require(NativeInterruptedHistory.note(split, current: next.id, messages: split.map(\.message))
                    == NativeInterruptedHistory.stoppedNote + NativeInterruptedHistory.askedNote + NativeInterruptedHistory.noteTail,
                    "when some of the reply's work has not confirmed it stopped, the note makes only the weaker statement")
        var acted = reply
        acted.failure = ReplyStatus.stoppedAfterAction
        try require(NativeInterruptedHistory.end(acted) == .stopped, "a reply the person stopped after an action is told as stopped, not failed")
        try require(NativeInterruptedHistory.note(NativeTurnHistoryMessage.snapshot([asked, reply], current: next, kept: []), current: next.id) == nil
                    && NativeInterruptedHistory.note(NativeTurnHistoryMessage.snapshot([asked, answered], current: later), current: later.id) == nil,
                    "an unmarked or finished reply gets no note")
        let sent = NativeChatHistoryBuilder.build(messages: history.map(\.message), systemPrompt: "Rules.")
        try require(!sent.contains { $0.role != "system" && ($0.content.contains(NativeInterruptedHistory.stoppedNote) || $0.content.contains("stopped before")) },
                    "the note is never part of the assistant's words or the conversation")
        let note = NativeInterruptedHistory.stoppedNote + NativeInterruptedHistory.noteTail
        let carried = NativeInterruptedHistory.beside(sent, note: note)
        try require(carried.last?.role == "user" && carried.last?.content == "What did I just ask you?\n\n" + note
                    && carried.dropLast().elementsEqual(sent.dropLast(), by: { $0.role == $1.role && $0.content == $1.content })
                    && !carried.contains { $0.role == "system" && $0.content.contains("stopped before") },
                    "the note rides beside the latest message of that request, once, and nowhere else")
        try require(NativeInterruptedHistory.beside(sent, note: nil).last?.content == "What did I just ask you?", "with no note the request is unchanged")
        let bare = NativeInterruptedHistory.without(carried, note: note)
        try require(bare.elementsEqual(sent, by: { $0.role == $1.role && $0.content == $1.content })
                    && NativeInterruptedHistory.without(sent, note: note).last?.content == sent.last?.content,
                    "the note comes off exactly, so the summary step sees the message as typed, and a request without it is left alone")
        let both = NativePreferenceBeside.attached(carried, preferences: ["Answer in metric units."])
        try require(NativePreferenceBeside.detached(both, preferences: ["Answer in metric units."]).last?.content == carried.last?.content,
                    "saved preferences still attach and detach cleanly around the note")
        var start = step("call-11", result: NativeInterruptedHistory.stoppedWork, state: .succeeded)
        start = NativeToolActivity(id: start.id, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
                                   request: start.request, result: start.result, state: .succeeded, confirmationRequired: false)
        let worked = stopped("", [start])
        let after = NativeTurnHistoryMessage.snapshot([asked, worked], current: next, kept: [worked.id])
        try require(NativeInterruptedHistory.note(after, current: next.id, messages: after.map(\.message))
                    == NativeInterruptedHistory.stoppedNote + NativeInterruptedHistory.workNote + NativeInterruptedHistory.noteTail,
                    "when the stopped reply had started work that was stopped, the note says so")
        func began(_ call: String, _ result: String) -> NativeToolActivity {
            NativeToolActivity(id: call, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
                               request: "{}", result: result, state: .succeeded, confirmationRequired: false)
        }
        func finished(_ result: String) -> Message {
            var message = Message(role: .assistant, text: "It is being written now.")
            message.toolActivities = [began("call-20", result)]
            return message
        }
        for (result, expected, what) in [(NativeInterruptedHistory.stoppedLater, NativeInterruptedHistory.stoppedAfterNote + NativeInterruptedHistory.noteTail, "stopped"),
                                         (NativeInterruptedHistory.askedLater, NativeInterruptedHistory.askedAfterNote + NativeInterruptedHistory.noteTail, "told to stop")] {
            let done = finished(result)
            let shot = NativeTurnHistoryMessage.snapshot([asked, done], current: next)
            try require(NativeInterruptedHistory.note(shot, current: next.id, messages: shot.map(\.message)) == expected,
                        "after a finished reply whose work was \(what) later, the next request is told so")
            try require(NativeInterruptedHistory.note(shot, current: next.id, messages: shot.map(\.message), directlyAfter: .some(UUID())) == nil,
                        "the note for work \(what) later is not added when another message came after that reply")
            let onward = NativeTurnHistoryMessage.snapshot([asked, done, next, answered], current: later)
            try require(NativeInterruptedHistory.note(onward, current: later.id, messages: onward.map(\.message)) == nil,
                        "once a reply has followed, work \(what) later gets no note")
        }
        var pair = finished(NativeInterruptedHistory.stoppedLater)
        pair.toolActivities.append(began("call-21", NativeInterruptedHistory.askedLater))
        let mixedLater = NativeTurnHistoryMessage.snapshot([asked, pair], current: next)
        try require(NativeInterruptedHistory.note(mixedLater, current: next.id, messages: mixedLater.map(\.message))
                    == NativeInterruptedHistory.askedAfterNote + NativeInterruptedHistory.noteTail,
                    "when one piece of a finished reply's work stopped and another has not confirmed it, the note makes only the weaker statement")
        let still = finished("{\"started\":true}")
        let running = NativeTurnHistoryMessage.snapshot([asked, still], current: next)
        try require(NativeInterruptedHistory.note(running, current: next.id, messages: running.map(\.message)) == nil,
                    "a finished reply whose work is running or finished gets no note")
        for text in [NativeInterruptedHistory.stoppedNote, NativeInterruptedHistory.failedNote, NativeInterruptedHistory.workNote, NativeInterruptedHistory.noteTail,
                     NativeInterruptedHistory.stoppedAfterNote, NativeInterruptedHistory.askedAfterNote] {
            try require(!text.contains("\u{2014}") && !text.contains(" I ") && !text.hasPrefix("I ") && !text.localizedCaseInsensitiveContains(AppLocationsSelftest.previousName), "the note is plain and not in the first person")
        }
        let old = try JSONDecoder().decode(NativeTurnHistoryMessage.self, from: JSONSerialization.data(withJSONObject: [
            "id": UUID().uuidString, "role": "assistant", "text": "Earlier.", "attachments": [Any](), "activities": [Any]()]))
        try require(old.interrupted == nil, "history saved before this reads back with no mark")
    }

    static func work() throws {
        let asked = Message(role: .user, text: "Write the guide as a document.")
        var start = step("call-9", request: "{\"title\":\"Tomato guide\"}", result: "{\"message\":\"Saved.\"}", state: .succeeded)
        start = NativeToolActivity(id: start.id, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
                                   request: start.request, result: start.result, state: .succeeded, confirmationRequired: false)
        let lookup = step("call-10", result: "{\"trays\":41}", state: .succeeded)
        let reply = stopped("On it.", [start, lookup])
        let next = Message(role: .user, text: "Is it on its way?")
        let history = NativeTurnHistoryMessage.snapshot([asked, reply], current: next, kept: [reply.id])
        func results(_ started: [String?]?) -> [String] {
            NativeInterruptedHistory.settled(history.map(\.message), history: history) { _, _ in started }
                .first { $0.id == reply.id }?.toolActivities.map { $0.result ?? "" } ?? []
        }
        try require(results([NativeInterruptedHistory.stoppedWork]) == [NativeInterruptedHistory.stoppedWork, "{\"trays\":41}"],
                    "work that was started and then stopped with the reply is sent as started and stopped, and other steps keep their saved results")
        try require(results([nil]) == ["{\"message\":\"Saved.\"}", "{\"trays\":41}"], "work still running or finished keeps its saved result")
        try require(results(nil) == ["{\"message\":\"Saved.\"}", "{\"trays\":41}"] && results([NativeInterruptedHistory.stoppedWork, NativeInterruptedHistory.stoppedWork]) == results(nil),
                    "when the work's record can't be found, or doesn't line up with the steps, the saved result stands")
        let made = try OngoingWorkFixture.reference(conversationID: "c", title: "Tomato guide", state: "canceled")
        func placed(_ source: NativeTaskReference, cancel: Bool) -> NativeTaskReference {
            NativeTaskReference(id: source.id, origin: NativeTaskOrigin(conversationID: "c", userMessageID: asked.id, assistantMessageID: reply.id),
                                engine: source.engine, request: source.request, createRequest: source.createRequest, body: source.body, profile: nil,
                                remoteTaskID: source.remoteTaskID, deliveryState: .accepted, cancelRequested: cancel, cancelDelivered: false,
                                lastDeliveryError: nil, snapshot: source.snapshot)
        }
        let running = try OngoingWorkFixture.reference(conversationID: "c", title: "Tomato guide", state: "running")
        let finished = try OngoingWorkFixture.reference(conversationID: "c", title: "Tomato guide", state: "completed")
        try require(NativeInterruptedHistory.started(by: reply.id, in: [placed(made, cancel: false)], interrupted: true) == [NativeInterruptedHistory.stoppedWork]
                    && NativeInterruptedHistory.started(by: reply.id, in: [placed(running, cancel: true)], interrupted: true) == [NativeInterruptedHistory.askedWork]
                    && NativeInterruptedHistory.started(by: reply.id, in: [placed(running, cancel: false)], interrupted: true) == [nil]
                    && NativeInterruptedHistory.started(by: reply.id, in: [placed(finished, cancel: false)], interrupted: true) == [nil]
                    && NativeInterruptedHistory.started(by: reply.id, in: [placed(finished, cancel: true)], interrupted: true) == [nil]
                    && NativeInterruptedHistory.started(by: reply.id, in: [made], interrupted: true) == nil,
                    "canceled work is stopped, work told to stop that hasn't confirmed says only that, finished work keeps its result, and work from another reply is never used")
        try require(!NativeInterruptedHistory.stoppedWork.contains(" I ") && !NativeInterruptedHistory.stoppedWork.contains("\u{2014}"), "the result is a plain fact, not a sentence in anyone's voice")
    }

    static func later() throws {
        let saved = "{\"message\":\"Saved. The document will appear in this conversation when it is ready.\",\"started\":true}"
        let asked = Message(role: .user, text: "Write the guide as a document.")
        let start = NativeToolActivity(id: "call-20", toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: 1,
                                       request: "{\"title\":\"Tomato guide\"}", result: saved, state: .succeeded, confirmationRequired: false)
        let lookup = step("call-21", result: "{\"trays\":41}", state: .succeeded)
        let reply = Message(role: .assistant, text: "I'll write the guide.", toolActivities: [start, lookup])
        let next = Message(role: .user, text: "Is that document on its way?")
        let history = NativeTurnHistoryMessage.snapshot([asked, reply], current: next)
        try require(history.first { $0.id == reply.id }?.interrupted == nil, "a reply that finished carries no interrupted mark")
        let sentMessages = history.map(\.message)
        func results(_ references: [NativeTaskReference], in messages: [Message]? = nil, history entries: [NativeTurnHistoryMessage]? = nil) -> [String] {
            NativeInterruptedHistory.settled(messages ?? sentMessages, history: entries ?? history) { id, interrupted in
                NativeInterruptedHistory.started(by: id, in: references, interrupted: interrupted)
            }.first { $0.id == reply.id }?.toolActivities.map { $0.result ?? "" } ?? []
        }
        func placed(_ state: String, cancel: Bool, replaced: Bool = false, index: Int? = nil) throws -> NativeTaskReference {
            let source = try OngoingWorkFixture.reference(conversationID: "c", title: "Tomato guide", state: state,
                                                          decision: state == "needs_decision" ? OngoingWorkFixture.decision : nil)
            var made = NativeTaskReference(id: source.id, origin: NativeTaskOrigin(conversationID: "c", userMessageID: asked.id, assistantMessageID: reply.id, index: index),
                                           engine: source.engine, request: source.request, createRequest: source.createRequest, body: source.body, profile: nil,
                                           remoteTaskID: source.remoteTaskID, deliveryState: .accepted, cancelRequested: cancel, cancelDelivered: false,
                                           lastDeliveryError: nil, snapshot: source.snapshot)
            if replaced { made.replacedBy = UUID() }
            return made
        }
        let lookedUp = "{\"trays\":41}"
        try require(results([try placed("canceled", cancel: true)]) == [NativeInterruptedHistory.stoppedLater, lookedUp]
                    && results([try placed("canceled", cancel: false)]) == [NativeInterruptedHistory.stoppedLater, lookedUp],
                    "work stopped after its reply finished is sent as started and then stopped, and the other step keeps its result")
        try require(results([try placed("running", cancel: true)]) == [NativeInterruptedHistory.askedLater, lookedUp]
                    && results([try placed("queued", cancel: true)]) == [NativeInterruptedHistory.askedLater, lookedUp],
                    "work told to stop that hasn't confirmed it is sent as told to stop, and nothing more")
        try require(results([try placed("running", cancel: false)]) == [saved, lookedUp], "work still running keeps its saved result")
        try require(results([try placed("completed", cancel: false)]) == [saved, lookedUp] && results([try placed("completed", cancel: true)]) == [saved, lookedUp]
                    && results([try placed("failed", cancel: false)]) == [saved, lookedUp] && results([try placed("failed", cancel: true)]) == [saved, lookedUp],
                    "finished and failed work keep the saved result, because their own message tells the rest")
        try require(results([try placed("needs_decision", cancel: false)]) == [saved, lookedUp], "work waiting on the person keeps its saved result")
        try require(results([try placed("canceled", cancel: true, replaced: true)]) == [saved, lookedUp], "work that was replaced by a change keeps its saved result")
        try require(results([try placed("canceled", cancel: true, index: 0), try placed("canceled", cancel: true, index: 1)]) == [saved, lookedUp] && results([]) == [saved, lookedUp],
                    "when the work doesn't line up with the steps, or can't be found, the saved result stands")
        let interrupted = stopped("I'll write the guide.", [start, lookup])
        let cut = NativeTurnHistoryMessage.snapshot([asked, interrupted], current: next, kept: [interrupted.id])
        func cutResults(_ references: [NativeTaskReference]) -> [String] {
            let rebased = references.map { reference -> NativeTaskReference in
                var moved = NativeTaskReference(id: reference.id, origin: NativeTaskOrigin(conversationID: "c", userMessageID: asked.id, assistantMessageID: interrupted.id),
                                                engine: reference.engine, request: reference.request, createRequest: reference.createRequest, body: reference.body, profile: nil,
                                                remoteTaskID: reference.remoteTaskID, deliveryState: .accepted, cancelRequested: reference.cancelRequested,
                                                cancelDelivered: false, lastDeliveryError: nil, snapshot: reference.snapshot)
                moved.replacedBy = reference.replacedBy
                return moved
            }
            return NativeInterruptedHistory.settled(cut.map(\.message), history: cut) { id, wasCut in
                NativeInterruptedHistory.started(by: id, in: rebased, interrupted: wasCut)
            }.first { $0.id == interrupted.id }?.toolActivities.map { $0.result ?? "" } ?? []
        }
        try require(cutResults([try placed("canceled", cancel: false)]) == [NativeInterruptedHistory.stoppedWork, lookedUp]
                    && cutResults([try placed("running", cancel: true)]) == [NativeInterruptedHistory.askedWork, lookedUp]
                    && cutResults([try placed("running", cancel: false)]) == [saved, lookedUp]
                    && cutResults([try placed("canceled", cancel: true, replaced: true)]) == [NativeInterruptedHistory.stoppedWork, lookedUp],
                    "a reply that was itself stopped still gets exactly the facts it got before")
        let canceled = [try placed("canceled", cancel: true)]
        _ = results(canceled)
        try require(reply.toolActivities.map(\.result) == [saved, lookedUp] && sentMessages.first { $0.id == reply.id }?.toolActivities.map(\.result) == [saved, lookedUp]
                    && history.first { $0.id == reply.id }?.activities.map(\.result) == [saved, lookedUp],
                    "the saved reply and the history are never changed, only the copy sent")
        let shown = Message(id: reply.id, role: .assistant, text: reply.text, createdAt: reply.createdAt, toolActivities: [start, lookup])
        try require(results(canceled, in: [asked, shown], history: []) == [NativeInterruptedHistory.stoppedLater, lookedUp],
                    "a finished reply is rewritten even when the history it is read against is empty")
        for fact in [NativeInterruptedHistory.stoppedLater, NativeInterruptedHistory.askedLater] {
            try require(!fact.contains("\u{2014}") && !fact.contains(" I ") && !fact.localizedCaseInsensitiveContains("produced anything"),
                        "the fact is plain, with no dash and no claim that nothing was produced: \(fact)")
            guard let object = try? JSONSerialization.jsonObject(with: Data(fact.utf8)) as? [String: Any],
                  let detail = object["detail"] as? String, let status = object["status"] as? String else {
                throw NativeTaskFixture.Failure.assertion("Interrupted reply kept: the fact reads as one object")
            }
            try require(try NativeToolLoop.serializedResult(.object(["detail": .string(detail), "status": .string(status)])) == fact,
                        "the fact has the same shape as any other tool result")
        }
        var told = start
        told.result = NativeInterruptedHistory.stoppedLater
        try require(NativeCompanionClaim.earlierLine(told).hasSuffix(NativeCompanionClaim.stoppedTail) && !NativeCompanionClaim.earlierLine(told).hasSuffix(": it succeeded")
                    && NativeCompanionClaim.earlierLine(start).hasSuffix(": it succeeded"),
                    "the check on a reply reads stopped work as started and then stopped, and other work as it was")
    }

    static func corrected() throws {
        let saved = "{\"message\":\"Saved.\",\"started\":true}"
        let refused = "{\"error\":\"Provide the kind of work and an objective.\"}"
        let declined = "{\"message\":\"Nothing was started.\",\"started\":false}"
        let asked = Message(role: .user, text: "Write the guide as a document.")
        func start(_ id: String, round: Int, result: String, state: NativeToolActivityState) -> NativeToolActivity {
            NativeToolActivity(id: id, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName, title: "Start work", round: round,
                               request: "{\"title\":\"Tomato guide\"}", result: result, state: state, confirmationRequired: false)
        }
        let failed = start("call-30", round: 1, result: refused, state: .failed)
        let fixed = start("call-31", round: 2, result: saved, state: .succeeded)
        let lookup = step("call-32", result: "{\"trays\":41}", state: .succeeded, round: 3)
        let next = Message(role: .user, text: "Is that document on its way?")
        func results(_ steps: [NativeToolActivity], cut: Bool = false, states: [String]) throws -> [String] {
            let reply = cut ? stopped("I'll write the guide.", steps) : Message(role: .assistant, text: "I'll write the guide.", toolActivities: steps)
            let history = NativeTurnHistoryMessage.snapshot([asked, reply], current: next, kept: cut ? [reply.id] : [])
            let references = try states.enumerated().map { index, state -> NativeTaskReference in
                let source = try OngoingWorkFixture.reference(conversationID: "c", title: "Tomato guide", state: state)
                return NativeTaskReference(id: source.id, origin: NativeTaskOrigin(conversationID: "c", userMessageID: asked.id, assistantMessageID: reply.id,
                                                                                    index: states.count > 1 ? index : nil),
                                           engine: source.engine, request: source.request, createRequest: source.createRequest, body: source.body, profile: nil,
                                           remoteTaskID: source.remoteTaskID, deliveryState: .accepted, cancelRequested: state == "canceled", cancelDelivered: false,
                                           lastDeliveryError: nil, snapshot: source.snapshot)
            }
            return NativeInterruptedHistory.settled(history.map(\.message), history: history) { id, interrupted in
                NativeInterruptedHistory.started(by: id, in: references, interrupted: interrupted)
            }.first { $0.id == reply.id }?.toolActivities.map { $0.result ?? "" } ?? []
        }
        let lookedUp = "{\"trays\":41}"
        try require(try results([failed, fixed, lookup], states: ["canceled"]) == [refused, NativeInterruptedHistory.stoppedLater, lookedUp],
                    "after a refused start and a corrected one, only the call that made the work is told it was stopped, and the refused call keeps its result")
        try require(try results([failed, fixed, lookup], states: ["running"]) == [refused, saved, lookedUp], "work still running keeps every saved result")
        try require(try results([failed, fixed, lookup], cut: true, states: ["canceled"]) == [refused, NativeInterruptedHistory.stoppedWork, lookedUp],
                    "a stopped reply with a refused start is told the same way for the call that made the work")
        let nothing = start("call-33", round: 1, result: declined, state: .succeeded)
        try require(try results([nothing, fixed], states: ["canceled"]) == [declined, NativeInterruptedHistory.stoppedLater],
                    "a start that answered that nothing was started is never mistaken for the one that started the work")
        let again = start("call-34", round: 2, result: saved, state: .succeeded)
        try require(try results([fixed, again], states: ["canceled"]) == [saved, saved],
                    "when two calls both say they started work and only one piece exists, neither is guessed at")
        try require(try results([fixed, again], states: ["canceled", "canceled"]) == [NativeInterruptedHistory.stoppedLater, NativeInterruptedHistory.stoppedLater],
                    "two calls that each made work are each told it was stopped")
        let pending = start("call-35", round: 2, result: "{\"message\":\"" + NativeTaskTools.acknowledged + "\",\"started\":false}", state: .succeeded)
        let noOp = start("call-36", round: 1, result: "{\"message\":\"" + NativeTaskTools.writeItHere + "\",\"started\":false}", state: .succeeded)
        let unconfirmed = start("call-37", round: 2, result: "{\"error\":\"not confirmed\"}", state: .failed)
        try require(try results([noOp, unconfirmed], states: ["canceled"]) == ["{\"message\":\"" + NativeTaskTools.writeItHere + "\",\"started\":false}", "{\"error\":\"not confirmed\"}"],
                    "a call that created no work is never rewritten, and an unclear match leaves both results as they were")
        try require(try results([failed, pending], states: ["canceled"]) == [refused, NativeInterruptedHistory.stoppedLater],
                    "a start saved before it was confirmed is still the one that made the work")
    }

    static func marker() throws {
        let turn = NativeConversationTurn(id: UUID(), conversationID: "c", userMessageID: UUID(), assistantMessageID: UUID(), mode: .chat, profile: "default",
                                          enabledToolIDs: [], persona: "", userScope: "", instructions: "", projectName: nil, grounding: [],
                                          memorySettings: .fresh, createdAt: Date(), history: [])
        try require(turn.keptExchange == .text, "a turn created now is marked")
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(turn)) as? [String: Any] ?? [:]
        object.removeValue(forKey: "keptExchange")
        let old = try JSONDecoder().decode(NativeConversationTurn.self, from: JSONSerialization.data(withJSONObject: object))
        try require(old.keptExchange == nil && NativeInterruptedHistory.marked([old, turn]) == [turn.assistantMessageID],
                    "a turn saved before this has no marker, so its reply stays out")
    }
}
