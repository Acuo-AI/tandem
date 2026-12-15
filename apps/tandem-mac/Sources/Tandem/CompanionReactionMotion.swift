import SwiftUI

struct CompanionPresentation: Equatable {
    var body: CompanionPose
    var face: CompanionPose
    var eyes: CompanionPose
    var prop: CompanionPose

    static func still(_ state: CompanionState, shape: CompanionShape) -> Self {
        let motion = CompanionMotion.of(state)
        return Self(body: motion.body.still,
                    face: CompanionAttentionMotion.containedFace(motion.face.still, eyes: motion.eyes.still, shape: shape),
                    eyes: motion.eyes.still, prop: motion.prop.still)
    }

    func mixed(with next: Self, fraction: Double) -> Self {
        let bounded = min(1, max(0, fraction))
        return Self(body: body.mixed(with: next.body, fraction), face: face.mixed(with: next.face, bounded),
                    eyes: eyes.mixed(with: next.eyes, bounded), prop: prop.mixed(with: next.prop, bounded))
    }
}

struct CompanionReactionTiming {
    let shape: CompanionShape

    var duration: Double {
        switch shape {
        case .pebble: 1.04
        case .fold: 0.78
        case .mallow: 1.12
        }
    }

    static let maximumDuration = CompanionShape.allCases.map { Self(shape: $0).duration }.max() ?? 0

    func blend(_ elapsed: Double) -> Double {
        let t = min(1, max(0, elapsed / (0.17 * duration)))
        guard t > 0, t < 1 else { return t }
        switch shape {
        case .pebble: return t * t * (3 - 2 * t)
        case .fold: return 1 - pow(1 - t, 3)
        case .mallow: return 1 - cos(t * .pi * 1.4) * pow(1 - t, 2)
        }
    }

    func apply(_ kind: CompanionReaction.Kind, at phase: Double, to pose: inout CompanionPresentation) {
        func pulse(_ start: Double, _ end: Double) -> Double {
            guard phase > start, phase < end else { return 0 }
            let lift = sin(.pi * (phase - start) / (end - start))
            return lift * lift
        }
        let dip: Double
        switch kind {
        case .handoff:
            dip = pulse(0, 0.52) - 0.19 * pulse(0.52, 0.88)
        case .result:
            dip = -1.12 * pulse(0, 0.52) + 0.52 * pulse(0.51, 0.92)
        case .question:
            let channel = CompanionMotion.of(.needsYou).body
            pose.body = channel.pose(at: 0.9 * phase)
            return
        }
        pose.body.ty += dip * 4
        pose.body.sx += dip * 0.034
        pose.body.sy -= dip * 0.067
        pose.face.ty += dip * 1.3
        pose.eyes.sy *= 1 - dip * 0.14
    }
}

struct CompanionReactionPlayer {
    private(set) var pose: CompanionPresentation?
    private var attention = CompanionAttentionMotion()
    private var previousState: CompanionState?
    private var playing: CompanionReactionCue?
    private var interrupted: CompanionReactionCue?
    private var glanceWeight = 0.0
    private var transition: (from: CompanionPresentation, start: TimeInterval)?
    private var origin: TimeInterval?

    @discardableResult
    mutating func step(now: TimeInterval, shape: CompanionShape, state: CompanionState, frame: CGRect,
                       input: CompanionAttentionInput, cue: CompanionReactionCue?, target: CGPoint?,
                       random: () -> Double) -> CompanionPresentation {
        if origin == nil { origin = now }
        let timing = CompanionReactionTiming(shape: shape)
        let elapsed = max(0, now - (origin ?? now))
        let phase = (now - (cue?.started ?? now)) / timing.duration
        if cue != interrupted { interrupted = nil }
        if let cue, !input.active || state == .listening || state == .speaking || state == .resting
            || (playing == cue && previousState != .thinking && state == .thinking)
            || (playing == cue && cue.event.kind == .question && state != .needsYou) {
            interrupted = cue
        }
        let active = cue.flatMap { candidate -> CompanionReactionCue? in
            guard phase >= 0, phase < 1, input.active,
                  input.typedTime < candidate.started, input.pointerTime <= candidate.started,
                  candidate != interrupted else { return nil }
            if candidate.event.kind == .question { return state == .needsYou ? candidate : nil }
            guard state != .needsYou, state != .thinking || candidate.event.kind == .handoff else { return nil }
            return candidate
        }
        if playing != nil && playing == cue && active == nil { interrupted = cue }
        if let pose, previousState != state || playing != active {
            transition = (pose, now)
        }
        playing = active
        previousState = state
        let glance = active != nil && phase > 0.12 && phase < 0.67 ? target : nil
        let dt = max(0, min(1.0 / 30, now - (attention.lastTime ?? now)))
        glanceWeight += ((glance == nil ? 0 : 1) - glanceWeight) * (1 - exp(-dt * 17))
        attention.step(now: now, input: input, frame: frame, state: state, enabled: input.active,
                       reactionTarget: glance, random: random)
        let motion = CompanionMotion.of(state)
        let body = state == .needsYou ? motion.body.still : motion.body.pose(at: elapsed)
        var next = CompanionPresentation(body: body, face: motion.face.pose(at: elapsed),
                                         eyes: motion.eyes.pose(at: elapsed), prop: motion.prop.pose(at: elapsed))
        if state == .ready { next.eyes.sy = 1 }
        if let active {
            timing.apply(active.event.kind, at: phase, to: &next)
        }
        next.body = attention.body(next.body)
        next.face = attention.face(next.face.mixed(with: .identity, glanceWeight))
        if state != .resting { next.eyes.sy *= attention.blink }
        if let transition {
            let mix = timing.blend(now - transition.start)
            next = transition.from.mixed(with: next, fraction: mix)
            if now - transition.start >= 0.17 * timing.duration { self.transition = nil }
        }
        next.face = CompanionAttentionMotion.containedFace(next.face, eyes: next.eyes, shape: shape)
        pose = next
        return next
    }
}
