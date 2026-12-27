import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var config: ConfigStore
    @State private var showingSearch = false
    @State private var searchProject: ProjectRecord?
    @State private var searchDocumentID: String?
    @State private var showingShortcuts = false
    @Environment(\.openWindow) private var openWindow
    @AppStorage("sidebarCollapsed", store: AppLocations.preferences) private var sidebarCollapsed = false
    @StateObject private var downloadNotices = DocumentDownloadNotices()
    @State private var windowWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 1200
    @State private var fullScreen = false
    @State private var history = WindowHistory()
    @State private var companionProfile = CompanionProfileState(launchedAt: Date())
    @State private var revealPane = UUID()
    @Environment(\.controlActiveState) private var activeState

    private func select(_ item: AppSection) {
        switch item {
        case .companion: store.openCompanionThread()
        case .chat: store.openChats()
        case .memory: store.section = .memory
        case .scheduled: store.openScheduledTable()
        case .projects, .artifacts, .tasks, .integrations: store.section = item
        }
    }

    private func perform(_ command: MacCommand) {
        switch command {
        case .newChat: store.newConversation()
        case .newWindow: openWindow(id: "main")
        case .search: showingSearch = true
        case .sidebar: sidebarCollapsed.toggle()
        case .back: step(forward: false)
        case .forward: step(forward: true)
        case .companion: select(.companion)
        case .tasks:
            select(.tasks)
            store.tasksOpened()
        case .library: select(.artifacts)
        case .scheduled: select(.scheduled)
        case .plugins: select(.integrations)
        case .shortcuts: showingShortcuts = true
        }
    }

    private var currentStop: WindowHistory.Stop {
        WindowHistory.Stop(section: store.section, conversationID: store.selectedID,
                           scheduleID: store.selectedScheduleID)
    }

    private func step(forward: Bool) {
        let conversations = Set(store.conversations.map(\.id))
        let schedules = Set(store.schedules.map(\.id))
        guard let stop = history.step(forward: forward, exists: {
            ($0.conversationID.map(conversations.contains) ?? true) && ($0.scheduleID.map(schedules.contains) ?? true)
        }) else { return }
        if stop.section == .chat, let id = stop.conversationID {
            store.select(id)
        } else if stop.section == .scheduled {
            store.section = .scheduled
            if let id = stop.scheduleID { store.openSchedule(id) } else { store.selectedScheduleID = nil }
        } else {
            select(stop.section)
        }
    }

    var body: some View {
        let document = shownDocument
        let paneWidth = documentWidth
        let documentFills = document != nil && paneWidth == nil
        return HStack(spacing: 0) {
            TandemSidebar(collapsed: $sidebarCollapsed, onSelect: select, onSearch: { showingSearch = true })
            Rectangle().fill(Theme.hairline).frame(width: 1).padding(.top, WindowStripMetrics.height)
            HStack(spacing: 0) {
                Group {
                    switch store.section {
                    case .companion:
                        CompanionProfileLayout(state: $companionProfile, shown: companionThread) { ChatPane(companion: true) }
                    case .chat:
                        ChatPane(companion: false)
                            .conversationHeader { ConversationTopBar(conversation: store.selected) }
                    case .memory: MemoryView()
                    case .scheduled: ScheduledMain()
                    case .tasks: TasksMain()
                    case .artifacts: ArtifactsView(searchDocumentID: $searchDocumentID)
                    case .projects: ProjectsView()
                    case .integrations: IntegrationsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(WindowStripPane(conversation: chatSection || store.section == .scheduled || store.section == .tasks))
                .environment(\.conversationSidebar, ConversationSidebarControl(collapsed: !sidebarWide, fullScreen: fullScreen) { sidebarCollapsed.toggle() })
                .disabled(documentFills)
                .environment(\.companionHostVisibleOverride, documentFills ? false : nil)
                .accessibilityHidden(documentFills)
                .overlay {
                    if documentFills, let document {
                        WorkDocumentPane(document: document, fills: true, opened: store.openWorkDocument, onClose: store.closeWorkDocument,
                                         notices: downloadNotices, editing: store.documentEditing(document))
                    }
                }
                if let document, let width = paneWidth {
                    Divider()
                    WorkDocumentPane(document: document, opened: store.openWorkDocument, onClose: store.closeWorkDocument,
                                     notices: downloadNotices, editing: store.documentEditing(document)).frame(width: width)
                } else if document != nil {
                    EmptyView()
                } else if store.showCanvas, chatSection {
                    Divider()
                    CanvasPanel().frame(width: 480)
                } else if chatSection, !companionThread, ConversationPresence.showsWorkPanel(
                    references: store.nativeTaskReferences, conversationID: store.selectedID,
                    wide: wideEnoughForWork, canvasOpen: store.showCanvas) {
                    OngoingWorkPanel(conversationID: store.selectedID, onSelect: { store.revealOngoingWork($0, from: revealPane) })
                        .frame(width: OngoingWorkMetrics.panelWidth)
                }
            }
            .background(Theme.ink)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        }
        .environment(\.revealPane, revealPane)
        .focusedSceneValue(\.macWindowActions, MacWindowActions(collapsed: sidebarCollapsed, canGoBack: history.canGoBack,
                                                               canGoForward: history.canGoForward, perform: perform))
        .sheet(isPresented: $showingShortcuts) { MacShortcutList(quickAsk: config.companionActiveShortcut) }
        .sheet(isPresented: $showingSearch) {
            UnifiedSearchPanel { result in
                if store.openSearchResult(result, from: revealPane, document: { searchDocumentID = $0 }) {
                    showingSearch = false
                    if case .project(let id) = result { searchProject = store.project(id) }
                }
            }
        }
        .sheet(item: $searchProject) { ProjectEditor(project: $0) }
        .onAppear {
            store.closedWindows.remove(revealPane)
            if activeState == .key || store.activeWindow == nil { store.activeWindow = revealPane }
        }
        .onChange(of: activeState) { _, state in
            if state == .key { store.activeWindow = revealPane }
        }
        .onDisappear {
            store.releaseReveal(from: revealPane)
            store.releaseWorkDocument(from: revealPane)
        }
        .modifier(WindowStripChrome(sidebarWide: sidebarWide, collapsed: sidebarCollapsed, fullScreen: fullScreen,
                                    canGoBack: history.canGoBack, canGoForward: history.canGoForward,
                                    back: { step(forward: false) }, forward: { step(forward: true) }) { sidebarCollapsed.toggle() })
        .onChange(of: currentStop, initial: true) { _, stop in history.visit(stop) }
        .background(WindowButtonsPlacer(fullScreen: $fullScreen))
        .ignoresSafeArea(.container, edges: .top)
        .task { await store.connect() }
        .onChange(of: store.grantConsentTick) { _, _ in config.enableFileTools() }
        .modifier(CompanionAttentionWindow())
        .modifier(MessageActionsHost())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .onChange(of: companionThread) { _, showing in
            if !showing { companionProfile.close(now: Date()) }
        }
        .onChange(of: store.showCanvas) { _, open in
            if open { companionProfile.close(now: Date()) }
        }
        .onChange(of: companionProfile.sideOpen) { _, open in
            if open, store.showCanvas { store.closeCanvas() }
            if open, store.shownWorkDocument(in: revealPane) != nil { store.closeWorkDocument() }
        }
        .onChange(of: store.shownWorkDocument(in: revealPane)?.id) { _, shown in
            if shown != nil { companionProfile.close(now: Date()) }
        }
        .environment(\.inspectMemorySource, { store.inspectMemoryCitation($0) })
        .environment(\.inspectPassageSource, { store.inspectPassage($0) })
        .sheet(item: $store.workflowContinuation) { pending in
            WorkflowPicker(conversation: pending.conversation, continuing: pending)
        }
        .sheet(item: $store.inspectedPassage) { PassageSheet(inspection: $0).environmentObject(store) }
        .sheet(item: $store.inspectedMemory) { MemoryDetailView(memory: $0, citedRevision: store.inspectedMemoryRevision, trace: store.inspectedMemoryTrace) }
        .sheet(isPresented: $config.showOnboarding) { OnboardingSheet() }
        .confirmationDialog(
            deletionTitle,
            isPresented: Binding(
                get: { store.pendingConversationDeletion != nil },
                set: { if !$0 { store.cancelDeleteConversation() } }),
            titleVisibility: .visible,
            presenting: store.pendingConversationDeletion
        ) { _ in
            Button("Keep artifacts") { store.confirmDeleteConversation(.keep) }
            Button("Delete artifacts too", role: .destructive) { store.confirmDeleteConversation(.delete) }
            Button("Cancel", role: .cancel) { store.cancelDeleteConversation() }
        } message: { pending in
            Text(Self.deletionMessage(pending.artifactCount))
        }
    }

    private var chatSection: Bool { store.section == .chat || store.section == .companion }
    private var sidebarWide: Bool { !sidebarCollapsed }
    private var companionThread: Bool {
        CompanionProfileState.available(section: store.section, companionThread: store.isCompanionThread(store.selectedID))
    }
    private var wideEnoughForWork: Bool { windowWidth >= OngoingWorkMetrics.minimumWindowWidth }
    private var shownDocument: WorkDocument? { chatSection ? store.shownWorkDocument(in: revealPane) : nil }
    private var documentWidth: CGFloat? { WorkDocumentMetrics.paneWidth(available: contentWidth) }

    private var deletionTitle: String {
        "Delete \u{201C}\(store.pendingConversationDeletion?.title ?? "chat")\u{201D}?"
    }

    static func deletionMessage(_ count: Int) -> String {
        let noun = count == 1 ? "an artifact" : "\(count) artifacts"
        let pronoun = count == 1 ? "it" : "them"
        return "This chat produced \(noun). You can keep \(pronoun) in Library or delete \(pronoun) with the chat."
    }
}

struct SidebarRow: View {
    @EnvironmentObject var store: ChatStore
    let convo: Conversation
    var onPin: () -> Void = {}
    var onRename: (String) -> Void = { _ in }
    var onMemoryExclusion: () -> Void = {}
    var onDelete: () -> Void = {}
    var revealsOptions = false
    var optionsBeside = false
    var hovered: Bool? = nil
    @State private var pointerOver = false
    @State private var renaming = false
    @State private var renameText = ""
    @State private var editingInstructions = false

    static func optionsLabel(_ title: String) -> String { "Options for \(title)" }

    @ViewBuilder
    static func items(_ convo: Conversation, store: ChatStore, rename: @escaping () -> Void, instructions: @escaping () -> Void,
                      onPin: @escaping () -> Void, onMemoryExclusion: @escaping () -> Void, onDelete: @escaping () -> Void) -> some View {
        Button("Rename", action: rename)
        Button(convo.pinned ? "Unpin" : "Pin", action: onPin)
        Button("Instructions…", action: instructions)
        if !store.projects.isEmpty {
            Menu("Move to project") {
                ForEach(store.projects) { project in
                    Toggle(project.name, isOn: Binding(get: { convo.projectID == project.id },
                                                       set: { _ in store.moveConversation(convo.id, toProject: project.id) }))
                }
            }
        }
        if convo.projectID != nil {
            Button("Remove from project") { store.moveConversation(convo.id, toProject: nil) }
        }
        Button(
            convo.memoryExcluded ? "Allow memory suggestions" : "Exclude from memory suggestions",
            action: onMemoryExclusion)
        Button("Delete", role: .destructive, action: onDelete)
    }

    static func moreIcon(shown: Bool) -> some View {
        InterfaceIconView(icon: .more, size: InterfaceIconSize.small)
            .foregroundStyle(Theme.textSecondary).frame(width: 22, height: 18).contentShape(Rectangle())
            .opacity(shown ? 1 : 0)
            .accessibilityHidden(false)
    }

    private var hovering: Bool { hovered ?? pointerOver }

    private func beginRename() {
        renameText = convo.title
        renaming = true
    }

    private var menuItems: some View {
        Self.items(convo, store: store, rename: beginRename, instructions: { editingInstructions = true },
                   onPin: onPin, onMemoryExclusion: onMemoryExclusion, onDelete: onDelete)
    }

    var body: some View {
        SidebarChatRowLabel(title: convo.title) {
            if hovering && optionsBeside {
                Self.moreIcon(shown: false).accessibilityHidden(true)
            } else if hovering || revealsOptions {
                Menu { menuItems } label: { Self.moreIcon(shown: true) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("Chat options").accessibilityLabel(Self.optionsLabel(convo.title))
            } else if convo.pinned {
                InterfaceIconView(icon: .pin, size: InterfaceIconSize.mark)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .onHover { pointerOver = $0 }
        .contextMenu { menuItems }
        .alert("Rename chat", isPresented: $renaming) {
            TextField("Title", text: $renameText)
            Button("Rename") { onRename(renameText) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $editingInstructions) {
            ConversationInstructionsEditor(conversation: convo)
        }
    }
}

struct SidebarRowOptions: View {
    @EnvironmentObject var store: ChatStore
    let convo: Conversation
    var shown = false
    var onPin: () -> Void = {}
    var onRename: (String) -> Void = { _ in }
    var onMemoryExclusion: () -> Void = {}
    var onDelete: () -> Void = {}
    @State private var renaming = false
    @State private var renameText = ""
    @State private var editingInstructions = false

    var body: some View {
        Menu {
            SidebarRow.items(convo, store: store, rename: { renameText = convo.title; renaming = true },
                             instructions: { editingInstructions = true },
                             onPin: onPin, onMemoryExclusion: onMemoryExclusion, onDelete: onDelete)
        } label: { SidebarRow.moreIcon(shown: shown) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Chat options").accessibilityLabel(SidebarRow.optionsLabel(convo.title))
        .alert("Rename chat", isPresented: $renaming) {
            TextField("Title", text: $renameText)
            Button("Rename") { onRename(renameText) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $editingInstructions) {
            ConversationInstructionsEditor(conversation: convo)
        }
    }
}

struct SidebarChatEntry: View {
    @EnvironmentObject var store: ChatStore
    let convo: Conversation
    let selected: Bool
    @State private var overRow: Bool
    @State private var overOptions = false

    init(convo: Conversation, selected: Bool, hovering: Bool = false) {
        self.convo = convo
        self.selected = selected
        _overRow = State(initialValue: hovering)
    }

    private var hovering: Bool { overRow || overOptions }

    var body: some View {
        let id = convo.id
        Button { store.select(id) } label: {
            SidebarRow(convo: convo, onPin: { store.togglePin(id) },
                       onRename: { store.renameConversation(id, title: $0) },
                       onMemoryExclusion: { store.toggleMemoryExclusion(id) },
                       onDelete: { store.deleteConversation(id) }, optionsBeside: true, hovered: hovering)
        }
        .buttonStyle(SidebarRowStyle(selected: selected))
        .accessibilityLabel(convo.title).accessibilityAddTraits(selected ? [.isSelected] : [])
        .onHover { overRow = $0 }
        .overlay(alignment: .trailing) {
            SidebarRowOptions(convo: convo, shown: hovering, onPin: { store.togglePin(id) },
                              onRename: { store.renameConversation(id, title: $0) },
                              onMemoryExclusion: { store.toggleMemoryExclusion(id) },
                              onDelete: { store.deleteConversation(id) })
                .padding(.trailing, SidebarMetrics.inset)
                .allowsHitTesting(hovering)
                .onHover { overOptions = $0 }
        }
    }
}

// MARK: - Chat pane

@MainActor
enum TranscriptRevealTiming {
    static var delay: Duration = .milliseconds(80)
    static var hold: Duration = .milliseconds(300)
}

struct ChatPane: View {
    var companion: Bool? = nil
    @Environment(\.conversationInset) private var headerInset
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var config: ConfigStore
    @Environment(\.isEnabled) private var enabled
    private var conversation: Conversation? {
        if store.section == .companion { return store.conversations.first { $0.id == store.companionThreadID } }
        return store.selected
    }
    @State private var highlightedMessageID: UUID?
    @State private var highlightVisible = false
    @State private var openedWorkReport: NativeResearchArtifact?
    @State private var revealTask: Task<Void, Never>?
    @State private var revealConversationID: String?
    @StateObject private var transcriptContinuity = CompanionTranscriptContinuity()
    @State private var followBox = TranscriptFollowBox()
    @State private var showsJump = false
    @State private var unseenReplies = 0
    @State private var firstUnseenReply: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.revealPane) private var revealPane

    private func cancelTaskReveal() {
        revealTask?.cancel()
        revealTask = nil
        revealConversationID = nil
        store.highlightedTaskID = nil
    }

    @discardableResult
    private func follow(_ conversationID: String, _ change: (inout TranscriptFollow) -> Void = { _ in }) -> TranscriptFollow {
        followBox.state.scope(conversationID, sends: store.composerSend.count)
        change(&followBox.state)
        if showsJump != followBox.state.showsJump { showsJump = followBox.state.showsJump }
        let waiting = followBox.state.unseenReplies(followBox.replies)
        if unseenReplies != waiting.count {
            if unseenReplies == 0, !waiting.isEmpty {
                AccessibilityNotification.Announcement(NewReplyMarker.title(waiting.count)).post()
            }
            unseenReplies = waiting.count
        }
        if firstUnseenReply != waiting.first { firstUnseenReply = waiting.first }
        return followBox.state
    }

    private func trackedTranscript(_ convo: Conversation, _ proxy: ScrollViewProxy) -> some View {
        transcriptRows(convo)
        .onScrollPhaseChange { _, phase in
            transcriptContinuity.scrollPhaseChanged(phase)
            follow(convo.id) { $0.scrollPhase(reader: phase == .tracking || phase == .interacting || phase == .decelerating) }
        }
        .onScrollGeometryChange(for: TranscriptGeometry.self) { geometry in
            TranscriptGeometry(offset: geometry.contentOffset.y, contentHeight: geometry.contentSize.height,
                               containerHeight: geometry.containerSize.height)
        } action: { _, next in
            let before = follow(convo.id)
            var catchUp = false
            let after = follow(convo.id) { catchUp = $0.geometry(next) }
            if store.isCompanionThread(convo.id) {
                if after.atLatest != before.atLatest {
                    transcriptContinuity.observe(nearBottom: after.atLatest, conversationID: convo.id)
                }
                if after.following != before.following {
                    transcriptContinuity.follows(after.following, conversationID: convo.id)
                }
            }
            if catchUp {
                let id = convo.id
                Task { @MainActor in
                    guard store.selectedID == id, follow(id).following else { return }
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
        .onScrollTargetVisibilityChange(idType: UUID.self, threshold: 0) { visible in
            if store.isCompanionThread(convo.id) {
                transcriptContinuity.observe(visible: visible, ordered: convo.messages.map(\.id), conversationID: convo.id)
            }
        }
    }

    private func followedTranscript(_ convo: Conversation, _ proxy: ScrollViewProxy) -> some View {
        trackedTranscript(convo, proxy)
        .onChange(of: answeredReplies(convo)) { (_: [UUID], replies: [UUID]) in
            noteSeen(convo)
            noteReplies(convo.id, replies)
        }
        .onChange(of: convo.messages.last?.text ?? "") {
            if follow(convo.id).following { proxy.scrollTo("bottom", anchor: .bottom) }
        }
        .onChange(of: convo.messages.count) {
            noteSeen(convo)
            followSend(convo.id)
            guard follow(convo.id).following else { return }
            if store.isCompanionThread(convo.id) || reduceMotion {
                proxy.scrollTo("bottom", anchor: .bottom)
            } else {
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .onChange(of: store.composerSend) {
            followSend(convo.id)
            if store.composerSend.conversationID == convo.id { proxy.scrollTo("bottom", anchor: .bottom) }
        }
        .onChange(of: store.pendingHighlightMessageID) {
            if store.pendingHighlightMessageID != nil { follow(convo.id) { $0.hold() } }
            revealPendingSource(proxy)
        }
        .onChange(of: store.pendingTaskReveal) {
            if store.pendingTaskReveal != nil { follow(convo.id) { $0.hold() } }
            revealPendingTask(proxy)
        }
        .onChange(of: store.revealRequest) {
            revealPendingSource(proxy)
            revealPendingTask(proxy)
        }
    }

    private func transcriptRows(_ convo: Conversation) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                let visible = store.transcriptMessages(convo)
                let summaryAnchor = store.summaryAnchor(in: convo, visible: visible)
                ForEach(visible) { msg in
                    let confirmation = store.turnConfirmations[msg.id]
                    let confirmationToken = store.turnConfirmationTokens[msg.id]
                    let restored = confirmation == nil ? store.restoredDocumentQuestions[msg.id] : nil
                    MessageRow(message: msg, nativeActions: true,
                               onAnswer: { id, sel, other in store.submitAsk(messageID: id, selections: sel, other: other) },
                               onOpenArtifact: { store.openArtifact($0) },
                               attachmentStore: store.attachmentStore,
                               pendingConfirmation: confirmation ?? restored,
                               onToolDecision: { decision, confirmed in
                                   if restored != nil { return store.answerRestoredDocumentQuestion(msg.id, decision: decision) }
                                   store.resolveTurnConfirmation(msg.id, decision: decision,
                                       requestID: confirmation?.id, token: confirmationToken, confirmed: confirmed)
                               },
                               onToolPicked: { free in
                                   store.resolveTurnConfirmation(msg.id, decision: .allowWhen,
                                       requestID: confirmation?.id, token: confirmationToken, free: free)
                               },
                               onRuleOffer: { blockID, answer, confirmed in
                                   store.answerRuleOffer(answer, messageID: msg.id, blockID: blockID, config: config, confirmed: confirmed)
                               },
                               companionThread: store.isCompanionThread(convo.id))
                        .companionTarget(msg.delivery?.isResult == true ? .message(msg.id) : nil)
                        .sendArrival(msg.id, send: store.composerSend)
                        .modifier(TranscriptHighlight(active: highlightedMessageID == msg.id && highlightVisible, messageID: msg.id))
                        .id(msg.id)
                    if msg.role == .user, let marker = store.preferenceMarker(for: msg, in: convo.id) {
                        TranscriptMarkerRow(marker: marker)
                            .id("\(msg.id.uuidString)-marker")
                    }
                    if msg.id == summaryAnchor, let checkpoint = store.chatCheckpoint(convo.id) {
                        ChatSummaryMarkerRow(checkpoint: checkpoint)
                            .id("\(msg.id.uuidString)-summary")
                    }
                }
                if !store.isCompanionThread(convo.id), let loss = store.historyLosses[convo.id], !loss.reviewed {
                    HistoryLossRow { store.reviewHistory(convo.id) }
                }
                if let status = store.summaryStatus(convo.id) {
                    ChatSummaryStatusRow(text: status.text, working: status.working)
                }
                Color.clear.frame(height: 1).id("bottom")
            }
            .scrollTargetLayout()
            .environment(\.scheduleChat, convo.originType == ChatStore.scheduleOriginType)
            .padding(.horizontal, 28)
            .padding(.top, showsNotice ? 22 : ConversationTopBarMetrics.transcriptTop)
            .padding(.bottom, 26)
            .frame(maxWidth: ConversationMetrics.columnWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func transcriptControl(_ conversationID: String, _ proxy: ScrollViewProxy) -> some View {
        if unseenReplies > 0, let target = firstUnseenReply {
            NewReplyMarker(count: unseenReplies) { jumpToReply(conversationID, target, proxy) }
                .padding(.bottom, 8)
                .transition(reduceMotion ? .identity : .opacity)
        } else if showsJump {
            JumpToLatestButton { jumpToLatest(conversationID, proxy) }
                .padding(.bottom, 8)
                .transition(reduceMotion ? .identity : .opacity)
        }
    }

    private func jumpToReply(_ conversationID: String, _ target: UUID, _ proxy: ScrollViewProxy) {
        follow(conversationID) { $0.jumpToReply() }
        if store.isCompanionThread(conversationID) { transcriptContinuity.follows(true, conversationID: conversationID) }
        if reduceMotion { proxy.scrollTo(target, anchor: .top) }
        else { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .top) } }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard store.selectedID == conversationID else { return }
            follow(conversationID) { $0.settled() }
        }
    }

    private func jumpToLatest(_ conversationID: String, _ proxy: ScrollViewProxy) {
        follow(conversationID) { $0.jumpToLatest() }
        if store.isCompanionThread(conversationID) { transcriptContinuity.follows(true, conversationID: conversationID) }
        if reduceMotion { proxy.scrollTo("bottom", anchor: .bottom) }
        else { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
    }

    private func answeredReplies(_ convo: Conversation) -> [UUID] {
        store.answeredReplies(convo)
    }

    private func noteSeen(_ convo: Conversation) {
        guard store.isCompanionThread(convo.id) else { return }
        transcriptContinuity.seen(newest: store.withoutRunLines(convo).last?.id, answered: answeredReplies(convo).count, conversationID: convo.id)
    }

    private func noteReplies(_ conversationID: String, _ replies: [UUID]) {
        let rows = conversation.map { store.withoutRunLines($0).map(\.id) } ?? []
        followBox.replies = replies
        follow(conversationID) { $0.replies(replies, rows: rows, covered: !enabled) }
    }

    private func followSend(_ conversationID: String) {
        follow(conversationID)
        guard store.composerSend.conversationID == conversationID else { return }
        var taken = false
        follow(conversationID) { taken = $0.sent(store.composerSend.count) }
        if taken, store.isCompanionThread(conversationID) { transcriptContinuity.follows(true, conversationID: conversationID) }
    }

    private func revealPendingTask(_ proxy: ScrollViewProxy) {
        guard showsItsSection, store.revealBelongs(to: revealPane), let taskID = store.pendingTaskReveal, let convo = conversation, !convo.messages.isEmpty,
              let reference = store.nativeTaskReferences.first(where: { $0.id.uuidString == taskID }),
              reference.origin.conversationID == convo.id else { return }
        let targetPane = store.revealPane
        store.pendingTaskReveal = nil
        guard let owner = OngoingWork.owningMessageID(taskID: taskID, fallback: reference.origin.assistantMessageID,
                                                      in: convo.messages) else { return }
        let artifact = OngoingWork.item(reference, newFlow: store.nativeTaskNewFlowIDs).artifact
        let origin = convo.id
        let generation = store.taskRevealGeneration
        cancelTaskReveal()
        revealConversationID = origin
        revealTask = Task { @MainActor in
            @MainActor func applies() -> Bool {
                OngoingWork.revealApplies(origin: origin, selectedConversationID: store.selectedID, generation: generation,
                                          latestGeneration: store.taskRevealGeneration, cancelled: Task.isCancelled)
            }
            try? await Task.sleep(for: .milliseconds(120))
            guard applies() else { return }
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(owner, anchor: .center) }
            store.highlightedTaskID = taskID
            var remaining = Duration.seconds(2)
            if let artifact {
                try? await Task.sleep(for: .milliseconds(350))
                guard applies() else { return }
                remaining -= .milliseconds(350)
                open(artifact, in: targetPane)
            }
            try? await Task.sleep(for: remaining)
            guard applies() else { return }
            if store.highlightedTaskID == taskID { store.highlightedTaskID = nil }
            revealTask = nil
            revealConversationID = nil
        }
    }

    private var paneArtifact: NativeResearchArtifact? {
        guard let open = store.openWorkDocument, open.conversationID == conversation?.id, open.pane == revealPane else { return nil }
        return open.artifact
    }

    private func open(_ artifact: NativeResearchArtifact, in targetPane: UUID?) {
        if artifact.isDocument {
            store.openWorkDocument(artifact, in: targetPane ?? store.windowInUse ?? revealPane)
        } else {
            openedWorkReport = artifact
        }
    }

    private func refreshCompanionOpening() {
        if store.section == .companion {
            store.prepareCompanionThread()
            if store.selectedID != store.companionThreadID { store.openCompanionThread() }
        } else if store.isCompanionThread(conversation?.id) {
            store.prepareCompanionOpening()
        }
    }

    private var showsItsSection: Bool { companion.map { $0 == (store.section == .companion) } ?? true }

    private func revealPendingSource(_ proxy: ScrollViewProxy) {
        guard showsItsSection, store.revealBelongs(to: revealPane), let id = store.pendingHighlightMessageID,
              conversation?.messages.contains(where: { $0.id == id }) == true else { return }
        let request = store.revealRequest
        Task { @MainActor in
            try? await Task.sleep(for: TranscriptRevealTiming.delay)
            guard showsItsSection, store.pendingHighlightMessageID == id, store.revealRequest == request,
                  store.revealBelongs(to: revealPane) else { return }
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
            let document = store.takePendingDocument(id, in: conversation?.messages ?? [])
            let targetPane = store.revealPane
            store.clearPendingHighlight(id)
            if let document { open(document, in: targetPane) }
            highlightedMessageID = id
            highlightVisible = true
            try? await Task.sleep(for: TranscriptRevealTiming.hold)
            withAnimation(.easeOut(duration: 1.8)) { highlightVisible = false }
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            if highlightedMessageID == id { highlightedMessageID = nil }
        }
    }

    private var showsNotice: Bool {
        if let notice = store.pendingSourceNotice, notice.conversationID == conversation?.id { return true }
        guard let convo = conversation, !convo.messages.isEmpty else { return false }
        return store.isCompanionThread(convo.id) ? store.companionThreadNotice != nil : store.focusedChatConfigurationError != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if let notice = store.pendingSourceNotice, notice.conversationID == conversation?.id {
                HStack(alignment: .top, spacing: 8) {
                    InterfaceIconView(icon: .info, size: InterfaceIconSize.regular).foregroundStyle(Theme.textSecondary)
                    Text(notice.message).font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button { store.dismissSourceNotice() } label: { InterfaceIconView(icon: .close, size: InterfaceIconSize.regular) }
                        .buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
                        .accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                .frame(maxWidth: ConversationMetrics.columnWidth)
                .padding(.horizontal, 28).padding(.top, ConversationTopBarMetrics.clearance)
                .accessibilityElement(children: .contain)
            }
            if let convo = conversation, !convo.messages.isEmpty, store.isCompanionThread(convo.id), let error = store.companionThreadNotice {
                HStack(alignment: .top, spacing: 8) {
                    InterfaceIconView(icon: .warning, size: InterfaceIconSize.regular).foregroundStyle(Theme.textSecondary)
                    CompanionLineText(line: error.line).font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if error.lead == CompanionErrorCopy.loadLead {
                        Button("Resume") { store.setDotState(.active) }
                            .font(.system(size: 12))
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                .frame(maxWidth: ConversationMetrics.columnWidth)
                .padding(.horizontal, 28)
                .padding(.top, store.pendingSourceNotice?.conversationID == conversation?.id ? 10 : ConversationTopBarMetrics.clearance)
                .accessibilityElement(children: .contain)
            }
            if let convo = conversation, !convo.messages.isEmpty, !store.isCompanionThread(convo.id), let error = store.focusedChatConfigurationError {
                ChatNotice(text: error)
                    .padding(.top, store.pendingSourceNotice?.conversationID == conversation?.id ? 10 : ConversationTopBarMetrics.clearance)
            }
            if let convo = conversation, !convo.messages.isEmpty {
                ScrollViewReader { proxy in
                    followedTranscript(convo, proxy)
                    .scrollClipDisabled(!showsNotice)
                    .padding(.top, showsNotice ? 0 : headerInset)
                    .clipped()
                    .overlay(alignment: .bottom) { transcriptControl(convo.id, proxy) }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: showsJump)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: unseenReplies)
                    .task(id: convo.id) {
                        store.refreshPreferenceMarkers(conversationID: convo.id)
                        let companion = store.isCompanionThread(convo.id)
                        let anchor = companion ? transcriptContinuity.begin(conversationID: convo.id, messages: convo.messages.map(\.id), answered: answeredReplies(convo).count) : nil
                        if !companion { transcriptContinuity.left() }
                        follow(convo.id) {
                            if anchor != nil || store.pendingHighlightMessageID != nil || store.pendingTaskReveal != nil
                                || store.pendingScrollMessageID != nil { $0.hold() }
                        }
                        noteReplies(convo.id, answeredReplies(convo))
                        let target = store.pendingScrollMessageID.flatMap { id in convo.messages.contains { $0.id == id } ? id : nil }
                        store.pendingScrollMessageID = nil
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        if let target { proxy.scrollTo(target, anchor: .top) }
                        else if let anchor { proxy.scrollTo(anchor, anchor: .top) }
                        else if follow(convo.id).following { proxy.scrollTo("bottom", anchor: .bottom) }
                        try? await Task.sleep(for: .milliseconds(100))
                        guard !Task.isCancelled else { return }
                        if companion { transcriptContinuity.finishRestoring(conversationID: convo.id) }
                        revealPendingSource(proxy)
                        revealPendingTask(proxy)
                    }
                    .modifier(WorkDocumentSheet(document: $openedWorkReport, inPane: paneArtifact))
                }
                ComposerField().padding(.horizontal, 28).padding(.bottom, 18).padding(.top, 6)
                    .frame(maxWidth: ConversationMetrics.columnWidth)
            } else if store.section == .companion || store.isCompanionThread(conversation?.id) {
                CompanionOpeningView(error: store.companionOpeningErrorLine,
                                     needsConnection: store.repository != nil && !store.pendingProfileAvailable,
                                     canRetry: store.repository != nil,
                                     resume: store.companionThreadNotice?.lead == CompanionErrorCopy.loadLead ? {
                                         store.setDotState(.active)
                                         store.openCompanionThread()
                                     } : nil) {
                    store.chatConfigurationError = nil
                    store.prepareCompanionThread()
                    store.openCompanionThread()
                }
                ComposerField().padding(.horizontal, 28).padding(.bottom, 18).padding(.top, 6)
                    .frame(maxWidth: ConversationMetrics.columnWidth)
            } else if let convo = conversation, convo.isPersisted, !store.isCompanionThread(convo.id) {
                ChatLoadingSkeleton()
                    .task(id: convo.id) { store.showUnloadedConversation(convo.id) }
                ComposerField().padding(.horizontal, 28).padding(.bottom, 18).padding(.top, 6)
                    .frame(maxWidth: ConversationMetrics.columnWidth)
            } else {
                EmptyChatView()
            }
        }
        .padding(.top, showsNotice || conversation?.messages.isEmpty != false ? headerInset : 0)
        .background(Theme.conversationBackground)
        .modifier(CompanionReactionReceiver(events: store.companionReactions, inThread: store.isCompanionThread(conversation?.id)))
        .onChange(of: conversation?.id) {
            follow(conversation?.id ?? "")
        }
        .onChange(of: store.selectedID) {
            if let revealConversationID, revealConversationID != store.selectedID { cancelTaskReveal() }
            refreshCompanionOpening()
        }
        .onAppear(perform: refreshCompanionOpening)
        .onChange(of: store.dotProfile) { refreshCompanionOpening() }
        .onChange(of: store.dotProfileLoaded) { refreshCompanionOpening() }
    }
}

private struct ChatLoadingSkeleton: View {
    @State private var moving = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if moving {
                Pulse(content: bars)
            } else {
                bars.opacity(LoadingMotion.pulseResting)
            }
        }
        .loadingMotion($moving)
    }

    private var bars: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) { bar(140); bar(nil); bar(360) }
            }
            Spacer()
        }
        .padding(.horizontal, 28).padding(.top, ConversationTopBarMetrics.transcriptTop).padding(.bottom, 26)
        .frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bar(_ w: CGFloat?) -> some View {
        RoundedRectangle(cornerRadius: 6).fill(Theme.surfaceHover).frame(height: 12)
            .frame(maxWidth: w ?? .infinity, alignment: .leading)
    }

    private struct Pulse<Content: View>: View {
        let content: Content
        @State private var low = false

        var body: some View {
            content
                .opacity(low ? LoadingMotion.pulseLow : LoadingMotion.pulseResting)
                .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { low = true } }
        }
    }
}

struct EmptyChatView: View {
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var config: ConfigStore

    private var project: ProjectRecord? { store.selectedID.flatMap(store.projectForConversation) }

    private var greeting: String {
        if project != nil { return "What should we work on?" }
        if store.isCompanionThread(store.selectedID) { return "What are we working on?" }
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 12 ? "morning" : (h < 18 ? "afternoon" : "evening")
        guard let name = config.ownerName else { return "Good \(part)" }
        return "Good \(part), \(name)"
    }

    private var starters: [String] {
        ["What's on today?"] + (NativeWeatherTools.isAvailable ? ["What's the weather?"] : []) + ["Research a topic for me"]
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 22) {
                HStack(spacing: 14) {
                    if project == nil {
                        ConversationFigureView(figure: ConversationPresence.greetingFigure(companionThread: store.isCompanionThread(store.selectedID)), size: 56)
                    }
                    Text(greeting).font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Theme.warmTextPrimary)
                }
                ComposerField()
                if let error = store.isCompanionThread(store.selectedID) ? store.chatConfigurationErrorLine : store.focusedChatConfigurationError.map(CompanionLine.literal) {
                    Label { CompanionLineText(line: error) } icon: { InterfaceIconView(icon: .warning, size: InterfaceIconSize.small) }
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                } else if store.isLive && project == nil {
                    if store.showFirstQuestion && store.draft.isEmpty && store.attachments.isEmpty && !store.isCompanionThread(store.selectedID) {
                        Button {
                            store.draft = FirstChatSetup.question
                            store.focusTick &+= 1
                        } label: {
                            StarterChipLabel(title: "What’s worth doing first?")
                        }
                        .buttonStyle(.plain)
                    } else {
                        FlowChips(items: starters) { s in store.draft = s; store.focusTick &+= 1 }
                    }
                } else if !store.isLive {
                    Button { config.showOnboarding = true } label: {
                        Label {
                            if store.isCompanionThread(store.selectedID) {
                                CompanionNamedText(template: "{name} isn't connected. Set up the connection")
                            } else {
                                Text("\(store.conversationAssistantLead) isn't connected. Set up the connection")
                            }
                        } icon: {
                            InterfaceIconView(icon: .connect, size: InterfaceIconSize.regular)
                        }
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(Theme.surface).clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 640)
            .padding(.horizontal, 28)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.conversationBackground)
    }
}

/// Wrapping row of tappable starter-prompt chips.
private struct FlowChips: View {
    let items: [String]
    let onTap: (String) -> Void
    var body: some View {
        HStack(spacing: 8) {
            ForEach(items, id: \.self) { s in
                Button { onTap(s) } label: { StarterChipLabel(title: s) }
                    .buttonStyle(.plain)
            }
        }
    }
}

struct StarterChipLabel: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 13)).foregroundStyle(Theme.warmTextPrimary)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Capsule().fill(Theme.cardFill))
            .overlay(Capsule().stroke(Theme.cardStroke, lineWidth: 1))
    }
}

enum ComposerControlKind {
    case plus, voice, dictate(active: Bool), send(active: Bool, generating: Bool), stop(enabled: Bool)
}

struct ComposerMentionList: View {
    let sections: [(ComposerMentionSection, [ComposerMentionItem])]
    let selection: Int
    let onHover: (Int) -> Void
    let onPick: (ComposerMentionItem) -> Void

    private var rows: [ComposerMentionItem] { sections.flatMap(\.1) }

    var body: some View {
        if rows.count > 8 {
            ScrollViewReader { proxy in
                ScrollView { list }
                    .frame(maxHeight: 300)
                    .onChange(of: selection) { _, index in
                        if let item = rows[safe: index] { proxy.scrollTo(item.id) }
                    }
            }
        } else {
            list
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(sections.enumerated()), id: \.offset) { sectionIndex, section in
                Text(section.0.rawValue).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, SidebarMetrics.inset).padding(.top, sectionIndex == 0 ? 2 : 10).padding(.bottom, 4)
                ForEach(section.1) { item in
                    let index = rows.firstIndex(of: item) ?? 0
                    Button { onPick(item) } label: {
                        HStack(spacing: SidebarMetrics.inset) {
                            InterfaceIconView(icon: item.icon, size: InterfaceIconSize.row)
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: SidebarMetrics.iconSlot, height: SidebarMetrics.iconSlot)
                            Text(item.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                            if !item.detail.isEmpty {
                                Text(item.detail).font(.system(size: 13)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, SidebarMetrics.inset)
                        .frame(height: SidebarMetrics.rowHeight)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: SidebarMetrics.radius, style: .continuous)
                            .fill(index == selection ? Theme.surfaceHover : .clear))
                        .contentShape(RoundedRectangle(cornerRadius: SidebarMetrics.radius, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .opacity(item.available ? 1 : 0.45)
                    .onHover { if $0 { onHover(index) } }
                    .id(item.id)
                    .accessibilityLabel(item.detail.isEmpty ? item.name : item.name + ", " + item.detail)
                }
            }
        }
        .padding(.bottom, 6)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

struct ComposerControlGlyph: View {
    let kind: ComposerControlKind
    static let size: CGFloat = 28
    static let plusSize: CGFloat = 30
    static let sendSize: CGFloat = 32

    private var fill: Color {
        switch kind {
        case .plus: Theme.assistantBubble
        case .voice: Theme.surfaceHover
        case .dictate(let active): active ? Theme.sage : Theme.surfaceHover
        case .send(let active, let generating): generating || active ? Theme.sage : Theme.sage.opacity(0.35)
        case .stop(let enabled): enabled ? Theme.sage : Theme.sage.opacity(0.35)
        }
    }

    private var tint: Color {
        switch kind {
        case .plus: Theme.warmTextSecondary
        case .voice: Theme.textSecondary
        case .dictate(let active): active ? Theme.onSage : Theme.textSecondary
        case .send, .stop: Theme.onSage
        }
    }

    private var diameter: CGFloat {
        switch kind {
        case .plus: Self.plusSize
        case .voice, .dictate: Self.size
        case .send, .stop: Self.sendSize
        }
    }

    private var iconSize: CGFloat {
        switch kind {
        case .plus: InterfaceIconSize.regular
        case .voice, .dictate: InterfaceIconSize.row
        case .send: InterfaceIconSize.rail
        case .stop: InterfaceIconSize.small
        }
    }

    var icon: InterfaceIcon {
        switch kind {
        case .plus: .add
        case .voice: .voice
        case .dictate(let active): active ? .dictating : .dictate
        case .send: .send
        case .stop: .stop
        }
    }

    var body: some View {
        InterfaceIconView(icon: icon, size: iconSize)
            .foregroundStyle(tint)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(fill))
            .frame(width: Self.sendSize, height: Self.sendSize)
            .contentShape(Rectangle())
    }
}

struct MessageRow: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.revealPane) private var revealPane
    @Environment(\.scheduledStepsShown) private var shownSteps
    @Environment(\.scheduleChat) private var scheduleChat
    let message: Message
    var nativeActions = true
    var onAnswer: ((UUID, [String], String) -> Void)? = nil
    var onOpenArtifact: ((Artifact) -> Void)? = nil
    var attachmentStore: NativeAttachmentStore? = nil
    var pendingConfirmation: NativeToolConfirmationRequest? = nil
    var onToolDecision: ((NativeCardChoiceKind, ServiceAllowConfirmed?) -> Void)? = nil
    var onToolPicked: (([String]) -> Void)? = nil
    var onRuleOffer: ((String, RuleOfferAnswer, ServiceAllowConfirmed?) -> Void)? = nil
    var companionThread = false

    private var drawn: Message {
        guard store.scheduleRunWorking(message) else { return message }
        var working = message
        working.state = .streaming
        return working
    }

    private var resultRanAt: Date? { store.scheduledResultStart(message) }

    private func cardRanAt(_ id: String) -> Date? {
        resultRanAt != nil && id.lowercased() == message.delivery?.referenceID.lowercased() ? nil : store.scheduleRunStart(id)
    }

    var body: some View {
        if ScheduledRunPrompt.draws(message, companionThread: companionThread) {
            ScheduledRunPrompt(message: message)
        } else if !companionThread || NativeTaskTranscript.showsCompanionMessage(message, awaitingDecision: pendingConfirmation != nil) {
        HStack(alignment: .top, spacing: 10) {
            if message.role == .assistant {
                if ConversationPresence.replyFigure(companionThread: companionThread) == .companion, !ReplyStatus.statusOnly(message) {
                    CompanionAvatar(size: ConversationMetrics.replyAvatarSize)
                        .environment(\.companionLiveState, .ready)
                        .padding(.top, 4)
                }
                VStack(alignment: .leading, spacing: 8) {
                    switch ScheduledRunHeader.kind(companionThread: companionThread, ranAt: resultRanAt,
                                                   worked: companionThread || !scheduleChat ? nil : store.scheduledResultWorked(message)) {
                    case .ran(let date): ScheduledRunTimeLine(date: date)
                    case .worked(let seconds):
                        ScheduledRunWorkedLine(seconds: seconds, steps: store.scheduledResultSteps(message), said: store.scheduledResultLines(message),
                                               icon: { store.scheduledStepIcon($0) },
                                               startsOpen: shownSteps > 0, listStartsOpen: shownSteps > 1)
                    case .none: EmptyView()
                    }
                    if scheduleChat, !companionThread {
                        ForEach(Array(store.scheduleRunWorkingLines(message).enumerated()), id: \.offset) { _, line in
                            ReplyWorkSaid(text: line)
                        }
                    }
                    let work = ReplyWorkModel.work(drawn, running: drawn.state == .streaming, references: store.nativeTaskReferences)
                    if let work {
                        ReplyWorkLine(work: work, icon: { store.scheduledStepIcon($0) }, startsOpen: shownSteps > 0, stepsStartOpen: shownSteps > 1,
                                      onStop: nativeActions && message.toolActivities.contains(where: \.isCancelableRun) ? { store.cancelToolRun(message.id) } : nil) {
                            ReplyWorkSaid(text: $0, companionThread: companionThread, sources: drawn.delivery == nil ? drawn.sources : [])
                        }
                    }
                    AssistantBody(message: work.map { ReplyWorkModel.saying($0.answer, in: drawn) } ?? drawn, section: .bubble, companionThread: companionThread, nativeActions: nativeActions, onAnswer: onAnswer, onOpenArtifact: onOpenArtifact,
                                  whole: work == nil ? nil : drawn, awaitingDecision: pendingConfirmation != nil)
                    if scheduleChat, !companionThread, let outcome = store.scheduledResultOutcome(message) {
                        Label { Text(outcome.title) } icon: { InterfaceIconView(icon: .warning, size: InterfaceIconSize.small) }
                            .font(.system(size: 11)).foregroundStyle(Theme.warmTextSecondary)
                    }
                    ForEach(NativeTaskTranscript.visibleActivities(in: message, companionThread: companionThread)) { activity in
                        if ImageReveal.drawn(activity) {
                            ImageRevealView(activity: activity, store: attachmentStore,
                                onCancel: nativeActions ? { store.cancelToolRun(message.id) } : nil)
                        }
                    }
                    if !companionThread, let pendingConfirmation {
                        NativeToolConfirmationBar(
                            request: pendingConfirmation,
                            prompt: NativeToolConfirmationBar.prompt(for: pendingConfirmation),
                            detail: NativeToolConfirmationBar.detail(for: pendingConfirmation, assistantName: CompanionSentence.placeholder),
                            actor: "Tandem",
                            onDecision: { onToolDecision?($0 ? .allowOnce : .decline, nil) },
                            onChoice: { onToolDecision?($0, $1) }, onPicked: onToolPicked)
                    }
                    if companionThread {
                        if let pendingConfirmation {
                            NativeToolConfirmationBar(request: pendingConfirmation,
                                prompt: NativeToolConfirmationBar.prompt(for: pendingConfirmation),
                                actor: CompanionSentence.placeholder,
                                onDecision: { onToolDecision?($0 ? .allowOnce : .decline, nil) },
                                onChoice: { onToolDecision?($0, $1) }, onPicked: onToolPicked,
                                companionThread: true)
                                .companionTarget(.message(message.id))
                        } else if let status = NativeTaskTranscript.companionStatus(in: message, awaitingDecision: false) {
                            HStack(spacing: 12) {
                                Text(status).font(.system(size: ConversationMetrics.bodySize))
                                if nativeActions, message.toolActivities.contains(where: { $0.state == .pending }) {
                                    Button("Stop") { store.stopAnswer(message.id, reason: ReplyStatus.stopped, by: .person) }
                                        .buttonStyle(ConversationButtonStyle(kind: .secondary))
                                }
                            }
                            .padding(.horizontal, ConversationMetrics.bubblePaddingH)
                            .padding(.vertical, ConversationMetrics.bubblePaddingV)
                            .background(Theme.assistantBubble)
                            .clipShape(RoundedRectangle(cornerRadius: ConversationMetrics.bubbleRadius, style: .continuous))
                        }
                    }
                    AssistantBody(message: drawn, section: .extras, companionThread: companionThread, nativeActions: nativeActions, onAnswer: onAnswer, onOpenArtifact: onOpenArtifact)
                    NativeWeatherAttributionView(activities: message.toolActivities)
                    ForEach(ImageReveal.loose(message.attachments, activities: NativeTaskTranscript.visibleActivities(in: message, companionThread: companionThread))) { attachment in
                        GeneratedImageView(attachment: attachment, store: attachmentStore)
                    }
                    if nativeActions && !message.displayBlocks.isEmpty {
                        NativeDisplayBlocksView(blocks: NativeTaskTranscript.visibleBlocks(in: message, companionThread: companionThread),
                            companionThread: companionThread && !NativeTaskDelivery.arrivesAsCard(message),
                            connectedTaskIDs: store.connectedNativeTaskIDs,
                            onCancel: store.cancelNativeTask, onRetry: store.retryNativeTask,
                            onDecide: store.answerNativeTask,
                            highlightedTaskID: store.highlightedTaskID,
                            onRuleOffer: onRuleOffer,
                            ranAt: cardRanAt,
                            onOpenDocument: { store.openWorkDocument(card: $0, in: revealPane) },
                            canOpenDocument: { store.hasWrittenDocument(card: $0) },
                            onOpenArtifact: { store.openWorkDocument($0, in: revealPane) },
                            stopFailed: store.nativeTaskStopFailures, tasksLink: store.tasksCardLink(companionConversation: companionThread))
                            .modifier(DocumentMessageActions(message: message, companionThread: companionThread))
                    }
                    if nativeActions, let note = store.checkNote(message.id) {
                        Text(note).font(.system(size: ConversationMetrics.metaSize)).foregroundStyle(Theme.warmTextSecondary)
                    }
                    if nativeActions && store.isQueuedAnswer(message.id) {
                        NativeAnswerControls(status: "Waiting to answer", canStop: true, stopLabel: "Cancel",
                                             onStop: { store.stopAnswer(message.id, reason: ReplyStatus.canceled, by: .person) })
                    } else if nativeActions, let note = store.answerNote(message.id) {
                        Text(note).font(.system(size: ConversationMetrics.metaSize)).foregroundStyle(Theme.warmTextSecondary)
                    } else if nativeActions, let status = store.replyStatus(message.id) {
                        if message.toolActivities.contains(where: { $0.state == .pending }) {
                            if companionThread, NativeTaskTranscript.companionStatus(in: message, awaitingDecision: false) == nil {
                                Text(NativeTaskTranscript.workingRequest).font(.system(size: ConversationMetrics.metaSize)).foregroundStyle(Theme.warmTextSecondary)
                            }
                        } else {
                            Text(status).font(.system(size: ConversationMetrics.metaSize)).foregroundStyle(Theme.warmTextSecondary)
                        }
                    }
                    if nativeActions && message.state == .interrupted {
                        let continuing = message.failure == ChatStore.windowContinue
                        if let note = message.interruptionNote {
                            if continuing || ReplyStatus.stoppedByPerson(message.failure) {
                                Text(note).font(.system(size: 11)).foregroundStyle(Theme.warmTextSecondary)
                            } else {
                                Label { Text(note) } icon: { InterfaceIconView(icon: .warning, size: InterfaceIconSize.small) }
                                    .font(.system(size: 11)).foregroundStyle(Theme.warmTextSecondary)
                            }
                        }
                        if ReplyStatus.offersRetry(message) {
                            let method = store.retryWorkflow(message.id)
                            Button(continuing ? "Continue" : method.map { "Retry with \($0.draft.name)" } ?? "Retry") {
                                store.retryAnswer(message.id, workflow: method?.link)
                            }
                                .disabled(store.resetHoldsReply(message.id))
                                .buttonStyle(ConversationButtonStyle(kind: .secondary))
                        }
                    }
                    AssistantBody(message: drawn, section: .actions, companionThread: companionThread, nativeActions: nativeActions, onAnswer: onAnswer, onOpenArtifact: onOpenArtifact)
                }
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 8) {
                    MessageReplyChip(message: message, companionThread: companionThread)
                    if !message.attachments.isEmpty {
                        SentAttachmentsBar(attachments: message.attachments, store: attachmentStore)
                    }
                    if !message.text.isEmpty {
                        Text(message.text)
                            .font(.system(size: ConversationMetrics.bodySize)).textSelection(.enabled)
                            .foregroundStyle(Theme.warmTextPrimary)
                            .padding(.horizontal, ConversationMetrics.bubblePaddingH)
                            .padding(.vertical, ConversationMetrics.bubblePaddingV)
                            .background(Theme.userBubble)
                            .clipShape(RoundedRectangle(cornerRadius: ConversationMetrics.bubbleRadius, style: .continuous))
                            .modifier(MessageActionsBubble(message: message, companionThread: companionThread, fill: Theme.userBubble,
                                                           trailing: true, selectableText: message.text))
                    }
                    if let note = message.routeNote {
                        AttachmentRouteBadge(
                            note: note,
                            missingImages: attachmentStore?.missingImageNames(
                                in: message.attachments) ?? [])
                    }
                }
            }
        }
        }
    }
}

struct AttachmentRouteBadge: View {
    let note: MessageRouteNote
    var missingImages: [String] = []
    @State private var showDisclosure = false

    private var icon: InterfaceIcon {
        switch note.route {
        case .direct: return missingImages.isEmpty ? .image : .warning
        case .bridged: return .bridged
        case .withheld: return .withheld
        }
    }

    private var label: String { Self.label(note, missingImages: missingImages) }

    static func label(_ note: MessageRouteNote, missingImages: [String]) -> String {
        switch note.route {
        case .direct where !missingImages.isEmpty:
            let names = missingImages.joined(separator: ", ")
            return missingImages.count == 1 ? "\(names) couldn't be loaded, so it wasn't sent" : "\(names) couldn't be loaded, so they weren't sent"
        case .direct:
            return "Image sent with your message"
        case .bridged where note.disclosure == nil:
            return "Having the image described first"
        case .bridged:
            return "Described by a second model first. The one answering didn't see the image itself."
        case .withheld:
            return "Sent without the attachment"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            InterfaceIconView(icon: icon, size: InterfaceIconSize.mark)
            Text(label).font(.system(size: 11))
            if note.route == .bridged, note.disclosure != nil {
                Button(showDisclosure ? "Hide description" : "Show description") {
                    showDisclosure.toggle()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.accent)
            }
        }
        .foregroundStyle(Theme.textSecondary)
        if showDisclosure, let disclosure = note.disclosure {
            Text(disclosure)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .foregroundStyle(Theme.textSecondary)
                .padding(10).frame(maxWidth: 480, alignment: .leading)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1))
        }
    }
}

struct NativeToolConfirmationBar: View {
    let request: NativeToolConfirmationRequest
    var prompt: String? = nil
    var detail: String? = nil
    var actor = "Tandem"
    var defaultApproval = true
    var allowApprove = true
    var allowDecline = true
    var onDecision: (Bool) -> Void
    var onChoice: ((NativeCardChoiceKind, ServiceAllowConfirmed?) -> Void)? = nil
    var onPicked: (([String]) -> Void)? = nil
    var companionThread = false
    @Environment(\.renderSafe) private var renderSafe

    static func prompt(for request: NativeToolConfirmationRequest) -> String? {
        if let prompt = NativeCompanionProfileTools.prompt(request) { return prompt }
        return nil
    }

    static func detail(for request: NativeToolConfirmationRequest, assistantName: String = "") -> String? {
        nil
    }

    static func sentence(for request: NativeToolConfirmationRequest, actor: String) -> String {
        NativeCardChoices.sentence(actor: actor, subject: request.subject, title: request.title)
    }

    static func closingLine(for request: NativeToolConfirmationRequest, actor: String, companionThread: Bool = false) -> CompanionLine? {
        guard let closing = closing(for: request, companionThread: companionThread) else { return nil }
        let line = CompanionLine.named(closing)
        return actor == CompanionSentence.placeholder ? line : .literal(line.plain(name: nil))
    }

    static func sentenceLine(for request: NativeToolConfirmationRequest, prompt: String?, actor: String) -> CompanionLine {
        if let first = prompt?.components(separatedBy: "\n").first { return .literal(first) }
        let rest = sentence(for: request, actor: "")
        return actor == CompanionSentence.placeholder ? .parts([.name, .text(rest)]) : .literal(actor + rest)
    }

    static func literal(for request: NativeToolConfirmationRequest, companionThread: Bool = false) -> String? {
        if request.toolID == NativeScheduleTools.toolID { return specificLiteral(for: request, companionThread: companionThread) }
        if let specific = specificLiteral(for: request) { return specific }
        if request.toolID == NativeTaskTools.toolID, let asked = NativeTaskTools.asked(inRequest: request.request) {
            if request.subject?.action == .documents && request.subject?.phrase?.contains("\"\(asked)\"") == true { return nil }
            return asked
        }
        let lines = NativeCompanionWorker.shownDetails(request.title, argumentsJSON: request.request)
        return lines.isEmpty ? nil : lines
    }

    static func specificLiteral(for request: NativeToolConfirmationRequest, now: Date = Date(), companionThread: Bool = false) -> String? {
        if request.toolID == NativeCommandTools.toolID, let command = NativeCommandTools.command(inRequest: request.request) {
            return NativeCommandTools.directory(inRequest: request.request).map { command + "\nin " + $0 } ?? command
        }
        if request.toolID == NativeFolderTools.toolID, let path = NativeFolderTools.pathArgument(inRequest: request.request) { return path }
        if request.toolID == NativeScheduleTools.toolID,
           let draft = NativeScheduleTools.draft(inRequest: request.request, now: now, companionThread: companionThread) {
            return NativeScheduleTools.literal(for: draft)
        }
        return nil
    }

    static func closing(for request: NativeToolConfirmationRequest, companionThread: Bool = false) -> String? {
        guard request.toolID == NativeScheduleTools.toolID,
              let draft = NativeScheduleTools.draft(inRequest: request.request, companionThread: companionThread) else { return nil }
        return NativeScheduleTools.destination(for: draft)
    }

    var answers: CardAnswers {
        if onChoice == nil || (companionThread && request.subject?.service != nil) { return CardAnswers() }
        return onPicked == nil ? CardAnswers.chat(request).withoutPicks() : CardAnswers.chat(request)
    }

    private var sentenceLine: CompanionLine {
        if let service = request.subject?.service {
            return .literal(CompanionPermissionText.question(service: service.service, action: service.tool, details: request.request))
        }
        return Self.sentenceLine(for: request, prompt: prompt, actor: actor)
    }

    private var block: String? {
        if request.subject?.service != nil {
            return CompanionPermissionText.arguments(request.request, service: request.subject?.service?.service)
                ?? "The request details couldn't be read. Decline and try again."
        }
        if let prompt {
            let rest = prompt.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
            return rest.isEmpty ? nil : rest
        }
        return Self.literal(for: request, companionThread: companionThread)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                InterfaceIconView(icon: .needsYou, size: InterfaceIconSize.row).foregroundStyle(Theme.sage)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Theme.sage.opacity(0.16)))
                VStack(alignment: .leading, spacing: 6) {
                    CompanionLineText(line: sentenceLine)
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.warmTextPrimary)
                    if let block {
                        ShotSafeScroll(renderSafe: renderSafe, axis: .vertical) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(block)
                                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                if prompt == nil, let closing = Self.closingLine(for: request, actor: actor, companionThread: companionThread) {
                                    CompanionLineText(line: closing)
                                }
                            }
                            .font(.system(size: 12, design: companionThread || request.subject?.service != nil ? .default : .monospaced)).foregroundStyle(Theme.warmTextPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: renderSafe ? nil : 180)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.conversationBackground))
                    }
                    if let detail {
                        CompanionNamedText(template: detail)
                            .font(.system(size: ConversationMetrics.metaSize)).foregroundStyle(Theme.warmTextSecondary)
                    }
                    if let notice = request.notice {
                        Text(notice)
                            .font(.system(size: ConversationMetrics.metaSize)).foregroundStyle(Theme.attention)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            CardAnswerRow(answers: answers, defaultApproval: defaultApproval,
                          allowApprove: allowApprove && (request.subject?.service == nil
                            || CompanionPermissionText.arguments(request.request, service: request.subject?.service?.service) != nil),
                          allowDecline: allowDecline,
                          onAllow: { onDecision(true) }, onDecline: { onDecision(false) },
                          onItem: { id in if let kind = NativeCardChoiceKind(rawValue: id) { onChoice?(kind, nil) } },
                          onConfirmed: { id, confirmed in if let kind = NativeCardChoiceKind(rawValue: id) { onChoice?(kind, confirmed) } },
                          onPicked: { _, free in onPicked?(free) })
                .id(request.id + (request.digest ?? ""))
        }
        .padding(14)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Theme.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous)
            .stroke(Theme.cardStroke, lineWidth: 1))
    }
}

struct ConversationButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    var kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        ConversationButtonBody(kind: kind, label: configuration.label, pressed: configuration.isPressed)
    }
}

private struct ConversationButtonBody: View {
    let kind: ConversationButtonStyle.Kind
    let label: ButtonStyleConfiguration.Label
    let pressed: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(kind == .primary ? Theme.onSage : Theme.warmTextPrimary)
            .padding(.horizontal, 14).frame(height: 28)
            .background(Capsule().fill(kind == .primary ? Theme.sage : Color.clear))
            .overlay(Capsule().stroke(kind == .primary ? Color.clear : Theme.cardStroke, lineWidth: 1))
            .clipShape(Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? (pressed ? 0.8 : 1) : 0.45)
    }
}

struct SageCapsuleLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.onSage)
            .padding(.horizontal, 14).frame(height: 28)
            .background(Capsule().fill(Theme.sage))
    }
}

struct ArtifactChip: View {
    let artifact: Artifact
    var detail: String? = nil

    nonisolated static func displayTitle(_ artifact: Artifact) -> String {
        let title = artifact.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        switch artifact.type {
        case .markdown: return "Document"
        case .code: return "Code"
        case .html: return "Web page"
        case .svg: return "Image"
        case .mermaid: return "Diagram"
        case .unknown: return "Result"
        }
    }

    var body: some View {
        ConversationResultRow(title: Self.displayTitle(artifact), action: detail ?? "Open")
    }
}

struct ConversationResultRow: View {
    let title: String
    var action: String = "Open"

    var body: some View {
        HStack(spacing: 12) {
            InterfaceIconView(icon: .document, size: InterfaceIconSize.row).foregroundStyle(Theme.warmTextSecondary)
                .frame(width: 22)
            Text(title)
                .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.warmTextPrimary)
                .lineLimit(3)
            Spacer(minLength: 12)
            SageCapsuleLabel(title: action)
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 10)
        .frame(maxWidth: 480, alignment: .leading)
        .background(Theme.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous)
            .stroke(Theme.cardStroke, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: ConversationMetrics.cardRadius, style: .continuous))
    }
}

// MARK: - Composer

struct ComposerField: View {
    @State private var showingContext = false
    @State private var showingSkills = false
    @State private var screenshotPicker: ScreenshotPicker?
    @State private var screenshotReview: ScreenshotReview?
    @State private var windowSelection: WindowGuideConsent?
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var config: ConfigStore
    @FocusState private var focused: Bool
    @Environment(\.revealPane) private var pane
    @State private var editingProject: ProjectRecord?
    @State private var managingProjectFiles: ProjectRecord?
    @State private var dropTargeted = false
    @State private var pasteMonitor: Any?
    @State private var mentionSelectionID: String?
    @State private var dismissedDraft: String?
    @State private var showingFolderUnsupported = false

    private var route: NativeComposerRoute { NativeComposerRoute(store: store, assistant: nil) }
    private var draft: Binding<String> {
        Binding(get: { route.draft }, set: { route.draft = $0 })
    }
    private var shared: SharedWindow? {
        guard let session = store.sharedWindow, session.origin.window == pane else { return nil }
        return session
    }
    private func submit() {
        if let shared, let recording = store.windowDictation {
            if recording.phase == .listening { store.dictate(in: shared) }
        } else {
            route.send()
        }
    }
    private var canSend: Bool { route.canSend && store.windowDictation == nil }
    private var mentionQuery: ComposerMentionQuery? {
        guard route.draft != dismissedDraft else { return nil }
        return ComposerMentions.query(in: route.draft)
    }
    private var mentionSections: [(ComposerMentionSection, [ComposerMentionItem])] {
        mentionQuery.map { store.mentionCatalog.sections($0.text) } ?? []
    }
    private var mentionRows: [ComposerMentionItem] { mentionSections.flatMap(\.1) }
    private var mentionIndex: Int { mentionRows.firstIndex { $0.id == mentionSelectionID } ?? 0 }
    private var pickerVisible: Bool { !mentionRows.isEmpty }

    private func pickMention(_ item: ComposerMentionItem) {
        guard let query = mentionQuery else { return }
        let next = ComposerMentions.insert(item, into: route.draft, replacing: query)
        route.draft = next
        dismissedDraft = next
        mentionSelectionID = nil
        if case .files = item.kind { pickFiles() }
        if case .folder = item.kind { pickFolder() }
        focused = true
    }

    private func moveMentionSelection(_ delta: Int) -> KeyPress.Result {
        let rows = mentionRows
        guard !rows.isEmpty else { return .ignored }
        mentionSelectionID = rows[(mentionIndex + delta + rows.count) % rows.count].id
        return .handled
    }

    private var project: ProjectRecord? { store.selectedID.flatMap(store.projectForConversation) }

    private var projectGrants: [FolderGrant] { project?.grants ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            if store.isCompanionThread(store.selectedID) {
                CompanionWorkingLine(work: store.companionBackgroundWork.conversationLine)
                    .padding(.horizontal, 22).padding(.bottom, 8)
            }
            composer
            if let project {
                HStack(spacing: 18) {
                    Button { editingProject = project } label: {
                        Label { Text(project.name).lineLimit(1).truncationMode(.middle) } icon: { InterfaceIconView(icon: .projects, size: InterfaceIconSize.regular) }
                    }.accessibilityLabel("Edit project \(project.name)").help(project.name)
                    Menu {
                        Button("Add files to this chat", action: pickFiles)
                        Button("Add folder…", action: pickFolder)
                        Button("Manage files and notes") { managingProjectFiles = project }
                    } label: {
                        Label { Text("Files") } icon: { InterfaceIconView(icon: .document, size: InterfaceIconSize.regular) }
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Files for \(project.name)")
                    Button { store.section = .integrations } label: {
                        Label { Text("Plugins") } icon: { InterfaceIconView(icon: .plugins, size: InterfaceIconSize.regular) }
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 13)).foregroundStyle(Theme.textPrimary).buttonStyle(.plain)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Theme.surface, in: UnevenRoundedRectangle(bottomLeadingRadius: 16, bottomTrailingRadius: 16))
                .padding(.horizontal, 12)
            }
        }
        .sheet(item: $editingProject) { ProjectEditor(project: $0) }
        .sheet(item: $managingProjectFiles) { ProjectFilesEditor(projectID: $0.id) }
        .sheet(isPresented: $showingSkills) {
            if let id = store.selectedID { WorkflowPicker(conversation: id) }
        }
        .sheet(item: $screenshotReview) { review in
            ScreenshotReviewSheet(image: review.screenshot.image,
                                  issue: store.screenshotIssue(adding: true),
                                  cancel: { screenshotReview = nil },
                                  add: {
                                      store.addScreenshot(review.screenshot, to: review.target)
                                      screenshotReview = nil
                                      focused = true
                                  })
        }
        .sheet(item: $windowSelection) { selected in
            WindowShareSheet(title: selected.choice.title, destination: store.windowDestination(selected.route), cancel: { windowSelection = nil }) {
                windowSelection = nil
                store.startWindowSharing(selected)
            }
        }
        .onChange(of: store.screenshotTarget(in: pane)) { previous, next in
            if previous != nil { cancelScreenshot() }
            if let session = store.sharedWindow, session.origin.window == pane, next?.revision != session.origin.revision {
                store.endWindowSharing()
            }
        }
        .onChange(of: store.windowGuideRoute) { _, route in
            if let session = store.sharedWindow, session.route != route { store.endWindowSharing() }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let session = shared {
                if session.canCapture {
                    WindowShareBar(title: session.title, destination: store.windowDestination(session.route),
                                   controlling: store.windowControl?.share == session.id, allow: { store.allowWindowControl(session.id) },
                                   takeOver: store.endWindowControl, stop: store.endWindowSharing)
                        .id(session.id)
                } else {
                    HStack {
                        Text("Window sharing is paused while you share a Vault tab in Chrome.")
                        Spacer()
                        Button("Stop", action: store.endWindowSharing)
                    }
                }
                if let recording = store.windowDictation {
                    WindowDictationLine(recording: recording)
                } else if let error = store.windowSpeechError {
                    Text(error.localizedDescription)
                        .font(.callout)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }
            }
            if let id = store.selectedID, let item = store.workflowSelections[id] {
                WorkflowSelection(conversation: id, item: item) { showingSkills = true }
            }
            if let error = store.attachmentError {
                HStack(spacing: 6) {
                    InterfaceIconView(icon: .warning, size: InterfaceIconSize.small)
                    Text(error).font(.system(size: 11))
                    Button {
                        store.attachmentError = nil
                    } label: {
                        InterfaceIconView(icon: .close, size: InterfaceIconSize.mark)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                }
                .foregroundStyle(Theme.textSecondary)
            }
            if let error = store.grantError {
                HStack(spacing: 6) {
                    InterfaceIconView(icon: .warning, size: InterfaceIconSize.small)
                    Text(error).font(.system(size: 11))
                    Button { store.grantError = nil } label: {
                        InterfaceIconView(icon: .close, size: InterfaceIconSize.mark)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                }
                .foregroundStyle(Theme.textSecondary)
            }
            if !store.selectedGrants.isEmpty || !projectGrants.isEmpty {
                FolderGrantChips(grants: store.selectedGrants, projectGrants: projectGrants, projectName: project?.name,
                                 unsupported: store.folderToolsUnsupportedReason,
                                 onRemove: { store.revokeGrant($0) }, availability: { store.folderState($0) })
                    .task(id: store.selectedGrants + projectGrants) { store.checkSharedFolders() }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in store.checkSharedFolders() }
            }
            ComposerReplyBar()
            if !store.attachments.isEmpty {
                AttachmentsBar(attachments: store.attachments, onRemove: { store.removeAttachment($0) })
                if store.attachments.contains(where: \.isScreenshot), let issue = store.screenshotIssue(adding: false) {
                    Text(issue)
                        .font(.callout).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }
            }
            if pickerVisible {
                ComposerMentionList(sections: mentionSections, selection: mentionIndex,
                                    onHover: { mentionSelectionID = mentionRows[safe: $0]?.id }, onPick: pickMention)
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button("Add files or photos") { pickFiles() }
                    Menu("Take Screenshot") {
                        Button("Window or Screen…") { takeScreenshot(.windowOrScreen) }
                        Button("Selected Area…") { takeScreenshot(.area) }
                    }
                    if store.sharedWindow == nil {
                        Button("Share Window…") { chooseWindow() }
                    } else {
                        Button("Stop Sharing") { store.endWindowSharing() }
                    }
                    Button("Add folder…") { pickFolder() }
                    Button("Skills…") { showingSkills = true }
                    if let prompts = try? store.promptLibrary?.reusablePrompts(), !prompts.isEmpty {
                        Divider()
                        ForEach(prompts) { prompt in
                            Button("Insert: \(prompt.name)") {
                                store.draft = store.draft.isEmpty
                                    ? prompt.content : store.draft + "\n" + prompt.content
                                store.focusTick &+= 1
                            }
                        }
                    }
                } label: {
                    ComposerControlGlyph(kind: .plus).accessibilityHidden(false)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .frame(width: ComposerControlGlyph.sendSize, height: ComposerControlGlyph.sendSize)
                .contentShape(Rectangle())
                .help("Add files, take a screenshot, add a folder, use a skill, or insert a saved prompt")
                .accessibilityLabel("Add attachments")
                TextField("Message \(store.conversationAssistantName)", text: draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: ConversationMetrics.bodySize))
                    .foregroundStyle(Theme.warmTextPrimary)
                    .lineLimit(project != nil && store.selected?.messages.isEmpty == true ? 3...8 : 1...8)
                    .focused($focused)
                    .padding(.vertical, 6)
                    .frame(minHeight: ComposerControlGlyph.sendSize)
                    .onChange(of: route.draft) { _, _ in mentionSelectionID = nil }
                    .onKeyPress(.upArrow) { moveMentionSelection(-1) }
                    .onKeyPress(.downArrow) { moveMentionSelection(1) }
                    .onKeyPress(.escape) {
                        guard pickerVisible else { return .ignored }
                        dismissedDraft = route.draft
                        return .handled
                    }
                    .onKeyPress(.return, phases: .down) { press in
                        if ComposerEditing.composing(ComposerEditing.editor) { return .ignored }
                        if press.modifiers.contains(.shift) {
                            return ComposerEditing.newline(in: ComposerEditing.editor) ? .handled : .ignored
                        }
                        if pickerVisible {
                            pickMention(mentionRows[mentionIndex])
                            return .handled
                        }
                        let target = store.selectedID
                        ComposerReturn.send(to: target, current: { store.selectedID }) { submit() }
                        return .handled
                    }
                if let shared, shared.canCapture {
                    let phase = store.windowDictation?.phase
                    ComposerVoiceControls(availability: ComposerVoiceAvailability(dictation: true, voiceChat: false),
                                          dictating: phase == .listening, assistantName: store.conversationAssistantName,
                                          dictationLabel: phase == .starting || phase == .finishing ? "Cancel dictation" : nil,
                                          onDictate: { store.dictate(in: shared) })
                }
                if let reading = store.contextReading, reading.showsRing {
                    Button { showingContext.toggle() } label: { ChatContextRing(reading: reading) }
                        .buttonStyle(.plain)
                        .help(reading.soon ? ChatContextReading.soonLine : ChatContextReading.title)
                        .accessibilityLabel(reading.ringLabel)
                }
                if let stoppable = store.selected.flatMap({ store.stoppableAnswer(in: $0.id) }) {
                    Button { store.stopAnswer(stoppable, by: .person) } label: {
                        ComposerControlGlyph(kind: .stop(enabled: true))
                    }
                    .buttonStyle(.plain)
                    .help("Stop answer")
                    .accessibilityLabel("Stop answer")
                } else if let run = store.selected.flatMap({ store.openScheduleRun(in: $0.id) }) {
                    Button { store.stopScheduleRun(run) } label: {
                        ComposerControlGlyph(kind: .stop(enabled: true))
                    }
                    .buttonStyle(.plain)
                    .help("Stop answer")
                    .accessibilityLabel("Stop answer")
                } else {
                    Button(action: submit) {
                        ComposerControlGlyph(kind: .send(active: canSend, generating: false))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .accessibilityLabel("Send")
                }
            }
        }
        .background {
            Button("", action: pickFiles).keyboardShortcut("u", modifiers: .command)
                .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: ConversationMetrics.composerRadius, style: .continuous).fill(Theme.cardFill))
        .overlay(RoundedRectangle(cornerRadius: ConversationMetrics.composerRadius, style: .continuous)
            .stroke(dropTargeted ? Theme.accent : Theme.cardStroke, lineWidth: dropTargeted ? 2 : 1))
        .focusedSceneValue(\.chatContextPresented, store.contextPanelID == nil ? nil : $showingContext)
        .onChange(of: store.contextPanelID) { _, _ in showingContext = false }
        .popover(isPresented: $showingContext, arrowEdge: .top) {
            if let id = store.contextPanelID {
                if let reading = store.contextReading {
                    ChatContextPanel(reading: reading, status: store.summaryStatus(id), busy: store.chatIsBusy(id),
                                     onChoose: { config.setCompactAt($0, store: store) },
                                     onCompact: { if !store.chatIsBusy(id) { _ = store.compactChat(id, keep: nil) } })
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(ChatContextReading.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                        ChatContextSetting(reading: nil, chosen: store.compactAt, still: false, onChoose: { config.setCompactAt($0, store: store) })
                    }
                    .padding(14)
                    .frame(width: 320, alignment: .leading)
                }
            }
        }
        .composerSettle(store.composerSend)
        .onAppear { installPasteMonitor() }
        .onDisappear {
            if shared != nil { store.cancelWindowDictation() }
            cancelScreenshot()
            removePasteMonitor()
        }
        .modifier(CompanionComposerAttention(focused: focused, draft: store.draft, sent: store.composerSend.count))
        .task(id: store.focusTick) {
            await Task.yield()
            guard !Task.isCancelled, pane == nil || store.activeWindow == nil || store.activeWindow == pane else { return }
            focused = true
        }
        .confirmationDialog(
            store.pendingSendDecision?.unavailable == true ? "Image model unavailable" :
                (store.pendingSendDecision?.imageLimit == nil ? "This model can't take images" : "Too many images for this model"),
            isPresented: Binding(
                get: { store.pendingSendDecision != nil },
                set: { if !$0 { route.cancelPendingSend() } }),
            titleVisibility: .visible
        ) {
            Button("Send without the attachments") { route.confirmWithoutAttachments() }
            Button("Cancel", role: .cancel) { route.cancelPendingSend() }
        } message: {
            if let decision = store.pendingSendDecision {
                if decision.unavailable {
                    Text(ChatStore.imageModelUnavailable)
                } else if let limit = decision.imageLimit {
                    Text("\(decision.modelID) accepts at most \(limit) image\(limit == 1 ? "" : "s") per request and no vision bridge is configured. Send the message without its \(decision.imageCount) images, or cancel and remove some. You can raise the limit or set up a bridge in Settings.")
                } else {
                    Text("\(decision.modelID) does not accept image input and no vision bridge is configured. Send the message without \(decision.imageCount == 1 ? "its image" : "its \(decision.imageCount) images"), or cancel and keep editing. You can set up a bridge or adjust this model's capabilities in Settings.")
                }
            }
        }
        .confirmationDialog(
            "The endpoint rejected a parameter",
            isPresented: Binding(
                get: { store.parameterRejection != nil },
                set: { if !$0 { route.clearParameterRejection() } }),
            titleVisibility: .visible
        ) {
            Button("Reset \(store.parameterRejection?.rejection.displayName ?? "the parameter") and try again") {
                resetRejectedParameter()
            }
            Button("Keep the value", role: .cancel) { route.clearParameterRejection() }
        } message: {
            if let prompt = store.parameterRejection {
                Text("\(prompt.model) rejected \(prompt.rejection.displayName): \(prompt.detail) Your message is saved in the conversation. Resetting sends the same message again without this setting.")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            route.addFiles(urls)
        } isTargeted: { dropTargeted = $0 }
        .alert("This model can't use folders", isPresented: $showingFolderUnsupported) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.folderToolsUnsupportedReason ?? "")
        }
    }

    private func chooseWindow() {
        guard screenshotPicker == nil, let origin = store.screenshotTarget(in: pane) else { return }
        guard let route = store.windowGuideRoute else {
            store.attachmentError = store.isLive ? WindowGuidance.needsVision : "Connect a model in Settings to share a window."
            return
        }
        let picker = ScreenshotPicker()
        screenshotPicker = picker
        store.attachmentError = nil
        picker.chooseWindow { result in
            screenshotPicker = nil
            guard store.screenshotTarget(in: pane) == origin else { return }
            switch result {
            case .success(let choice?):
                windowSelection = WindowGuideConsent(choice: choice, origin: origin, route: route)
            case .success(nil): break
            case .failure(let error): store.attachmentError = error.localizedDescription
            }
        }
    }

    private func takeScreenshot(_ source: ScreenshotPicker.Source) {
        guard screenshotPicker == nil, let target = store.screenshotTarget(in: pane) else { return }
        let picker = ScreenshotPicker()
        screenshotPicker = picker
        store.attachmentError = nil
        picker.start(source) { result in
            screenshotPicker = nil
            guard store.screenshotTarget(in: pane) == target else { return }
            switch result {
            case .success(let screenshot?):
                screenshotReview = ScreenshotReview(target: target, screenshot: screenshot)
            case .success(nil): break
            case .failure(let error): store.attachmentError = error.localizedDescription
            }
        }
    }

    private func cancelScreenshot() {
        screenshotPicker?.cancel()
        windowSelection = nil
        screenshotReview = nil
    }

    private func pickFolder() {
        if store.folderToolsUnsupportedReason != nil {
            showingFolderUnsupported = true
            return
        }
        FilePicker.pickFolder { url in
            guard let url else { return }
            store.grantFolder(url)
        }
    }

    private func resetRejectedParameter() {
        guard let prompt = store.parameterRejection else { return }
        store.parameterRejection = nil
        config.clearRejectedParameter(model: prompt.model, rejection: prompt.rejection)
        try? config.save()
        if let resolved = config.nativeResolved { store.applyNativeOptions(resolved) }
        store.retryLastTurn(conversationID: prompt.conversationID)
    }

    private func pickFiles() {
        FilePicker.pick { urls in route.addFiles(urls) }
    }

    private func installPasteMonitor() {
        guard pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard focused,
                  let window = event.window, window == NSApp.keyWindow,
                  event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
                  event.charactersIgnoringModifiers == "v" else { return event }
            let pasteboard = NSPasteboard.general
            if pasteboard.string(forType: .string) != nil { return event }
            let fileURLs = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?
                .filter(\.isFileURL) ?? []
            if !fileURLs.isEmpty {
                store.addFiles(fileURLs)
                return nil
            }
            if let images = pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage],
               !images.isEmpty {
                let datas = images.compactMap(\.pngData)
                if !datas.isEmpty {
                    store.addPastedImages(datas)
                    return nil
                }
            }
            return event
        }
    }

    private func removePasteMonitor() {
        if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
        pasteMonitor = nil
    }
}

struct ChatNotice: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            InterfaceIconView(icon: .warning, size: InterfaceIconSize.regular).foregroundStyle(Theme.textSecondary)
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
        .frame(maxWidth: ConversationMetrics.columnWidth)
        .padding(.horizontal, 28)
        .accessibilityElement(children: .contain)
    }
}
