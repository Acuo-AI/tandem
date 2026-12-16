import AppKit
import SwiftUI

struct VaultSettingsTab: View {
    @EnvironmentObject private var store: ChatStore
    @StateObject private var model: VaultModel
    @FocusState private var focused: Focus?
    @State private var searchVisible = false
    @State private var returnTo: Focus?
    @State private var window: NSWindow?

    private enum Focus: Hashable { case add, search, item(UUID) }

    init(fixture: VaultModel? = nil) {
        _model = StateObject(wrappedValue: fixture ?? VaultModel())
    }

    var body: some View {
        Group {
            switch model.page {
            case .loading: ProgressView().controlSize(.small)
            case .setup:
                VStack {
                    gate("Set up Vault", detail: "Your logins, cards and contacts stay encrypted on this Mac. They don’t sync. If you lose this Mac or start over with a new companion, you may lose access to these items.", button: "Set Up Vault") {
                        model.perform(.enroll)
                    }
                    PrivateSiteSessions(sites: store.privateSites)
                }.padding(.horizontal, 20)
            case .ready: contents
            case .locked:
                gate("Vault is locked", detail: "Open Vault while you’re signed in and this Mac is unlocked.", button: "Open Vault") { open() }
            case .unavailable:
                gate("Can’t open Vault", detail: "Check that your login keychain is unlocked and Tandem can access it. If the key or saved data is missing, restore a trusted copy.", button: "Try Again") { open() }
            case .changed:
                gate("Vault changed", detail: "Reload your saved items before making another change.", button: "Reload") { open() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(VaultWindowReader { host in
            window = host
            if let host, store.settingsTab == .vault { protect(host) }
        })
        .onAppear { if store.settingsTab == .vault { open() } }
        .onDisappear { close() }
        .onChange(of: store.settingsTab) { _, next in
            if next == .vault { open() } else { close() }
        }
        .onChange(of: store.companionThreadID) { old, new in
            close()
            if old == nil, new != nil, !store.isResettingCompanion, store.settingsTab == .vault { open() }
        }
        .onChange(of: store.isResettingCompanion) { _, resetting in if resetting { close() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if let host = note.object as? NSWindow, host === window { close() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in close() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in close() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: .init("com.apple.screenIsLocked"))) { _ in close() }
        .onReceive(NotificationCenter.default.publisher(for: VaultPrivacy.capture)) { _ in close() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if store.settingsTab == .vault, model.page != .locked, !VaultSession.unlocked { close() }
        }
        .sheet(item: $model.editor, onDismiss: restoreFocus) { entry in
            VaultEditor(model: model, draft: entry)
        }
        .privacySensitive()
    }

    private func protect(_ window: NSWindow) {
        VaultPrivacy.window = window
        if let session = store.sharedWindow, session.inputPID == getpid(),
           session.inputWindow == CGWindowID(window.windowNumber) { store.endWindowSharing() }
    }

    private func open() {
        if let window { protect(window) }
        guard !ScreenshotPicker.isCapturing else { close(); return }
        model.open(store)
    }

    private func close() {
        model.clear()
        searchVisible = false
        returnTo = nil
        focused = nil
        if VaultPrivacy.window === window { VaultPrivacy.window = nil }
    }

    private func restoreFocus() {
        if let selection = model.focus {
            focused = .item(selection.id)
            model.focus = nil
        } else if case .item(let id) = returnTo, !model.catalog.rows(model.category, matching: model.query).contains(where: { $0.selection.id == id }) {
            focused = .add
        } else {
            focused = returnTo
        }
        returnTo = nil
    }

    private func gate(_ title: String, detail: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            InterfaceIconView(icon: .locked, size: 34).foregroundStyle(Theme.accent)
            Text(title).font(.title2.weight(.semibold))
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button(button, action: action).buttonStyle(.borderedProminent).disabled(model.busy).padding(.top, 4)
        }
        .frame(width: 366)
    }

    private var contents: some View {
        VStack(spacing: 0) {
            controls
                .frame(maxWidth: 704)
                .padding(.horizontal, 20)
                .padding(.top, 16)
            if searchVisible { search.frame(maxWidth: 704).padding(.horizontal, 20).padding(.top, 12) }
            ScrollViewReader { proxy in
                Form {
                    if model.category == .card { VaultPayments(model: model) }
                    if model.category == .all && model.query.isEmpty { PrivateSiteSessions(sites: store.privateSites) }
                    let rows = model.catalog.rows(model.category, matching: model.query)
                    if rows.isEmpty {
                        ContentUnavailableView {
                            Label {
                                Text(model.query.isEmpty ? emptyTitle : "No matching items")
                            } icon: {
                                InterfaceIconView(icon: model.query.isEmpty ? model.category.icon : .search, size: 32)
                            }
                        } description: {
                            Text(model.query.isEmpty ? "Choose Add Item to save a login, card or contact." : "Try another search or choose All.")
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Section {
                            ForEach(rows, id: \.selection.id) { row in
                                item(row).id(row.selection.id)
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .onChange(of: focused) { _, next in
                    if case .item(let id) = next { proxy.scrollTo(id) }
                }
            }
        }
        .disabled(model.busy)
    }

    private var emptyTitle: String {
        switch model.category {
        case .all: "Your Vault is empty"
        case .card: "No saved cards"
        case .contact: "No saved contacts"
        case .login: "No saved logins"
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("Show items", selection: $model.category) {
                ForEach(VaultCategory.allCases) { category in
                    Text("\(category.rawValue)  \(model.catalog.rows(category).count)").tag(category)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            Spacer(minLength: 0)
            Button {
                searchVisible = true
                focused = .search
            } label: {
                InterfaceIconView(icon: .search, size: 15)
            }
            .accessibilityLabel("Search Vault")
            .keyboardShortcut("f")
            .help("Search Vault")
            Menu("Add Item") {
                ForEach([VaultCategory.login, .card, .contact]) { category in
                    Button {
                        returnTo = .add
                        model.editor = VaultEntry(category)
                    } label: {
                        Label { Text(category.singular.capitalized) } icon: { InterfaceTabImage.image(category.icon) }
                    }
                }
            }
            .fixedSize()
            .focused($focused, equals: .add)
        }
    }

    private var search: some View {
        HStack {
            InterfaceIconView(icon: .search, size: 15).foregroundStyle(.secondary)
            TextField("Search Vault", text: $model.query)
                .textFieldStyle(.plain)
                .focused($focused, equals: .search)
                .onExitCommand { endSearch() }
            Button(action: endSearch) { InterfaceIconView(icon: .clear, size: 15) }
                .accessibilityLabel("Close search")
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused == .search ? Color.accentColor : Theme.hairline, lineWidth: 1))
    }

    private func endSearch() {
        searchVisible = false
        model.query = ""
        focused = .add
    }

    private func item(_ row: CompanionVault.Summary) -> some View {
        Button {
            returnTo = .item(row.selection.id)
            model.perform(.edit(row))
        } label: {
            HStack(spacing: 12) {
                InterfaceIconView(icon: row.category.icon, size: 18)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 31, height: 31)
                    .background(Theme.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.heading(model.catalog)).fontWeight(.medium)
                    let detail = row.detail(model.catalog)
                    if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                Spacer()
                if row.selection == model.catalog.preferred {
                    Text("Default").font(.caption).foregroundStyle(.secondary)
                }
                InterfaceIconView(icon: .next, size: 13).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($focused, equals: .item(row.selection.id))
    }
}

@MainActor
enum VaultPrivacy {
    static weak var window: NSWindow?
    static weak var checkout: NSWindow?
    static let capture = Notification.Name("VaultWillCapture")

    static var windowIDs: [CGWindowID] {
        [window, checkout].compactMap { $0 }.flatMap { host in
            ([host] + (host.childWindows ?? [])).compactMap { CGWindowID(exactly: $0.windowNumber) }
        }
    }

    static func contains(_ id: CGWindowID) -> Bool { windowIDs.contains(id) }

    static func hideForCapture() {
        guard window != nil || checkout != nil else { return }
        window?.orderOut(nil)
        checkout?.orderOut(nil)
        NotificationCenter.default.post(name: capture, object: nil)
    }
}

private struct VaultWindowReader: NSViewRepresentable {
    let changed: (NSWindow?) -> Void

    final class Reader: NSView {
        var changed: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Task { @MainActor [weak self] in self?.changed?(self?.window) }
        }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.changed = changed
        return view
    }

    func updateNSView(_ view: Reader, context: Context) { view.changed = changed }
}
