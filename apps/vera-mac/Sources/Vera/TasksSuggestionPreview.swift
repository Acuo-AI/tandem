import SwiftUI

struct TasksSuggestionPreview: View {
    @Environment(\.renderSafe) private var renderSafe
    let suggestion: TasksSuggestion
    let source: String
    var starting = false
    var problem: String? = nil
    let onStart: () -> Void
    let onDismiss: () -> Void
    var horizontal: CGFloat = TasksMainLook.horizontal
    var top: CGFloat = WindowStripMetrics.height + TasksMainLook.top

    private typealias Look = TasksMainLook

    var body: some View {
        ShotSafeScroll(renderSafe: renderSafe) {
            VStack(alignment: .leading, spacing: 0) {
                Text(suggestion.title)
                    .font(.system(size: Look.titleSize, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(suggestion.reason)
                    .font(.system(size: Look.bodySize))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Look.titleToSummary)
                HStack(spacing: 6) {
                    InterfaceIconView(icon: .chat, size: InterfaceIconSize.small)
                        .accessibilityHidden(true)
                    Text(source).lineLimit(1).truncationMode(.tail)
                }
                .font(.system(size: Look.metaSize))
                .foregroundStyle(ScheduledRunLook.muted)
                .padding(.top, Look.summaryToMeta)
                if !suggestion.steps.isEmpty {
                    TasksStepsView(steps: suggestion.preview).padding(.top, Look.metaToSteps)
                }
                HStack(spacing: 8) {
                    Button(TasksSuggestionList.startTitle, action: onStart)
                        .buttonStyle(ConversationButtonStyle(kind: .primary))
                        .disabled(starting)
                        .accessibilityLabel(TasksSuggestionList.startLabel(suggestion.title))
                    Button(TasksSuggestionList.dismissTitle, action: onDismiss)
                        .buttonStyle(ConversationButtonStyle(kind: .secondary))
                        .disabled(starting)
                        .accessibilityLabel(TasksSuggestionList.dismissLabel(suggestion.title))
                }
                .padding(.top, Look.stepsToResult)
                if let problem {
                    TasksProblemLine(line: problem).padding(.top, Look.titleToSummary)
                }
            }
            .frame(maxWidth: Look.maxWidth, alignment: .leading)
            .padding(.horizontal, horizontal)
            .padding(.top, top)
            .padding(.bottom, Look.top)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

extension ChatStore {
    func suggestionPreview(_ suggestion: TasksSuggestion, horizontal: CGFloat = TasksMainLook.horizontal,
                           top: CGFloat = WindowStripMetrics.height + TasksMainLook.top,
                           onStarted: @escaping @MainActor (UUID) -> Void = { _ in }) -> TasksSuggestionPreview {
        TasksSuggestionPreview(suggestion: suggestion, source: suggestionSourceLine(suggestion),
                               starting: taskRowsCache.starting.contains(suggestion.id),
                               problem: taskRowsCache.startProblem == suggestion.id ? TasksSuggestionList.startFailed : nil,
                               onStart: {
                                   Task { @MainActor in
                                       if let id = await self.startSuggestion(suggestion) { onStarted(id) }
                                   }
                               },
                               onDismiss: { _ = self.dismissSuggestion(suggestion.id) },
                               horizontal: horizontal, top: top)
    }
}
