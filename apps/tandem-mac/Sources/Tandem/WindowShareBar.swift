import SwiftUI

struct WindowShareBar: View {
    let title: String
    let destination: String
    let controlling: Bool
    let allow: () -> Void
    let takeOver: () -> Void
    let stop: () -> Void
    @State private var confirming = false

    private var actions: some View {
        HStack(spacing: 8) {
            if controlling {
                Button("Take Over", action: takeOver)
                    .accessibilityLabel("Take over and keep sharing")
            } else {
                Button("Control…") { confirming = true }
                    .accessibilityLabel("Allow control of this window")
            }
            Button("Stop", action: stop)
                .accessibilityLabel("Stop sharing and control")
        }
        .fixedSize()
        .confirmationDialog("Allow Tandem to control \(title)?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Allow Control", action: allow)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tandem can click, type and scroll in this window. Move your pointer or press a key to take over.")
        }
    }

    private var recipient: some View {
        Text(destination).font(.callout).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    private var windowTitle: some View {
        Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.middle).accessibilityLabel("Sharing \(title)")
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                InterfaceIconView(icon: .canvas).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    windowTitle
                    recipient
                }
                .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                actions
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    windowTitle
                    Spacer(minLength: 4)
                    actions
                }
                recipient
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }
}

struct WindowShareSheet: View {
    let title: String
    let destination: String
    let cancel: () -> Void
    let share: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Share Window").font(.title3.weight(.semibold))
            Label { Text(title) } icon: { InterfaceIconView(icon: .canvas) }
                .fixedSize(horizontal: false, vertical: true)
            if destination.contains("\n") {
                Text(destination).fixedSize(horizontal: false, vertical: true)
            } else {
                LabeledContent("Share with", value: destination).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Share Window", action: share).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
