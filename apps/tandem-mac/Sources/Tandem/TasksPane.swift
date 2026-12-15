import SwiftUI

struct TasksListState: Equatable {
    var folded: Set<TasksGroup> = TasksGroup.foldedAtFirst
    var searching = false
    var search = ""
    var filter: TasksFilter = .all
    var sort: TasksSort = .needsYouFirst
    var tab: TasksTab = .all
}

struct TasksPaneState: Equatable {
    var list = TasksListState()
    var highlight: UUID?
    var picked: UUID?

    init(picked: UUID? = nil) {
        self.picked = picked
        highlight = picked
    }

    mutating func open(_ id: UUID) {
        highlight = id
        picked = id
    }

    mutating func back() {
        picked = nil
    }
}

enum TasksPaneChat: Equatable {
    case showHere
    case openChat
}

@MainActor
enum TasksPane {
    static let closeTitle = "Close"
    static let backLabel = "Back to the list"

    static func headerTop() -> CGFloat {
        ConversationTopBarMetrics.top + max(0, (ConversationTopBarMetrics.height - 24) / 2)
    }

    static func shown(_ picked: UUID?, rows: [TasksRow]) -> TasksRow? {
        guard let picked else { return nil }
        return rows.first { $0.id == picked }
    }

    static func chat(_ row: TasksRow, companionThreadID: String?, conversations: [Conversation]) -> TasksPaneChat? {
        guard TasksChat.target(row.reference, conversations: conversations) != nil else { return nil }
        guard let companionThreadID, row.reference.origin.conversationID == companionThreadID else { return .openChat }
        return .showHere
    }
}

extension ChatStore {
    func taskPaneChat(_ row: TasksRow) -> TasksPaneChat? {
        TasksPane.chat(row, companionThreadID: companionThreadID, conversations: conversations)
    }

    func openTaskPaneChat(_ row: TasksRow, from pane: UUID?) {
        guard taskPaneChat(row) != nil else { return }
        loadMessagesIfNeeded(row.reference.origin.conversationID)
        revealOngoingWork(row.reference, from: pane)
    }
}

struct TasksCompanionPane: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.revealPane) private var revealPane
    @State private var state: TasksPaneState
    @State private var prompt: TasksPrompt?
    var width: CGFloat
    var now = Date()
    let onClose: () -> Void

    init(width: CGFloat, picked: UUID? = nil, now: Date = Date(), onClose: @escaping () -> Void) {
        self.width = width
        self.now = now
        self.onClose = onClose
        _state = State(initialValue: TasksPaneState(picked: picked))
    }

    var body: some View {
        let row = TasksPane.shown(state.picked, rows: store.taskRows())
        let suggestion = row == nil ? store.suggestion(state.picked) : nil
        let covered = row != nil || suggestion != nil
        ZStack(alignment: .topLeading) {
            TasksSidebar(now: now, selection: $state.highlight, onOpen: { state.open($0) }, onClose: onClose,
                         headerTop: TasksPane.headerTop(), listState: $state.list)
                .opacity(covered ? 0 : 1)
                .allowsHitTesting(!covered)
                .disabled(covered)
                .accessibilityHidden(covered)
            if let row {
                detail(row)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Theme.sidebar)
            } else if let suggestion {
                preview(suggestion)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Theme.sidebar)
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
        .background {
            Button("", action: onClose).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
        .modifier(TasksActionPrompts(prompt: $prompt))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AppSection.tasks.title)
    }

    private var bar: some View {
        HStack(spacing: 0) {
            TasksBackButton(label: TasksPane.backLabel) { state.back() }
            Spacer(minLength: 8)
            Button(action: onClose) {
                InterfaceIconView(icon: .close, size: InterfaceIconSize.regular)
                    .foregroundStyle(ScheduledSidebarLook.muted)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowStyle(selected: false))
            .help(TasksPane.closeTitle).accessibilityLabel(TasksPane.closeTitle)
        }
        .padding(.leading, ConversationTopBarMetrics.edge - 8)
        .padding(.trailing, ScheduledSidebarLook.textInset - 6)
        .padding(.top, ConversationTopBarMetrics.top)
    }

    private func preview(_ suggestion: TasksSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            bar
            store.suggestionPreview(suggestion, horizontal: ScheduledSidebarLook.textInset + 2, top: 14) { id in
                state.list.tab = .all
                state.open(id)
            }
            .id(suggestion.id)
        }
    }

    private func detail(_ row: TasksRow) -> some View {
        let chat = store.taskPaneChat(row)
        return VStack(alignment: .leading, spacing: 0) {
            bar
            TasksDetailView(detail: TasksStepsModel.detail(row), now: now, actions: store.taskActions(row),
                            disabled: store.disabledTaskActions(row), decision: store.taskDecision(row),
                            problem: store.taskProblem(row),
                            onAction: { prompt = store.runTaskAction($0, on: row) },
                            onOpenChat: chat == nil ? nil : { store.openTaskPaneChat(row, from: revealPane) },
                            answerCard: store.taskAnswerCard(row),
                            onAnswer: { prompt = store.runTaskAction(.answer(choice: $0, title: ""), on: row) },
                            horizontal: ScheduledSidebarLook.textInset + 2, top: 14)
                .id(row.id)
        }
    }
}

extension TasksList {
    static func returnTarget(_ ids: [UUID], selected: UUID?) -> UUID? {
        if let selected, ids.contains(selected) { return selected }
        return ids.first
    }
}
