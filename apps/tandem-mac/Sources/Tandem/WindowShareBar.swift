import SwiftUI

struct WindowShareBar: View {
    let title: String
    let destination: String
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            InterfaceIconView(icon: .canvas).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(destination).font(.callout).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Sharing \(title). \(destination)")
            Spacer(minLength: 4)
            Button("Stop", action: stop)
                .accessibilityLabel("Stop sharing window")
                .fixedSize()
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
