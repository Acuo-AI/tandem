import SwiftUI

enum ScheduledPageLook {
    static let contentWidth: CGFloat = 1040
    static let gutter: CGFloat = 32
    static let titleSize: CGFloat = 26
    static let headerSize: CGFloat = 12
    static let rowSize: CGFloat = 13
    static let iconSize: CGFloat = 16
    static let iconGap: CGFloat = 10
    static let rowHeight: CGFloat = 44
    static let rowInset: CGFloat = 8
    static let narrowWidth: CGFloat = 620
    static let columnShare: CGFloat = 0.24
    static let menuWidth: CGFloat = 30
    static let radius: CGFloat = 7
    static let searchWidth: CGFloat = 220
    static let muted = Color(light: "#878787", dark: "#868686")
    static let name = Color(light: "#2B2B2B", dark: "#DADADA")
}

extension EnvironmentValues {
    @Entry var scheduledShotMenu: String? = nil
}

struct ScheduledTableChoices: Equatable {
    var search = ""
    var status: ScheduledStatus = .all
    var sort: ScheduledSort = .standard
}

struct ScheduledPage: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    @Environment(\.scheduledShotMenu) private var shotMenu
    @State private var editing: ScheduleEditorTarget?
    @State private var confirmingDelete: NativeSchedule?
    @Binding var choices: ScheduledTableChoices
    @State private var width: CGFloat = 1000
    @FocusState private var focusedRow: String?
    @Environment(\.rowShotFocusFirst) private var shotFocusFirst
    var now = Date()

    private typealias Look = ScheduledPageLook
    static let title = "Scheduled"
    static let addTitle = "Add"
    static let searchPrompt = "Search"
    static let filterTitle = "Filter"
    static let statusTitle = "Status"
    static let sortTitle = "Sort by"
    static let taskColumn = "Task"
    static let nextRunColumn = "Next run"
    static let scheduledColumn = "Scheduled"
    static let emptyLine = "Nothing is scheduled yet."
    static let noMatchLine = "Nothing scheduled matches."
    static let deleteLine = "This will permanently delete the scheduled task and stop future runs"
    static let deleteButton = "Delete scheduled task"

    static func deleteTitle(_ name: String) -> String { "Delete \(name)?" }
    static func actionsLabel(_ name: String) -> String { "Actions for \(name)" }
    static func narrow(_ width: CGFloat) -> Bool { width < Look.narrowWidth }

    init(choices: Binding<ScheduledTableChoices> = .constant(ScheduledTableChoices()), now: Date = Date()) {
        _choices = choices
        self.now = now
    }

    private var search: String { choices.search }
    private var status: ScheduledStatus { choices.status }
    private var sort: ScheduledSort { choices.sort }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if renderSafe {
                content(now)
            } else {
                TimelineView(.everyMinute) { context in content(context.date) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.bg)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .modifier(ScheduleActionPresentation(editing: $editing, confirmingDelete: $confirmingDelete))
        .onAppear { if !renderSafe { store.reloadSchedules() } }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                titleText
                Spacer(minLength: 16)
                controls(searchWidth: Look.searchWidth)
            }
            VStack(alignment: .leading, spacing: 14) {
                titleText
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    controls(searchWidth: nil)
                }
            }
        }
        .padding(.top, 34)
        .frame(maxWidth: Look.contentWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Look.gutter)
    }

    private var titleText: some View {
        Text(Self.title).font(.system(size: Look.titleSize, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            .accessibilityAddTraits(.isHeader)
            .fixedSize()
    }

    @ViewBuilder
    private func controls(searchWidth: CGFloat?) -> some View {
        if !store.schedules.isEmpty {
            filterMenu
            searchField.frame(width: searchWidth).frame(minWidth: 140, maxWidth: searchWidth ?? Look.searchWidth)
        }
        addButton
    }

    private func glyph(active: Bool) -> some View {
        InterfaceIconView(icon: .filter, size: InterfaceIconSize.regular)
            .foregroundStyle(active ? Theme.accent : Theme.textSecondary)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: Look.radius).fill(active ? Theme.surfaceSelected : Color.clear))
            .contentShape(Rectangle())
    }

    private func checked(_ title: String, _ on: Bool) -> some View {
        Label { Text(title) } icon: { on ? InterfaceTabImage.image(.tick) : nil }
    }

    @ViewBuilder
    private var filterMenu: some View {
        if renderSafe {
            glyph(active: status != .all)
        } else {
            Menu {
                Section(Self.statusTitle) {
                    ForEach(ScheduledStatus.allCases) { option in
                        Button { choices.status = option } label: { checked(option.title, status == option) }
                    }
                }
                Section(Self.sortTitle) {
                    ForEach(ScheduledSort.allCases) { option in
                        Button { choices.sort = option } label: { checked(option.title, sort == option) }
                    }
                }
            } label: { glyph(active: status != .all).accessibilityHidden(false) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(Self.filterTitle)
                .accessibilityLabel(Self.filterTitle)
                .accessibilityValue(status.title)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            InterfaceIconView(icon: .search, size: InterfaceIconSize.small).foregroundStyle(Theme.textSecondary)
            if renderSafe {
                Text(search.isEmpty ? Self.searchPrompt : search).font(.system(size: 13))
                    .foregroundStyle(search.isEmpty ? Theme.textSecondary : Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            } else {
                TextField(Self.searchPrompt, text: $choices.search).textFieldStyle(.plain).font(.system(size: 13))
                    .accessibilityLabel(Self.searchPrompt)
                    .onExitCommand { choices.search = "" }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(Theme.surface))
        .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
    }

    private var addButton: some View {
        Button { store.clearScheduleNotice(); editing = .new } label: {
            HStack(spacing: 5) {
                InterfaceIconView(icon: .add, size: InterfaceIconSize.small)
                Text(Self.addTitle).font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(Theme.bg)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(Theme.textPrimary))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .keyboardShortcut("n", modifiers: [.command, .shift])
        .help(Self.addTitle)
    }

    @ViewBuilder
    private func content(_ now: Date) -> some View {
        let rows = ScheduledList.table(store.schedules, status: status, search: search, now: now, sort: sort,
                                       madeHere: store.schedulesMadeHere)
        if store.schedules.isEmpty {
            line(Self.emptyLine)
        } else if rows.isEmpty {
            line(Self.noMatchLine)
        } else {
            ShotSafeScroll(renderSafe: renderSafe) {
                table(rows, now: now)
                    .padding(.top, 18).padding(.bottom, 28)
                    .frame(maxWidth: Look.contentWidth)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Look.gutter)
            }
        }
    }

    private func line(_ text: String) -> some View {
        VStack(spacing: 8) {
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            notices
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var notices: some View {
        ForEach([store.scheduleError, store.scheduleNotice].compactMap { $0 }, id: \.self) { line in
            Text(line).font(.system(size: 12)).foregroundStyle(Look.muted)
        }
    }

    private func table(_ rows: [NativeSchedule], now: Date) -> some View {
        let narrow = Self.narrow(width)
        let column = max(0, (min(width, Look.contentWidth + Look.gutter * 2) - Look.gutter * 2) * Look.columnShare)
        return VStack(alignment: .leading, spacing: 0) {
            if !narrow {
                ScheduledTableHeader(column: column)
            }
            ForEach(rows) { schedule in
                let held = NativeScheduleControls.pausedNote(schedule, assistantPaused: store.isDotPaused)
                    .map { CompanionLine.named($0).plain(name: store.companionName) }
                ScheduledTableRow(schedule: schedule,
                                  next: ScheduledList.nextRunWords(schedule, now: now, held: held),
                                  repeats: ScheduledList.scheduledWords(schedule.cadence),
                                  narrow: narrow, column: column,
                                  shotMenu: shotMenu == schedule.id,
                                  focus: $focusedRow,
                                  shotFocused: shotFocusFirst && schedule.id == rows.first?.id,
                                  open: { schedule.owner == .dot ? store.openCompanionSchedule(schedule.id) : store.openSchedule(schedule.id) },
                                  menu: { ScheduleActions(schedule: schedule, editing: $editing, confirmingDelete: $confirmingDelete) })
                    .overlay(alignment: .topTrailing) {
                        if shotMenu == schedule.id {
                            ScheduledMenuShot(controls: NativeScheduleControls.controls(for: schedule, assistantPaused: store.isDotPaused, now: now))
                                .offset(x: -4, y: Look.rowHeight - 6)
                        }
                    }
                    .zIndex(shotMenu == schedule.id ? 1 : 0)
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            VStack(alignment: .leading, spacing: 4) { notices }.padding(.top, 10).padding(.leading, Look.rowInset)
        }
        .onChange(of: rows.map(\.id)) { _, ids in focusedRow = RowFocus.kept(focusedRow, in: ids) }
    }

}

struct ScheduleActionPresentation: ViewModifier {
    @EnvironmentObject var store: ChatStore
    @Binding var editing: ScheduleEditorTarget?
    @Binding var confirmingDelete: NativeSchedule?

    func body(content: Content) -> some View {
        content
            .sheet(item: $editing) { target in
                ScheduleEditor(target: target) { draft in
                    switch target {
                    case .new:
                        if let created = store.createAndStart(draft) { store.openSchedule(created.id) }
                    case .existing(let schedule):
                        store.updateSchedule(schedule.id, with: draft)
                    }
                }
                .environmentObject(store)
            }
            .alert(confirmingDelete.map { ScheduledPage.deleteTitle($0.title) } ?? "",
                   isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }),
                   presenting: confirmingDelete) { schedule in
                Button("Cancel", role: .cancel) {}
                Button(ScheduledPage.deleteButton, role: .destructive) {
                    store.deleteSchedule(schedule.id)
                    if store.selectedScheduleID == schedule.id { store.selectedScheduleID = nil }
                }
            } message: { _ in
                Text(ScheduledPage.deleteLine)
            }
    }
}

struct ScheduleActions: View {
    @EnvironmentObject var store: ChatStore
    let schedule: NativeSchedule
    @Binding var editing: ScheduleEditorTarget?
    @Binding var confirmingDelete: NativeSchedule?

    var body: some View {
        ForEach(NativeScheduleControls.controls(for: schedule, assistantPaused: store.isDotPaused), id: \.self) { control in
            Button {
                store.clearScheduleNotice()
                switch control {
                case .runNow: store.runScheduleNow(schedule.id)
                case .pause: store.setSchedule(schedule.id, enabled: false)
                case .resume: store.setSchedule(schedule.id, enabled: true)
                case .resumeAssistant: store.setDotState(.active)
                case .edit: editing = .existing(schedule)
                }
            } label: {
                Label { CompanionNamedText(template: NativeScheduleControls.title(control)) } icon: {
                    InterfaceTabImage.image(ScheduledSidebarLook.icon(control))
                }
            }
        }
        Divider()
        Button(role: .destructive) { store.clearScheduleNotice(); confirmingDelete = schedule } label: {
            Label { Text("Delete") } icon: { InterfaceTabImage.image(.trash) }
        }
    }
}

struct ScheduledTableHeader: View {
    let column: CGFloat
    private typealias Look = ScheduledPageLook

    var body: some View {
        HStack(spacing: 0) {
            Text(ScheduledPage.taskColumn).frame(maxWidth: .infinity, alignment: .leading)
            Text(ScheduledPage.nextRunColumn).frame(width: column, alignment: .leading)
            Text(ScheduledPage.scheduledColumn).frame(width: column, alignment: .leading)
            Color.clear.frame(width: Look.menuWidth, height: 1)
        }
        .font(.system(size: Look.headerSize))
        .foregroundStyle(Look.muted)
        .padding(.horizontal, Look.rowInset)
        .padding(.bottom, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
        .accessibilityHidden(true)
    }
}

struct ScheduledTableRow<Actions: View>: View {
    @Environment(\.renderSafe) private var renderSafe
    let schedule: NativeSchedule
    let next: String
    let repeats: String
    let narrow: Bool
    let column: CGFloat
    var shotMenu = false
    var focus: FocusState<String?>.Binding
    var shotFocused = false
    let open: () -> Void
    @ViewBuilder let menu: () -> Actions
    @State private var hovering = false
    @FocusState private var menuFocused: Bool

    private typealias Look = ScheduledPageLook

    private var focused: Bool { focus.wrappedValue == schedule.id || shotFocused }
    private var showsMenu: Bool { RowFocus.showsMenu(hovering: hovering, focused: focused, menuFocused: menuFocused) || shotMenu }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .focused(focus, equals: schedule.id)
                .onKeyPress(.return) { open(); return .handled }
                .contextMenu { menu() }
                .accessibilityLabel(schedule.title)
                .accessibilityValue("\(ScheduledPage.nextRunColumn) \(next), \(repeats)")
                .accessibilityActions { menu() }
            menuButton
        }
        .padding(.horizontal, Look.rowInset)
        .frame(minHeight: Look.rowHeight)
        .background(RoundedRectangle(cornerRadius: Look.radius, style: .continuous)
            .fill(hovering || focused ? Theme.surfaceHover : .clear))
        .overlay(RoundedRectangle(cornerRadius: Look.radius, style: .continuous)
            .stroke(focused ? Theme.accent : Color.clear, lineWidth: RowFocus.outline))
        .onHover { hovering = $0 }
    }

    private var label: some View {
        HStack(alignment: narrow ? .top : .center, spacing: 0) {
            HStack(alignment: .top, spacing: Look.iconGap) {
                InterfaceIconView(icon: .scheduled, size: Look.iconSize).foregroundStyle(Look.muted)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(schedule.title).font(.system(size: Look.rowSize)).foregroundStyle(Look.name)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if narrow {
                        Text("\(next) \u{00B7} \(repeats)").font(.system(size: 12)).foregroundStyle(Look.muted)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
            if !narrow {
                cell(next)
                cell(repeats)
            }
        }
    }

    private func cell(_ text: String) -> some View {
        Text(text).font(.system(size: Look.rowSize)).foregroundStyle(Look.muted)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            .padding(.trailing, 8)
            .frame(width: column, alignment: .leading)
    }

    @ViewBuilder
    private var menuButton: some View {
        let glyph = InterfaceIconView(icon: .more, size: InterfaceIconSize.regular).foregroundStyle(Theme.textPrimary)
            .frame(width: Look.menuWidth, height: 24)
        if renderSafe {
            glyph.opacity(showsMenu ? 1 : 0)
        } else {
            Menu { menu() } label: { glyph }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: Look.menuWidth)
                .focused($menuFocused)
                .opacity(showsMenu ? 1 : 0)
                .help(ScheduledPage.actionsLabel(schedule.title))
                .accessibilityLabel(ScheduledPage.actionsLabel(schedule.title))
        }
    }
}

struct ScheduledMenuShot: View {
    let controls: [NativeScheduleControl]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(controls, id: \.self) { control in
                Label { CompanionNamedText(template: NativeScheduleControls.title(control)) } icon: {
                    InterfaceIconView(icon: ScheduledSidebarLook.icon(control), size: InterfaceIconSize.regular)
                }
                .font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 6).padding(.vertical, 2)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Label { Text("Delete") } icon: { InterfaceIconView(icon: .trash, size: InterfaceIconSize.regular) }
                .font(.system(size: 13)).foregroundStyle(Color.red)
                .padding(.horizontal, 6).padding(.vertical, 2)
        }
        .padding(6).frame(width: 170, alignment: .leading)
        .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 1))
    }
}
