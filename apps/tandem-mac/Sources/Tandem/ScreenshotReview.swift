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

struct ScreenshotReviewSheet: View {
    let image: NSImage
    let issue: String?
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
            if let issue {
                Text(issue)
                    .font(.callout)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
