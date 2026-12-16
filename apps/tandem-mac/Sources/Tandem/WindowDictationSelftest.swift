import AVFoundation
import Speech

@MainActor
enum WindowDictationSelftest {
    typealias Fixture = WindowGuidanceSelftest

    final class Source: WindowSpeechSource {
        let completion = AsyncThrowingStream<Void, Error>.makeStream()
        var report: ((WindowSpeechEvent) -> Void)?
        var waiting = false
        var stopped = false
        var canceled = false

        func listen(_ report: @escaping @MainActor (WindowSpeechEvent) -> Void) async throws {
            self.report = report
            if !waiting { report(.listening) }
            for try await _ in completion.stream {}
        }

        func finish() { stopped = true }

        func cancel() {
            canceled = true
            completion.continuation.finish()
        }
    }

    static func run() async throws {
        try await conversion()
        try await interruptions()
        try await correction()
        try await lateReply()
        print("WINDOW DICTATION SELFTEST OK")
    }

    static func conversion() async throws {
        guard let source = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false),
              let samples = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4800) else {
            throw WindowSpeechProblem.device
        }
        samples.frameLength = samples.frameCapacity
        for channel in 0..<2 {
            samples.floatChannelData?[channel].initialize(repeating: 0, count: Int(samples.frameLength))
        }
        let audio = AsyncThrowingStream<AnalyzerInput, Error>.makeStream()
        let sink = try WindowAudioInput(from: source, to: target, continuation: audio.continuation)
        sink.receive(samples)
        audio.continuation.finish()
        var inputs = audio.stream.makeAsyncIterator()
        let sample = try await inputs.next()
        try Fixture.check(sample != nil, "A stereo microphone buffer reaches the on-device analyzer")
    }

    static func interruptions() async throws {
        let transport = ScriptedNativeToolTransport(rounds: [])
        let store = try await Fixture.make(transport)
        let session = try Fixture.begin(store)
        let check = Fixture.check
        store.draft = "Keep this."
        try check(store.windowDictation == nil, "Sharing alone never starts dictation")
        for problem in [WindowSpeechProblem.access, .device, .unavailable] {
            let source = Source()
            source.waiting = problem == .access
            store.dictate(in: session, using: source)
            try await Fixture.ready { source.report != nil }
            source.report?(.words("Allow", final: false))
            source.completion.continuation.finish(throwing: problem)
            try await Fixture.ready { store.windowDictation == nil }
            try check(store.windowSpeechError == problem && store.sharedWindow === session && store.draft == "Keep this.",
                      "Access denial, lost input and unavailable speech keep the draft and shared window")
        }
        let off = Source()
        store.dictate(in: session, using: off)
        try await Fixture.ready { off.report != nil }
        off.report?(.words("Temporary", final: false))
        store.dictate(in: session)
        try check(off.stopped && store.windowDictation?.phase == .finishing, "Mute stops audio before final recognition")
        store.draft = "Use Friday."
        let next = Source()
        store.dictate(in: session, using: next)
        try await Fixture.ready { next.report != nil }
        off.report?(.words("Thursday.", final: true))
        try check(off.canceled && store.draft == "Use Friday." && store.windowDictation?.preview == "",
                  "Typing wins over a delayed transcript even after listening starts again")
        next.completion.continuation.finish(throwing: WindowSpeechProblem.access)
        next.report?(.words("Delayed final.", final: true))
        try await Fixture.ready { store.windowDictation == nil }
        try check(store.windowSpeechError == .access && store.sharedWindow === session && store.draft == "Use Friday.",
                  "Revocation invalidates speech even before the recognition loop finishes")
        let revoked = Source()
        store.dictate(in: session, using: revoked)
        try await Fixture.ready { revoked.report != nil }
        store.endWindowSharing()
        revoked.report?(.words("Yes", final: true))
        try check(revoked.canceled && store.windowDictation == nil && store.sharedWindow == nil && store.draft == "Use Friday." &&
                  transport.histories.isEmpty, "Stop cancels listening and no speech alone sends anything")

        let other = try Fixture.begin(store)
        let slow = Source()
        slow.waiting = true
        store.dictate(in: other, using: slow)
        try await Fixture.ready { slow.report != nil }
        store.activeWindow = UUID()
        slow.report?(.listening)
        slow.report?(.words("Replace this.", final: true))
        try check(slow.canceled && store.windowDictation == nil && store.sharedWindow == nil && store.draft == "Use Friday.",
                  "Changing the active chat window cancels microphone setup and ignores late speech")
    }

    static func decisionReady(_ reply: Message, requests: [UUID: NativeToolConfirmationRequest]) -> Bool {
        requests[reply.id] != nil || reply.state != .streaming
    }

    static func correction() async throws {
        let check = Fixture.check
        let target = WindowGuideTarget(x: 0.25, y: 0.25, width: 0.25, height: 0.25)
        let first = WindowStep(kind: .type, target: WindowGuideTarget(x: 0, y: 0.25, width: 0.25, height: 0.25), value: "Basil")
        let edit = WindowStep(kind: .type, target: target, value: "Basil")
        let save = WindowStep(kind: .key, target: target, value: "save")
        let steps = [first, edit, WindowStep(kind: .done), save, WindowStep(kind: .done), WindowStep(kind: .done)]
        let transport = ScriptedNativeToolTransport(rounds: try steps.map(WindowControlSelftest.proposal))
        let store = try await Fixture.make(transport)
        let session = try Fixture.begin(store)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var field = ""
        var applied = [WindowStep]()
        let device = WindowControlDevice(listen: { _ in }, activate: { _, probe in try probe.check() },
            prepare: { _, step, _ in
                WindowPreparedStep(label: "Item", fingerprint: String(applied.count),
                                   typedResult: step.kind == .type ? "1" : nil, execute: { probe in
                    try probe.check()
                    if step.kind == .type { field = step.value ?? "" }
                    if step == save { try Data(field.utf8).write(to: file, options: .withoutOverwriting) }
                    applied.append(step)
                }, verify: { probe in
                    try probe.check()
                    session.receive(Fixture.view(at: 16 + applied.count))
                    return applied.last == step
                })
            })
        let control = WindowControlSession(session.id, device: device)
        store.windowControl = control
        store.draft = "Enter Basil in column A."
        store.send()
        try await Fixture.ready { !store.turnConfirmations.isEmpty }
        let original = store.turnConfirmations
        guard let firstReply = store.selected?.messages.last?.id, original[firstReply] != nil else { throw WindowInputError.unverified }
        let conversation = store.selectedID
        let source = Source()
        let began = ContinuousClock.now
        store.dictate(in: session, using: source)
        let stopped = began.duration(to: .now)
        try check(!control.active && store.windowControl == nil && store.turnConfirmations.isEmpty && applied.isEmpty,
                  "Starting the microphone withdraws a pending edit before receiving sound")
        print("Spoken interruption stopped pending input in \(stopped)")
        try await Fixture.ready { source.report != nil }
        source.report?(.words("Yes", final: false))
        store.resolveTurnConfirmation(firstReply, approved: true)
        try check(store.windowDictation?.preview == "Yes" && store.draft.isEmpty && applied.isEmpty && transport.histories.count == 1,
                  "Interim speech does not submit a message or authorize the earlier change")
        source.report?(.words("Wait,", final: true))
        source.report?(.words("use the other one.", final: false))
        store.dictate(in: session)
        source.report?(.words("use column B instead.", final: true))
        source.completion.continuation.finish()
        try await Fixture.ready { store.windowDictation == nil }
        try check(store.draft == "Wait, use column B instead." && store.windowControl == nil && transport.histories.count == 1,
                  "Only final speech is editable, with no restored permission")
        store.windowControl = WindowControlSession(session.id, device: device)
        for (index, action) in [edit, save].enumerated() {
            if index == 1 { store.draft = "Save the changes." }
            let step = index == 0 ? "corrected edit" : "typed save"
            let previous = store.selected?.messages.last?.id
            store.send()
            guard let reply = store.selected?.messages.last, reply.role == .assistant, reply.id != previous else {
                throw NativeTaskFixture.Failure.assertion("Could not send the \(step). \(store.attachmentError ?? store.chatConfigurationError ?? "")")
            }
            try check(!decisionReady(reply, requests: [:]) && !decisionReady(reply, requests: original),
                      "The queued \(step) needs its own decision")
            try await Fixture.ready {
                guard let current = store.selected?.messages.last, current.id == reply.id else { return false }
                return decisionReady(current, requests: store.turnConfirmations)
            }
            guard let request = store.turnConfirmations[reply.id], store.turnConfirmations.count == 1 else {
                throw NativeTaskFixture.Failure.assertion("Missing decision for the \(step). \(store.selected?.messages.last?.failure ?? "")")
            }
            if index == 0 {
                let history = transport.histories.last ?? []
                try check(history.contains { $0.role == "assistant" && $0.content.contains("Enter Basil in column A.") } &&
                          history.last(where: { $0.role == "user" })?.content.contains("Wait, use column B instead.") == true,
                          "The model sees the interrupted request alongside a correction that only supplies the column")
            }
            try check(applied.count == index, "The new step still needs a decision")
            store.resolveTurnConfirmation(reply.id, approved: true, requestID: request.id)
            try await Fixture.ready {
                guard let current = store.selected?.messages.last, current.id == reply.id else { return false }
                return current.state != .streaming && !store.generating
            }
            try check(store.selected?.messages.last?.state == .complete && store.turnConfirmations.isEmpty
                      && applied.count == index + 1 && applied.last == action, "Only the approved \(step) ran")
        }
        let saved = try String(contentsOf: file, encoding: .utf8)
        let messages = store.selected?.messages.filter { $0.role == .user }.map(\.text)
        try check(saved == "Basil" && applied == [edit, save] && store.selectedID == conversation &&
                  messages == ["Enter Basil in column A.", "Wait, use column B instead.", "Save the changes."],
                  "The original conversation holds the correction and the later typed save in order")
        store.endWindowSharing()
        let fresh = try Fixture.begin(store)
        store.windowControl = WindowControlSession(fresh.id, device: device)
        store.draft = "Check the current view."
        try await Fixture.sendAndWait(store)
        try check(transport.histories.last?.contains { $0.content.contains("Enter Basil in column A.") } == false && applied == [edit, save],
                  "Starting another share leaves the interrupted instruction behind")
        store.endWindowSharing()
    }

    static func lateReply() async throws {
        let slow = HeldWindowAnswer()
        let store = try await Fixture.make(slow)
        let session = try Fixture.begin(store)
        store.draft = "Show me the first column."
        store.send()
        try await Fixture.ready { !slow.received.isEmpty }
        let source = Source()
        store.dictate(in: session, using: source)
        try await Fixture.ready { source.report != nil }
        slow.finish()
        source.report?(.words("Use the second one.", final: true))
        source.completion.continuation.finish()
        try await Fixture.ready { store.windowDictation == nil && !store.generating }
        try Fixture.check(session.target == nil && store.draft == "Use the second one.", "An interrupted direction cannot replace a new draft")
        store.endWindowSharing()
    }
}
