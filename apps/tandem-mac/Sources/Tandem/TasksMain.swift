import SwiftUI

enum TasksMainLook {
    static let titleSize: CGFloat = 20
    static let bodySize: CGFloat = ConversationMetrics.bodySize
    static let metaSize: CGFloat = 12
    static let maxWidth: CGFloat = 720
    static let horizontal: CGFloat = 48
    static let top: CGFloat = 40
    static let titleToSummary: CGFloat = 8
    static let summaryToMeta: CGFloat = 8
    static let metaToSteps: CGFloat = 26
    static let stepsToResult: CGFloat = 18
    static let metaToActions: CGFloat = 14
    static let resultPadding: CGFloat = 16
    static let resultRadius: CGFloat = 12
}

struct TasksMain: View {
    @EnvironmentObject var store: ChatStore
    @State private var prompt: TasksPrompt?
    var now = Date()
    var chatColumn: AnyView? = nil

    static let noneSelected = "No task selected"

    var body: some View {
        Group {
            if let id = store.selectedTaskID, let row = store.taskRows().first(where: { $0.id == id }) {
                if let open = store.shownTaskChat {
                    TasksChatPane(target: open, column: chatColumn, onBack: { store.closeTaskChat() })
                } else {
                    let chat = store.taskChatTarget(row) != nil
                    VStack(spacing: 0) {
                        TasksDetailView(detail: TasksStepsModel.detail(row), now: now, actions: store.taskActions(row),
                                        disabled: store.disabledTaskActions(row), decision: store.taskDecision(row),
                                        problem: store.taskProblem(row),
                                        onAction: { prompt = store.runTaskAction($0, on: row) },
                                        onOpenChat: chat ? { _ = store.openTaskChat(row) } : nil,
                                        answerCard: store.taskAnswerCard(row),
                                        onAnswer: { prompt = store.runTaskAction(.answer(choice: $0, title: ""), on: row) })
                        if chat {
                            TasksReplyBox(onSend: { store.replyToTask(row, text: $0) })
                        }
                    }
                    .id(row.id)
                }
            } else if let suggestion = store.suggestion(store.selectedSuggestionID) {
                store.suggestionPreview(suggestion).id(suggestion.id)
            } else if store.tasksTab == .suggested {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(Self.noneSelected)
                    .font(.system(size: ScheduledEmptyLook.titleSize, weight: .light))
                    .foregroundStyle(ScheduledEmptyLook.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.conversationBackground)
        .onAppear {
            store.reloadTaskMarks()
            store.reloadSuggestions()
            store.settleSuggestionSelection()
        }
        .onChange(of: store.selectedTaskID) { store.closeTaskChat() }
        .modifier(TasksActionPrompts(prompt: $prompt))
    }
}

struct TasksDetailView: View {
    @Environment(\.renderSafe) private var renderSafe
    let detail: TasksDetail
    let now: Date
    var actions: [TasksAction] = []
    var disabled: Set<TasksAction> = []
    var decision: NativeTaskCardPresentation? = nil
    var problem: String? = nil
    var onAction: (TasksAction) -> Void = { _ in }
    var onOpenChat: (() -> Void)? = nil
    var answerCard: NativeTaskCardPresentation? = nil
    var onAnswer: (String) -> Void = { _ in }
    var horizontal: CGFloat = TasksMainLook.horizontal
    var top: CGFloat = WindowStripMetrics.height + TasksMainLook.top

    private typealias Look = TasksMainLook

    var body: some View {
        ShotSafeScroll(renderSafe: renderSafe) {
            VStack(alignment: .leading, spacing: 0) {
                Text(detail.title)
                    .font(.system(size: Look.titleSize, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let summary = detail.summary {
                    CompanionLineText(line: summary)
                        .font(.system(size: Look.bodySize))
                        .foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Look.titleToSummary)
                }
                meta.padding(.top, Look.summaryToMeta)
                if let waits = detail.waitsOn {
                    HStack(alignment: .top, spacing: 6) {
                        InterfaceIconView(icon: .question, size: InterfaceIconSize.small)
                            .padding(.top, 1)
                        CompanionLineText(line: waits)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: Look.bodySize))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityElement(children: .combine)
                    .padding(.top, Look.summaryToMeta)
                }
                if let decision {
                    VStack(alignment: .leading, spacing: 10) {
                        NativeTaskDecisionContext(card: decision)
                    }
                    .padding(.top, Look.metaToActions)
                }
                if let answerCard {
                    TasksAnswerRow(card: answerCard, work: detail.title, onAnswer: onAnswer)
                        .padding(.top, Look.metaToActions)
                }
                if !TasksActions.menu(actions).isEmpty {
                    TasksActionRow(actions: TasksActions.menu(actions), disabled: disabled, work: detail.title, onAction: onAction)
                        .padding(.top, Look.metaToActions)
                }
                if let problem {
                    TasksProblemLine(line: problem).padding(.top, Look.titleToSummary)
                }
                if !detail.steps.steps.isEmpty {
                    TasksStepsView(steps: detail.steps).padding(.top, Look.metaToSteps)
                }
                if let result = detail.result {
                    resultView(result).padding(.top, Look.stepsToResult)
                }
            }
            .frame(maxWidth: Look.maxWidth, alignment: .leading)
            .padding(.horizontal, horizontal)
            .padding(.top, top)
            .padding(.bottom, Look.top)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var meta: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                InterfaceIconView(icon: detail.icon, size: InterfaceIconSize.small)
                Text(metaLine).lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(metaLine)
            if let onOpenChat {
                Text("\u{00B7}").accessibilityHidden(true)
                TasksQuietLink(title: TasksChat.openTitle, action: onOpenChat)
            }
        }
        .font(.system(size: Look.metaSize))
        .foregroundStyle(ScheduledRunLook.muted)
    }

    private var metaLine: String {
        [detail.state, detail.changed.map { TasksTime.updated($0, now: now) }].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    private func resultView(_ result: TasksResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(result.title)
                .font(.system(size: Look.bodySize, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if !result.text.isEmpty {
                Text(result.text)
                    .font(.system(size: Look.bodySize))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Look.resultPadding)
        .background(RoundedRectangle(cornerRadius: Look.resultRadius, style: .continuous).fill(Theme.assistantBubble))
        .accessibilityElement(children: .combine)
    }
}
