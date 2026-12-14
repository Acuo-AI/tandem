import SwiftUI

enum ScheduledSidebarLook {
    static let titleSize: CGFloat = 17.5
    static let rowSize: CGFloat = 14
    static let lineSize: CGFloat = 12
    static let textInset: CGFloat = 16
    static let boxInset: CGFloat = 7.5
    static let boxTrailing: CGFloat = 8
    static let titleTop: CGFloat = 8.5
    static let titleToNew: CGFloat = 16
    static let newToSection: CGFloat = 19
    static let sectionToRows: CGFloat = 15.5
    static let lineGap: CGFloat = 4.8
    static let boxPadding: CGFloat = 2
    static let rowGap: CGFloat = 9
    static let rowsToSection: CGFloat = 26
    static let foldedToSection: CGFloat = 29.5
    static let plusSize: CGFloat = 16
    static let plusLead: CGFloat = 16
    static let newTextLead: CGFloat = 39
    static let radius: CGFloat = 5
    static let filterGap: CGFloat = 13
    static let filterLines: [CGFloat] = [13, 9, 5]
    static let filterLineGap: CGFloat = 4
    static let filterStroke: CGFloat = 1.25
    static let name = Color(light: "#494949", dark: "#C3C3C3")
    static let muted = Color(light: "#878787", dark: "#868686")
    static let selection = Color(light: "#DEDEDE", dark: "#303030")

    static func icon(_ control: NativeScheduleControl) -> InterfaceIcon {
        switch control {
        case .pause: return .paused
        case .resume, .resumeAssistant: return .resume
        case .runNow: return .refresh
        case .edit: return .edit
        }
    }
}

struct ScheduledMain: View {
    @EnvironmentObject var store: ChatStore

    var body: some View {
        content
            .onAppear { sync() }
            .onChange(of: store.selectedScheduleChat?.id) { sync() }
    }

    private func sync() {
        guard let id = store.selectedScheduleID, let chat = store.selectedScheduleChat, store.selectedID != chat.id else { return }
        store.openSchedule(id)
    }

    enum Shown: Equatable {
        case chat(Conversation)
        case titleOnly(String)
        case empty
    }

    static func shown(_ store: ChatStore) -> Shown {
        if let chat = store.shownScheduleChat { return .chat(chat) }
        if let schedule = store.selectedSchedule, schedule.owner != .dot { return .titleOnly(schedule.title) }
        return .empty
    }

    @ViewBuilder private var content: some View {
        switch Self.shown(store) {
        case .chat(let chat):
            VStack(spacing: 0) {
                ConversationTopBar(conversation: chat)
                ChatPane(companion: false)
            }
        case .titleOnly(let title):
            VStack(spacing: 0) {
                ScheduledTitleBar(title: title)
                ForEach([store.scheduleError, store.scheduleNotice].compactMap { $0 }, id: \.self) { line in
                    Text(line).font(.system(size: 13)).foregroundStyle(Theme.textSecondary).padding(.top, 24)
                }
                Spacer(minLength: 0)
            }
        case .empty:
            ScheduledPage(choices: $store.scheduledTableChoices).padding(.top, WindowStripMetrics.height)
        }
    }
}

struct ScheduledTitleBar: View {
    @Environment(\.conversationSidebar) private var sidebar
    let title: String

    private var leadingClearance: CGFloat {
        guard let sidebar else { return 0 }
        return WindowStripMetrics.titleClearance(sidebarWide: !sidebar.collapsed, fullScreen: sidebar.fullScreen)
    }

    var body: some View {
        HStack(spacing: ConversationTopBarMetrics.gap) {
            Color.clear.frame(width: max(0, leadingClearance - ConversationTopBarMetrics.edge), height: ConversationTopBarMetrics.height)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.warmTextPrimary)
                .lineLimit(1).truncationMode(.tail)
                .frame(height: ConversationTopBarMetrics.height)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ConversationTopBarMetrics.edge)
        .padding(.top, ConversationTopBarMetrics.top)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.conversationBackground)
    }
}

struct ScheduledFilterGlyph: View {
    private typealias Look = ScheduledSidebarLook

    var body: some View {
        VStack(spacing: Look.filterLineGap - Look.filterStroke) {
            ForEach(Array(Look.filterLines.enumerated()), id: \.offset) { _, width in
                Capsule().fill(Look.muted).frame(width: width, height: Look.filterStroke)
            }
        }
        .accessibilityHidden(true)
    }
}
