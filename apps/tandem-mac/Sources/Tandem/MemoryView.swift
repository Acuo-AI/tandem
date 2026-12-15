import SwiftUI

struct MemoryOpening: Identifiable {
    let record: NativeMemoryRecord
    let editing: Bool
    var id: String { record.id + (editing ? "|edit" : "|view") }
}

struct MemoryView: View {
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var config: ConfigStore
    @Environment(\.openSettings) private var openSettings
    @State private var search: String
    @State private var selectedProject: String?
    @State private var toggledSections: Set<String>
    @State private var opened: MemoryOpening?
    @State private var changeRequest = ""
    @State private var showClear = false
    @State private var showDomainRecord = false
    @State private var showReview = false
    @State private var pendingRemoval: NativeMemoryRecord?
    @State private var upcoming: [String: [NativeDomainEntry]] = [:]
    @State private var upcomingSubjects: [NativeUpcomingSubject] = []
    @State private var openedUpcoming: NativeUpcomingSubject?
    @State private var unavailableSources: Set<String> = []
    @State private var listWidth: CGFloat = 900

    init(initialSearch: String = "", toggledSections: Set<String> = []) {
        _search = State(initialValue: initialSearch)
        _toggledSections = State(initialValue: toggledSections)
    }

    private var memoryOn: Bool { config.nativeSettings.memory.enabled }

    private var selectedProjectName: String? {
        selectedProject.flatMap { store.project($0)?.name }
    }

    private var sections: [MemoryListSection] {
        MemoryListModel.sections(records: store.memoryRecords, upcoming: upcomingSubjects, query: search, project: selectedProject)
    }

    private var stateLine: MemoryStateLine? {
        MemoryListModel.stateLine(store.memoryServiceState, progress: store.memoryIndexingProgress, groom: store.memoryGroomOutcome)
    }

    private var libraryLoaded: Bool {
        if case .failed = store.memoryServiceState, store.memoryRecords.isEmpty { return false }
        return true
    }

    private var canSend: Bool {
        memoryOn && !changeRequest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 24) {
            header
            switches
            if let line = stateLine { stateRow(line) }
            if let entry = MemoryListModel.reviewEntry(store.memoryProposals) { reviewEntry(entry) }
            list
        }
        .frame(maxWidth: 940)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 30)
        .padding(.vertical, 24)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                page
            }
            changeBox
        }
        .background(Theme.bg)
        .sheet(item: $opened) { MemoryDetailView(memory: $0.record, startEditing: $0.editing) }
        .sheet(item: $openedUpcoming) { NativeUpcomingSubjectView(subject: $0) }
        .sheet(isPresented: $showDomainRecord) { NativeDomainRecordView() }
        .sheet(isPresented: $showReview) { MemoryReviewList() }
        .confirmationDialog(
            MemoryScreenCopy.clearQuestion, isPresented: $showClear,
            titleVisibility: .visible
        ) {
            Button(MemoryScreenCopy.clearApproved, role: .destructive) { store.clearNativeMemory() }
            Button(MemoryScreenCopy.cancel, role: .cancel) {}
        } message: {
            Text(MemoryScreenCopy.clearMessage)
        }
        .memoryRemovalConfirmation($pendingRemoval)
        .task {
            store.loadMemoryLibrary()
            loadLibraryState()
            await store.probeMemoryEndpoint()
        }
        .onChange(of: store.memoryRecords) { _, _ in loadLibraryState() }
        .onChange(of: store.memoryLibraryRevision) { _, _ in loadLibraryState() }
    }

    private func loadLibraryState() {
        guard let repository = store.repository as? LocalChatRepository else { return }
        upcoming = (try? repository.upcomingDomainCare()) ?? [:]
        upcomingSubjects = (try? repository.upcomingOnlySubjects()) ?? []
        unavailableSources = (try? repository.memoriesWithUnavailableSources()) ?? []
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(MemoryScreenCopy.title).font(.system(size: 26, weight: .bold))
                .lineLimit(1).fixedSize()
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            searchField
            if !store.projects.isEmpty { projectMenu }
            moreMenu
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            InterfaceIconView(icon: .search, size: InterfaceIconSize.small)
                .foregroundStyle(Theme.textSecondary)
            TextField(MemoryScreenCopy.search, text: $search)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .accessibilityLabel(MemoryScreenCopy.search)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(minWidth: 120, idealWidth: 220, maxWidth: 220)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline))
    }

    private var projectMenu: some View {
        Menu {
            Button(MemoryScreenCopy.allProjects) { selectedProject = nil }
            ForEach(store.projects) { project in
                Button(project.name) { selectedProject = project.id }
            }
        } label: {
            Text(selectedProjectName ?? MemoryScreenCopy.project).lineLimit(1).truncationMode(.tail)
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: 160)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(MemoryScreenCopy.filterProject)
        .accessibilityValue(selectedProjectName ?? MemoryScreenCopy.allProjects)
    }

    private var moreMenu: some View {
        Menu {
            Button(MemoryScreenCopy.recordFromEvidence) { showDomainRecord = true }
                .disabled(!memoryOn)
                .accessibilityHint(MemoryScreenCopy.recordFromEvidenceHint)
            Button(MemoryScreenCopy.settings) { OpenSettingsSection(store: store, openSettings: openSettings)(.memory) }
                .accessibilityHint(MemoryScreenCopy.settingsHint)
            Divider()
            Button(MemoryScreenCopy.clearAll, role: .destructive) { showClear = true }
        } label: {
            InterfaceIconView(icon: .more, size: InterfaceIconSize.regular)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(MemoryScreenCopy.moreMemoryActions)
        .accessibilityLabel(MemoryScreenCopy.moreMemoryActions)
    }

    private var switches: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let notice = store.memorySettingsNotice {
                HStack(spacing: 6) {
                    InterfaceIconView(icon: .warning, size: InterfaceIconSize.mark)
                    Text(notice).font(.system(size: 12))
                }
                .foregroundStyle(Theme.textSecondary)
                .accessibilityElement(children: .combine)
                .padding(.bottom, 8)
            }
            switchRow(MemorySettingsCopy.useMemory, MemoryScreenCopy.useMemoryDetail, \.enabled) { EmptyView() }
            Divider().overlay(Theme.hairline)
            switchRow(MemorySettingsCopy.searchPastChats, MemoryScreenCopy.searchPastChatsDetail, \.searchPastChats) {
                Button(MemoryScreenCopy.searchNow) { store.scanPastChatsIfAllowed() }
                    .disabled(!config.nativeSettings.memory.searchPastChats)
                    .accessibilityLabel(MemoryScreenCopy.searchNowLabel)
            }
            Divider().overlay(Theme.hairline)
            switchRow(MemorySettingsCopy.suggest, MemoryScreenCopy.chatSuggestionsDetail, \.generateFromChats) { EmptyView() }
        }
    }

    private func switchRow<Accessory: View>(
        _ title: String, _ detail: String, _ keyPath: WritableKeyPath<NativeMemorySettings, Bool>,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory()
            Toggle(isOn: config.liveMemoryBinding(keyPath, store: store)) { Text(title) }
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityHint(detail)
        }
        .padding(.vertical, 12)
    }

    private func stateRow(_ line: MemoryStateLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if line.isProblem {
                InterfaceIconView(icon: .warning, size: InterfaceIconSize.mark)
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(line.text).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if line.settingsLink {
                SettingsSectionLink(MemoryScreenCopy.settings, tab: .memory)
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .accessibilityHint(MemoryScreenCopy.settingsHint)
            }
            Spacer(minLength: 0)
        }
    }

    private func reviewEntry(_ text: String) -> some View {
        Button { showReview = true } label: {
            HStack(spacing: 10) {
                Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(MemoryScreenCopy.review).font(.system(size: 12)).foregroundStyle(Theme.accent)
                InterfaceIconView(icon: .next, size: InterfaceIconSize.mark)
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityHint(MemoryScreenCopy.reviewEntryHint)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var list: some View {
        let shown = sections
        if let empty = MemoryListModel.emptyState(sections: shown, records: store.memoryRecords, upcoming: upcomingSubjects,
                                                  query: search, project: selectedProject, loaded: libraryLoaded) {
            Text(empty.text).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                .padding(.vertical, 8)
        } else {
            VStack(alignment: .leading, spacing: 22) {
                ForEach(shown) { section in
                    MemorySectionView(
                        section: section, expanded: MemoryListModel.isExpanded(section.kind, toggled: toggledSections),
                        toggle: { toggledSections = MemoryListModel.toggling(section.kind, in: toggledSections) },
                        upcoming: upcoming, unavailableSources: unavailableSources, now: Date(), compact: listWidth < 640,
                        opened: $opened, pendingRemoval: $pendingRemoval, openedUpcoming: $openedUpcoming)
                }
            }
        }
    }

    private var changeBox: some View {
        HStack(spacing: 8) {
            TextField(MemoryScreenCopy.changePlaceholder(name: store.companionName), text: $changeRequest)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .onSubmit { submitChange() }
                .disabled(!memoryOn)
                .accessibilityLabel(MemoryScreenCopy.composerLabel)
                .accessibilityHint(MemoryScreenCopy.composerHint)
            Button { submitChange() } label: {
                InterfaceIconView(icon: .send, size: InterfaceIconSize.small)
                    .foregroundStyle(canSend ? Theme.onAccent : Theme.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(canSend ? Theme.accent : Theme.surfaceHover))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel(MemoryScreenCopy.addSuggestion)
            .accessibilityHint(MemoryScreenCopy.addSuggestionHint)
        }
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 6)
        .background(Capsule().fill(Theme.surface))
        .overlay(Capsule().strokeBorder(Theme.hairline))
        .clipShape(Capsule())
        .frame(maxWidth: 940)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 30)
        .padding(.vertical, 14)
        .background(Theme.bg)
    }

    private func submitChange() {
        guard canSend else { return }
        let request = changeRequest
        changeRequest = ""
        store.requestMemoryChange(request)
    }
}

private struct MemorySectionView: View {
    @EnvironmentObject var store: ChatStore
    let section: MemoryListSection
    let expanded: Bool
    let toggle: () -> Void
    let upcoming: [String: [NativeDomainEntry]]
    let unavailableSources: Set<String>
    let now: Date
    let compact: Bool
    @Binding var opened: MemoryOpening?
    @Binding var pendingRemoval: NativeMemoryRecord?
    @Binding var openedUpcoming: NativeUpcomingSubject?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    InterfaceIconView(icon: expanded ? .expand : .next, size: InterfaceIconSize.mark)
                        .foregroundStyle(Theme.textSecondary)
                    Text(section.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                    Spacer()
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(section.title)
            .accessibilityValue(expanded ? MemoryScreenCopy.expanded : MemoryScreenCopy.collapsed)
            .accessibilityAddTraits([.isHeader, .isButton])
            if expanded {
                Divider().overlay(Theme.hairline)
                ForEach(section.records) { memory in
                    MemoryRow(
                        memory: memory, upcoming: upcoming[memory.id] ?? [], sourceGone: unavailableSources.contains(memory.id), now: now,
                        compact: compact,
                        open: { editing in opened = MemoryOpening(record: memory, editing: editing) },
                        forget: { pendingRemoval = memory },
                        restore: restoreAction(memory))
                    Divider().overlay(Theme.hairline)
                }
                ForEach(section.upcoming) { subject in
                    MemoryUpcomingRow(subject: subject, open: { openedUpcoming = subject })
                    Divider().overlay(Theme.hairline)
                }
            }
        }
    }

    private func restoreAction(_ memory: NativeMemoryRecord) -> (() -> Void)? {
        guard section.kind == .notInUse, MemoryListModel.canRestore(memory) else { return nil }
        return { _ = store.restoreNativeMemory(memory) }
    }
}

private struct MemoryRow: View {
    let memory: NativeMemoryRecord
    let upcoming: [NativeDomainEntry]
    let sourceGone: Bool
    let now: Date
    let compact: Bool
    let open: (Bool) -> Void
    let forget: () -> Void
    let restore: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Button { open(false) } label: { content }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(MemoryListModel.rowAccessibilityLabel(memory, now: now))
                .accessibilityHint(MemoryScreenCopy.opensDetails)
                .accessibilityAddTraits(.isButton)
            if compact { actionMenu } else { actionButtons }
        }
        .padding(.vertical, 10)
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(memory.title).font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                .lineLimit(1).truncationMode(.tail)
                .frame(width: compact ? 140 : 180, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    MemoryLineView(text: memory.summary, size: 13, color: Theme.textSecondary)
                        .lineLimit(1).truncationMode(.tail)
                    if memory.sensitiveConsent == true {
                        InterfaceIconView(icon: .locked, size: InterfaceIconSize.mark)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                ForEach(upcoming) { entry in
                    UpcomingCareView(entry: entry, size: 11)
                }
                if memory.domainEntityID != nil {
                    Text(MemoryScreenCopy.workedOut)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                if sourceGone {
                    Text(MemoryScreenCopy.sourceGone)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(minWidth: 60, idealWidth: 160, maxWidth: .infinity, alignment: .leading)
            Text(MemoryListModel.changed(memory.updatedAt, now: now))
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .lineLimit(1).fixedSize()
        }
        .contentShape(Rectangle())
    }

    private var actionButtons: some View {
        HStack(spacing: 12) {
            action(MemoryScreenCopy.view, MemoryScreenCopy.viewMemory(memory.title)) { open(false) }
            if let restore {
                action(MemoryScreenCopy.useAgain, MemoryScreenCopy.useAgain(memory.title), restore)
            } else {
                action(MemoryScreenCopy.edit, MemoryScreenCopy.editMemory(memory.title)) { open(true) }
            }
            action(MemoryScreenCopy.forget, MemoryScreenCopy.forgetMemory(memory.title), forget)
        }
        .fixedSize()
    }

    private func action(_ title: String, _ label: String, _ perform: @escaping () -> Void) -> some View {
        Button(title, action: perform)
            .buttonStyle(.borderless)
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
            .accessibilityLabel(label)
    }

    private var actionMenu: some View {
        Menu {
            Button(MemoryScreenCopy.view) { open(false) }
            if let restore {
                Button(MemoryScreenCopy.useAgain, action: restore)
            } else {
                Button(MemoryScreenCopy.edit) { open(true) }
            }
            Button(MemoryScreenCopy.forget, role: .destructive, action: forget)
        } label: {
            InterfaceIconView(icon: .more, size: InterfaceIconSize.small)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(MemoryScreenCopy.moreActions(memory.title))
    }
}

private struct MemoryUpcomingRow: View {
    let subject: NativeUpcomingSubject
    let open: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Button(action: open) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(subject.label).font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(width: 180, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(subject.entries) { entry in
                            UpcomingCareView(entry: entry, size: 12)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(MemoryScreenCopy.upcoming).font(.system(size: 12)).foregroundStyle(Theme.accent)
                        .fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(MemoryScreenCopy.upcomingLabel(subject.label))
            .accessibilityHint(MemoryScreenCopy.upcomingHint)
            .accessibilityAddTraits(.isButton)
            Button(MemoryScreenCopy.view, action: open)
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityLabel(MemoryScreenCopy.viewMemory(subject.label))
        }
        .padding(.vertical, 10)
    }
}

private struct MemoryReviewList: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(MemoryScreenCopy.reviewChanges).font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(MemoryScreenCopy.done) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(MemoryScreenCopy.done)
            }
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(store.memoryProposals) { proposal in
                        MemoryProposalRow(proposal: proposal)
                    }
                }
            }
        }
        .padding(24).frame(width: 640, height: 520)
        .onChange(of: store.memoryProposals.isEmpty) { _, empty in
            if empty { dismiss() }
        }
    }
}

struct NativeCareLineView: View {
    let line: NativeCareLine
    var size: CGFloat = 12
    var dateText: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            InterfaceIconView(icon: line.state.icon, size: InterfaceIconSize.small).foregroundStyle(color)
            Text(line.activity).font(.system(size: size))
            Text(dateText.map(MemoryScreenCopy.upcomingOn) ?? line.state.label)
                .font(.system(size: max(size - 1, 9), weight: .semibold)).foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch line.state {
        case .completed: .green
        case .planned: Theme.accent
        case .uncertain: .orange
        case .recommended, .possible, .notOccurred: Theme.textSecondary
        }
    }
}

struct MemoryLineView: View {
    let text: String
    var size: CGFloat = 12
    var color: Color = Theme.textPrimary

    var body: some View {
        if let care = NativeCareLine.parse(text) {
            NativeCareLineView(line: care, size: size)
        } else {
            Text(text).font(.system(size: size)).foregroundStyle(color)
        }
    }
}

struct UpcomingCareView: View {
    let entry: NativeDomainEntry
    var size: CGFloat = 12

    var body: some View {
        if case .care(let activity, _) = entry.payload {
            NativeCareLineView(line: NativeCareLine(activity: activity, state: .planned), size: size,
                dateText: entry.occurredAt.formatted(date: .abbreviated, time: .omitted))
        }
    }
}

private struct MemoryRemovalConfirmation: ViewModifier {
    @EnvironmentObject var store: ChatStore
    @Binding var memory: NativeMemoryRecord?
    var onLeave: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            MemoryScreenCopy.forgetQuestion,
            isPresented: Binding(get: { memory != nil }, set: { if !$0 { memory = nil } }),
            titleVisibility: .visible, presenting: memory
        ) { item in
            if let source = item.sourceConversationID, store.conversations.contains(where: { $0.id == source }) {
                Button(MemoryScreenCopy.openSourceConversation) {
                    memory = nil
                    store.openMemorySource(item)
                    onLeave()
                }
            }
            Button(MemoryScreenCopy.forget, role: .destructive) {
                memory = nil
                store.deleteNativeMemory(item)
                onLeave()
            }
            Button(MemoryScreenCopy.cancel, role: .cancel) { memory = nil }
        } message: { _ in
            Text(MemoryScreenCopy.forgetMessage)
        }
    }
}

extension View {
    fileprivate func memoryRemovalConfirmation(_ memory: Binding<NativeMemoryRecord?>, onLeave: @escaping () -> Void = {}) -> some View {
        modifier(MemoryRemovalConfirmation(memory: memory, onLeave: onLeave))
    }
}

private struct NativeUpcomingSubjectView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) var dismiss
    let subject: NativeUpcomingSubject

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(subject.label).font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(MemoryScreenCopy.done) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(MemoryScreenCopy.done)
            }
            Text(MemoryScreenCopy.upcomingNote)
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(subject.entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            UpcomingCareView(entry: entry, size: 13)
                            if let source = subject.sources.first(where: { $0.id == entry.id }) {
                                Text(source.text).font(.system(size: 12)).textSelection(.enabled)
                                Button(MemoryScreenCopy.openSourceMessage) {
                                    store.openMemorySource(conversationID: source.source.conversationID, messageID: source.source.messageID)
                                    dismiss()
                                }
                                .accessibilityLabel(MemoryScreenCopy.openSourceMessage(for: String(source.text.prefix(60))))
                            } else {
                                Text(MemoryScreenCopy.sourceUnavailable).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24).frame(width: 560, height: 380)
    }
}

private struct MemoryProposalRow: View {
    @EnvironmentObject var store: ChatStore
    let proposal: NativeMemoryProposal
    @State private var showReview = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            InterfaceIconView(icon: proposalIcon, size: InterfaceIconSize.regular).foregroundStyle(.orange)
                .frame(width: 30, height: 30).background(.orange.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(MemoryScreenCopy.shownTitle(proposal)).font(.system(size: 13, weight: .semibold))
                MemoryLineView(text: MemoryScreenCopy.shownSummary(proposal), color: Theme.textSecondary)
                Text(proposal.displayLabel).font(.system(size: 10, weight: .semibold)).foregroundStyle(.orange)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button(MemoryScreenCopy.dismiss) { store.dismissMemoryProposal(proposal) }
                .accessibilityLabel(MemoryScreenCopy.dismissSuggestion(MemoryScreenCopy.shownTitle(proposal)))
                .accessibilityHint(MemoryScreenCopy.dismissHint)
            Button(MemoryScreenCopy.review) { showReview = true }.buttonStyle(.borderedProminent)
                .accessibilityLabel(MemoryScreenCopy.reviewSuggestion(MemoryScreenCopy.shownTitle(proposal)))
        }
        .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline))
        .sheet(isPresented: $showReview) { MemoryProposalReviewView(proposal: proposal) }
    }

    private var proposalIcon: InterfaceIcon {
        switch proposal.kind {
        case .create: .add
        case .update: .edit
        case .merge, .consolidate: .bridged
        case .suppress: .withheld
        case .expire: .scheduled
        case .delete, .cleanup: .trash
        }
    }
}

struct MemoryProposalReviewView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) var dismiss
    let proposal: NativeMemoryProposal
    @State private var details: String
    @State private var reviewError: String?
    @State private var projected: [String]?
    @State private var awaitingNotice: String?

    init(proposal: NativeMemoryProposal) {
        self.proposal = proposal
        _details = State(initialValue: Self.initialDetails(proposal))
    }

    static func initialDetails(_ proposal: NativeMemoryProposal) -> String {
        proposal.details.joined(separator: "\n")
    }

    private var targets: [NativeMemoryRecord] {
        proposal.targetIDs.compactMap { id in store.memoryRecords.first { $0.id == id } }
    }

    private var domainCurrent: NativeMemoryRecord? {
        guard let domain = proposal.domain else { return nil }
        return store.memoryRecords.first {
            $0.domainEntityID == domain.entry.entityID && $0.bank == domain.entry.scope && $0.status == .approved
        }
    }

    private var affected: [NativeMemoryRecord] {
        proposal.domain == nil ? targets : (domainCurrent.map { [$0] } ?? [])
    }

    private var before: [NativeMemoryRecord] {
        if proposal.domain != nil { return affected }
        return [.update, .merge].contains(proposal.kind) ? targets : []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(MemoryScreenCopy.shownTitle(proposal)).font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(proposal.displayLabel)
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.orange)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(.orange.opacity(0.12), in: Capsule())
                Spacer()
                Button(MemoryScreenCopy.close) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(MemoryScreenCopy.closeReview)
                    .accessibilityHint(MemoryScreenCopy.closeReviewHint)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    MemoryLineView(text: MemoryScreenCopy.shownSummary(proposal), size: 13, color: Theme.textSecondary)
                    if !affected.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(affected.count == 1 ? MemoryScreenCopy.affectsOne : MemoryScreenCopy.affectsMany)
                                .font(.system(size: 12, weight: .semibold))
                            ForEach(affected) { record in
                                Label { Text(record.title) } icon: { InterfaceIconView(icon: .memory, size: InterfaceIconSize.small) }
                                    .font(.system(size: 12))
                            }
                        }
                    }
                    if !before.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(MemoryScreenCopy.before).font(.system(size: 12, weight: .semibold))
                            ForEach(before) { record in
                                VStack(alignment: .leading, spacing: 4) {
                                    if before.count > 1 {
                                        Text(record.title).font(.system(size: 12, weight: .semibold))
                                    }
                                    if proposal.domain == nil {
                                        MemoryLineView(text: record.summary, size: 12, color: Theme.textSecondary)
                                    }
                                    ForEach(Array(record.details.enumerated()), id: \.offset) { _, line in
                                        MemoryLineView(text: line, size: 12)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    if let domain = proposal.domain {
                        Text(MemoryScreenCopy.after).font(.system(size: 12, weight: .semibold))
                        VStack(alignment: .leading, spacing: 4) {
                            if let projected, !projected.isEmpty {
                                ForEach(Array(projected.enumerated()), id: \.offset) { _, line in
                                    MemoryLineView(text: line, size: 13).textSelection(.enabled)
                                }
                            } else if projected != nil {
                                Text(domain.entry.occurredAt > Date()
                                     ? MemoryScreenCopy.takesEffect(domain.entry.occurredAt.formatted(date: .long, time: .shortened))
                                     : MemoryScreenCopy.nothingCurrent)
                                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                        if let awaitingNotice {
                            Text(awaitingNotice).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        }
                        Text(MemoryScreenCopy.evidenceAdded).font(.system(size: 12, weight: .semibold))
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(proposal.details.enumerated()), id: \.offset) { _, line in
                                MemoryLineView(text: line, size: 12, color: Theme.textSecondary).textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        Text(before.isEmpty ? MemoryScreenCopy.suggestedDetails : MemoryScreenCopy.after).font(.system(size: 12, weight: .semibold))
                        TextEditor(text: $details).font(.system(size: 13)).frame(minHeight: 160)
                            .padding(6).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel(MemoryScreenCopy.suggestedDetails)
                            .accessibilityHint(MemoryScreenCopy.suggestedDetailsHint)
                    }
                }
            }
            if let reviewError { Text(reviewError).font(.system(size: 12)).foregroundStyle(.red) }
            HStack {
                if let source = proposal.sourceConversationID {
                    Button(MemoryScreenCopy.openSourceConversation) {
                        store.openMemorySource(conversationID: source, messageID: proposal.sourceMessageID)
                        dismiss()
                    }
                    .accessibilityLabel(MemoryScreenCopy.openSourceConversation)
                } else {
                    Text(MemoryScreenCopy.requestedInMemory)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button(MemoryScreenCopy.dismiss) { store.dismissMemoryProposal(proposal); dismiss() }
                    .accessibilityLabel(MemoryScreenCopy.dismissSuggestion)
                    .accessibilityHint(MemoryScreenCopy.dismissHint)
                Button(proposal.domain == nil ? MemoryScreenCopy.approve : MemoryScreenCopy.acceptRecord) {
                    if store.acceptMemoryProposal(proposal,
                        editedDetails: proposal.domain == nil ? details.split(whereSeparator: \.isNewline).map(String.init) : nil) {
                        dismiss()
                    } else if case .failed(let reason) = store.memoryServiceState { reviewError = reason }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(proposal.domain == nil ? nil : .defaultAction)
                .accessibilityLabel(proposal.domain == nil ? MemoryScreenCopy.approve : MemoryScreenCopy.acceptRecord)
                .accessibilityHint(MemoryScreenCopy.approveHint)
            }
        }
        .padding(24).frame(width: 640, height: 600)
        .task {
            guard proposal.domain != nil, let repository = store.repository as? LocalChatRepository else { return }
            let preview = repository.domainReviewPreview(proposal)
            projected = preview.after
            awaitingNotice = preview.notice
            if let error = preview.error { reviewError = error }
        }
    }
}

struct MemoryDetailView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) var dismiss
    let memory: NativeMemoryRecord
    let citedRevision: Int?
    var trace: NativeMemoryRetrievalTrace? = nil
    @State private var editing: Bool
    @State private var title: String
    @State private var summary: String
    @State private var details: String
    @State private var pendingRemoval: NativeMemoryRecord?
    @State private var evidence: [NativeMemoryEvidence] = []
    @State private var evidenceError: String?
    @State private var saveError: String?
    @State private var upcoming: [NativeDomainEntry] = []
    @State private var correcting = false

    init(memory: NativeMemoryRecord, citedRevision: Int? = nil, trace: NativeMemoryRetrievalTrace? = nil, startEditing: Bool = false) {
        self.memory = memory
        self.citedRevision = citedRevision
        self.trace = trace
        _editing = State(initialValue: startEditing && MemoryListModel.freelyEditable(memory))
        _title = State(initialValue: memory.title)
        _summary = State(initialValue: memory.summary)
        _details = State(initialValue: memory.details.joined(separator: "\n"))
    }

    private var durability: String {
        guard let expiry = memory.expiry else { return MemoryScreenCopy.keptUntilRemoved }
        let date = expiry.formatted(date: .long, time: .omitted)
        return expiry > Date() ? MemoryScreenCopy.expiresOn(date) : MemoryScreenCopy.expiredOn(date)
    }

    private var correction: NativeDomainRecordPrefill {
        NativeDomainRecordPrefill(memoryID: memory.id, replaces: NativeDomainRecordPrefill.latest(evidence.first?.domainSources ?? []))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(editing ? MemoryScreenCopy.editTitle : memory.title).font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if editing {
                    Button(MemoryScreenCopy.cancel) { stopEditing() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel(MemoryScreenCopy.cancel)
                        .accessibilityHint(MemoryScreenCopy.cancelHint)
                } else {
                    if MemoryListModel.freelyEditable(memory) {
                        Button(MemoryScreenCopy.edit) { editing = true }
                            .accessibilityLabel(MemoryScreenCopy.editMemory(memory.title))
                    }
                    Button(MemoryScreenCopy.done) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel(MemoryScreenCopy.done)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if editing { editFields } else { readContent }
                    if !evidence.isEmpty {
                        DisclosureGroup(MemoryScreenCopy.sourcesAndChanges) {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(Array(evidence.enumerated()), id: \.element.id) { index, item in
                                    evidenceRow(item, current: index == 0)
                                }
                            }
                            .padding(.top, 6)
                        }
                        .accessibilityLabel(MemoryScreenCopy.sourcesAndChanges)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let saveError {
                Text(saveError).font(.system(size: 12)).foregroundStyle(.red)
            }
            if let evidenceError {
                Text(evidenceError).font(.system(size: 12)).foregroundStyle(.red)
            }
            HStack {
                if memory.sourceConversationID != nil {
                    Button(MemoryScreenCopy.openSourceConversation) {
                        store.openMemorySource(memory)
                        dismiss()
                    }
                    .accessibilityLabel(MemoryScreenCopy.openSourceConversation)
                } else {
                    Text(MemoryScreenCopy.createdInMemory)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button(MemoryScreenCopy.forget, role: .destructive) { pendingRemoval = memory }
                    .accessibilityLabel(MemoryScreenCopy.forgetMemory(memory.title))
                    .accessibilityHint(MemoryScreenCopy.forgetHint)
                if !MemoryListModel.freelyEditable(memory) {
                    Button(MemoryScreenCopy.correct) { correcting = true }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(evidence.isEmpty)
                        .accessibilityLabel(MemoryScreenCopy.correct)
                        .accessibilityHint(MemoryScreenCopy.correctHint)
                } else if editing {
                    Button(MemoryScreenCopy.save) {
                        if store.editNativeMemory(
                            memory, title: title, summary: summary,
                            details: details.split(whereSeparator: \.isNewline).map(String.init)) {
                            dismiss()
                        } else if case .failed(let detail) = store.memoryServiceState {
                            saveError = detail
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel(MemoryScreenCopy.saveChanges)
                }
            }
        }
        .padding(24).frame(width: 620, height: 640)
        .task {
            do { evidence = try store.memoryEvidence(memory.id) }
            catch {
                ChatStore.logMemoryProblem(error, "memory_sources_failed")
                evidenceError = MemoryScreenCopy.sourcesFailed
            }
            if memory.domainEntityID != nil, let repository = store.repository as? LocalChatRepository {
                upcoming = ((try? repository.upcomingDomainCare()) ?? [:])[memory.id] ?? []
            }
        }
        .sheet(isPresented: $correcting) { NativeDomainRecordView(prefill: correction) }
        .memoryRemovalConfirmation($pendingRemoval) { dismiss() }
    }

    private var readContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            MemoryLineView(text: memory.summary, size: 13, color: Theme.textSecondary)
                .textSelection(.enabled)
            if let citedRevision, evidence.first?.revision != citedRevision, !evidence.isEmpty {
                Text(MemoryScreenCopy.changedSinceAnswer)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Text(MemoryScreenCopy.details).font(.system(size: 12, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(memory.details.enumerated()), id: \.offset) { _, line in
                    MemoryLineView(text: line, size: 13)
                }
                ForEach(upcoming) { entry in
                    UpcomingCareView(entry: entry, size: 13)
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
            if memory.domainEntityID != nil {
                Text(MemoryScreenCopy.calculated)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(durability)
                if let project = memory.projectID.flatMap({ store.project($0) }) {
                    Text(MemoryScreenCopy.fromProject(project.name))
                }
                if memory.sensitiveConsent == true {
                    HStack(spacing: 6) {
                        InterfaceIconView(icon: .locked, size: InterfaceIconSize.mark)
                        Text(MemoryScreenCopy.sensitive)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var editFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let citedRevision, evidence.first?.revision != citedRevision, !evidence.isEmpty {
                Text(MemoryScreenCopy.changedSinceAnswer)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            TextField(MemoryScreenCopy.name, text: $title).textFieldStyle(.roundedBorder)
                .accessibilityLabel(MemoryScreenCopy.name)
            TextField(MemoryScreenCopy.summary, text: $summary).textFieldStyle(.roundedBorder)
                .accessibilityLabel(MemoryScreenCopy.summary)
            Text(MemoryScreenCopy.details).font(.system(size: 12, weight: .semibold))
            TextEditor(text: $details).font(.system(size: 13)).frame(minHeight: 180)
                .padding(6).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel(MemoryScreenCopy.details)
                .accessibilityHint(MemoryScreenCopy.detailsHint)
        }
    }

    private func stopEditing() {
        title = memory.title
        summary = memory.summary
        details = memory.details.joined(separator: "\n")
        saveError = nil
        editing = false
    }

    private func evidenceRow(_ item: NativeMemoryEvidence, current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(current ? MemoryScreenCopy.current : MemoryScreenCopy.earlierVersion)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(current ? Theme.accent : Theme.textSecondary)
                Text(item.record.updatedAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                if item.revision == citedRevision {
                    Text(MemoryScreenCopy.usedInAnswer).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
                }
            }
            .accessibilityElement(children: .combine)
            MemoryLineView(text: item.record.summary, size: 12).fontWeight(.medium)
            ForEach(item.domainSources) { source in
                VStack(alignment: .leading, spacing: 3) {
                    if source.superseded {
                        Label {
                            Text(source.supersededAt.map { MemoryScreenCopy.supersededOn($0.formatted(date: .abbreviated, time: .omitted)) } ?? MemoryScreenCopy.superseded)
                        } icon: { InterfaceIconView(icon: .undo, size: InterfaceIconSize.small) }
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }
                    Text(source.text).font(.system(size: 12)).textSelection(.enabled)
                        .foregroundStyle(source.superseded ? Theme.textSecondary : Theme.textPrimary)
                    Button(MemoryScreenCopy.openSourceConversation) {
                        store.openMemorySource(conversationID: source.source.conversationID, messageID: source.source.messageID)
                        dismiss()
                    }
                        .accessibilityLabel(MemoryScreenCopy.openSourceConversation(for: String(source.text.prefix(60))))
                }
            }
            if item.domainSources.isEmpty {
                if let text = item.sourceText {
                    Text(text).font(.system(size: 12)).textSelection(.enabled)
                    if let conversation = item.record.sourceConversationID {
                        Button(MemoryScreenCopy.openSourceMessage) {
                            store.openMemorySource(conversationID: conversation, messageID: item.record.sourceMessageID, expectedText: text)
                            dismiss()
                        }
                        .accessibilityLabel(current ? MemoryScreenCopy.openSourceMessage : MemoryScreenCopy.openSourceMessageEarlier)
                    }
                } else {
                    Text(item.record.sourceConversationID == nil ? MemoryScreenCopy.savedInMemory : MemoryScreenCopy.sourceUnavailable)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }
}

struct NativeMemoryShotSurface: View {
    let variant: String
    private let rows = NativeMemoryRecord.shotLibrary
    private let now = Date(timeIntervalSince1970: 1_785_600_000 + 3 * 86_400)

    private static let sampleRequest = "Remember that I prefer morning meetings"
    private static let sampleName = "Response style"

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack { TandemMark(size: 20); Text("Tandem").font(.system(size: 15, weight: .semibold)) }
                ForEach(SidebarDestination.primary + SidebarDestination.secondary) { destination in
                    Label { Text(destination.title) } icon: { InterfaceIconView(icon: destination.glyph, size: InterfaceIconSize.regular) }
                        .foregroundStyle(destination == .memory ? Theme.accent : Theme.textPrimary)
                }
                Spacer()
            }
            .padding(18).frame(width: 238).frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.sidebar)
            Rectangle().fill(Theme.hairline).frame(width: 1)
            ZStack {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    switches
                    if let line = stateLine {
                        Text(line).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }
                    if ["memory-review", "memory-duplicate", "memory-expiry"].contains(variant) { reviewEntry }
                    library
                    Spacer()
                    changeBox
                }
                .padding(26)
                .blur(radius: overlayVariant ? 1.5 : 0)
                if overlayVariant { Color.black.opacity(0.34) }
                overlay
            }
            .background(Theme.bg)
        }
        .foregroundStyle(Theme.textPrimary)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(MemoryScreenCopy.title).font(.system(size: 25, weight: .bold))
            Spacer()
            HStack(spacing: 6) {
                InterfaceIconView(icon: .search, size: InterfaceIconSize.mark)
                Text(MemoryScreenCopy.search).font(.system(size: 11))
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .frame(width: 180, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.hairline))
            InterfaceIconView(icon: .more, size: InterfaceIconSize.small).foregroundStyle(Theme.textSecondary)
        }
    }

    private var switches: some View {
        let items: [(String, String, Bool)] = [
            (MemorySettingsCopy.useMemory, MemoryScreenCopy.useMemoryDetail, variant != "memory-off"),
            (MemorySettingsCopy.searchPastChats, MemoryScreenCopy.searchPastChatsDetail, true),
            (MemorySettingsCopy.suggest, MemoryScreenCopy.chatSuggestionsDetail, true),
        ]
        return VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider().overlay(Theme.hairline) }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.0).font(.system(size: 12))
                        Text(item.1).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Toggle(item.0, isOn: .constant(item.2)).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                .padding(.vertical, 8)
            }
        }
    }

    private var stateLine: String? {
        switch variant {
        case "memory-off": return MemoryScreenCopy.offDetail
        case "memory-setup": return MemoryScreenCopy.setupDetail
        case "memory-unavailable": return MemoryScreenCopy.unreachable + " " + MemoryScreenCopy.chatStillWorks
        default: return nil
        }
    }

    private var reviewEntry: some View {
        HStack {
            Text(MemoryScreenCopy.changesToReview(variant == "memory-review" ? 3 : 1)).font(.system(size: 12, weight: .medium))
            Spacer()
            Text(MemoryScreenCopy.review).font(.system(size: 11)).foregroundStyle(Theme.accent)
            InterfaceIconView(icon: .next, size: InterfaceIconSize.badge).foregroundStyle(Theme.textSecondary)
        }
        .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline))
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(NativeMemoryGroup.allCases) { group in
                let items = rows.filter { $0.libraryGroup == group }
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6) {
                            InterfaceIconView(icon: .expand, size: InterfaceIconSize.badge).foregroundStyle(Theme.textSecondary)
                            Text(MemoryScreenCopy.groupName(group)).font(.system(size: 13, weight: .semibold))
                        }
                        .padding(.bottom, 6)
                        Divider().overlay(Theme.hairline)
                        ForEach(items) { memory in
                            HStack(spacing: 12) {
                                Text(memory.title).font(.system(size: 11)).lineLimit(1).frame(width: 150, alignment: .leading)
                                Text(memory.summary).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                                    .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                                Text(MemoryListModel.changed(memory.updatedAt, now: now)).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                                Text(MemoryScreenCopy.view).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                                Text(MemoryScreenCopy.edit).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                                Text(MemoryScreenCopy.forget).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                            }
                            .padding(.vertical, 7)
                            Divider().overlay(Theme.hairline)
                        }
                    }
                }
            }
        }
    }

    private var changeBox: some View {
        HStack {
            Text(variant == "memory-change" ? Self.sampleRequest : MemoryScreenCopy.changePlaceholder(name: nil))
                .font(.system(size: 11))
                .foregroundStyle(variant == "memory-change" ? Theme.textPrimary : Theme.textSecondary)
            Spacer()
            InterfaceIconView(icon: .send, size: InterfaceIconSize.mark)
                .foregroundStyle(Theme.onAccent)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Theme.accent))
        }
        .padding(.leading, 14).padding(.trailing, 5).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.hairline))
    }

    private var overlayVariant: Bool {
        ["memory-detail", "memory-clear"].contains(variant)
    }

    @ViewBuilder private var overlay: some View {
        switch variant {
        case "memory-detail":
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(Self.sampleName).font(.system(size: 18, weight: .semibold))
                    Spacer()
                    Text(MemoryScreenCopy.edit).foregroundStyle(Theme.accent)
                    Text(MemoryScreenCopy.done).foregroundStyle(Theme.accent)
                }
                Text("Prefers direct practical answers").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                Text(MemoryScreenCopy.details).font(.system(size: 11, weight: .semibold))
                Text("Prefers direct practical answers with clear tradeoffs")
                    .font(.system(size: 12)).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
                Text(MemoryScreenCopy.keptUntilRemoved).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                HStack {
                    Text(MemoryScreenCopy.openSourceConversation).font(.system(size: 10)).foregroundStyle(Theme.accent)
                    Spacer()
                    Text(MemoryScreenCopy.forget).foregroundStyle(.red)
                }
            }.padding(22).frame(width: 560).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        case "memory-clear":
            VStack(alignment: .leading, spacing: 14) {
                Text(MemoryScreenCopy.clearQuestion).font(.system(size: 18, weight: .semibold))
                Text(MemoryScreenCopy.clearMessage)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                HStack { Spacer(); Text(MemoryScreenCopy.cancel); Text(MemoryScreenCopy.clearApproved).foregroundStyle(.red) }
            }.padding(22).frame(width: 500).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        default: EmptyView()
        }
    }
}

struct MemoryRecallTraceView: View {
    let trace: NativeMemoryRetrievalTrace
    let memoryID: String
    @State private var expanded = false

    private var lines: [String] {
        trace.entry(for: memoryID).map { entry in
            "\(entry.source): rank \(entry.rank), score \(String(format: "%.3f", entry.score))"
        } + [trace.rerankNote]
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.top, 4)
        } label: {
            Label { Text(MemoryScreenCopy.whyUsed) } icon: { InterfaceIconView(icon: .search, size: InterfaceIconSize.small) }
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }
}
