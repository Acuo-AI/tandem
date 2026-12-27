import SwiftUI

enum TasksAction: Hashable, Identifiable, Sendable {
    case stop
    case answer(choice: String, title: String)
    case retry
    case markDone
    case markNotDone
    case rename
    case archive
    case unarchive
    case delete

    var id: String {
        switch self {
        case .stop: return "stop"
        case .answer(let choice, _): return "answer." + choice
        case .retry: return "retry"
        case .markDone: return "markDone"
        case .markNotDone: return "markNotDone"
        case .rename: return "rename"
        case .archive: return "archive"
        case .unarchive: return "unarchive"
        case .delete: return "delete"
        }
    }

    var title: String {
        switch self {
        case .stop: return TasksActions.stopTitle
        case .answer(_, let title): return title
        case .retry: return NativeTaskCardPresentation.choiceTitle("retry") ?? TasksActions.retryTitle
        case .markDone: return "Mark as done"
        case .markNotDone: return "Mark as not done"
        case .rename: return TasksActions.renameTitle
        case .archive: return "Archive"
        case .unarchive: return "Unarchive"
        case .delete: return TasksActions.deleteTitle
        }
    }

    var destructive: Bool { self == .delete }
    var answers: Bool { if case .answer = self { true } else { false } }
}

enum TasksPrompt: Identifiable, Equatable {
    case rename(TasksRow)
    case delete(TasksRow)

    var id: String {
        switch self {
        case .rename(let row): return "rename." + row.id.uuidString
        case .delete(let row): return "delete." + row.id.uuidString
        }
    }

    var renaming: TasksRow? { if case .rename(let row) = self { row } else { nil } }
    var deleting: TasksRow? { if case .delete(let row) = self { row } else { nil } }
}

enum TasksActions {
    static let stopTitle = "Stop"
    static let retryTitle = "Retry"
    static let renameTitle = "Rename"
    static let deleteTitle = "Delete"
    static let cancelTitle = "Cancel"
    static let saveTitle = "Save"
    static let nameLabel = "Name"
    static let saveFailed = "That couldn't be saved. Try again."
    static let stopWait: Duration = .seconds(5)
    static let stopPoll: Duration = .milliseconds(100)

    static func menu(_ actions: [TasksAction]) -> [TasksAction] { actions.filter { !$0.answers } }

    static func deleteQuestion(_ name: String) -> String { "Delete \u{201C}\(name)\u{201D}?" }
    static func answerLabel(_ title: String, work: String) -> String { "\(title), answer for \(work)" }

    static func running(_ card: NativeTaskCardPresentation) -> Bool {
        [.preparing, .queued, .working, .stopping].contains(card.status)
    }

    static func approval(_ card: NativeTaskCardPresentation) -> Bool {
        card.status == .needsInput && card.offeredChoices.contains(NativeCardChoiceKind.allowOnce.rawValue)
            && card.offeredChoices.contains(NativeCardChoiceKind.decline.rawValue)
    }

    static func card(_ row: TasksRow, chat: NativeTaskCardPresentation?) -> NativeTaskCardPresentation {
        if let chat { return chat }
        var card = row.card
        if card.status == .needsInput, let decision = row.reference.snapshot?.decision {
            card.choices = decision.choices.filter { NativeTaskCardPresentation.choiceTitle($0) != nil }
        }
        return card
    }

    static func shown(_ row: TasksRow, chat: NativeTaskCardPresentation?, connected: Bool) -> NativeTaskCardPresentation {
        card(row, chat: chat).displayed(connected: connected).card
    }

    static func decision(_ row: TasksRow, chat: NativeTaskCardPresentation? = nil, connected: Bool = true) -> NativeTaskCardPresentation? {
        let card = shown(row, chat: chat, connected: connected)
        guard card.status == .needsInput, !(card.details ?? "").isEmpty || card.notice != nil else { return nil }
        return card
    }

    static func answers(_ card: NativeTaskCardPresentation) -> [TasksAction] {
        guard card.status == .needsInput else { return [] }
        if approval(card) {
            let menus = card.isCompanion && card.service != nil ? CardAnswers()
                : CardAnswers.task(choices: card.offeredChoices, covers: card.covers, neverTitle: card.neverTitle,
                                   service: card.service, arguments: card.arguments)
            let more = (menus.allowMenu + menus.declineMenu).filter { menus.confirms[$0.id] == nil && menus.picks[$0.id] == nil }
            let both: [TasksAction] = [.answer(choice: NativeCardChoiceKind.decline.rawValue, title: menus.declineTitle),
                                       .answer(choice: NativeCardChoiceKind.allowOnce.rawValue, title: menus.allowTitle)]
            return both + more.map { TasksAction.answer(choice: $0.id, title: $0.title) }
        }
        guard let question = CardQuestion.make(choices: card.offeredChoices, stop: nil) else { return [] }
        var list: [TasksAction] = []
        if let decline = question.decline { list.append(.answer(choice: decline, title: question.answers.declineTitle)) }
        list.append(.answer(choice: question.allow, title: question.answers.allowTitle))
        return list + question.answers.declineMenu.map { TasksAction.answer(choice: $0.id, title: $0.title) }
    }

    static func offersRetry(_ card: NativeTaskCardPresentation) -> Bool {
        card.asksRetry || (card.status == .failed && card.offeredChoices.contains("retry"))
            || (card.canRetry && (card.status == .stopped || card.status == .failed))
    }

    static func offered(_ row: TasksRow, chat: NativeTaskCardPresentation? = nil, connected: Bool = true) -> [TasksAction] {
        let card = shown(row, chat: chat, connected: connected)
        let isRunning = running(self.card(row, chat: chat))
        var actions: [TasksAction] = []
        if isRunning {
            actions.append(.stop)
        } else if offersRetry(card) {
            actions.append(.retry)
        } else {
            actions += answers(card)
        }
        if row.marks.done {
            actions.append(.markNotDone)
        } else if !isRunning, row.group != .done {
            actions.append(.markDone)
        }
        actions += [.rename, row.marks.archived ? TasksAction.unarchive : TasksAction.archive, .delete]
        return actions
    }

    static func answerCard(_ row: TasksRow, chat: NativeTaskCardPresentation? = nil, connected: Bool = true) -> NativeTaskCardPresentation? {
        guard offered(row, chat: chat, connected: connected).contains(where: \.answers) else { return nil }
        return shown(row, chat: chat, connected: connected)
    }

    static func disabled(_ row: TasksRow, chat: NativeTaskCardPresentation? = nil, connected: Bool = true,
                         busy: Bool = false) -> Set<TasksAction> {
        var disabled: Set<TasksAction> = busy ? [.delete] : []
        if running(card(row, chat: chat)) && !shown(row, chat: chat, connected: connected).canCancel { disabled.insert(.stop) }
        return disabled
    }
}

extension ChatStore {
    var tasksMarksRepository: (any TasksMarksRepository)? {
        (repository as? any TasksMarksRepository) ?? (nativeTaskRepository as? any TasksMarksRepository)
    }

    func reloadTaskMarks() {
        guard let loaded = try? tasksMarksRepository?.taskMarksTable(), loaded != taskRowsCache.marks else { return }
        objectWillChange.send()
        taskRowsCache.marks = loaded
    }

    func setTaskProblem(_ id: UUID, _ line: String?) {
        guard taskRowsCache.problems[id] != line else { return }
        objectWillChange.send()
        taskRowsCache.problems[id] = line
        if line != nil, section == .tasks { selectedTaskID = id }
    }

    func setTaskBusy(_ id: UUID, _ busy: Bool) {
        guard taskRowsCache.busy.contains(id) != busy else { return }
        objectWillChange.send()
        if busy { taskRowsCache.busy.insert(id) } else { taskRowsCache.busy.remove(id) }
    }

    func taskProblem(_ row: TasksRow) -> String? {
        taskRowsCache.problems[row.id] ?? (nativeTaskStopFailures.contains(row.id.uuidString) ? ChatStore.workStopFailed : nil)
    }

    func taskConnected(_ row: TasksRow) -> Bool {
        guard let base = nativeTaskEngine.base, let engine = try? NativeTaskEngineIdentity(base) else { return false }
        return row.reference.engine == engine
    }

    func chatCard(_ row: TasksRow) -> NativeTaskCardPresentation? {
        guard row.card.status == .needsInput else { return nil }
        let origin = row.reference.origin
        let message = conversations.first { $0.id == origin.conversationID }?.messages.first { $0.id == origin.assistantMessageID }
        return message?.displayBlocks.lazy.compactMap { block -> NativeTaskCardPresentation? in
            if case .taskCard(let card) = block, card.id == row.id.uuidString { return card }
            return nil
        }.first
    }

    func taskActions(_ row: TasksRow) -> [TasksAction] {
        TasksActions.offered(row, chat: chatCard(row), connected: taskConnected(row))
    }

    func taskAnswerCard(_ row: TasksRow) -> NativeTaskCardPresentation? {
        TasksActions.answerCard(row, chat: chatCard(row), connected: taskConnected(row))
    }

    func disabledTaskActions(_ row: TasksRow) -> Set<TasksAction> {
        var disabled = TasksActions.disabled(row, chat: chatCard(row), connected: taskConnected(row), busy: taskRowsCache.busy.contains(row.id))
        if isResettingCompanion, isCompanionThread(row.reference.origin.conversationID) { disabled.insert(.retry) }
        return disabled
    }

    func taskDecision(_ row: TasksRow) -> NativeTaskCardPresentation? {
        TasksActions.decision(row, chat: chatCard(row), connected: taskConnected(row))
    }

    func runTaskAction(_ action: TasksAction, on row: TasksRow) -> TasksPrompt? {
        switch action {
        case .stop: cancelNativeTask(row.id.uuidString)
        case .answer(let choice, _): answerNativeTask(row.id.uuidString, choice: choice)
        case .retry: retryNativeTask(row.id.uuidString)
        case .markDone: markTask(row.id, done: true)
        case .markNotDone: markTask(row.id, done: false)
        case .archive: archiveTask(row.id, archived: true)
        case .unarchive: archiveTask(row.id, archived: false)
        case .rename: return .rename(row)
        case .delete: return .delete(row)
        }
        return nil
    }

    @discardableResult
    func markTask(_ id: UUID, done: Bool, at date: Date = Date()) -> Bool {
        saveTaskMark(id) { try $0.setTaskDone(id: id, at: done ? date : nil) }
    }

    @discardableResult
    func archiveTask(_ id: UUID, archived: Bool, at date: Date = Date()) -> Bool {
        saveTaskMark(id) { try $0.setTaskArchived(id: id, at: archived ? date : nil) }
    }

    private func saveTaskMark(_ id: UUID, _ write: (any TasksMarksRepository) throws -> Void) -> Bool {
        guard let repository = tasksMarksRepository, (try? write(repository)) != nil else {
            setTaskProblem(id, TasksActions.saveFailed)
            reloadTaskMarks()
            return false
        }
        setTaskProblem(id, nil)
        reloadTaskMarks()
        return true
    }

    func replaceTaskBlocks(_ changed: [UUID: [NativeDisplayBlock]], removing removed: Set<UUID> = [], card id: UUID? = nil) {
        guard !changed.isEmpty || !removed.isEmpty || id != nil else { return }
        for index in conversations.indices {
            if !removed.isEmpty, conversations[index].messages.contains(where: { removed.contains($0.id) }) {
                conversations[index].messages.removeAll { removed.contains($0.id) }
            }
            for message in conversations[index].messages.indices {
                let current = conversations[index].messages[message].displayBlocks
                var next = changed[conversations[index].messages[message].id] ?? current
                if let id { next = next.filter { !TasksMarksStore.showsCard($0, id: id) } }
                if next != current { conversations[index].messages[message].displayBlocks = next }
            }
        }
    }

    @discardableResult
    func renameTask(_ id: UUID, to name: String) -> Bool {
        guard let repository = tasksMarksRepository else { return false }
        let previous = taskRowsCache.marks.marks[id]?.name
        guard let changed = try? repository.setTaskName(id: id, name: TasksMarks.shownName(name)) else { return false }
        if let projections = nativeTaskRepository as? any NativeTaskProjectionRepository,
           let saved = (try? projections.taskProjection(id: id)) ?? nil {
            do {
                if let update = try projections.projectTask(id: id, snapshot: nil, cursor: 0, connectionNote: saved.connectionNote,
                                                            lease: nil, generation: nil) {
                    applyNativeTaskUpdates([update])
                }
            } catch {
                if let restored = try? repository.setTaskName(id: id, name: previous) { replaceTaskBlocks(restored) }
                reloadTaskMarks()
                return false
            }
        }
        replaceTaskBlocks(changed)
        reloadTaskMarks()
        return true
    }

    func confirmedTaskStop(_ id: UUID, waiting: Duration = TasksActions.stopWait) async -> Bool {
        guard requestNativeTaskStop(id) else { return false }
        if let nativeTaskTracker {
            let presses = nativeTaskStopPresses
            presses.insert(id)
            await nativeTaskTracker.deliverCancellation(id)
            presses.remove(id)
        }
        let deadline = ContinuousClock.now.advanced(by: waiting)
        while true {
            if let saved = (try? nativeTaskRepository?.taskReference(id: id)) ?? nil, TasksMarksStore.stopConfirmed(saved) {
                nativeTaskStopFailures.remove(id.uuidString)
                return true
            }
            guard ContinuousClock.now < deadline else { break }
            try? await Task.sleep(for: TasksActions.stopPoll)
        }
        nativeTaskStopFailures.insert(id.uuidString)
        return false
    }

    @discardableResult
    func deleteTask(_ id: UUID, waiting: Duration = TasksActions.stopWait) async -> Bool {
        guard !taskRowsCache.busy.contains(id) else { return false }
        guard let repository = tasksMarksRepository else {
            setTaskProblem(id, TasksActions.saveFailed)
            return false
        }
        let pressedAt = Date()
        setTaskBusy(id, true)
        defer { setTaskBusy(id, false) }
        if let reference = (try? nativeTaskRepository?.taskReference(id: id)) ?? nil, !TasksMarksStore.stopConfirmed(reference) {
            guard await confirmedTaskStop(id, waiting: waiting) else { return false }
        }
        let deletion: TasksDeletion
        do {
            deletion = try repository.deleteTask(id: id, pressedAt: pressedAt)
        } catch TasksMarksError.stillRunning {
            nativeTaskStopFailures.insert(id.uuidString)
            return false
        } catch {
            setTaskProblem(id, TasksActions.saveFailed)
            return false
        }
        replaceTaskBlocks(deletion.changedMessages, removing: deletion.removedMessages, card: id)
        setTaskProblem(id, nil)
        nativeTaskStopFailures.remove(id.uuidString)
        if selectedTaskID == id { selectedTaskID = nil }
        reloadNativeTaskReferences()
        reloadTaskMarks()
        return true
    }
}

struct TasksActionRow: View {
    let actions: [TasksAction]
    var disabled: Set<TasksAction> = []
    let work: String
    let onAction: (TasksAction) -> Void

    var body: some View {
        WrappingLayout(spacing: 8) {
            ForEach(actions) { action in
                Button(role: action.destructive ? .destructive : nil) { onAction(action) } label: { Text(action.title) }
                    .buttonStyle(ConversationButtonStyle(kind: .secondary))
                    .disabled(disabled.contains(action))
                    .accessibilityLabel(action.answers ? TasksActions.answerLabel(action.title, work: work) : action.title)
            }
        }
    }
}

struct TasksAnswerRow: View {
    let card: NativeTaskCardPresentation
    let work: String
    let onAnswer: (String) -> Void

    var body: some View {
        if TasksActions.approval(card) {
            CardAnswerRow(answers: card.isCompanion && card.service != nil ? CardAnswers()
                            : CardAnswers.task(choices: card.offeredChoices, covers: card.covers, neverTitle: card.neverTitle,
                                               service: card.service, arguments: card.arguments),
                          leading: true,
                          onAllow: { onAnswer(NativeCardChoiceKind.allowOnce.rawValue) },
                          onDecline: { onAnswer(NativeCardChoiceKind.decline.rawValue) },
                          onItem: { onAnswer($0) },
                          onConfirmed: { _, confirmed in onAnswer(NativeCardChoices.confirmedWire(confirmed)) },
                          onPicked: { _, free in onAnswer(NativeCardChoices.whenWire(free)) })
                .id(card.details ?? card.id)
        } else if let question = CardQuestion.make(choices: card.offeredChoices, stop: nil) {
            if let decline = question.decline {
                CardAnswerRow(answers: question.answers, defaultApproval: false, even: question.even, leading: true,
                              onAllow: { onAnswer(question.allow) }, onDecline: { onAnswer(decline) }, onItem: { onAnswer($0) })
            } else {
                Button(question.answers.allowTitle) { onAnswer(question.allow) }
                    .buttonStyle(ConversationButtonStyle(kind: .secondary))
                    .accessibilityLabel(TasksActions.answerLabel(question.answers.allowTitle, work: work))
            }
        }
    }
}

struct TasksActionMenu: View {
    let actions: [TasksAction]
    var disabled: Set<TasksAction> = []
    let onAction: (TasksAction) -> Void

    var body: some View {
        ForEach(actions) { action in
            if action.destructive { Divider() }
            Button(role: action.destructive ? .destructive : nil) { onAction(action) } label: { Text(action.title) }
                .disabled(disabled.contains(action))
        }
    }
}

struct TasksProblemLine: View {
    let line: String

    var body: some View {
        Label { Text(line) } icon: { InterfaceIconView(icon: .warning, size: InterfaceIconSize.small) }
            .font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct TasksRenameSheet: View {
    let current: String
    let onSave: (String) -> Bool
    let onCancel: () -> Void
    @State private var name: String
    @State private var failed = false
    @FocusState private var focused: Bool

    init(current: String, onSave: @escaping (String) -> Bool, onCancel: @escaping () -> Void) {
        self.current = current
        self.onSave = onSave
        self.onCancel = onCancel
        _name = State(initialValue: current)
    }

    private var changed: Bool { name != current }

    private func save() {
        guard changed else { return }
        failed = !onSave(name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(TasksActions.renameTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            TextField(TasksActions.nameLabel, text: $name)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13))
                .focused($focused)
                .accessibilityLabel(TasksActions.nameLabel)
                .onSubmit { save() }
            if failed { TasksProblemLine(line: TasksActions.saveFailed) }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(TasksActions.cancelTitle, action: onCancel)
                    .buttonStyle(ConversationButtonStyle(kind: .secondary))
                    .keyboardShortcut(.cancelAction)
                Button(TasksActions.saveTitle) { save() }
                    .buttonStyle(ConversationButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!changed)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(Theme.surface)
        .onAppear { focused = true }
    }
}

struct TasksActionPrompts: ViewModifier {
    @EnvironmentObject var store: ChatStore
    @Binding var prompt: TasksPrompt?

    private var renaming: Binding<TasksRow?> {
        Binding(get: { prompt?.renaming }, set: { if $0 == nil, prompt?.renaming != nil { prompt = nil } })
    }

    private var deleting: Binding<Bool> {
        Binding(get: { prompt?.deleting != nil }, set: { if !$0, prompt?.deleting != nil { prompt = nil } })
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: renaming) { row in
                TasksRenameSheet(current: row.title, onSave: { name in
                    guard store.renameTask(row.id, to: name) else { return false }
                    prompt = nil
                    return true
                }, onCancel: { prompt = nil })
            }
            .confirmationDialog(TasksActions.deleteQuestion(prompt?.deleting?.title ?? ""), isPresented: deleting,
                                titleVisibility: .visible, presenting: prompt?.deleting) { row in
                Button(TasksActions.deleteTitle, role: .destructive) {
                    prompt = nil
                    Task { await store.deleteTask(row.id) }
                }
                Button(TasksActions.cancelTitle, role: .cancel) { prompt = nil }
            }
    }
}
