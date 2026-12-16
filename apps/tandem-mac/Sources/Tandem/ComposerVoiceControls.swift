import SwiftUI

struct ComposerVoiceAvailability: Equatable {
    var dictation: Bool
    var voiceChat: Bool

    var any: Bool { dictation || voiceChat }
}

struct ComposerVoiceControls: View {
    let availability: ComposerVoiceAvailability
    let dictating: Bool
    let assistantName: String
    var animated = true
    var dictationLabel: String? = nil
    var onDictate: () -> Void = {}
    var onVoiceChat: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            if availability.dictation {
                Button(action: onDictate) { DictationGlyph(active: dictating, animated: animated) }
                    .buttonStyle(.plain)
                    .help(dictationLabel ?? (dictating ? "Stop dictating" : "Dictate into the message"))
                    .accessibilityLabel(dictationLabel ?? (dictating ? "Stop dictating" : "Dictate"))
            }
            if availability.voiceChat {
                Button(action: onVoiceChat) { ComposerControlGlyph(kind: .voice) }
                    .buttonStyle(.plain)
                    .disabled(dictating)
                    .help("Talk with \(assistantName)")
                    .accessibilityLabel("Voice chat")
            }
        }
    }
}

struct WindowDictationLine: View {
    let recording: WindowDictation

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(recording.status)
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
            if !recording.preview.isEmpty {
                Text(recording.preview)
                    .font(.system(size: ConversationMetrics.bodySize))
                    .lineLimit(3)
                    .truncationMode(.head)
            }
        }
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
    }
}

struct DictationGlyph: View {
    let active: Bool
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        ComposerControlGlyph(kind: .dictate(active: active))
            .overlay {
                if active {
                    Circle()
                        .stroke(Theme.sage.opacity(expanded ? 0 : 0.5), lineWidth: 2)
                        .scaleEffect(expanded ? 1.45 : 1.12)
                        .allowsHitTesting(false)
                        .onAppear {
                            guard animated, !reduceMotion else { return }
                            withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) { expanded = true }
                        }
                        .onDisappear { expanded = false }
                }
            }
    }
}
