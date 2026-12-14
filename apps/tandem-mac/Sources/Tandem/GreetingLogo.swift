import SwiftUI

enum GreetingHello {
    static let sequence = "Hello"

    static func plays(_ chat: String?, visible: Bool, greeted: Set<String>) -> Bool {
        guard let chat, visible else { return false }
        return !greeted.contains(chat)
    }

    @MainActor
    @discardableResult
    static func greet(_ chat: String?, visible: Bool, controller: TandemMotionController, greeted: inout Set<String>) -> Bool {
        guard let chat, plays(chat, visible: visible, greeted: greeted) else { return false }
        greeted.insert(chat)
        controller.play(sequence, loop: false)
        return true
    }
}

@MainActor
enum GreetingHelloLedger {
    static var greeted: Set<String> = []
}

struct GreetingLogo: View {
    @EnvironmentObject private var store: ChatStore
    var size: CGFloat

    var body: some View {
        GreetingLogoHost(chat: store.selectedID, size: size)
            .id(store.selectedID ?? "")
    }
}

private struct GreetingLogoHost: View {
    let chat: String?
    let size: CGFloat
    @Environment(\.renderSafe) private var renderSafe
    @StateObject private var controller = TandemMotionController()

    var body: some View {
        AnimatedTandemLogo(controller: controller)
            .frame(width: size * TandemLogoGeometry.aspectRatio, height: size)
            .background {
                if !renderSafe {
                    TandemHostVisibilityProbe { visible in
                        GreetingHello.greet(chat, visible: visible, controller: controller, greeted: &GreetingHelloLedger.greeted)
                    }
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Tandem")
    }
}
