import AppKit
import Combine
import SwiftUI

enum CompanionReactionTarget: Hashable {
    case work(UUID)
    case message(UUID)
}

enum CompanionReaction: Equatable {
    case handoff(UUID)
    case result(UUID)
    case question(CompanionReactionTarget)

    enum Kind { case handoff, result, question }

    var kind: Kind {
        switch self {
        case .handoff: .handoff
        case .result: .result
        case .question: .question
        }
    }

    var target: CompanionReactionTarget {
        switch self {
        case .handoff(let id): .work(id)
        case .result(let id): .message(id)
        case .question(let target): target
        }
    }
}

struct CompanionReactionCue: Equatable {
    let event: CompanionReaction
    let started: TimeInterval
}

@MainActor
final class CompanionReactionEvents {
    let changes = PassthroughSubject<CompanionReaction, Never>()
    private var accepted: Set<UUID> = []
    private var questions: [CompanionReactionTarget: String] = [:]
    private var results: Set<UUID> = []

    func tasks(_ references: [NativeTaskReference], thread: String?, initial: Bool) {
        for reference in references where reference.origin.conversationID == thread && reference.deliveryState == .accepted {
            let first = accepted.insert(reference.id).inserted
            guard !reference.cancelRequested, reference.replacedBy == nil, reference.snapshot?.cancelRequested != true else { continue }
            if let snapshot = reference.snapshot, snapshot.state == .needsDecision, let decision = snapshot.decision {
                if (try? NativeTaskProjection.display(reference: reference, snapshot: snapshot))?.card.status == .needsInput {
                    question(.work(reference.id), id: decision.id, initial: initial)
                }
            } else if first && !initial && reference.snapshot?.state.isTerminal != true {
                changes.send(.handoff(reference.id))
            }
        }
    }

    func question(_ target: CompanionReactionTarget, id: String, initial: Bool) {
        guard questions.updateValue(id, forKey: target) != id, !initial else { return }
        changes.send(.question(target))
    }

    func delivered(_ post: NativeTaskDeliveredPost, thread: String?) {
        guard post.conversationID == thread, let delivery = post.message.delivery,
              delivery.isResult, delivery.finished, let id = UUID(uuidString: delivery.referenceID),
              results.insert(id).inserted else { return }
        changes.send(.result(post.message.id))
    }
}

enum CompanionReactionHost: Int {
    case header, profile, sidebar
}

@MainActor
final class CompanionReactionWindow {
    private let views = NSHashTable<CompanionAttentionFrameView>.weakObjects()
    private let center: (CompanionAttentionFrameView) -> CGPoint?
    private weak var owner: CompanionAttentionFrameView?
    private var current: CompanionReactionCue?
    private var covered = false
    private var presented = false

    init(center: @escaping (CompanionAttentionFrameView) -> CGPoint? = { $0.visibleCenter }) {
        self.center = center
    }

    func register(_ view: CompanionAttentionFrameView) {
        views.add(view)
    }

    func hide(_ view: NSView?) {
        if presented && owner === view { clear() }
    }

    func clear() {
        owner = nil
        current = nil
        presented = false
    }

    func play(_ event: CompanionReaction, now: TimeInterval, covered: Bool = false) {
        clear()
        guard !covered || event.kind != .result else { return }
        self.covered = covered
        if preferredHost != nil { current = CompanionReactionCue(event: event, started: now) }
    }

    private var preferredHost: CompanionAttentionFrameView? {
        views.allObjects.filter { $0.host != nil && (!covered || $0.host == .sidebar) && center($0) != nil }
            .min { ($0.host?.rawValue ?? Int.max) < ($1.host?.rawValue ?? Int.max) }
    }

    func coverageChanged(_ covered: Bool) {
        guard !presented, let current else { return clear() }
        play(current.event, now: current.started, covered: covered)
    }

    func sample(_ view: NSView?, now: TimeInterval) -> (CompanionReactionCue?, CGPoint?) {
        guard let current else { return (nil, nil) }
        if !presented { owner = preferredHost }
        guard let owner, view === owner else { return (nil, nil) }
        presented = true
        guard center(owner) != nil, now - current.started < CompanionReactionTiming.maximumDuration else {
            clear()
            return (nil, nil)
        }
        if covered { return (current, nil) }
        let point = views.allObjects.lazy.filter { $0.target == current.event.target && $0.window === owner.window }
            .compactMap(center).first
        return (current, point)
    }
}

struct CompanionReactionReceiver: ViewModifier {
    let events: CompanionReactionEvents
    let inThread: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.companionAttentionSource) private var source
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.renderSafe) private var renderingShot

    func body(content: Content) -> some View {
        content
            .onReceive(events.changes) { event in
                guard inThread, !reduceMotion, !renderingShot, let source, source.input.active else { return }
                source.reactions.play(event, now: source.clock(), covered: !enabled)
            }
            .onChange(of: inThread) { source?.reactions.clear() }
            .onChange(of: enabled) { source?.reactions.coverageChanged(!enabled) }
            .onDisappear { source?.reactions.clear() }
    }
}

struct CompanionReactionAnchor: NSViewRepresentable {
    let target: CompanionReactionTarget
    @Environment(\.companionAttentionSource) private var source

    func makeNSView(context: Context) -> CompanionAttentionFrameView { CompanionAttentionFrameView() }

    func updateNSView(_ view: CompanionAttentionFrameView, context: Context) {
        view.target = target
        source?.reactions.register(view)
    }
}

extension View {
    func companionTarget(_ target: CompanionReactionTarget?) -> some View {
        background {
            if let target {
                CompanionReactionAnchor(target: target).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}
