import AppKit
import SwiftUI

@MainActor
enum CompanionMenuIcon {
    private static var last: (appearance: CompanionAppearance, unread: Int, image: NSImage)?

    static func image(appearance: CompanionAppearance, unread: Int) -> NSImage {
        if let last, last.appearance == appearance, last.unread == unread { return last.image }
        let number = String(unread)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold)
        let text = (number as NSString).size(withAttributes: [.font: font])
        let badge = unread > 0 ? max(13, ceil(text.width) + 6) : 0
        let size = NSSize(width: badge > 0 ? 16 + badge : 22, height: 22)
        let image = NSImage(size: size, flipped: true) { _ in
            let box = CGRect(x: 0, y: 0, width: 22, height: 22)
            let face = NSBezierPath(cgPath: appearance.shape.bodyPath(in: box).cgPath)
            NSColor.black.set()
            face.lineWidth = 1.65
            face.lineJoinStyle = .round
            face.stroke()
            for x: CGFloat in [8, 12] {
                NSBezierPath(roundedRect: NSRect(x: x, y: 9, width: 2, height: 4.5), xRadius: 1, yRadius: 1).fill()
            }
            if badge > 0 {
                let rect = NSRect(x: 16, y: 0, width: badge, height: 13)
                let context = NSGraphicsContext.current?.cgContext
                context?.saveGState()
                context?.setBlendMode(.clear)
                NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: -1), xRadius: 7.5, yRadius: 7.5).fill()
                context?.setBlendMode(.normal)
                NSBezierPath(roundedRect: rect, xRadius: 6.5, yRadius: 6.5).fill()
                context?.setBlendMode(.destinationOut)
                (number as NSString).draw(at: NSPoint(x: rect.midX - text.width / 2, y: rect.midY - text.height / 2),
                                          withAttributes: [.font: font, .foregroundColor: NSColor.black])
                context?.restoreGState()
            }
            return true
        }
        image.isTemplate = true
        last = (appearance, unread, image)
        return image
    }
}

struct CompanionMenuSession {
    let threadID: String?
    private let history: Set<UUID>

    @MainActor
    init(store: ChatStore) {
        store.loadMenuCompanion()
        let current = store.companionThreadID
        threadID = current
        let waiting = Set(store.unreadCompanionReplies.map(\.id))
        let messages = store.conversations.first(where: { $0.id == current })?.messages ?? []
        history = Set(messages.lazy.filter { $0.state != .streaming && !waiting.contains($0.id) }.map(\.id))
        store.markCompanionSeen()
    }

    func rows(_ messages: [Message]) -> [Message] {
        messages.filter { message in
            !history.contains(message.id) && message.contentType != .runOrigin &&
            (message.checkIn != nil || TranscriptVisibility.shows(message))
        }
    }
}

struct CompanionMenuHost: NSViewRepresentable {
    final class Reference {
        weak var view: TandemHostVisibilityView?
    }

    @MainActor
    final class Coordinator {
        var monitor: Any?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func handle(_ event: NSEvent, in window: NSWindow?, dismiss: () -> Void) -> NSEvent? {
        guard event.type == .keyDown, event.keyCode == 53, let window, window.isVisible,
              event.window === window, !ComposerEditing.composing(window.firstResponder as? NSTextView) else { return event }
        dismiss()
        return nil
    }

    let dismiss: () -> Void
    let visibility: (TandemHostVisibilityView) -> Void

    func makeNSView(context: Context) -> TandemHostVisibilityView {
        let view = TandemHostVisibilityView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak view, dismiss] event in
            Self.handle(event, in: view?.window, dismiss: dismiss)
        }
        view.onChange = { [weak view] _ in
            DispatchQueue.main.async {
                if let view { visibility(view) }
            }
        }
        return view
    }

    static func dismantleNSView(_ view: TandemHostVisibilityView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        view.onChange = nil
    }

    func updateNSView(_ view: TandemHostVisibilityView, context: Context) {
        view.evaluate()
    }
}

struct CompanionMenuFace: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.companionAppearance) private var appearance
    @Environment(\.companionLiveState) private var state

    var body: some View {
        VStack(spacing: -12) {
            CompanionAvatarView(appearance: appearance, state: state, size: 62, name: store.companionDisplayName)
                .zIndex(1)
            Text(store.companion.leading)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
        .contentShape(Rectangle())
    }
}
