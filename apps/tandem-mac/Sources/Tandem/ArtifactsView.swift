import SwiftUI
import AppKit
import MarkdownUI

extension ArtifactKind {
    var label: String {
        switch self {
        case .document: return "Document"
        case .image: return "Image"
        case .fileChange: return "File change"
        case .canvas: return "Canvas"
        }
    }

    var icon: InterfaceIcon {
        switch self {
        case .document: return .document
        case .image: return .image
        case .fileChange: return .file
        case .canvas: return .canvas
        }
    }
}

enum ArtifactKindFilter: CaseIterable, Identifiable, Hashable {
    case all, document, image, fileChange, canvas

    var id: Self { self }

    var title: String {
        switch self {
        case .all: return "All"
        case .document: return "Documents"
        case .image: return "Images"
        case .fileChange: return "File changes"
        case .canvas: return "Canvas"
        }
    }

    func matches(_ kind: ArtifactKind) -> Bool {
        switch self {
        case .all: return true
        case .document: return kind == .document
        case .image: return kind == .image
        case .fileChange: return kind == .fileChange
        case .canvas: return kind == .canvas
        }
    }
}

enum ArtifactDateLabel {
    static func text(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let style = Date.FormatStyle(date: .omitted, time: .omitted).month(.abbreviated).day()
        return sameYear ? date.formatted(style) : date.formatted(style.year())
    }

    static func origin(_ record: ArtifactRecord, companionName: String?) -> String {
        if record.originTitle == CompanionSavedText.marker {
            return ArtifactLibrarySelection.companionOriginLabel(name: CompanionSentence.savedName(companionName))
        }
        let title = record.originTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title
    }
}

struct ArtifactLibrarySelection: Equatable {
    static func contentKept(kind: ArtifactKind, details: ArtifactDetails) -> Bool {
        kind != .fileChange || details.contentAvailable
    }

    static let openTitle = "Open in conversation"
    static let reviseTitle = "Revise"
    static let saveTitle = "Save as…"
    static let revealTitle = "Reveal in Finder"
    static let copyTitle = "Copy"

    static func actionTitles(conversationExists: Bool, contentKept: Bool, canReveal: Bool) -> [String] {
        var titles: [String] = []
        if conversationExists { titles.append(openTitle) }
        if conversationExists, contentKept { titles.append(reviseTitle) }
        if contentKept { titles.append(saveTitle) }
        if canReveal { titles.append(revealTitle) }
        if contentKept { titles.append(copyTitle) }
        return titles
    }

    var selectedID: String?
    var search = ""
    var filter: ArtifactKindFilter = .all
    var conversationFilter: String? {
        didSet { if conversationFilter == nil { holdsCompanionFilter = false } }
    }
    var holdsCompanionFilter = false
    var openedID: String?
    var sort: LibrarySort = .lastOpened

    func companionID(_ current: String?) -> String? {
        holdsCompanionFilter ? conversationFilter : current
    }

    mutating func companionThreadChanged(from old: String?, to new: String?) {
        if let old, conversationFilter == old {
            if let new {
                conversationFilter = new
                holdsCompanionFilter = false
            } else {
                holdsCompanionFilter = true
            }
        } else if holdsCompanionFilter, let new {
            conversationFilter = new
            holdsCompanionFilter = false
        }
    }

    func visible(_ records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil,
                 title: (ArtifactRecord) -> String = \.title) -> [ArtifactRecord] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.filter { record in
            guard filter.matches(record.kind) else { return false }
            if let conversationFilter, !Self.matches(record, conversation: conversationFilter, companionThreadID: companionID(companionThreadID)) { return false }
            guard !query.isEmpty else { return true }
            return LibraryTitle.matches(record, shown: title(record), query: query)
                || (Self.searchableOrigin(record, companionName: companionName)?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    static func matches(_ record: ArtifactRecord, conversation: String, companionThreadID: String?) -> Bool {
        if record.conversationID == conversation { return true }
        return conversation == companionThreadID && record.originTitle == CompanionSavedText.marker
    }

    static func searchableOrigin(_ record: ArtifactRecord, companionName: String?) -> String? {
        guard record.originTitle == CompanionSavedText.marker else { return record.originTitle }
        return companionOriginLabel(name: CompanionSentence.savedName(companionName))
    }

    func selected(in records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) -> ArtifactRecord? {
        guard let selectedID else { return nil }
        return visible(records, companionName: companionName, companionThreadID: companionThreadID).first { $0.id == selectedID }
    }

    func resolved(in records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) -> ArtifactRecord? {
        var settled = self
        settled.reconcile(records, companionName: companionName, companionThreadID: companionThreadID)
        return settled.selected(in: records, companionName: companionName, companionThreadID: companionThreadID)
    }

    mutating func reconcile(_ records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) {
        let shown = visible(records, companionName: companionName, companionThreadID: companionThreadID)
        if let selectedID, shown.contains(where: { $0.id == selectedID }) { return }
        selectedID = shown.first?.id
    }

    mutating func open(_ id: String, in records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) -> Bool {
        guard let record = records.first(where: { $0.id == id }) else {
            reconcile(records, companionName: companionName, companionThreadID: companionThreadID)
            return false
        }
        search = ""
        if !filter.matches(record.kind) { filter = .all }
        if let conversationFilter, !Self.matches(record, conversation: conversationFilter, companionThreadID: companionID(companionThreadID)) {
            self.conversationFilter = nil
        }
        selectedID = record.id
        return true
    }

    mutating func adoptConversation(_ id: String, in records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil) {
        conversationFilter = id
        search = ""
        filter = .all
        reconcile(records, companionName: companionName, companionThreadID: companionThreadID)
    }

    mutating func apply(conversation: String?, open id: String?, in records: [ArtifactRecord], companionName: String? = nil,
                        companionThreadID: String? = nil) {
        if let conversation { adoptConversation(conversation, in: records, companionName: companionName, companionThreadID: companionThreadID) }
        if let id { _ = open(id, in: records, companionName: companionName, companionThreadID: companionThreadID) }
    }

    static let companionFilterTitle = "From {name}"

    static func companionOriginLabel(name: String?) -> String {
        name ?? "Your companion"
    }
}

extension ChatStore {
    func librarySaveData(_ version: ArtifactVersion) -> Result<Data, ArtifactExportProblem> {
        let result = artifactSource(version)
        guard case .success(let data) = result, !version.details.sources.isEmpty,
              let kind = (artifactRecords.first(where: { $0.id == version.artifactID })
                ?? (try? artifactRepository?.artifact(version.artifactID)))?.kind,
              kind == .document || (kind == .canvas && (version.details.canvasType ?? .markdown) == .markdown),
              let text = String(data: data, encoding: .utf8) else { return result }
        let exported = CitationResolver.exportText(text, sources: version.details.sources)
        return exported == text ? result : .success(Data(exported.utf8))
    }

    static let originSeparator = " · "

    func artifactOriginLine(_ record: ArtifactRecord, lead: String = "", tail: String = "") -> CompanionLine {
        let companion = isCompanionThread(record.conversationID) || record.originTitle == CompanionSavedText.marker
        guard companion, companionName != nil else {
            let label = artifactOriginLabel(record)
            if label.isEmpty { return .literal(lead + (tail.hasPrefix(Self.originSeparator) ? String(tail.dropFirst(Self.originSeparator.count)) : tail)) }
            return .literal(lead + label + tail)
        }
        var parts: [CompanionLinePart] = []
        if !lead.isEmpty { parts.append(.text(lead)) }
        parts.append(.name)
        if !tail.isEmpty { parts.append(.text(tail)) }
        return .parts(parts)
    }

    func artifactOriginLabel(_ record: ArtifactRecord) -> String {
        if let id = record.conversationID, isCompanionThread(id) {
            return ArtifactLibrarySelection.companionOriginLabel(name: companionName)
        }
        return ArtifactDateLabel.origin(record, companionName: companionName)
    }
}

struct ArtifactsView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    @AppStorage(LibraryLayout.preferenceKey, store: AppLocations.preferences) private var storedLayout = LibraryLayout.grid.rawValue
    @State private var state: ArtifactLibrarySelection
    @State private var exportNotice: ArtifactExportNotice?
    @State private var noticeDismissal: Task<Void, Never>?
    @State private var revising: ArtifactRecord?
    @State private var copies = CopyFeedback()
    private let shotLayout: LibraryLayout?
    @Binding private var searchDocumentID: String?

    init(initialSelection: String? = nil, conversationFilter: String? = nil,
         initialFilter: ArtifactKindFilter = .all, initialSearch: String = "",
         initialExportNotice: ArtifactExportNotice? = nil, initialSort: LibrarySort = .lastOpened,
         initialLayout: LibraryLayout? = nil, searchDocumentID: Binding<String?> = .constant(nil)) {
        _searchDocumentID = searchDocumentID
        _state = State(initialValue: ArtifactLibrarySelection(
            selectedID: initialSelection, search: initialSearch, filter: initialFilter,
            conversationFilter: conversationFilter, openedID: initialSelection, sort: initialSort))
        _exportNotice = State(initialValue: initialExportNotice)
        shotLayout = initialLayout
    }

    private var layout: LibraryLayout {
        shotLayout ?? LibraryLayout(rawValue: storedLayout) ?? .grid
    }

    private var conversationFilterTitle: CompanionLine? {
        guard let conversationFilter = state.conversationFilter else { return nil }
        if store.isCompanionThread(conversationFilter) || state.holdsCompanionFilter {
            return .named(ArtifactLibrarySelection.companionFilterTitle)
        }
        return store.conversations.first { $0.id == conversationFilter }.map { (conversation: Conversation) -> CompanionLine in .literal("From \(conversation.title)") }
    }

    private var browsed: [ArtifactRecord] {
        state.browsed(store.artifactRecords, companionName: store.companionName, companionThreadID: store.companionThreadID, title: store.libraryTitle)
    }

    private var opened: ArtifactRecord? {
        state.opened(in: store.artifactRecords)
    }

    private var handlers: LibraryItemHandlers {
        LibraryItemHandlers(
            open: { openItem($0.id) },
            revise: { record in
                openItem(record.id)
                revising = record
            },
            save: { record, version, name in beginExport(record, current(record, version), name) },
            copy: { record, version in copy(record, current(record, version)) },
            copies: copies)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let exportNotice {
                ArtifactExportStrip(
                    notice: exportNotice, renderSafe: renderSafe,
                    chooseAnother: { chooseAnotherLocation() }, dismiss: { dismissNotice() })
            }
            if let opened {
                ArtifactDetail(record: opened, onBack: { state.closeItem() }, onSaveAs: beginExport,
                               onRevise: { revising = opened })
                    .id(opened.id)
            } else {
                browser
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .sheet(item: $revising) { record in
            ArtifactReviseSheet { change in store.reviseArtifact(record, change: change) }
        }
        .onAppear {
            if !renderSafe { store.reloadArtifacts() }
            consumeRequests()
            settle(store.artifactRecords)
        }
        .onChange(of: searchDocumentID, initial: true) { _, id in
            guard let id else { return }
            openItem(id)
            searchDocumentID = nil
        }
        .onChange(of: store.requestedArtifactID) { _, _ in consumeRequests() }
        .onChange(of: store.pendingLibraryConversationID) { _, _ in consumeRequests() }
        .onChange(of: state.search) { _, _ in settle(store.artifactRecords) }
        .onChange(of: state.filter) { _, _ in settle(store.artifactRecords) }
        .onChange(of: state.conversationFilter) { _, _ in settle(store.artifactRecords) }
        .onChange(of: store.artifactRecords) { _, records in settle(records) }
        .onChange(of: store.companionThreadID) { old, new in
            state.companionThreadChanged(from: old, to: new)
            state.reconcile(store.artifactRecords, companionName: store.companionName, companionThreadID: new)
        }
        .onChange(of: store.companionName) { _, name in state.reconcile(store.artifactRecords, companionName: name, companionThreadID: store.companionThreadID) }
    }

    private func settle(_ records: [ArtifactRecord]) {
        state.reconcile(records, companionName: store.companionName, companionThreadID: store.companionThreadID)
        if state.openedID != nil, state.opened(in: records) == nil { state.closeItem() }
    }

    private func openItem(_ id: String) {
        guard state.openItem(id, in: store.artifactRecords) else { return }
        store.markArtifactOpened(id)
    }

    private func consumeRequests() {
        let conversation = store.pendingLibraryConversationID
        let id = store.requestedArtifactID
        guard conversation != nil || id != nil else { return }
        store.pendingLibraryConversationID = nil
        store.requestedArtifactID = nil
        state.apply(conversation: conversation, open: id, in: store.artifactRecords, companionName: store.companionName,
                    companionThreadID: store.companionThreadID)
        if let id {
            openItem(id)
        } else {
            state.closeItem()
        }
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            LibraryHeader(state: $state, layout: layout, showsControls: !store.artifactRecords.isEmpty,
                          setLayout: { storedLayout = $0.rawValue })
            if let title = conversationFilterTitle {
                conversationChip(title)
                    .padding(.top, 12)
            }
            if store.artifactRecords.isEmpty {
                line(ArtifactLibrarySelection.emptyLine)
            } else if browsed.isEmpty {
                line(ArtifactLibrarySelection.noMatchLine)
            } else {
                ShotSafeScroll(renderSafe: renderSafe) {
                    Group {
                        switch layout {
                        case .grid: LibraryGrid(records: browsed, handlers: handlers)
                        case .list: LibraryList(records: browsed, handlers: handlers)
                        }
                    }
                    .padding(.top, 22).padding(.bottom, 28)
                    .frame(maxWidth: LibraryHeader.contentWidth)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, LibraryHeader.gutter)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func conversationChip(_ title: CompanionLine) -> some View {
        HStack {
            Button {
                state.conversationFilter = nil
            } label: {
                HStack(spacing: 6) {
                    CompanionLineText(line: title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    InterfaceIconView(icon: .close, size: InterfaceIconSize.mark)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(Theme.surfaceSelected))
            }
            .buttonStyle(.plain)
            .help("Showing only results from this conversation")
            .accessibilityLabel("\(title.plain(name: store.companionName)). Clear filter")
            Spacer(minLength: 0)
        }
        .frame(maxWidth: LibraryHeader.contentWidth)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, LibraryHeader.gutter)
    }

    private func current(_ record: ArtifactRecord, _ version: ArtifactVersion) -> ArtifactVersion {
        store.artifactVersions(record.id).last ?? version
    }

    private func copy(_ record: ArtifactRecord, _ version: ArtifactVersion) {
        let store = store
        let kind = record.kind
        copies.copy(record.id) {
            ArtifactCopy.source(kind: kind, version: version, data: { store.artifactData($0) }, text: { store.artifactText($0) })
        }
    }

    private var exportFlow: ArtifactExportFlow {
        let store = store
        return ArtifactExportFlow(
            exporter: ArtifactExporter(read: { store.librarySaveData($0) }),
            choose: { fileName, directory in Self.chooseDestination(fileName: fileName, directory: directory) })
    }

    private static func chooseDestination(fileName: String, directory: URL?) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        panel.canCreateDirectories = true
        if let directory { panel.directoryURL = directory }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    private func beginExport(_ record: ArtifactRecord, _ version: ArtifactVersion, _ fileName: String) {
        guard let notice = exportFlow.begin(record, version: version, fileName: fileName, title: store.libraryTitle(record)) else { return }
        show(notice)
    }

    private func chooseAnotherLocation() {
        guard let attempt = exportNotice?.attempt,
              let notice = exportFlow.chooseAnother(attempt) else { return }
        show(notice)
    }

    private func dismissNotice() {
        noticeDismissal?.cancel()
        noticeDismissal = nil
        exportNotice = nil
    }

    private func show(_ notice: ArtifactExportNotice) {
        noticeDismissal?.cancel()
        noticeDismissal = nil
        exportNotice = notice
        guard !renderSafe else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: notice.message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        guard notice.isSaved else { return }
        noticeDismissal = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, exportNotice == notice else { return }
            exportNotice = nil
            noticeDismissal = nil
        }
    }
}

struct ArtifactExportStrip: View {
    let notice: ArtifactExportNotice
    let renderSafe: Bool
    let chooseAnother: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                InterfaceIconView(icon: notice.isSaved ? .done : .warning, size: InterfaceIconSize.small)
                    .foregroundStyle(notice.isSaved ? Theme.accent : Color.orange)
                    .accessibilityHidden(true)
                Text(notice.message).font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !notice.isSaved { controls.fixedSize() }
            }
            .padding(.horizontal, 24).padding(.vertical, 9)
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .background(Theme.surface)
        .accessibilityElement(children: .contain)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            if notice.canChooseLocation { control("Save somewhere else…", action: chooseAnother) }
            if renderSafe {
                InterfaceIconView(icon: .close, size: InterfaceIconSize.mark).foregroundStyle(Theme.textSecondary)
            } else {
                Button(action: dismiss) {
                    InterfaceIconView(icon: .close, size: InterfaceIconSize.mark)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.textSecondary)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
    }

    @ViewBuilder
    private func control(_ title: String, action: @escaping () -> Void) -> some View {
        if renderSafe {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.accent)
        } else {
            Button(title, action: action)
                .buttonStyle(.borderless).font(.system(size: 12))
                .accessibilityLabel(title)
        }
    }
}

private struct ArtifactDetail: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    let record: ArtifactRecord
    let onBack: () -> Void
    let onSaveAs: (ArtifactRecord, ArtifactVersion, String) -> Void
    let onRevise: () -> Void
    @State private var chosenVersionID: String?
    @State private var copies = CopyFeedback()

    static let backTitle = "Library"

    var body: some View {
        let versions = store.artifactVersions(record.id)
        let version = versions.first { $0.id == chosenVersionID } ?? versions.last
        VStack(alignment: .leading, spacing: 0) {
            back
                .padding(.horizontal, 16).padding(.top, 14)
            header(versions: versions, version: version)
                .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 14)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if let version {
                ShotSafeScroll(renderSafe: renderSafe) {
                    ArtifactContent(record: record, version: version)
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("This item has no saved versions.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: version?.id) { _, shown in
            if let shown { copies.clear(except: shown) } else { copies.clear() }
        }
        .onDisappear { copies.clear() }
    }

    @ViewBuilder
    private var back: some View {
        let label = HStack(spacing: 4) {
            InterfaceIconView(icon: .back, size: InterfaceIconSize.small)
            Text(Self.backTitle).font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .contentShape(Rectangle())
        if renderSafe {
            label
        } else {
            Button(action: onBack) { label }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Back to your Library")
                .accessibilityLabel("Back to your Library")
        }
    }

    private func header(versions: [ArtifactVersion], version: ArtifactVersion?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.libraryTitle(record)).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                        .textSelection(.enabled)
                    CompanionLineText(line: store.artifactOriginLine(record, lead: "\(record.kind.label) · ",
                                                                     tail: " · \(ArtifactDateLabel.text(version?.createdAt ?? record.updatedAt))"))
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if versions.count > 1, let version {
                    versionPicker(versions: versions, current: version)
                }
            }
            if let version { actions(version: version) }
        }
    }

    @ViewBuilder
    private func versionPicker(versions: [ArtifactVersion], current: ArtifactVersion) -> some View {
        let label = "Version \(current.ordinal) of \(versions.count)" + (current.details.edited ? DocumentEditCopy.libraryEdited : "")
        if renderSafe {
            HStack(spacing: 4) {
                Text(label).font(.system(size: 12))
                InterfaceIconView(icon: .sort, size: InterfaceIconSize.mark)
            }
            .foregroundStyle(Theme.textSecondary)
        } else {
            Menu {
                ForEach(versions.reversed()) { item in
                    Button {
                        chosenVersionID = item.id
                    } label: {
                        if item.id == current.id {
                            Label { Text("Version \(item.ordinal)" + (item.details.edited ? DocumentEditCopy.libraryEdited : "")) } icon: { InterfaceTabImage.image(.tick) }
                        } else {
                            Text("Version \(item.ordinal)" + (item.details.edited ? DocumentEditCopy.libraryEdited : ""))
                        }
                    }
                }
            } label: {
                Text(label).font(.system(size: 12))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Version")
            .accessibilityValue(label)
        }
    }

    private func actions(version: ArtifactVersion) -> some View {
        let items = store.libraryActions(
            record, version: version, revise: onRevise,
            save: { onSaveAs(record, version, $0) }, copy: { copy(version) })
        return HStack(spacing: 14) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if renderSafe {
                    if index == 0 {
                        Text(item.id).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.onAccent)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Theme.accent).clipShape(RoundedRectangle(cornerRadius: 6))
                    } else {
                        Label { Text(item.id) } icon: { InterfaceIconView(icon: item.icon, size: InterfaceIconSize.small) }
                            .font(.system(size: 12)).foregroundStyle(Theme.accent)
                    }
                } else if index == 0 {
                    Button(item.id, action: item.run)
                        .buttonStyle(.borderedProminent).controlSize(.small).font(.system(size: 12))
                        .accessibilityLabel(item.id)
                        .modifier(ArtifactCopyMark(feedback: copies, id: version.id, shows: item.id == ArtifactLibrarySelection.copyTitle))
                } else {
                    Button(action: item.run) {
                        Label { Text(item.id) } icon: { InterfaceIconView(icon: item.icon, size: InterfaceIconSize.small) }
                    }
                    .buttonStyle(.borderless).font(.system(size: 12))
                    .accessibilityLabel(item.id)
                    .modifier(ArtifactCopyMark(feedback: copies, id: version.id, shows: item.id == ArtifactLibrarySelection.copyTitle))
                }
            }
        }
    }

    private func copy(_ version: ArtifactVersion) {
        let store = store
        let kind = record.kind
        copies.copy(version.id) {
            ArtifactCopy.source(kind: kind, version: version, data: { store.artifactData($0) }, text: { store.artifactText($0) })
        }
    }
}

enum ArtifactCopy {
    static func source(kind: ArtifactKind, version: ArtifactVersion,
                       data: (ArtifactVersion) -> Data?, text: (ArtifactVersion) -> String?) -> CopySource {
        switch kind {
        case .image:
            guard let bytes = data(version) else { return .unavailable(CopyOutcome.unreadableFile) }
            guard let image = NSImage(data: bytes) else { return .unavailable(CopyOutcome.unreadableImage) }
            return .image(image)
        case .document, .canvas:
            guard let body = text(version) else { return .unavailable(CopyOutcome.unreadableFile) }
            return .text(CitationResolver.exportText(body, sources: version.details.sources))
        case .fileChange:
            guard let body = text(version) else { return .unavailable(CopyOutcome.unreadableFile) }
            return .text(body)
        }
    }
}

private struct ArtifactCopyMark: ViewModifier {
    let feedback: CopyFeedback
    let id: String
    let shows: Bool

    func body(content: Content) -> some View {
        if shows {
            content.copyFeedback(feedback, id: id, placement: .after)
        } else {
            content
        }
    }
}

private struct ArtifactContent: View {
    @EnvironmentObject var store: ChatStore
    let record: ArtifactRecord
    let version: ArtifactVersion

    var body: some View {
        switch record.kind {
        case .document: document
        case .canvas where (version.details.canvasType ?? .markdown) == .markdown && !version.details.sources.isEmpty: document
        case .canvas: canvas
        case .image: image
        case .fileChange: ArtifactFileChangeContent(version: version, text: store.artifactText(version) ?? "")
        }
    }

    private var missing: some View {
        Text("This item is no longer on disk.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
    }

    @ViewBuilder
    private var document: some View {
        if let text = store.artifactText(version) {
            let sources = version.details.sources.isEmpty ? [] : NativeResearchReportSafety.sources(version.details.sources)
            let resolved = CitationResolver.resolve(text: text, sources: sources, allowRecovery: true)
            VStack(alignment: .leading, spacing: 18) {
                CitedText(resolved: resolved, style: .document)
                if !resolved.sources.isEmpty {
                    SourcesRow(sources: resolved.sources, numbered: false)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .markdownImageProvider(NativeResearchImageProvider())
            .markdownInlineImageProvider(NativeResearchInlineImageProvider())
            .environment(\.openURL, OpenURLAction { url in
                NativeResearchReportSafety.destination(url.absoluteString) == nil ? .discarded : .systemAction
            })
        } else {
            missing
        }
    }

    @ViewBuilder
    private var canvas: some View {
        if let text = store.artifactText(version) {
            let artifact = Artifact(id: version.id, title: record.title, type: version.details.canvasType ?? .markdown,
                                    language: version.details.language ?? "", content: text)
            ArtifactPreview(artifact: artifact)
                .frame(minHeight: 460)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
        } else {
            missing
        }
    }

    @ViewBuilder
    private var image: some View {
        if let data = store.artifactData(version), let picture = NSImage(data: data) {
            Image(nsImage: picture)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: min(picture.size.width, 640), alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                .accessibilityLabel(version.details.prompt ?? store.libraryTitle(record))
        } else {
            Text("This image is no longer on disk.").font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
        }
    }
}

private struct ArtifactDiffCell: Hashable {
    enum Tone { case same, removed, added }
    let text: String
    let tone: Tone
}

private struct ArtifactDiffRow: Identifiable {
    let id: Int
    let left: ArtifactDiffCell?
    let right: ArtifactDiffCell?
    let gap: Bool
}

private struct ArtifactFileChangeContent: View {
    let version: ArtifactVersion
    let text: String

    private var details: ArtifactDetails { version.details }
    private var kind: NativeFileChangeKind { details.changeKind ?? .edited }

    private var change: NativeFileChange {
        NativeFileChange(path: details.filePath ?? version.fileName, kind: kind, movedFrom: details.movedFrom)
    }

    private var sides: (before: String, after: String) {
        switch kind {
        case .created: return ("", text)
        case .trashed: return (details.beforeText ?? text, "")
        case .edited: return (details.beforeText ?? "", text)
        case .moved, .directory: return ("", "")
        }
    }

    private var rows: [ArtifactDiffRow] {
        let (before, after) = sides
        guard before != after else { return [] }
        var rows: [ArtifactDiffRow] = []
        for hunk in NativeLineDiff.hunks(before: before, after: after) {
            if hunk.id > 0 { rows.append(ArtifactDiffRow(id: rows.count, left: nil, right: nil, gap: true)) }
            var removed: [String] = []
            var added: [String] = []
            func flush() {
                for index in 0..<max(removed.count, added.count) {
                    rows.append(ArtifactDiffRow(
                        id: rows.count,
                        left: index < removed.count ? ArtifactDiffCell(text: removed[index], tone: .removed) : nil,
                        right: index < added.count ? ArtifactDiffCell(text: added[index], tone: .added) : nil,
                        gap: false))
                }
                removed.removeAll()
                added.removeAll()
            }
            for line in hunk.lines {
                switch line {
                case .same(let value):
                    flush()
                    let cell = ArtifactDiffCell(text: value, tone: .same)
                    rows.append(ArtifactDiffRow(id: rows.count, left: cell, right: cell, gap: false))
                case .removed(let value): removed.append(value)
                case .added(let value): added.append(value)
                }
            }
            flush()
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(change.title).font(.system(size: 14, weight: .medium))
                if let path = details.filePath {
                    Text(path).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                }
                if let movedFrom = details.movedFrom, kind == .moved {
                    Text("from \(movedFrom)").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
            }
            if !details.contentAvailable {
                Text("The file's contents weren't kept.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            } else {
                if details.truncated {
                    Text("This change was too large to keep in full.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                let rows = rows
                if !rows.isEmpty { diff(rows) }
            }
        }
    }

    private func diff(_ rows: [ArtifactDiffRow]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                columnTitle("Before")
                Rectangle().fill(Theme.hairline).frame(width: 1)
                columnTitle("After")
            }
            .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            ForEach(rows) { row in
                HStack(spacing: 0) {
                    cell(row.left, gap: row.gap)
                    Rectangle().fill(Theme.hairline).frame(width: 1)
                    cell(row.right, gap: row.gap)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 4)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Changes to \(change.name)")
    }

    private func columnTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 7)
    }

    private func cell(_ cell: ArtifactDiffCell?, gap: Bool) -> some View {
        let tone = cell?.tone ?? .same
        let color: Color = tone == .removed ? .red : (tone == .added ? .green : Theme.textSecondary)
        let fill: Color = tone == .removed ? Color.red.opacity(0.08) : (tone == .added ? Color.green.opacity(0.08) : .clear)
        return Text(gap ? "…" : (cell?.text ?? ""))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(gap ? Theme.textSecondary : color)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 12).padding(.vertical, 1)
            .background(cell == nil ? Color.clear : fill)
            .textSelection(.enabled)
    }
}

private struct ArtifactReviseSheet: View {
    let onSend: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var change = ""

    private var trimmed: String { change.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What should change?").font(.system(size: 15, weight: .semibold))
            TextField("Describe the change", text: $change, axis: .vertical)
                .lineLimit(4...10)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("What should change")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Send") {
                    onSend(trimmed)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
