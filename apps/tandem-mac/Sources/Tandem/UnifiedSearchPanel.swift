import SwiftUI

struct UnifiedSearchPanel: View {
    struct Request: Equatable {
        let query: String
        let scope: UnifiedSearch.Scope
        let revision: Int

        func sameSearch(as other: Request?) -> Bool { query == other?.query && scope == other?.scope }
    }

    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.renderSafe) private var renderSafe
    @FocusState private var focused: Bool
    @State private var search = UnifiedSearch()
    @State private var text: String
    @State private var scope = UnifiedSearch.Scope.all
    @State private var revision = 0
    @State private var finished: Request?
    @State private var awaiting: Request?
    @State private var results = UnifiedSearch.Results()
    @State private var selected: UnifiedSearch.Target?
    let open: (UnifiedSearch.Target) -> Void

    init(text: String = "", open: @escaping (UnifiedSearch.Target) -> Void) {
        _text = State(initialValue: text)
        self.open = open
    }

    private var request: Request {
        Request(query: text.trimmingCharacters(in: .whitespacesAndNewlines), scope: scope, revision: revision)
    }

    var body: some View {
        let current = request
        VStack(spacing: 0) {
            field
            Picker("Search in", selection: $scope) {
                ForEach(UnifiedSearch.Scope.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 18)
            .padding(.bottom, 14)
            .onChange(of: scope) { focused = true }
            if !current.query.isEmpty {
                Divider()
                Group {
                    if finished != current {
                        ProgressView("Searching…").controlSize(.small)
                    } else if results.rows.isEmpty && !results.incomplete {
                        SidebarNoMatches(query: current.query, onClear: clear)
                    } else {
                        resultList
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 360)
            }
        }
        .frame(width: 600)
        .background(Theme.bg)
        .foregroundStyle(Theme.textPrimary)
        .onAppear { focused = true }
        .onExitCommand { dismiss() }
        .onChange(of: current) { _, next in
            if !next.sameSearch(as: awaiting) { awaiting = nil }
        }
        .onReceive(store.$conversations.dropFirst()) { _ in revision &+= 1 }
        .onReceive(store.$projects.dropFirst()) { _ in revision &+= 1 }
        .onReceive(store.$artifactRecords.dropFirst()) { _ in revision &+= 1 }
        .onReceive(store.$companionThreadID.dropFirst()) { _ in revision &+= 1 }
        .onReceive(store.$scheduleRuns.dropFirst()) { _ in revision &+= 1 }
        .onReceive(store.$scheduleRunStarts.dropFirst()) { _ in revision &+= 1 }
        .task(id: current) {
            let source = UnifiedSearch.Source(store)
            guard let updated = try? await search.results(source, text: current.query, scope: current.scope),
                  !Task.isCancelled, request == current else { return }
            if !current.sameSearch(as: finished) || !updated.rows.contains(where: { $0.id == selected }) {
                selected = updated.rows.first?.id
            }
            results = updated
            finished = current
            if current.sameSearch(as: awaiting) { submit() }
            awaiting = nil
            if !current.query.isEmpty && updated.rows.isEmpty && !updated.incomplete {
                AccessibilityNotification.Announcement(SidebarSearch.line(current.query)).post()
            }
        }
    }

    private var field: some View {
        HStack(spacing: 12) {
            InterfaceIconView(icon: .search, size: 18).foregroundStyle(Theme.textSecondary)
            TextField("Search chats, messages and documents", text: $text)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search chats, messages and documents")
                .font(.system(size: 17))
                .focused($focused)
                .onSubmit(submit)
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.downArrow) { move(1) }
            if !text.isEmpty && (finished != request || !results.rows.isEmpty || results.incomplete || request.query.isEmpty) {
                Button(action: clear) { InterfaceIconView(icon: .clear, size: 15) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel(SidebarSearch.clear)
            }
            Button("Cancel") { dismiss() }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .frame(height: 56)
    }

    private var resultList: some View {
        ScrollViewReader { proxy in
            ShotSafeScroll(renderSafe: renderSafe) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if results.incomplete {
                        HStack {
                            Text("Some chats couldn’t be searched.")
                            Button("Try again") { revision &+= 1 }
                        }
                        .padding(10)
                    }
                    ForEach(results.rows.indices, id: \.self) { index in
                        let row = results.rows[index]
                        if index == 0 || results.rows[index - 1].kind != row.kind {
                            Text(row.kind.rawValue)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.top, 10)
                                .padding(.bottom, 3)
                                .accessibilityAddTraits(.isHeader)
                        }
                        item(row).id(row.id)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            .onChange(of: selected) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func item(_ row: UnifiedSearch.Row) -> some View {
        let active = row.id == selected
        return Button { open(row.id) } label: {
            HStack(spacing: 12) {
                InterfaceIconView(icon: icon(row.kind), size: 16)
                    .foregroundStyle(active ? Theme.accent : Theme.textSecondary)
                VStack(alignment: .leading, spacing: 3) {
                    highlighted(row.title).font(.system(size: 14)).lineLimit(2)
                    if let detail = row.detail, !detail.isEmpty {
                        highlighted(detail).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if active {
                    InterfaceIconView(icon: .goForward, size: 14).foregroundStyle(Theme.accent).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(active ? Theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func highlighted(_ value: String) -> Text {
        var string = AttributedString(value)
        if let range = UnifiedSearch.range(of: request.query, in: value),
           let match = Range(range, in: string) {
            string[match].foregroundColor = Theme.accent
            string[match].inlinePresentationIntent = .stronglyEmphasized
        }
        return Text(string)
    }

    private func icon(_ kind: UnifiedSearch.Kind) -> InterfaceIcon {
        switch kind {
        case .projects: .folder
        case .chats: .chat
        case .messages: .reply
        case .companion: .companion
        case .documents: .document
        }
    }

    private func clear() {
        text = ""
        focused = true
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        guard finished == request, !results.rows.isEmpty else { return .ignored }
        selected = UnifiedSearch.next(in: results.rows, selected: selected, offset: offset)
        if let row = results.rows.first(where: { $0.id == selected }) {
            AccessibilityNotification.Announcement([row.title, row.detail].compactMap { $0 }.joined(separator: ", ")).post()
        }
        return .handled
    }

    private func submit() {
        guard !request.query.isEmpty else { return }
        guard finished == request else { awaiting = request; return }
        if let selected { open(selected) }
    }
}
