import AppKit
import Combine

@MainActor
enum CompanionReactionSelftest {
    static func run() throws {
        let require = NativeTaskFixture.require
        let events = CompanionReactionEvents()
        var received: [CompanionReaction] = []
        let subscription = events.changes.sink { received.append($0) }
        defer { subscription.cancel() }
        let thread = "companion"
        let work = try OngoingWorkFixture.reference(conversationID: thread, title: "Look up a train", state: "queued")
        let foreign = try OngoingWorkFixture.reference(conversationID: "ordinary", title: "Check a timetable", state: "running")
        let pending = try OngoingWorkFixture.reference(conversationID: thread, title: "Find a ticket", state: "needs_decision",
                                                      decision: OngoingWorkFixture.decision)
        var task = work
        task.deliveryState = .pending
        events.tasks([task, foreign], thread: thread, initial: true)
        task.deliveryState = .rejected
        events.tasks([task], thread: thread, initial: false)
        try require(received.isEmpty, "Pending, rejected and unrelated work stay quiet")
        events.tasks([work, foreign], thread: thread, initial: false)
        events.tasks([work], thread: thread, initial: false)
        try require(received == [.handoff(work.id)], "An accepted queue entry earns one nod")
        events.tasks([work, pending], thread: thread, initial: false)
        events.tasks([work, pending], thread: thread, initial: false)
        try require(received.last == .question(.work(pending.id)) && received.count == 2, "One entrance per decision")
        let automatic = try OngoingWorkFixture.reference(conversationID: thread, title: "Keep looking", workerType: "companion",
                                                        state: "needs_decision",
                                                        decision: ["id": "next", "prompt": "Continue?", "choices": ["continue", "finish"]])
        events.tasks([work, pending, automatic], thread: thread, initial: false)
        try require(received.count == 2, "An automatic continuation beside a real question stays quiet")
        let restored = CompanionReactionEvents()
        let history = restored.changes.sink { received.append($0) }
        defer { history.cancel() }
        restored.tasks([work, pending], thread: thread, initial: true)
        restored.tasks([work, pending], thread: thread, initial: false)
        try require(received.count == 2, "Loading history never replays accepted work or a question")
        let references = OngoingWorkFixture.unfinishedReferences()
        for reference in references {
            guard let snapshot = reference.snapshot,
                  let message = NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: false) else { continue }
            let post = NativeTaskDeliveredPost(conversationID: reference.origin.conversationID, message: message)
            events.delivered(post, thread: thread)
            events.delivered(post, thread: reference.origin.conversationID)
            events.delivered(post, thread: reference.origin.conversationID)
        }
        try require(received.count == 3 && received.last?.kind == .result, "Only a successful delivered result perks once")
        try routing()
        try motion()
    }

    static func routing() throws {
        let require = NativeTaskFixture.require
        let host = CompanionAttentionFrameView()
        let sidebar = CompanionAttentionFrameView()
        let target = CompanionAttentionFrameView()
        let work = UUID()
        let event = CompanionReaction.handoff(work)
        host.host = .header
        sidebar.host = .sidebar
        target.target = .work(work)
        let window = CompanionReactionWindow { $0.isHidden ? nil : $0.frame.origin }
        for view in [sidebar, target, host] { window.register(view) }
        window.play(event, now: 0)
        window.hide(host)
        window.coverageChanged(true)
        try require(window.sample(host, now: 0.1).0 == nil && window.sample(sidebar, now: 0.1).0?.event == event
                    && window.sample(sidebar, now: 0.1).1 == nil, "A document covering chat leaves only the sidebar without a glance")
        window.coverageChanged(false)
        try require(window.sample(host, now: 0.15).0 == nil, "Uncovering chat cannot replay a sidebar nod")
        window.play(.result(UUID()), now: 0.2, covered: true)
        try require(window.sample(sidebar, now: 0.3).0 == nil, "Results require a visible conversation")
        host.host = .profile
        sidebar.isHidden = true
        window.play(event, now: 0.4)
        try require(window.sample(host, now: 0.6).0?.event == event, "A chat with only its profile visible uses that figure")
        host.host = .header
        sidebar.isHidden = false
        window.play(event, now: 1)
        try require(window.sample(host, now: 1.1).0?.event == event && window.sample(sidebar, now: 1.1).0 == nil,
                    "Only the header responds when both are visible")
        target.setFrameOrigin(CGPoint(x: 160, y: 20))
        try require(window.sample(host, now: 1.2).1 == target.frame.origin, "A moving card supplies its current place")
        target.isHidden = true
        try require(window.sample(host, now: 1.3).1 == nil, "A hidden card cannot draw the eyes")
        host.isHidden = true
        try require(window.sample(host, now: 1.4).0 == nil && window.sample(sidebar, now: 1.4).0 == nil,
                    "A cue cannot move to a second host")
        window.play(event, now: 2)
        try require(window.sample(sidebar, now: 2.1).0?.event == event, "The sidebar takes a new cue when the header is absent")
        window.hide(sidebar)
        try require(window.sample(sidebar, now: 2.2).0 == nil, "A hidden identity drops its cue")
        sidebar.isHidden = true
        window.play(event, now: 3)
        sidebar.isHidden = false
        try require(window.sample(sidebar, now: 3.1).0 == nil, "No playback on return")
        window.play(event, now: 4)
        window.clear()
        try require(window.sample(sidebar, now: 4.1).0 == nil, "Disabling motion discards the current gesture")
    }

    static func motion() throws {
        let require = NativeTaskFixture.require
        let frame = CGRect(x: 0, y: 0, width: 36, height: 36)
        let target = CGPoint(x: 240, y: -150)
        let start = CompanionReactionCue(event: .handoff(UUID()), started: 5)
        let source = CompanionAttentionSource()
        source.clock = { 4.99 }
        source.activate(true)
        source.composer(target, focused: true, typed: true)
        source.submitted()
        try require(source.input.typedTime == -.infinity, "Clearing a sent draft is not new typing")
        var immediate = CompanionReactionPlayer()
        for tick in 0...8 {
            immediate.step(now: 5 + Double(tick) / 30, shape: .pebble, state: .ready, frame: frame, input: source.input,
                           cue: start, target: nil, random: { 0.5 })
        }
        try require((immediate.pose?.body.ty ?? 0) > 3, "Work accepted immediately after send gets its nod")
        for shape in CompanionShape.allCases {
            var player = CompanionReactionPlayer()
            var input = CompanionAttentionInput(active: true)
            func step(_ now: TimeInterval, _ state: CompanionState, _ cue: CompanionReactionCue?, _ point: CGPoint? = nil) -> CompanionPresentation {
                player.step(now: now, shape: shape, state: state, frame: frame, input: input, cue: cue, target: point, random: { 0.5 })
            }
            for index in 0...28 {
                let state: CompanionState = index == 0 ? .ready : index < 12 ? .researching : index < 22 ? .speaking : .resting
                let mixed = step(Double(index) / 30, state, nil)
                try require(abs(mixed.face.tx) <= 6 && abs(mixed.face.ty) <= 4 && mixed.eyes.sy > 0,
                            "The body may spring without overshooting gaze or inverting the eyes")
            }
            player = CompanionReactionPlayer()
            let idle = step(4.98, .ready, nil)
            let entering = step(5, .researching, start, target)
            try require(entering == idle, "A new pose starts with the current presentation")
            var last = entering
            for index in 1...14 {
                last = step(5 + Double(index) / 60, .researching, start, target)
            }
            input.composer = CGPoint(x: -200, y: 60)
            input.typedTime = 5.24
            let typing = step(5.24, .ready, start, target)
            try require(typing == last, "Typing interrupts the nod without a jump")
            for index in 1...30 {
                last = step(5.24 + Double(index) / 60, .ready, start, target)
            }
            try require(last.face.tx < 0 && last.face.ty < 0, "The eyes settle toward the input instead of the card")
            let question = CompanionReactionCue(event: .question(.work(UUID())), started: 6)
            for index in 0...85 {
                last = step(6 + Double(index) / 60, .needsYou, question, index < 25 ? target : nil)
                try require(frame.contains(CompanionFigure.bodyBounds(shape: shape, pose: last.body, size: 36)),
                            "The figure remains inside the host")
                try require(CompanionAttentionMotion.containedFace(last.face, eyes: last.eyes, shape: shape) == last.face,
                            "The eyes stay within each silhouette")
            }
            try require(last.body.ty == CompanionMotion.of(.needsYou).body.still.ty, "The question holds after its entrance")
            let voice = step(7.45, .listening, nil)
            try require(voice == last, "Voice takes over from the held pose")
        }
    }
}
