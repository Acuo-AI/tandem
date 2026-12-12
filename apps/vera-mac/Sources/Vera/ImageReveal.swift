import SwiftUI
import AppKit

enum ImageReveal {
    static let crossfade: Double = 0.28
    static let settle: Double = 0.2

    static func drawn(_ activity: NativeToolActivity) -> Bool {
        guard activity.name == NativeImageTools.toolName else { return false }
        return activity.state == .pending || NativeImageTools.attachment(from: activity) != nil
    }

    static func revealedFiles(_ activities: [NativeToolActivity]) -> Set<String> {
        Set(activities.filter(drawn).compactMap { NativeImageTools.attachment(from: $0)?.fileName })
    }

    static func loose(_ attachments: [MessageAttachment], activities: [NativeToolActivity]) -> [MessageAttachment] {
        let drawnFiles = revealedFiles(activities)
        return attachments.filter { attachment in
            guard attachment.isImage else { return false }
            guard let fileName = attachment.fileName else { return true }
            return !drawnFiles.contains(fileName)
        }
    }

    static func animates(startedPending: Bool, reduceMotion: Bool) -> Bool {
        startedPending && !reduceMotion
    }

    enum Phase: Equatable {
        case saved
        case missing
        case placeholder
        case finished(lifted: Bool)
    }

    static func phase(hasImage: Bool, startedPending: Bool, missing: Bool, decoded: Bool, settled: Bool, lifted: Bool,
                      frozen: Double?) -> Phase {
        guard hasImage else { return .placeholder }
        if let frozen { return decoded && frozen >= 1 ? .finished(lifted: true) : .placeholder }
        if !startedPending { return .saved }
        if missing { return .missing }
        return decoded && settled ? .finished(lifted: lifted) : .placeholder
    }
}

struct ImageRevealView: View {
    let activity: NativeToolActivity
    var store: NativeAttachmentStore? = nil
    var onCancel: (() -> Void)? = nil
    var frozen: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.renderSafe) private var renderSafe
    @State private var startedPending: Bool
    @State private var decoded: NSImage?
    @State private var missing = false
    @State private var revealed: Double = 0
    @State private var settled = false
    @State private var lifted = false

    init(activity: NativeToolActivity, store: NativeAttachmentStore? = nil, onCancel: (() -> Void)? = nil, frozen: Double? = nil) {
        self.activity = activity
        self.store = store
        self.onCancel = onCancel
        self.frozen = frozen
        _startedPending = State(initialValue: activity.state == .pending || frozen != nil)
    }

    private var attachment: MessageAttachment? { NativeImageTools.attachment(from: activity) }

    private var box: CGSize { ImageGenerationPlaceholder.box(for: activity) }

    private var shownImage: NSImage? {
        if let decoded { return decoded }
        guard renderSafe, let store, let fileName = attachment?.fileName else { return nil }
        return store.image(for: fileName)
    }

    var body: some View {
        content.task(id: attachment?.fileName) { await load() }
    }

    private var phase: ImageReveal.Phase {
        ImageReveal.phase(hasImage: attachment != nil, startedPending: startedPending, missing: missing,
                          decoded: shownImage != nil, settled: settled, lifted: lifted, frozen: frozen)
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .saved:
            if let attachment { GeneratedImageView(attachment: attachment, store: store, box: box) }
        case .missing:
            if let attachment { GeneratedImageView(attachment: attachment, store: store) }
        case .finished(let isLifted):
            if let attachment, let image = shownImage {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Creating image").font(.system(size: 14)).hidden()
                        .padding(.bottom, 10)
                        .frame(height: isLifted ? 0 : nil, alignment: .top)
                        .clipped()
                        .accessibilityHidden(true)
                    GeneratedImageView(attachment: attachment, store: store, box: box, decoded: image)
                }
                .onAppear {
                    guard !lifted else { return }
                    withAnimation(.easeOut(duration: ImageReveal.settle)) { lifted = true }
                }
            }
        case .placeholder:
            ImageGenerationPlaceholder(
                activity: activity, onCancel: activity.state == .pending ? onCancel : nil,
                frozenTime: frozen == nil ? nil : ImageGenerationPlaceholder.restingTime,
                reveal: shownImage, revealAmount: frozen ?? revealed)
        }
    }

    private func load() async {
        guard frozen == nil, startedPending, decoded == nil, let fileName = attachment?.fileName, let store else { return }
        guard let image = store.image(for: fileName) else {
            missing = true
            return
        }
        decoded = image
        guard ImageReveal.animates(startedPending: startedPending, reduceMotion: reduceMotion) else {
            revealed = 1
            settled = true
            lifted = true
            return
        }
        withAnimation(.easeInOut(duration: ImageReveal.crossfade)) { revealed = 1 }
        try? await Task.sleep(for: .seconds(ImageReveal.crossfade))
        withAnimation(.easeOut(duration: ImageReveal.settle)) { settled = true }
    }
}
