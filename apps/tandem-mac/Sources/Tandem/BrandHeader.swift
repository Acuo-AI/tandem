import SwiftUI

struct BrandAttempt: Equatable {
    enum Kind: Equatable { case reply, work }
    let id: UUID
    let kind: Kind
    let conversationID: String
    let running: Bool
    let outcome: TandemLogoCue?
    var handoff = false
}

struct BrandOutcomeTracker: Equatable {
    private(set) var running: Set<UUID> = []
    private(set) var spent: Set<UUID> = []

    mutating func observe(_ attempts: [BrandAttempt], selected: String?, companionSelected: Bool, chatShown: Bool = true,
                          visible: Bool) -> TandemLogoCue? {
        let foregroundReply = attempts.contains { $0.kind == .reply && $0.running && $0.conversationID == selected }
        var cue: TandemLogoCue?
        for attempt in attempts {
            if attempt.running {
                spent.remove(attempt.id)
                running.insert(attempt.id)
                continue
            }
            guard let outcome = attempt.outcome, running.contains(attempt.id) else { continue }
            running.remove(attempt.id)
            spent.insert(attempt.id)
            guard visible, chatShown, !companionSelected, attempt.conversationID == selected else { continue }
            if attempt.kind == .reply && attempt.handoff && outcome == .gather { continue }
            if attempt.kind == .work && foregroundReply { continue }
            cue = outcome
        }
        let present = Set(attempts.map(\.id))
        running.formIntersection(present)
        spent.formIntersection(present)
        return cue
    }
}

struct BrandContext: Equatable {
    let selected: String?
    let companionSelected: Bool
    let chatShown: Bool
    let visible: Bool
}

@MainActor
enum BrandAttempts {
    static func observe(_ store: ChatStore) -> [BrandAttempt] {
        let started = Set(store.nativeTaskReferences.map(\.origin.assistantMessageID))
        let replies = store.conversationTurns.map { reply($0, store: store, started: started) }
        let work = store.nativeTaskReferences.compactMap(work)
        return replies + work
    }

    static func reply(_ turn: NativeConversationTurn, store: ChatStore, started: Set<UUID>) -> BrandAttempt {
        let conversation = store.conversations.first { $0.id == turn.conversationID }
        let message = conversation?.messages.first { $0.id == turn.assistantMessageID }
        let running = turn.state == .pending || turn.state == .running
        return BrandAttempt(id: turn.id, kind: .reply, conversationID: turn.conversationID, running: running,
                            outcome: replyOutcome(turn.state, message: message),
                            handoff: started.contains(turn.assistantMessageID))
    }

    static func work(_ reference: NativeTaskReference) -> BrandAttempt? {
        guard reference.replacedBy == nil else { return nil }
        let state = reference.snapshot?.state
        let rejected = reference.deliveryState == .rejected
        let running = state.map(workRunning) ?? !rejected
        let delivered = reference.snapshot?.result != nil
        return BrandAttempt(id: reference.id, kind: .work, conversationID: reference.origin.conversationID, running: running,
                            outcome: workOutcome(state, delivered: delivered, rejected: rejected))
    }

    static func replyOutcome(_ state: NativeConversationTurn.State, message: Message?) -> TandemLogoCue? {
        switch TandemLogoPresence.terminalEvent(turn: state, message: message) {
        case .completed: return .gather
        case .canceled: return .pause
        case .failed: return .recover
        case .none: return nil
        }
    }

    static func workRunning(_ state: NativeTaskState) -> Bool {
        switch state {
        case .queued, .running, .blocked, .needsDecision, .paused: return true
        case .completed, .failed, .canceled, .unknown: return false
        }
    }

    static func workOutcome(_ state: NativeTaskState?, delivered: Bool, rejected: Bool = false) -> TandemLogoCue? {
        if state == nil && rejected { return .recover }
        switch state {
        case .completed: return delivered ? .gather : nil
        case .failed: return .recover
        case .canceled: return .pause
        default: return nil
        }
    }
}

@MainActor
final class BrandOutcomeModel: ObservableObject {
    let controller: TandemMotionController
    private var tracker = BrandOutcomeTracker()
    private var context: BrandContext?

    init(controller: TandemMotionController = TandemMotionController()) {
        self.controller = controller
    }

    func observe(_ attempts: [BrandAttempt], context next: BrandContext) {
        if let context, context != next { controller.stop() }
        context = next
        guard let cue = tracker.observe(attempts, selected: next.selected, companionSelected: next.companionSelected,
                                        chatShown: next.chatShown, visible: next.visible) else { return }
        controller.play(cue.rawValue, loop: false)
    }
}

struct SidebarBrandHeader: View {
    static let markSize: CGFloat = 16
    static let titleSize: CGFloat = 19

    @EnvironmentObject private var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    @StateObject private var model = BrandOutcomeModel()
    @State private var visible = false

    var body: some View {
        let attempts = renderSafe ? [] : BrandAttempts.observe(store)
        HStack(spacing: 6) {
            AnimatedTandemLogo(controller: model.controller)
                .frame(width: Self.markSize * TandemLogoGeometry.aspectRatio, height: Self.markSize)
                .accessibilityHidden(true)
            Text("Tandem")
                .font(.system(size: Self.titleSize, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(Theme.textPrimary)
        }
        .padding(.leading, 4)
        .background {
            if !renderSafe { TandemHostVisibilityProbe { visible = $0 } }
        }
        .onAppear { observe(attempts) }
        .onChange(of: attempts) { _, next in observe(next) }
        .onChange(of: context) { _, _ in observe(attempts) }
    }

    private var context: BrandContext {
        BrandContext(selected: store.selectedID, companionSelected: store.isCompanionThread(store.selectedID),
                     chatShown: store.section == .chat, visible: visible)
    }

    private func observe(_ attempts: [BrandAttempt]) {
        guard !renderSafe else { return }
        model.observe(attempts, context: context)
    }
}
