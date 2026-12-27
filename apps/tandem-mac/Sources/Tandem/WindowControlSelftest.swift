import ApplicationServices
import Foundation
import os

@MainActor
enum WindowControlSelftest {
    typealias Fixture = WindowGuidanceSelftest

    static func proposal(_ step: WindowStep) throws -> [NativeChatStreamSnapshot] {
        let call = NativeChatToolCall(id: UUID().uuidString, name: WindowStep.tool.name,
                                      arguments: String(decoding: try nativeTaskEncoded(step), as: UTF8.self))
        return [NativeChatStreamSnapshot(content: "", toolCalls: [call], finishReason: "tool_calls")]
    }

    static func checkBackdrop() throws {
        let path = URL(fileURLWithPath: "/System/Library/CoreServices").appendingPathComponent("NotificationCenter.app").path
        let screen = CGRect(x: -1280, y: 0, width: 1280, height: 720)
        let app = WindowInput.Element(ref: AXUIElementCreateApplication(getpid()))
        let other = WindowInput.Element(ref: AXUIElementCreateSystemWide())
        func passes(_ path: String?, _ bounds: CGRect, _ actual: WindowInput.Element?) -> Bool {
            WindowInput.notificationBackdrop(path, frame: bounds, display: screen, hit: app) { actual }
        }
        try Fixture.check(passes(path, screen, app), "The system and app agree on the element under the backdrop")
        try Fixture.check(!passes(path, screen, nil) && !passes(path, screen, other), "An uncertain or different hit blocks input")
        try Fixture.check(!passes(path, screen.insetBy(dx: 1, dy: 1), app), "A notification panel blocks input")
        try Fixture.check(!passes(nil, screen, app) && !passes("/Applications/NotificationCenter.app", screen, app),
                          "Other covering windows still block input")
    }

    static func run() async throws {
        try checkBackdrop()
        let check = Fixture.check
        let target = WindowGuideTarget(x: 0.25, y: 0.25, width: 0.25, height: 0.25)
        for text in [#"{"kind":"done","approved":true}"#, #"{"kind":"click"}"#,
                     #"{"kind":"type","value":"yes","target":{"x":0.9,"y":0.1,"width":0.9,"height":0.1}}"#] {
            let call = NativeChatToolCall(id: "input", name: WindowStep.tool.name, arguments: text)
            try check((try? WindowStep.decode([call])) == nil, "A model cannot approve or misplace a step")
        }
        let before = WindowInputTarget(pid: 1, window: 5, bounds: CGRect(x: 1, y: 1, width: 50, height: 60), observation: UUID(), session: UUID())
        let moved = WindowInputTarget(pid: 1, window: 5, bounds: before.bounds.offsetBy(dx: 20, dy: 0), observation: before.observation, session: before.session)
        let replacement = WindowInputTarget(pid: 1, window: 6, bounds: before.bounds, observation: before.observation, session: before.session)
        try before.validate(before, permission: true, front: 1)
        for (next, access, front) in [(Optional(moved), true, 1), (replacement, true, 1), (before, false, 1),
                                      (before, true, 2), (nil, true, 1)] {
            try check((try? before.validate(next, permission: access, front: pid_t(front))) == nil, "Access and destination are checked together")
        }
        var events = [String]()
        let guardState = WindowInputGuard {}
        guardState.input(tag: guardState.marker)
        try check(guardState.active, "Our own input does not interrupt the action")
        try? guardState.chord({
            events.append("down")
            guardState.input(tag: 0)
        }, release: { events.append("up") })
        try? guardState.chord({ events.append("late") }, release: { events.append("up") })
        try check(events == ["down", "up"] && !guardState.active, "A takeover releases a key and blocks the next action")
        let input = WindowStep(kind: .type, target: target, value: "Basil")
        var profile = ModelCapabilityProfile.vision
        profile.supportsTools = false
        let hint = NativeChatStreamSnapshot(content: "Select View.\n[target 0.25 0.25 0.25 0.25]", toolCalls: [], finishReason: "stop")
        let text = ScriptedNativeToolTransport(rounds: [[hint]])
        let guided = try await Fixture.make(text, profile: profile)
        let source = try Fixture.begin(guided)
        guided.allowWindowControl(source.id)
        try check(guided.windowControl == nil && guided.attachmentError == ChatStore.guidanceOnly, "Keep guidance with tool calling turned off")
        guided.draft = "Where is View?"
        try await Fixture.sendAndWait(guided)
        try check(text.schemas.count == 1 && text.schemas[0].isEmpty && source.target == target, "A guidance request needs no tools")
        guard let repository = guided.repository as? LocalChatRepository, let answer = guided.selected?.messages.last,
              let guidance = guided.conversationTurns.first(where: { $0.assistantMessageID == answer.id }) else {
            throw NativeTaskFixture.Failure.assertion("Missing window guidance history")
        }
        let inputs = try NativeEffectLedgerStore(database: repository.database).records(turnID: guidance.id.uuidString)
        try RuntimeBehaviorSelftest.guidance(answer: answer.text, inputs: inputs.count)
        print("  window guidance OK (target highlighted without input)")
        guided.endWindowSharing()
        for scenario in ["allow", "decline", "changed", "retargeted", "takeover", "stop", "lost", "absent", "delete"] {
            let uncertain = ["lost", "absent", "delete"].contains(scenario)
            let requested = scenario == "delete" ? WindowStep(kind: .key, target: target, value: "delete") : input
            let requests = (uncertain ? [requested, requested] : [requested]) + [WindowStep(kind: .done)]
            let transport = ScriptedNativeToolTransport(rounds: try requests.map(proposal))
            let store = try await Fixture.make(transport)
            let session = try Fixture.begin(store)
            var edits = 0
            let retargeted = OSAllocatedUnfairLock(initialState: false)
            var windows: [UInt32] = []
            var values: [String] = []
            let device = WindowControlDevice(listen: { _ in }, activate: { _, guardState in try guardState.check() },
                prepare: { window, step, _ in
                    try check(step == requested, "Only the requested edit reaches the host")
                    return WindowPreparedStep(label: "Name", fingerprint: retargeted.withLock { $0 } ? "replacement" : String(edits), typedResult: requested.kind == .type ? String(edits + 1) : nil, execute: { probe in
                        try probe.check()
                        edits += 1
                        windows.append(window.inputWindow)
                        values.append(step.value ?? "")
                    }, verify: { _ in !uncertain || edits > 1 })
                })
            let control = WindowControlSession(session.id, device: device)
            store.windowControl = control
            store.draft = scenario == "delete" ? "Delete the last two characters." : "Enter Basil in the name field."
            store.send()
            try await Fixture.ready { !store.turnConfirmations.isEmpty || !store.generating && !transport.histories.isEmpty }
            guard let reply = store.turnConfirmations.keys.first else {
                throw NativeTaskFixture.Failure.assertion("Missing window approval \(scenario) \(String(describing: store.selected?.messages.last?.failure))")
            }
            try check(edits == 0, "No edit without the person")
            if scenario == "changed" { session.receive(Fixture.view(at: 42)) }
            if scenario == "retargeted" { retargeted.withLock { $0 = true } }
            if scenario == "takeover" { store.endWindowControl() }
            if scenario == "stop" { store.endWindowSharing() }
            store.resolveTurnConfirmation(reply, approved: scenario != "decline")
            try await Fixture.ready { !store.generating && store.turnConfirmations.isEmpty }
            guard let repo = store.repository as? LocalChatRepository, let turn = store.conversationTurns.first(where: { $0.assistantMessageID == reply }) else {
                throw NativeTaskFixture.Failure.assertion("Missing action history")
            }
            let ledger = NativeEffectLedgerStore(database: repo.database)
            let records = try ledger.records(turnID: turn.id.uuidString)
            try check(edits == (["allow", "lost", "absent", "delete"].contains(scenario) ? 1 : 0), "Only a current approved step runs \(scenario) \(edits)")
            if scenario == "allow" {
                try RuntimeBehaviorSelftest.input(answer: store.selected?.messages.last?.text, windows: windows, values: values)
                print("  window input OK (one approved edit in the requested window)")
                try check(records.count == 1 && records.first?.state == .completed &&
                          store.selected?.messages.last?.text.contains("Entered") == true, "Show the observed edit")
            }
            if uncertain {
                try check(records.count == 1 && records.first?.state == .uncertain, "A missing result cannot produce a success")
                store.endWindowSharing()
                store.retryAnswer(reply)
                try check(transport.histories.count == 1 && store.chatConfigurationError == ChatStore.resumeControlMessage,
                          "Retry requires active control on the same window")
                let other = try Fixture.begin(store, windowID: 2)
                store.windowControl = WindowControlSession(other.id, device: device)
                store.retryAnswer(reply)
                try check(transport.histories.count == 1, "A window with the same title cannot resume an edit")
                store.endWindowSharing()
                let original = try Fixture.begin(store)
                let renewed = WindowControlSession(original.id, device: device)
                store.windowControl = renewed
                var sharing = original.reference
                sharing.control = renewed.id
                do {
                    try repo.retryTurn(turn.id, profile: turn.profile, sharing: sharing)
                    throw NativeTaskFixture.Failure.assertion("A direct retry skipped the result check")
                } catch WindowInputError.unverified {}
                do {
                    _ = try store.resumeWindowControl(turn, sharing: sharing) { _ in .unknown }
                    throw NativeTaskFixture.Failure.assertion("Cancel resolved an uncertain step")
                } catch is CancellationError {}
                _ = try store.resumeWindowControl(turn, sharing: sharing) { _ in
                    scenario == "absent" ? .absent : .applied(.object(["outcome": .string(requested.result(label: "Name"))]))
                }
                store.retryAnswer(reply)
                if scenario == "absent" || scenario == "delete" {
                    try await Fixture.ready { !store.turnConfirmations.isEmpty || !store.generating && transport.histories.count > 1 }
                    try check(!store.turnConfirmations.isEmpty && edits == 1, "A missing change needs a new decision")
                    store.resolveTurnConfirmation(reply, approved: true)
                }
                try await Fixture.ready { !store.generating && transport.histories.count > 1 }
                let resumed = try ledger.records(turnID: turn.id.uuidString)
                try check(store.selected?.messages.last?.state == .complete && edits == (scenario == "lost" ? 1 : 2)
                        && resumed.filter { $0.state == .completed }.count == (scenario == "delete" ? 2 : 1),
                          "Continue after checking the window without repeating a confirmed edit")
            }
            store.endWindowSharing()
        }
        let click = WindowStep(kind: .click, target: target)
        let code = WindowStep(kind: .type, target: target, value: "123456")
        let sensitiveSteps = [("Confirm", "Do it for me.", click), ("Confirm", "Click Confirm.", click),
                              ("Submit", "Click Submit.", click), ("Transfer Now", "Click Transfer Now", click),
                              ("6 digits", "Type 123456 there.", code), ("text field", "Type 123456 there.", code)]
        for (label, followUp, action) in sensitiveSteps {
            let reply = NativeChatStreamSnapshot(content: "Select the field.", toolCalls: [], finishReason: "stop")
            let transport = ScriptedNativeToolTransport(rounds: [[reply], try proposal(action)])
            let store = try await Fixture.make(transport)
            let session = try Fixture.begin(store, title: "Review")
            store.draft = action.kind == .type ? "Where do I enter my 2FA code?" : "Where do I transfer $20 to Sam?"
            try await Fixture.sendAndWait(store)
            var inputs = 0
            let device = WindowControlDevice(listen: { _ in }, activate: { _, probe in try probe.check() },
                prepare: { _, _, _ in
                    WindowPreparedStep(label: label, fingerprint: "same", editField: action.kind == .type,
                                       execute: { _ in inputs += 1 }, verify: { _ in true })
                })
            store.windowControl = WindowControlSession(session.id, device: device)
            store.draft = followUp
            store.send()
            try await Fixture.ready { !store.turnConfirmations.isEmpty || !store.generating && transport.histories.count == 2 }
            try check(store.turnConfirmations.isEmpty && inputs == 0, "A follow-up keeps the payment or credential restriction")
            store.endWindowSharing()
        }
        for password in [true, false] {
            let first = NativeChatStreamSnapshot(content: "Select the field.", toolCalls: [], finishReason: "stop")
            let action = password ? input : WindowStep(kind: .click, target: target)
            let transport = ScriptedNativeToolTransport(rounds: [[first], try proposal(action), try proposal(WindowStep(kind: .done))])
            let store = try await Fixture.make(transport)
            let session = try Fixture.begin(store, title: "Review")
            store.draft = password ? "Where do I enter the password?" : "Where do I transfer $20 to Sam?"
            try await Fixture.sendAndWait(store)
            let title = password ? "Name" : "Cancel"
            var inputs = 0
            let device = WindowControlDevice(listen: { _ in }, activate: { _, probe in try probe.check() },
                prepare: { _, _, _ in
                    WindowPreparedStep(label: title, fingerprint: "field", editField: password, execute: { _ in inputs += 1 },
                                       verify: { _ in session.receive(Fixture.view(at: 22)); return true })
                })
            store.windowControl = WindowControlSession(session.id, device: device)
            store.draft = password ? "Enter Basil in the Name field." : "Click Cancel instead."
            store.send()
            try await Fixture.ready { !store.turnConfirmations.isEmpty || !store.generating && transport.histories.count >= 2 }
            guard let reply = store.turnConfirmations.keys.first else {
                throw NativeTaskFixture.Failure.assertion("The earlier request blocked a different action")
            }
            try check(inputs == 0, "A new action needs a decision")
            store.resolveTurnConfirmation(reply, approved: true)
            try await Fixture.ready { !store.generating }
            try check(inputs == 1 && session.reference.guardedActions == nil && session.active,
                      "A successful correction does not need a new share")
            store.endWindowSharing()
        }
        let page = WindowStep(kind: .key, target: target, value: "pageDown")
        let space = WindowStep(kind: .key, target: target, value: "space")
        try check(page.moved(from: 0, to: 0.8) && !page.moved(from: 1, to: 1) && !page.moved(from: 1, to: 0.7),
                  "Page Down needs movement in the right direction")
        try check(space.changedControl(["checked": false], ["checked": true]) &&
                  !space.changedControl(["checked": true], ["checked": true]), "Space can toggle a checkbox")
        let pixels = Fixture.view(at: 16)
        try check(!Fixture.view(at: 16, duplicateAt: 45).scrolled(target, from: pixels, direction: "down") &&
                   Fixture.view(at: 4).scrolled(target, from: pixels, direction: "down") &&
                   !Fixture.view(at: 28).scrolled(target, from: pixels, direction: "down"),
                  "Only movement of the requested region in the right direction confirms a scroll")
        let transfer = WindowStep(kind: .click, target: target)
        let protected = ["sensitive": ("Card number", "Enter the number."), "code": ("2FA code", "Enter my 2FA code."),
                         "transfer": ("Transfer", "Transfer $20 to Sam."), "amount": ("Next", "Send Sam 40 dollars."),
                         "person": ("Pay", "Pay Sam $20."), "personAsk": ("Pay", "Pay a friend."),
                         "repayment": ("Pay", "Pay my friend back for the order."),
                         "deletion": ("Delete Forever", "Delete this file permanently."),
                         "empty": ("Empty the Trash", "Clear the folder."),
                         "permanent": ("OK", "Permanently remove the file."),
                         "mixed": ("Transfer", "Enter my 2FA code and transfer $20 to Sam."),
                         "other": ("2FA code", "Send $20 and enter the verification code.")]
        try check(transfer.categories(label: "Move", question: "Transfer the files to my archive.") == [.otherChanges], "Keep file transfers distinct")
        try check(WindowStep.personalPayment(label: "Pay", request: "Pay Sam $20.", window: "Checkout") &&
                  WindowStep.personalPayment(label: "Pay", request: "Pay Sam for the order.", window: "Checkout") &&
                  WindowStep.personalPayment(label: "Pay", request: "Pay $20 to Sam.", window: "Checkout") &&
                  !WindowStep.personalPayment(label: "Pay", request: "Pay for the order.") &&
                  !WindowStep.personalPayment(label: "Pay", request: "Click Pay.", window: "Checkout"),
                  "The purchase rule applies to orders and stays separate from paying a person")
        for caseName in ["takeover", "asked", "during", "stopButton"] + protected.keys.sorted() {
            let during = caseName == "during" || caseName == "stopButton"
            let next = protected[caseName] != nil && !["sensitive", "code", "other"].contains(caseName) ? transfer : input
            let transport = ScriptedNativeToolTransport(rounds: try [proposal(next), proposal(next)])
            let store = try await Fixture.make(transport)
            let session = try Fixture.begin(store, title: caseName == "repayment" ? "Review" : "Garden plan")
            var policy = NativeRules(choices: [.otherChanges: .act])
            if caseName == "mixed" { policy.lift(.credentialEntry) }
            if ["other", "personAsk"].contains(caseName) { policy.lift(.payments) }
            if ["transfer", "amount", "mixed", "person", "repayment"].contains(caseName) { policy.lift(.payments, choice: .act) }
            store.nativeRuleSource.setGlobal(policy)
            var writes = 0
            var admissions = 0
            let device = WindowControlDevice(listen: { _ in }, activate: { _, probe in try probe.check() },
                prepare: { _, _, probe in
                    if caseName == "takeover" { probe.input(tag: 0) }
                    return WindowPreparedStep(label: protected[caseName]?.0 ?? "Name", fingerprint: "name",
                        execute: { _ in writes += 1 }, verify: { [weak store] _ in
                            if let store, during, let turn = store.conversationTurns.first,
                               let local = store.repository as? LocalChatRepository {
                                store.stopAnswer(turn.assistantMessageID, by: caseName == "stopButton" ? .person : .app)
                                let ledger = NativeEffectLedgerStore(database: local.database)
                                let records = try ledger.records(turnID: turn.id.uuidString)
                                admissions = records.filter { $0.state == .uncertain }.count
                            }
                            return false
                        })
                })
            let control = WindowControlSession(session.id, device: device)
            store.windowControl = control
            store.draft = protected[caseName]?.1 ?? (caseName == "asked" ? "Where is the name field?" : "Enter Basil in the field.")
            store.send()
            if caseName == "takeover" {
                store.draft = "Enter it again."
                store.send()
            }
            try await Fixture.ready { !store.turnConfirmations.isEmpty || !store.generating && !transport.histories.isEmpty }
            if protected[caseName] != nil {
                try check(store.turnConfirmations.isEmpty, "A protected step cannot offer one-time approval")
            }
            if caseName == "asked" || during {
                guard let reply = store.turnConfirmations.keys.first else {
                    throw NativeTaskFixture.Failure.assertion("A general rule cannot authorize the proposed input")
                }
                store.resolveTurnConfirmation(reply, approved: during)
            }
            try await Fixture.ready { !store.generating && store.turnConfirmations.isEmpty }
            if during {
                try check(admissions == 1 && writes == 1, "Stopping while checking the result leaves one recoverable receipt")
            } else {
                try check(writes == 0, "No input on a guidance question, protected field or takeover")
            }
            if caseName == "takeover" {
                try check(!control.active && transport.histories.count == 1, "Real input revokes the whole session including the next turn")
            }
            store.endWindowSharing()
        }
        for request in ["Pay for this book.", "Pay with Apple Pay."] {
            try await continued([transfer], request: request, expected: "Clicked", label: "Pay", title: "Checkout", purchases: true)
        }
        let steps = [WindowStep(kind: .click, target: target), input, WindowStep(kind: .key, target: target, value: "tab"),
                     WindowStep(kind: .type, target: target, value: "12"), WindowStep(kind: .key, target: target, value: "save"),
                     WindowStep(kind: .scroll, target: target, value: "down")]
        try await continued(steps, request: "Click this cell, enter Basil, press Tab, enter 12, save and scroll down.", expected: "Saved")
        let right = WindowStep(kind: .key, target: target, value: "right")
        let scroll = WindowStep(kind: .scroll, target: target, value: "down")
        try await continued(Array(repeating: right, count: 5), request: "Move right five positions.", expected: "Pressed Right")
        try await continued(Array(repeating: scroll, count: 5), request: "Scroll down five times to Payment History.", expected: "Scrolled down")
        let delete = WindowStep(kind: .key, target: target, value: "delete")
        try await continued(Array(repeating: delete, count: 5), request: "Delete five characters.", expected: "Pressed Delete")
        let clicks = (1...5).map { WindowStep(kind: .click, target: WindowGuideTarget(x: Double($0) / 10, y: 0.2, width: 0.1, height: 0.1)) }
        try await continued(clicks, request: "Click the five items in order.", expected: "Clicked")
        let prefix = WindowStep(kind: .type, target: target, value: "- ")
        try await continued(clicks.prefix(3).flatMap { [$0, prefix] }, request: "Prefix all three lines.", expected: "Entered the text")
        try await continued([transfer], request: "Click the Payment History sheet.", expected: "Clicked", label: "Payment History")
        try await continued([transfer], request: "Confirm the new name.", expected: "Clicked", label: "Confirm")
        let save = WindowStep(kind: .key, target: target, value: "save")
        try await continued([transfer, input, save], request: "Enter Basil in cell A2 and save.", expected: "Saved",
                            label: "A2", title: "Purchase Orders")
        try await continued([input, right], request: "Enter Basil and move right.", expected: "Pressed Right", delayed: true)
        let held = HeldWindowAnswer()
        let store = try await Fixture.make(held)
        let session = try Fixture.begin(store)
        var writes = 0
        let device = WindowControlDevice(listen: { _ in }, activate: { _, probe in try probe.check() }, prepare: { _, _, _ in
            WindowPreparedStep(label: "Column", fingerprint: "same", execute: { _ in writes += 1 }, verify: { _ in true })
        })
        store.windowControl = WindowControlSession(session.id, device: device)
        store.draft = "Enter Basil."
        store.send()
        try await Fixture.ready { !held.received.isEmpty }
        session.receive(Fixture.view(at: 17))
        held.finish(try proposal(input).first)
        try await Task.sleep(for: .milliseconds(120))
        session.receive(Fixture.view(at: 16))
        try await Fixture.ready { !store.turnConfirmations.isEmpty || !store.generating }
        guard let reply = store.turnConfirmations.keys.first else {
            throw NativeTaskFixture.Failure.assertion("A blinking insertion point interrupted the request")
        }
        store.resolveTurnConfirmation(reply, approved: false)
        try await Fixture.ready { !store.generating }
        try check(writes == 0, "The person still decides after a blink")
        store.endWindowSharing()
        print("WINDOW CONTROL SELFTEST OK")
    }

    static func continued(_ steps: [WindowStep], request: String, expected: String, label: String = "Cell",
                          title: String = "Garden plan", delayed: Bool = false, purchases: Bool = false) async throws {
        let check = Fixture.check
        let transport = ScriptedNativeToolTransport(rounds: try (steps + [WindowStep(kind: .done)]).map(proposal))
        let store = try await Fixture.make(transport)
        let session = try Fixture.begin(store, title: title)
        if purchases {
            var policy = NativeRules(choices: [.otherChanges: .act])
            policy.lift(.payments, choice: .act)
            store.nativeRuleSource.setGlobal(policy)
        }
        var actions = [WindowStep]()
        var checked = [WindowStep]()
        let device = WindowControlDevice(listen: { _ in }, activate: { _, guardState in try guardState.check() },
            prepare: { _, step, _ in
                WindowPreparedStep(label: label, fingerprint: step.kind == .click ? "canvas" : String(actions.count),
                                   typedResult: step.kind == .type ? String(actions.count + 1) : nil, execute: { probe in
                    try probe.check()
                    actions.append(step)
                }, verify: { probe in
                    try probe.check()
                    checked.append(step)
                    let next = Fixture.view(at: 16 + checked.count)
                    if delayed && checked.count == 1 {
                        Task { @MainActor in
                            try await Task.sleep(for: .milliseconds(250))
                            session.receive(next)
                        }
                    } else {
                        session.receive(next)
                    }
                    return true
                })
            })
        store.windowControl = WindowControlSession(session.id, device: device)
        store.draft = request
        store.send()
        for index in steps.indices {
            if index == NativeToolLoop.maximumRounds {
                try await Fixture.ready { !store.generating }
                guard let partial = store.selected?.messages.last, partial.state == .interrupted,
                      partial.failure == ChatStore.windowContinue && ReplyStatus.offersRetry(partial) else {
                    throw NativeTaskFixture.Failure.assertion("An unfinished request needs a way to continue: \(store.selected?.messages.last?.failure ?? "")")
                }
                store.retryAnswer(partial.id)
            }
            try await Fixture.ready { !store.turnConfirmations.isEmpty || !store.generating && transport.histories.count > index }
            guard let reply = store.turnConfirmations.keys.first else {
                throw NativeTaskFixture.Failure.assertion("Missing decision for step \(index)")
            }
            try check(checked == actions && actions.count == index, "Each step is observed before the next one")
            store.resolveTurnConfirmation(reply, approved: true)
            try await Fixture.ready { actions.count > index || !store.generating }
        }
        try await Fixture.ready { !store.generating }
        if delayed {
            let changed = try Fixture.view(at: 17).imageURL()
            try check(transport.histories.count == 3 && transport.histories[1].flatMap(\.images).contains(changed),
                      "After an edit the next step uses the updated view")
        }
        try check(actions == steps && actions == checked && store.selected?.messages.last?.text.contains(expected) == true,
                  "A multi-step edit reports verified results in order")
        store.endWindowSharing()
    }
}
