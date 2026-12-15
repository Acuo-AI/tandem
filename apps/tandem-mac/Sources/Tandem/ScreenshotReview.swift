import SwiftUI

struct ScreenshotTarget: Equatable {
    let conversation: String
    let revision: UUID
    let window: UUID?
    let sent: Int
}

struct ScreenshotReview: Identifiable {
    let target: ScreenshotTarget
    let screenshot: ScreenshotImage
    var id: UUID { screenshot.id }
}

enum ScreenshotDestination {
    static func address(_ url: URL) -> String? {
        guard let host = url.host(), !host.isEmpty else { return nil }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    static func message(route: AttachmentRoute?, chat: NativeChatConfig?, bridge: VisionBridgeConfig?) -> String {
        guard let chat, let destination = address(chat.baseURL) else {
            return "Connect a model in Settings to send this screenshot."
        }
        switch route {
        case .direct:
            return "When you send, \(destination) receives the image."
        case .bridged:
            guard let bridge, let vision = address(bridge.baseURL) else {
                return "Check your image settings before sending."
            }
            if vision == destination {
                return "The vision model at \(vision) gets the image when you send. Your chat model gets a description."
            }
            return "When you send, \(vision) gets the image and \(destination) gets a description."
        case nil:
            return "Choose a model in Settings to send this screenshot."
        case .needsDecision:
            return "This model can’t take the current images. Remove an image, switch models or set up a vision bridge in Settings."
        }
    }
}

struct ScreenshotReviewSheet: View {
    let image: NSImage
    let destination: String
    let cancel: () -> Void
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Review screenshot").font(.title3.weight(.semibold))
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.hairline.opacity(0.4))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
                .accessibilityLabel("Selected screenshot")
            Text(destination)
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Add to Message", action: add)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 620, height: 464)
        .background(Theme.conversationBackground)
    }
}
