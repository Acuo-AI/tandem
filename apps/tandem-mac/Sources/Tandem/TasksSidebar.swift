import SwiftUI

extension ChatStore {
    func taskRowsKey() -> TasksRowsKey {
        var times: [UUID: Date] = [:]
        for reference in nativeTaskReferences where reference.snapshot == nil && TasksList.included(reference) {
            let messages = conversations.first { $0.id == reference.origin.conversationID }?.messages ?? []
            times[reference.id] = messages.first { $0.id == reference.origin.assistantMessageID }?.createdAt
                ?? messages.first { $0.id == reference.origin.userMessageID }?.createdAt
        }
        return TasksRowsKey(references: nativeTaskReferences, newFlow: nativeTaskNewFlowIDs, times: times, marks: taskRowsCache.marks)
    }

    func taskRows() -> [TasksRow] {
        taskRowsCache.rows(for: taskRowsKey())
    }
}

struct TasksSidebar: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    @State private var ownList = TasksListState()
    @State private var prompt: TasksPrompt?
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @State private var keyboardMoved = false
    var now = Date()
    var selection: Binding<UUID?>? = nil
    var onOpen: ((UUID) -> Void)? = nil
    var onClose: (() -> Void)? = nil
    var headerTop: CGFloat = ScheduledSidebarLook.titleTop
    var listState: Binding<TasksListState>? = nil

    private var list: Binding<TasksListState> { listState ?? $ownList }

    private var folded: Set<TasksGroup> {
        get { list.wrappedValue.folded }
        nonmutating set { list.wrappedValue.folded = newValue }
    }

    private var searching: Bool {
        get { list.wrappedValue.searching }
        nonmutating set { list.wrappedValue.searching = newValue }
    }

    private var search: String {
        get { list.wrappedValue.search }
        nonmutating set { list.wrappedValue.search = newValue }
    }

    private var filter: TasksFilter {
        get { list.wrappedValue.filter }
        nonmutating set { list.wrappedValue.filter = newValue }
    }

    private var sort: TasksSort {
        get { list.wrappedValue.sort }
        nonmutating set { list.wrappedValue.sort = newValue }
    }

    private var selected: UUID? {
        get {
            if let selection { return selection.wrappedValue }
            return store.selectedTaskID
        }
        nonmutating set {
            if let selection {
                selection.wrappedValue = newValue
            } else {
                if newValue != nil { store.selectedSuggestionID = nil }
                store.selectedTaskID = newValue
            }
        }
    }

    private var selectedSuggestion: UUID? {
        get {
            if let selection { return selection.wrappedValue }
            return store.selectedSuggestionID
        }
        nonmutating set {
            if let selection {
                selection.wrappedValue = newValue
            } else {
                if newValue != nil { store.selectedTaskID = nil }
                store.selectedSuggestionID = newValue
            }
        }
    }

    private var tab: TasksTab {
        get { listState == nil ? store.tasksTab : list.wrappedValue.tab }
        nonmutating set {
            if listState == nil { store.tasksTab = newValue } else { list.wrappedValue.tab = newValue }
        }
    }

    private var tabBinding: Binding<TasksTab> {
        Binding(get: { tab }, set: { chosen in
            let changed = chosen != tab
            tab = chosen
            if changed { opened(chosen) }
        })
    }

    private typealias Look = ScheduledSidebarLook

    var body: some View {
        let rows = store.taskRows()
        VStack(alignment: .leading, spacing: 0) {
            header
            PagePills(selection: tabBinding)
                .padding(.leading, Look.textInset - 12)
                .padding(.top, 10)
            if searching { searchField.padding(.top, 8) }
            if renderSafe {
                tabContent(rows, now: now)
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    TimelineView(.everyMinute) { context in
                        ScrollView { tabContent(rows, now: context.date) }
                    }
                    .focusable()
                    .focused($listFocused)
                    .focusEffectDisabled()
                    .onKeyPress(.downArrow) { move(rows, by: 1) }
                    .onKeyPress(.upArrow) { move(rows, by: -1) }
                    .onKeyPress(.return) { choose(rows) }
                    .onKeyPress(.delete) { requestDelete(rows) }
                    .onChange(of: selected) { _, selected in
                        guard keyboardMoved, let selected else { return }
                        keyboardMoved = false
                        withAnimation(.easeInOut(duration: 0.12)) { proxy.scrollTo(selected) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: filter) { _, chosen in folded = chosen.unfolding(folded) }
        .onAppear {
            store.reloadTaskMarks()
            store.reloadSuggestions()
            store.settleSuggestionSelection()
        }
        .onChange(of: store.suggestionsAllowed) { store.settleSuggestionSelection() }
        .modifier(TasksActionPrompts(prompt: $prompt))
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text(AppSection.tasks.title).font(.system(size: Look.titleSize, weight: .medium)).foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if tab.filters {
                filterMenu
            } else if store.suggestionsAllowed {
                refreshButton
            }
            Button { toggleSearch() } label: {
                InterfaceIconView(icon: .search, size: InterfaceIconSize.regular)
                    .foregroundStyle(Look.muted)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowStyle(selected: searching))
            .help(TasksList.searchTitle).accessibilityLabel(TasksList.searchTitle)
            if let onClose {
                Button(action: onClose) {
                    InterfaceIconView(icon: .close, size: InterfaceIconSize.regular)
                        .foregroundStyle(Look.muted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(SidebarRowStyle(selected: false))
                .padding(.leading, 4)
                .help(TasksPane.closeTitle).accessibilityLabel(TasksPane.closeTitle)
            }
        }
        .padding(.leading, Look.textInset).padding(.trailing, Look.textInset - 6)
        .padding(.top, headerTop)
    }

    private var refreshButton: some View {
        Button { propose(force: true) } label: {
            InterfaceIconView(icon: .refresh, size: InterfaceIconSize.regular)
                .foregroundStyle(Look.muted)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowStyle(selected: false))
        .disabled(store.taskRowsCache.proposing)
        .padding(.trailing, Look.filterGap)
        .help(TasksSuggestionList.refreshTitle).accessibilityLabel(TasksSuggestionList.refreshTitle)
    }

    @ViewBuilder private func tabContent(_ rows: [TasksRow], now: Date) -> some View {
        switch tab {
        case .all: content(rows, now: now)
        case .suggested: suggested
        }
    }

    @ViewBuilder private var suggested: some View {
        let all = store.shownSuggestions()
        VStack(alignment: .leading, spacing: 0) {
            if store.suggestionsAllowed, store.taskRowsCache.proposing {
                quietLine(TasksSuggestionList.proposingLine)
            } else if store.suggestionsAllowed, store.taskRowsCache.proposeFailed {
                quietLine(TasksSuggestionList.failedLine)
            }
            switch TasksSuggestionList.empty(all, search: search, allowed: store.suggestionsAllowed) {
            case .off:
                quietLine(TasksSuggestionList.offLine)
            case .nothing:
                if !store.taskRowsCache.proposing { quietLine(TasksSuggestionList.nothingLine) }
            case .noMatch(let needle):
                VStack(alignment: .leading, spacing: Look.rowGap) {
                    Text(TasksList.noMatch(needle))
                    if !renderSafe {
                        Button(TasksList.clearSearch) { clearSearch() }
                            .buttonStyle(.plain)
                            .foregroundStyle(Look.name)
                            .underline()
                    }
                }
                .font(.system(size: Look.lineSize))
                .foregroundStyle(Look.muted)
                .padding(.horizontal, Look.textInset)
                .padding(.top, Look.newToSection)
            case nil:
                VStack(alignment: .leading, spacing: Look.rowGap) {
                    ForEach(TasksSuggestionList.visible(all, search: search)) { suggestion in
                        TasksSuggestionRow(suggestion: suggestion, selected: selectedSuggestion == suggestion.id,
                                           starting: store.taskRowsCache.starting.contains(suggestion.id),
                                           onStart: { start(suggestion) }) {
                            selectedSuggestion = suggestion.id
                            listFocused = true
                            onOpen?(suggestion.id)
                        }
                        .padding(.leading, Look.boxInset).padding(.trailing, Look.boxTrailing)
                        .id(suggestion.id)
                    }
                }
                .padding(.top, Look.newToSection)
            }
        }
        .padding(.bottom, 16)
    }

    private func quietLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: Look.lineSize))
            .foregroundStyle(Look.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Look.textInset)
            .padding(.top, Look.newToSection)
    }

    private func opened(_ chosen: TasksTab) {
        if chosen == .suggested {
            store.reloadSuggestions()
            propose(force: false)
        } else if listState == nil {
            store.selectedSuggestionID = nil
        }
    }

    private func propose(force: Bool) {
        Task { await store.proposeSuggestions(force: force) }
    }

    private func start(_ suggestion: TasksSuggestion) {
        Task {
            guard let id = await store.startSuggestion(suggestion) else {
                if store.taskRowsCache.startProblems[suggestion.id] != nil {
                    selectedSuggestion = suggestion.id
                    onOpen?(suggestion.id)
                }
                return
            }
            tab = .all
            selected = id
            onOpen?(id)
        }
    }

    @ViewBuilder private var filterMenu: some View {
        let glyph = ScheduledFilterGlyph().offset(y: 0.5).frame(width: 24, height: 24).contentShape(Rectangle())
        if renderSafe {
            glyph.padding(.trailing, Look.filterGap)
        } else {
            Menu {
                Section(TasksList.filterHeading) {
                    Picker(TasksList.showTitle, selection: list.filter) {
                        ForEach(TasksFilter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                Divider()
                Picker(TasksList.sortTitle, selection: list.sort) {
                    ForEach(TasksSort.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            } label: { glyph }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24, height: 24)
            .padding(.trailing, Look.filterGap)
            .help(TasksList.filterHeading).accessibilityLabel(TasksList.filterHeading)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            InterfaceIconView(icon: .search, size: InterfaceIconSize.small).foregroundStyle(Theme.textSecondary)
            TextField(TasksList.searchTitle, text: list.search).textFieldStyle(.plain).font(.system(size: SidebarMetrics.labelSize))
                .focused($searchFocused)
                .onExitCommand { clearSearch() }
        }
        .modifier(SidebarFieldChrome())
        .padding(.horizontal, Look.boxInset)
    }

    @ViewBuilder private func content(_ rows: [TasksRow], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let empty = TasksList.empty(rows, filter: filter, search: search, name: store.companionName) {
                emptyLine(empty)
            } else {
                switch TasksList.listing(rows, filter: filter, sort: sort, search: search, name: store.companionName) {
                case .flat(let shown):
                    VStack(alignment: .leading, spacing: Look.rowGap) {
                        ForEach(shown) { row in rowView(row, now: now) }
                    }
                    .padding(.top, Look.newToSection)
                case .grouped(let sections):
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        let previousFolded = index > 0 && folded.contains(sections[index - 1].group)
                        groupHeader(section)
                            .padding(.top, index == 0 ? Look.newToSection : (previousFolded ? Look.foldedToSection : Look.rowsToSection))
                        if !folded.contains(section.group) {
                            VStack(alignment: .leading, spacing: Look.rowGap) {
                                ForEach(section.rows) { row in rowView(row, now: now) }
                            }
                            .padding(.top, Look.sectionToRows)
                        }
                    }
                }
            }
        }
        .padding(.bottom, 16)
    }

    @ViewBuilder private func emptyLine(_ empty: TasksEmpty) -> some View {
        VStack(alignment: .leading, spacing: Look.rowGap) {
            switch empty {
            case .nothingYet:
                Text(TasksList.nothingYet)
            case .nothingInFilter:
                Text(TasksList.nothingInFilter)
            case .noMatch(let needle):
                Text(TasksList.noMatch(needle))
                if !renderSafe {
                    Button(TasksList.clearSearch) { clearSearch() }
                        .buttonStyle(.plain)
                        .foregroundStyle(Look.name)
                        .underline()
                }
            }
        }
        .font(.system(size: Look.lineSize))
        .foregroundStyle(Look.muted)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Look.textInset)
        .padding(.top, Look.newToSection)
    }

    private func groupHeader(_ section: TasksSection) -> some View {
        let isFolded = folded.contains(section.group)
        return Button {
            if isFolded { folded.remove(section.group) } else { folded.insert(section.group) }
        } label: {
            HStack(spacing: 6) {
                Text(section.group.title).font(.system(size: Look.rowSize))
                Text("\u{00B7} \(section.rows.count)").font(.system(size: Look.rowSize)).monospacedDigit()
                InterfaceIconView(icon: isFolded ? .next : .expand, size: InterfaceIconSize.badge)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Look.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, Look.textInset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TasksList.groupLabel(section.group, count: section.rows.count))
        .accessibilityValue(isFolded ? "Collapsed" : "Expanded")
        .accessibilityHint(isFolded ? "Shows this group" : "Hides this group")
        .accessibilityAddTraits([.isHeader, .isButton])
    }

    private func rowView(_ row: TasksRow, now: Date) -> some View {
        TasksSidebarRow(row: row, now: now, selected: selected == row.id,
                        actions: TasksActions.menu(store.taskActions(row)), disabled: store.disabledTaskActions(row),
                        onAction: { prompt = store.runTaskAction($0, on: row) }) {
            selected = row.id
            listFocused = true
            onOpen?(row.id)
        }
        .padding(.leading, Look.boxInset).padding(.trailing, Look.boxTrailing)
        .id(row.id)
    }

    private func ordered(_ rows: [TasksRow]) -> [UUID] {
        let listing = TasksList.listing(rows, filter: filter, sort: sort, search: search, name: store.companionName)
        return TasksList.ordered(listing, folded: folded).map(\.id)
    }

    private var suggestionIDs: [UUID] {
        store.suggestionsAllowed ? TasksSuggestionList.visible(store.shownSuggestions(), search: search).map(\.id) : []
    }

    private func move(_ rows: [TasksRow], by offset: Int) -> KeyPress.Result {
        guard !searchFocused else { return .ignored }
        if tab == .suggested {
            let ids = suggestionIDs
            guard !ids.isEmpty else { return .ignored }
            selectedSuggestion = TasksList.step(ids, from: selectedSuggestion, by: offset)
            return .handled
        }
        let ids = ordered(rows)
        guard !ids.isEmpty else { return .ignored }
        let next = TasksList.step(ids, from: selected, by: offset)
        keyboardMoved = next != selected
        selected = next
        return .handled
    }

    private func choose(_ rows: [TasksRow]) -> KeyPress.Result {
        guard !searchFocused else { return .ignored }
        if tab == .suggested {
            guard let target = TasksList.returnTarget(suggestionIDs, selected: selectedSuggestion) else { return .ignored }
            selectedSuggestion = target
            onOpen?(target)
            return .handled
        }
        guard let target = TasksList.returnTarget(ordered(rows), selected: selected) else { return .ignored }
        if target != selected {
            keyboardMoved = true
            selected = target
        }
        onOpen?(target)
        return .handled
    }

    private func requestDelete(_ rows: [TasksRow]) -> KeyPress.Result {
        guard !searchFocused, tab == .all, let current = selected,
              ordered(rows).contains(current), let row = rows.first(where: { $0.id == current }) else { return .ignored }
        prompt = .delete(row)
        return .handled
    }

    private func toggleSearch() {
        searching.toggle()
        if searching { searchFocused = true } else { search = "" }
    }

    private func clearSearch() {
        search = ""
        searching = false
        searchFocused = false
        listFocused = true
    }
}

struct TasksSidebarRow: View {
    @Environment(\.renderSafe) private var renderSafe
    let row: TasksRow
    let now: Date
    let selected: Bool
    var actions: [TasksAction] = []
    var disabled: Set<TasksAction> = []
    var onAction: (TasksAction) -> Void = { _ in }
    let open: () -> Void
    @State private var hovering = false

    private typealias Look = ScheduledSidebarLook

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Look.radius, style: .continuous)
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                InterfaceIconView(icon: row.icon, size: InterfaceIconSize.small)
                    .foregroundStyle(row.group == .needsYou ? Theme.textPrimary : Look.muted)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: Look.lineGap) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(row.title).font(.system(size: Look.rowSize))
                            .foregroundStyle(selected ? Theme.textPrimary : Look.name)
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        if let changed = row.changed {
                            Text(TasksTime.ago(changed, now: now)).font(.system(size: Look.lineSize)).foregroundStyle(Look.muted)
                                .monospacedDigit().lineLimit(1).fixedSize()
                        }
                    }
                    CompanionLineText(line: row.line).font(.system(size: Look.lineSize)).foregroundStyle(Look.muted)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Look.textInset - Look.boxInset)
            .padding(.trailing, 6)
            .padding(.vertical, Look.boxPadding)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .background(shape.fill(selected ? Look.selection : hovering && !renderSafe ? Theme.surfaceHover : .clear))
        .onHover { hovering = $0 }
        .contextMenu { TasksActionMenu(actions: actions, disabled: disabled, onAction: onAction) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TasksList.accessibilityLabel(row, now: now))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
    }
}

struct TasksSuggestionRow: View {
    @Environment(\.renderSafe) private var renderSafe
    let suggestion: TasksSuggestion
    let selected: Bool
    var starting = false
    let onStart: () -> Void
    let open: () -> Void
    @State private var hovering = false

    private typealias Look = ScheduledSidebarLook

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Look.radius, style: .continuous)
        HStack(alignment: .center, spacing: 8) {
            Button(action: open) {
                HStack(alignment: .top, spacing: 8) {
                    InterfaceIconView(icon: .idea, size: InterfaceIconSize.small)
                        .foregroundStyle(Look.muted)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: Look.lineGap) {
                        Text(suggestion.title).font(.system(size: Look.rowSize))
                            .foregroundStyle(selected ? Theme.textPrimary : Look.name)
                            .lineLimit(2).truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(suggestion.reason).font(.system(size: Look.lineSize)).foregroundStyle(Look.muted)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([suggestion.title, suggestion.reason].joined(separator: ", "))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
            Button(TasksSuggestionList.startTitle, action: onStart)
                .buttonStyle(ConversationButtonStyle(kind: .secondary))
                .disabled(starting)
                .accessibilityLabel(TasksSuggestionList.startLabel(suggestion.title))
        }
        .padding(.leading, Look.textInset - Look.boxInset)
        .padding(.trailing, 6)
        .padding(.vertical, Look.boxPadding)
        .background(shape.fill(selected ? Look.selection : hovering && !renderSafe ? Theme.surfaceHover : .clear))
        .onHover { hovering = $0 }
    }
}
