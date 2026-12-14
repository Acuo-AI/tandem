import SwiftUI

enum SendArrival {
    static let settle: Double = 0.2
    static let rise: CGFloat = 6
    static let window: TimeInterval = 1

    static func plays(_ messageID: UUID, send: ComposerSend, now: Date, spent: UUID? = nil) -> Bool {
        guard send.messageID == messageID, spent != messageID, let at = send.at else { return false }
        let elapsed = now.timeIntervalSince(at)
        return elapsed >= 0 && elapsed < window
    }

    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: settle)
    }
}

@MainActor
enum SendArrivalLedger {
    private(set) static var spent: UUID?

    static func spend(_ messageID: UUID) { spent = messageID }
}

struct SendArrivalModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived: Bool
    private let frozen: Double?
    private let messageID: UUID

    init(_ messageID: UUID, send: ComposerSend, now: Date = Date(), frozen: Double? = nil) {
        self.messageID = messageID
        self.frozen = frozen
        let plays = frozen == nil && MainActor.assumeIsolated {
            SendArrival.plays(messageID, send: send, now: now, spent: SendArrivalLedger.spent)
        }
        _arrived = State(initialValue: !plays)
    }

    private var amount: Double { frozen ?? (arrived ? 1 : 0) }

    func body(content: Content) -> some View {
        content
            .opacity(amount)
            .offset(y: SendArrival.rise * (1 - amount))
            .onAppear {
                guard frozen == nil, !arrived else { return }
                SendArrivalLedger.spend(messageID)
                withAnimation(SendArrival.animation(reduceMotion: reduceMotion)) { arrived = true }
            }
    }
}

struct ComposerSettleModifier: ViewModifier {
    let send: ComposerSend
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(SendArrival.animation(reduceMotion: reduceMotion), value: send.count)
    }
}

extension View {
    func sendArrival(_ messageID: UUID, send: ComposerSend) -> some View {
        modifier(SendArrivalModifier(messageID, send: send))
    }

    func composerSettle(_ send: ComposerSend) -> some View {
        modifier(ComposerSettleModifier(send: send))
    }
}
