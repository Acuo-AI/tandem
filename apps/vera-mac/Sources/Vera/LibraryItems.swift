import AppKit
import SwiftUI

struct LibraryItemAction: Identifiable {
    let id: String
    let icon: InterfaceIcon
    let run: () -> Void
}

extension ChatStore {
    func libraryRevealURL(_ record: ArtifactRecord, _ version: ArtifactVersion) -> URL? {
        switch record.kind {
        case .image:
            return artifactFileURL(version)
        case .fileChange:
            let details = version.details
            let candidates = details.changeKind == .trashed
                ? [details.movedFrom, details.filePath] : [details.filePath, details.movedFrom]
            guard let path = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0) }) else {
                return nil
            }
            return URL(fileURLWithPath: path)
        case .document, .canvas:
            return nil
        }
    }

    func librarySuggestedName(_ record: ArtifactRecord, _ version: ArtifactVersion) -> String {
        if record.kind == .fileChange, let path = version.details.filePath {
            let name = URL(fileURLWithPath: path).lastPathComponent
            if !name.isEmpty { return name }
        }
        return ArtifactExporter.fileName(title: libraryTitle(record), fallback: record.kind.label,
                                         extension: URL(fileURLWithPath: version.fileName).pathExtension)
    }

    func libraryActions(_ record: ArtifactRecord, version: ArtifactVersion, revise: @escaping () -> Void,
                        save: @escaping (String) -> Void, copy: @escaping () -> Void) -> [LibraryItemAction] {
        let reveal = libraryRevealURL(record, version)
        let titles = ArtifactLibrarySelection.actionTitles(
            conversationExists: artifactConversationExists(record),
            contentKept: ArtifactLibrarySelection.contentKept(kind: record.kind, details: version.details),
            canReveal: reveal != nil)
        let name = librarySuggestedName(record, version)
        return titles.map { title in
            switch title {
            case ArtifactLibrarySelection.openTitle:
                LibraryItemAction(id: title, icon: .chat) { [weak self] in self?.openArtifactConversation(record) }
            case ArtifactLibrarySelection.reviseTitle:
                LibraryItemAction(id: title, icon: .edit, run: revise)
            case ArtifactLibrarySelection.saveTitle:
                LibraryItemAction(id: title, icon: .download) { save(name) }
            case ArtifactLibrarySelection.revealTitle:
                LibraryItemAction(id: title, icon: .folder) {
                    if let reveal { NSWorkspace.shared.activateFileViewerSelecting([reveal]) }
                }
            default:
                LibraryItemAction(id: title, icon: .copy, run: copy)
            }
        }
    }
}

struct LibraryItemHandlers {
    let open: (ArtifactRecord) -> Void
    let revise: (ArtifactRecord) -> Void
    let save: (ArtifactRecord, ArtifactVersion, String) -> Void
    let copy: (ArtifactRecord, ArtifactVersion) -> Void
    let copies: CopyFeedback
}

struct LibraryItemMenu: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    let record: ArtifactRecord
    let handlers: LibraryItemHandlers

    static func label(_ title: String) -> String { "More for \(title)" }

    var body: some View {
        if renderSafe {
            icon
        } else {
            Menu { LibraryItemMenuItems(record: record, handlers: handlers) } label: { icon.accessibilityHidden(false) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("More")
                .accessibilityLabel(Self.label(store.libraryTitle(record)))
        }
    }

    private var icon: some View {
        InterfaceIconView(icon: .more, size: InterfaceIconSize.small)
            .foregroundStyle(Theme.textSecondary)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
    }
}

struct LibraryItemMenuItems: View {
    @EnvironmentObject var store: ChatStore
    let record: ArtifactRecord
    let handlers: LibraryItemHandlers

    var body: some View {
        Button { handlers.open(record) } label: { Label { Text("Open") } icon: { InterfaceIcon.next.menuImage } }
        if let version = LibraryPreviewCache.shared.version(record, store: store) {
            ForEach(store.libraryActions(
                record, version: version, revise: { handlers.revise(record) },
                save: { handlers.save(record, version, $0) }, copy: { handlers.copy(record, version) })) { action in
                Button(action: action.run) { Label { Text(action.id) } icon: { action.icon.menuImage } }
            }
        }
    }
}

struct LibraryGrid: View {
    let records: [ArtifactRecord]
    let handlers: LibraryItemHandlers
    @FocusState private var focusedID: String?
    @Environment(\.rowShotFocusFirst) private var shotFocusFirst

    static let columns = [GridItem(.adaptive(minimum: 220, maximum: 360), spacing: 20, alignment: .top)]

    var body: some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 26) {
            ForEach(records) { record in
                LibraryCard(record: record, handlers: handlers, focus: $focusedID, shotFocused: shotFocusFirst && record.id == records.first?.id)
            }
        }
        .onChange(of: records.map(\.id)) { _, ids in focusedID = RowFocus.kept(focusedID, in: ids) }
    }
}

struct LibraryCard: View {
    @EnvironmentObject var store: ChatStore
    let record: ArtifactRecord
    let handlers: LibraryItemHandlers
    var focus: FocusState<String?>.Binding
    var shotFocused = false
    @State private var hovering = false
    @FocusState private var menuFocused: Bool

    private var focused: Bool { focus.wrappedValue == record.id || shotFocused }

    var body: some View {
        Button { handlers.open(record) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear
                    .aspectRatio(1.75, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .top) { LibraryPreview(record: record) }
                    .overlay(alignment: .bottomLeading) {
                        if let outcome = handlers.copies.outcome(for: record.id) {
                            CopyFeedbackBadge(outcome: outcome).padding(10)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .stroke(focused ? Theme.accent : hovering ? Theme.textSecondary.opacity(0.5) : Theme.hairline,
                                lineWidth: focused ? RowFocus.outline + 0.5 : 1))
                Text(store.libraryTitle(record)).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1).truncationMode(.tail)
                    .padding(.top, 10).padding(.horizontal, 4)
                Text(LibraryTime.card(record)).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .padding(.top, 2).padding(.horizontal, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused(focus, equals: record.id)
        .onKeyPress(.return) { handlers.open(record); return .handled }
        .accessibilityLabel("\(record.kind.label), \(store.libraryTitle(record))")
        .accessibilityValue(LibraryTime.activity(record))
        .accessibilityHint("Opens it")
        .overlay(alignment: .topTrailing) {
            LibraryItemMenu(record: record, handlers: handlers)
                .focused($menuFocused)
                .background(Circle().fill(Theme.surface.opacity(0.92)))
                .padding(8)
                .opacity(RowFocus.showsMenu(hovering: hovering, focused: focused, menuFocused: menuFocused) ? 1 : 0)
        }
        .onHover { hovering = $0 }
        .contextMenu { LibraryItemMenuItems(record: record, handlers: handlers) }
    }
}

struct LibraryList: View {
    let records: [ArtifactRecord]
    let handlers: LibraryItemHandlers
    @FocusState private var focusedID: String?
    @Environment(\.rowShotFocusFirst) private var shotFocusFirst

    var body: some View {
        LazyVStack(spacing: 2) {
            ForEach(records) { record in
                LibraryListRow(record: record, handlers: handlers, focus: $focusedID, shotFocused: shotFocusFirst && record.id == records.first?.id)
            }
        }
        .onChange(of: records.map(\.id)) { _, ids in focusedID = RowFocus.kept(focusedID, in: ids) }
    }
}

struct LibraryListRow: View {
    @EnvironmentObject var store: ChatStore
    let record: ArtifactRecord
    let handlers: LibraryItemHandlers
    var focus: FocusState<String?>.Binding
    var shotFocused = false
    @State private var hovering = false

    private var focused: Bool { focus.wrappedValue == record.id || shotFocused }

    var body: some View {
        HStack(spacing: 12) {
            Button { handlers.open(record) } label: {
                HStack(spacing: 12) {
                    InterfaceIconView(icon: record.kind.icon, size: InterfaceIconSize.small)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.hairline, lineWidth: 1))
                    Text(store.libraryTitle(record)).font(.system(size: 13)).foregroundStyle(Theme.textPrimary)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 12)
                    Text(LibraryTime.activity(record)).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .lineLimit(1).fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused(focus, equals: record.id)
            .onKeyPress(.return) { handlers.open(record); return .handled }
            .accessibilityLabel("\(record.kind.label), \(store.libraryTitle(record))")
            .accessibilityValue(LibraryTime.activity(record))
            .accessibilityHint("Opens it")
            LibraryItemMenu(record: record, handlers: handlers)
                .copyFeedback(handlers.copies, id: record.id, placement: .before)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering || focused ? Theme.surfaceHover : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? Theme.accent : Color.clear, lineWidth: RowFocus.outline))
        .onHover { hovering = $0 }
        .contextMenu { LibraryItemMenuItems(record: record, handlers: handlers) }
    }
}
