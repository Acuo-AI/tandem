import SwiftUI

@MainActor
enum ConversationTopBarMetrics {
    static let top: CGFloat = WindowStripMetrics.controlTop
    static let edge: CGFloat = CompanionProfileMetrics.edge
    static let height: CGFloat = SidebarRoundButtonStyle.size
    static let iconSize: CGFloat = 18
    static let gap: CGFloat = 8
    static let transcriptTop: CGFloat = 16
    static let clearance: CGFloat = 16
    static let figure: CGFloat = 72
    static let overlap: CGFloat = 16
    static let pillHeight: CGFloat = 28
    static let controlsWidth = edge + 2 * height + gap

    static func inset(companion: Bool) -> CGFloat {
        companion ? top + figure + pillHeight - overlap + 8 : WindowStripMetrics.height
    }

    static func stacksControls(column: CGFloat) -> Bool {
        column < 2 * (controlsWidth + gap) + figure
    }

    static func nameWidth(column: CGFloat) -> CGFloat {
        let margin = stacksControls(column: column) ? edge : controlsWidth + gap
        return min(240, max(figure, column - 2 * margin))
    }
}

enum ConversationTopBarAction: Hashable, Sendable {
    case toggleProfile
    case pause
    case resume
    case rules
    case startOver
    case rename
    case pin
    case unpin
    case instructions
    case moveToProject(String)
    case prepareNote
    case removeFromProject
    case excludeFromMemory
    case allowMemory
    case delete

    var key: String {
        switch self {
        case .toggleProfile: "toggle-profile"
        case .pause: "pause"
        case .resume: "resume"
        case .rules: "rules"
        case .startOver: "start-over"
        case .rename: "rename"
        case .pin: "pin"
        case .unpin: "unpin"
        case .instructions: "instructions"
        case .moveToProject(let project): "move-to-project:\(project)"
        case .prepareNote: "prepare-note"
        case .removeFromProject: "remove-from-project"
        case .excludeFromMemory: "exclude-from-memory"
        case .allowMemory: "allow-memory"
        case .delete: "delete"
        }
    }
}

struct ConversationTopBarMenuItem: Hashable, Identifiable, Sendable {
    let id: String
    let title: String
    var action: ConversationTopBarAction?
    var destructive: Bool
    var checked: Bool
    var children: [ConversationTopBarMenuItem]

    init(title: String, action: ConversationTopBarAction, destructive: Bool = false, checked: Bool = false) {
        self.id = action.key
        self.title = title
        self.action = action
        self.destructive = destructive
        self.checked = checked
        self.children = []
    }

    init(id: String, title: String, children: [ConversationTopBarMenuItem]) {
        self.id = id
        self.title = title
        self.action = nil
        self.destructive = false
        self.checked = false
        self.children = children
    }
}

struct ConversationTopBarTarget: Hashable, Identifiable, Sendable {
    let id: String

    init(id: String) { self.id = id }

    init?(_ conversation: Conversation?) {
        guard let conversation else { return nil }
        self.id = conversation.id
    }

    func resolve(in conversations: [Conversation]) -> Conversation? {
        conversations.first { $0.id == id }
    }

    @MainActor func rename(to title: String, in store: ChatStore) {
        store.renameConversation(id, title: title)
    }

    @MainActor func instructionsSubject(in store: ChatStore) -> Conversation? {
        resolve(in: store.conversations)
    }
}

struct ConversationSidebarControl {
    let collapsed: Bool
    var fullScreen = false
    let toggle: @MainActor () -> Void
}

private struct ConversationSidebarControlKey: EnvironmentKey {
    static let defaultValue: ConversationSidebarControl? = nil
}

extension EnvironmentValues {
    var conversationSidebar: ConversationSidebarControl? {
        get { self[ConversationSidebarControlKey.self] }
        set { self[ConversationSidebarControlKey.self] = newValue }
    }
}

enum ConversationTopBarModel {
    static func sidebarTitle(collapsed: Bool) -> String { collapsed ? "Show sidebar" : "Hide sidebar" }

    static func sidebarIcon(collapsed: Bool) -> InterfaceIcon { collapsed ? .sidebar : .sidebarShown }

    static let moreTitle = "More options"

    static func showsTasks(companion: Bool) -> Bool { companion }

    static func pillTitle(name: String, profileOpen: Bool) -> String {
        CompanionProfileCopy.toggleTitle(name: name, open: profileOpen)
    }

    static func rulesTitle(stricter: Bool) -> String {
        stricter ? "Stricter rules for this chat" : "Rules for this chat"
    }

    static func companionMenu(name: String, profileOpen: Bool, paused: Bool, stricter: Bool = false) -> [ConversationTopBarMenuItem] {
        [
            ConversationTopBarMenuItem(title: CompanionProfileCopy.toggleTitle(name: name, open: profileOpen), action: .toggleProfile),
            ConversationTopBarMenuItem(title: paused ? "Resume" : "Pause", action: paused ? .resume : .pause),
            ConversationTopBarMenuItem(title: rulesTitle(stricter: stricter), action: .rules),
            ConversationTopBarMenuItem(title: "Start over\u{2026}", action: .startOver),
        ]
    }

    static func chatMenu(_ conversation: Conversation?, projects: [ProjectRecord], companionThread: Bool, stricter: Bool = false) -> [ConversationTopBarMenuItem] {
        guard let conversation, !companionThread else { return [] }
        var items = [
            ConversationTopBarMenuItem(title: "Rename", action: .rename),
            ConversationTopBarMenuItem(title: conversation.pinned ? "Unpin" : "Pin", action: conversation.pinned ? .unpin : .pin),
            ConversationTopBarMenuItem(title: "Instructions\u{2026}", action: .instructions),
            ConversationTopBarMenuItem(title: rulesTitle(stricter: stricter), action: .rules),
        ]
        if !projects.isEmpty {
            items.append(ConversationTopBarMenuItem(id: "move-to-project", title: "Move to project", children: projects.map {
                ConversationTopBarMenuItem(title: $0.name, action: .moveToProject($0.id), checked: conversation.projectID == $0.id)
            }))
        }
        if conversation.projectID != nil {
            items.append(ConversationTopBarMenuItem(title: "Save project note\u{2026}", action: .prepareNote))
            items.append(ConversationTopBarMenuItem(title: "Remove from project", action: .removeFromProject))
        }
        items.append(conversation.memoryExcluded
            ? ConversationTopBarMenuItem(title: "Allow memory suggestions", action: .allowMemory)
            : ConversationTopBarMenuItem(title: "Exclude from memory suggestions", action: .excludeFromMemory))
        items.append(ConversationTopBarMenuItem(title: "Delete", action: .delete, destructive: true))
        return items
    }

    static func chatTitle(_ conversation: Conversation?, companionThread: Bool) -> String? {
        guard let conversation, !companionThread else { return nil }
        let title = conversation.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, hasStarted(conversation) else { return nil }
        return title
    }

    static func hasStarted(_ conversation: Conversation) -> Bool {
        !conversation.messages.isEmpty || conversation.titleSource != .fallback
    }
}

extension EnvironmentValues {
    @Entry var conversationInset: CGFloat = 0
}

extension View {
    @MainActor func conversationHeader(companion: Bool = false, stacked: Bool = false, @ViewBuilder bar: () -> some View) -> some View {
        let inset = ConversationTopBarMetrics.inset(companion: companion) + (stacked ? WindowStripMetrics.height : 0)
        return environment(\.conversationInset, inset)
            .overlay(alignment: .top) {
                bar()
                    .frame(maxWidth: .infinity, minHeight: inset, alignment: .top)
                    .background(alignment: .top) {
                        ConversationHeaderFade().frame(height: inset + ConversationTopBarMetrics.transcriptTop)
                    }
                    .accessibilitySortPriority(1)
            }
    }
}

private struct ConversationHeaderFade: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if !reduceTransparency {
                Rectangle().fill(.ultraThinMaterial)
            }
            Theme.conversationBackground.opacity(reduceTransparency ? 1 : 0.84)
        }
        .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                     .init(color: .black, location: 0.55),
                                     .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ConversationTitleMenu<Items: View>: View {
    @Environment(\.renderSafe) private var renderSafe
    let title: String
    @ViewBuilder let items: () -> Items

    var body: some View {
        if renderSafe {
            label
        } else {
            Menu(content: items) { label }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .accessibilityLabel(title)
                .help(title)
        }
    }

    private var label: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.warmTextPrimary)
                .lineLimit(1).truncationMode(.tail)
            InterfaceIconView(icon: .expand, size: 12)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
        }
        .frame(height: ConversationTopBarMetrics.height)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

struct ConversationTopBar: View {
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var config: ConfigStore
    @Environment(\.renderSafe) private var renderSafe
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.messageActions) private var messageActions
    @Environment(\.conversationSidebar) private var sidebar
    var profile: Binding<CompanionProfileState>? = nil
    var fixed: CompanionOverviewModel? = nil
    var conversation: Conversation? = nil
    var onBack: (() -> Void)?
    var stacked = false
    private typealias Look = ConversationTopBarMetrics
    @State private var renaming = false
    @State private var renameTarget: ConversationTopBarTarget?
    @State private var renameText = ""
    @State private var noteTarget: ConversationTopBarTarget?
    @State private var instructionsTarget: ConversationTopBarTarget?
    @State private var confirmingStartOver = false
    @State private var removal = NativeDotRemovalSummary()
    @State private var showingRules = false
    @State private var moreHovering = false
    @State private var tasksHovering = false

    private var companion: Bool { profile != nil && onBack == nil }
    private var mention: String { fixed?.mention ?? store.companion.inline }
    private var profileOpen: Bool { profile?.wrappedValue.isOpen ?? false }
    private var tasksOpen: Bool { profile?.wrappedValue.tasksOpen ?? false }
    private var paused: Bool { fixed?.paused ?? store.isDotPaused }
    private var chatTitle: String? {
        if profile != nil, onBack != nil { return store.companion.threadTitle }
        return ConversationTopBarModel.chatTitle(conversation, companionThread: store.isCompanionThread(conversation?.id))
    }

    private var rulesConversationID: String? { profile != nil ? store.companionThreadID : conversation?.id }

    private var stricter: Bool { rulesConversationID.map { !store.conversationRules(for: $0).isEmpty } ?? false }

    private var items: [ConversationTopBarMenuItem] {
        if profile != nil { return ConversationTopBarModel.companionMenu(name: mention, profileOpen: profileOpen, paused: paused, stricter: stricter) }
        return ConversationTopBarModel.chatMenu(conversation, projects: store.projects,
                                                companionThread: store.isCompanionThread(conversation?.id), stricter: stricter)
    }

    private var leadingClearance: CGFloat {
        guard let sidebar else { return 0 }
        return WindowStripMetrics.titleClearance(sidebarWide: !sidebar.collapsed, fullScreen: sidebar.fullScreen)
    }

    var body: some View {
        ZStack(alignment: .top) {
            if companion {
                GeometryReader { proxy in
                    profileButton
                        .frame(maxWidth: Look.nameWidth(column: proxy.size.width))
                        .frame(maxWidth: .infinity)
                }
                .frame(height: Look.figure + Look.pillHeight - Look.overlap)
                .padding(.top, stacked ? WindowStripMetrics.height : 0)
            }
            HStack(spacing: Look.gap) {
                if let onBack {
                    TasksBackButton(label: TasksChat.backLabel, action: onBack)
                        .fixedSize()
                }
                if !companion, let chatTitle {
                    ConversationTitleMenu(title: chatTitle) { menuContents(items) }
                }
                Spacer(minLength: 0)
                if ConversationTopBarModel.showsTasks(companion: companion) { slot { tasksButton } }
                slot { moreButton }
            }
            .padding(.leading, max(Look.edge, leadingClearance))
            .padding(.trailing, Look.edge)
        }
        .padding(.top, Look.top)
        .opacity(messageActions?.open == nil ? 1 : 0.55)
        .alert("Rename chat", isPresented: $renaming, presenting: renameTarget) { target in
            TextField("Title", text: $renameText)
            Button("Rename") { target.rename(to: renameText, in: store) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $noteTarget) { target in
            ProjectNoteEditor(conversation: target.id)
        }
        .sheet(item: $instructionsTarget) { target in
            if let captured = target.instructionsSubject(in: store) { ConversationInstructionsEditor(conversation: captured) }
        }
        .confirmationDialog(DotProfileCopy.startOverTitle(mention), isPresented: $confirmingStartOver, titleVisibility: .visible) {
            Button("Start over", role: .destructive) { _ = store.resetDot() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(removal.sentence(name: store.companion.leading))
        }
    }

    private func slot<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().frame(width: ConversationTopBarMetrics.height, height: ConversationTopBarMetrics.height)
    }

    private func roundIcon(_ icon: InterfaceIcon) -> some View {
        InterfaceIconView(icon: icon, size: ConversationTopBarMetrics.iconSize)
    }

    @ViewBuilder private var profileButton: some View {
        let title = ConversationTopBarModel.pillTitle(name: mention, profileOpen: profileOpen)
        if renderSafe {
            companionPillLabel.accessibilityLabel(title)
        } else {
            Button(action: toggleProfile) { companionPillLabel }
                .buttonStyle(.plain)
                .help(title).accessibilityLabel(title)
        }
    }

    private var companionPillLabel: some View {
        VStack(spacing: -Look.overlap) {
            CompanionAvatar(size: Look.figure, reactionHost: .header)
                .frame(width: Look.figure, height: Look.figure)
                .accessibilityHidden(true)
            CompanionNamedText(template: CompanionSentence.placeholder)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.warmTextPrimary)
                .lineLimit(1).truncationMode(.tail)
                .padding(.horizontal, 12)
                .frame(height: Look.pillHeight)
                .background(Capsule().fill(CompanionTileStyle.fill(selected: profileOpen, hovering: false, pressed: false)))
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var moreButton: some View {
        let items = items
        if !items.isEmpty {
            if renderSafe {
                moreLabel.accessibilityLabel(ConversationTopBarModel.moreTitle)
            } else {
                Menu { menuContents(items) } label: { moreLabel }
                    .menuStyle(.button).buttonStyle(.plain)
                    .menuIndicator(.hidden).fixedSize()
                    .onHover { moreHovering = $0 }
                    .help(ConversationTopBarModel.moreTitle).accessibilityLabel(ConversationTopBarModel.moreTitle)
                    .popover(isPresented: $showingRules, arrowEdge: .bottom) {
                        ConversationRulesEditor(conversationID: rulesConversationID).environmentObject(store)
                    }
            }
        }
    }

    @ViewBuilder private var tasksButton: some View {
        if renderSafe {
            tasksLabel.accessibilityLabel(AppSection.tasks.title)
        } else {
            Button(action: toggleTasks) { tasksLabel }
                .buttonStyle(.plain)
                .onHover { tasksHovering = $0 }
                .help(AppSection.tasks.title).accessibilityLabel(AppSection.tasks.title)
                .accessibilityAddTraits(tasksOpen ? AccessibilityTraits.isSelected : AccessibilityTraits())
        }
    }

    private var tasksLabel: some View {
        roundIcon(AppSection.tasks.glyph)
            .foregroundStyle(Theme.textPrimary)
            .frame(width: SidebarRoundButtonStyle.size, height: SidebarRoundButtonStyle.size)
            .background(Circle().fill(CompanionTileStyle.fill(selected: tasksOpen, hovering: tasksHovering && !renderSafe, pressed: false)))
            .contentShape(Circle())
    }

    private func toggleTasks() {
        guard let profile else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { profile.wrappedValue.toggleTasks(now: Date()) }
    }

    private var moreLabel: some View {
        InterfaceIconView(icon: .more, size: companion ? Look.iconSize : WindowStripMetrics.glyphSize)
            .foregroundStyle(companion || moreHovering ? Theme.textPrimary : Theme.textSecondary)
            .frame(width: SidebarRoundButtonStyle.size, height: SidebarRoundButtonStyle.size)
            .background {
                if companion {
                    Circle().fill(CompanionTileStyle.fill(selected: false, hovering: moreHovering, pressed: false))
                }
            }
            .contentShape(Circle())
            .accessibilityHidden(false)
    }

    private func menuContents(_ items: [ConversationTopBarMenuItem]) -> some View {
        ForEach(items) { item in
            if !item.children.isEmpty {
                Menu(item.title) {
                    ForEach(item.children) { child in
                        Toggle(child.title, isOn: Binding(get: { child.checked }, set: { _ in perform(child.action) }))
                    }
                }
            } else {
                Button(item.title, role: item.destructive ? .destructive : nil) { perform(item.action) }
            }
        }
    }

    private func toggleProfile() {
        guard let profile else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { profile.wrappedValue.toggle(now: Date()) }
    }

    private func perform(_ action: ConversationTopBarAction?) {
        guard let action else { return }
        let id = conversation?.id
        switch action {
        case .toggleProfile: toggleProfile()
        case .pause: store.setDotState(.paused)
        case .resume: store.setDotState(.active)
        case .rules: showingRules = true
        case .startOver:
            removal = store.dotRemovalSummary()
            confirmingStartOver = true
        case .rename:
            guard let target = ConversationTopBarTarget(conversation) else { return }
            renameTarget = target
            renameText = target.resolve(in: store.conversations)?.title ?? conversation?.title ?? ""
            renaming = true
        case .pin, .unpin: if let id { store.togglePin(id) }
        case .prepareNote: noteTarget = ConversationTopBarTarget(conversation)
        case .instructions: instructionsTarget = ConversationTopBarTarget(conversation)
        case .moveToProject(let project): if let id { store.moveConversation(id, toProject: project) }
        case .removeFromProject: if let id { store.moveConversation(id, toProject: nil) }
        case .excludeFromMemory, .allowMemory: if let id { store.toggleMemoryExclusion(id) }
        case .delete: if let id { store.deleteConversation(id) }
        }
    }
}

struct TopBarMenuProposal: View {
    struct Card: Identifiable {
        let title: String
        let items: [ConversationTopBarMenuItem]
        var id: String { title }
    }

    let cards: [Card]

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            ForEach(cards) { card($0.title, $0.items) }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.conversationBackground)
    }

    private func card(_ title: String, _ items: [ConversationTopBarMenuItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                InterfaceIconView(icon: .more, size: ConversationTopBarMetrics.iconSize)
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: SidebarRoundButtonStyle.size, height: SidebarRoundButtonStyle.size)
                    .background(Circle().fill(Theme.cardFill))
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.warmTextSecondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    row(item, indent: 0)
                    ForEach(item.children) { row($0, indent: 1) }
                }
            }
            .padding(.vertical, 6)
            .frame(width: 300, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
        }
    }

    private func row(_ item: ConversationTopBarMenuItem, indent: Int) -> some View {
        HStack(spacing: 6) {
            Text(item.checked ? "\u{2713}" : "").frame(width: 12)
            Text(item.title)
            Spacer(minLength: 0)
            if !item.children.isEmpty { Text("\u{203A}").foregroundStyle(Theme.warmTextSecondary) }
        }
        .font(.system(size: 13))
        .foregroundStyle(item.destructive ? Color.red : Theme.warmTextPrimary)
        .padding(.leading, 10 + CGFloat(indent) * 16).padding(.trailing, 12)
        .frame(height: 26)
    }
}
