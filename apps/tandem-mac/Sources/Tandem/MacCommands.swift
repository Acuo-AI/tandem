import SwiftUI

enum MacCommand: CaseIterable {
    case newChat, newWindow, search, sidebar, back, forward
    case companion, tasks, library, scheduled, plugins, shortcuts

    var shortcut: MacShortcut {
        switch self {
        case .newChat: MacShortcut("New Chat", "n")
        case .newWindow: MacShortcut("New Window", "n", [.option, .command])
        case .search: MacShortcut("Search", "k")
        case .sidebar: MacShortcut("Show or Hide Sidebar", "s", [.control, .command])
        case .back: MacShortcut("Back", "[")
        case .forward: MacShortcut("Forward", "]")
        case .companion: MacShortcut("Companion", "1")
        case .tasks: MacShortcut(SidebarDestination.tasks.title, "2")
        case .library: MacShortcut(SidebarDestination.library.title, "3")
        case .scheduled: MacShortcut(SidebarDestination.scheduled.title, "4")
        case .plugins: MacShortcut(SidebarDestination.integrations.title, "5")
        case .shortcuts: MacShortcut("Keyboard Shortcuts", "/")
        }
    }
    func shortcut(avoiding active: CompanionShortcut?) -> MacShortcut {
        let standard = shortcut
        guard standard.matches(active) else { return standard }
        let alternate: EventModifiers = switch self {
        case .newChat, .newWindow: [.option, .shift, .command]
        default: standard.modifiers.union(.option)
        }
        return MacShortcut(standard.name, standard.key, alternate)
    }
}

struct MacShortcut {
    let name: String
    let key: KeyEquivalent
    let modifiers: EventModifiers
    let symbols: String
    let spoken: String
    private let registration: CompanionShortcut?

    init(_ name: String, _ key: KeyEquivalent, _ modifiers: EventModifiers = .command) {
        self.name = name
        self.key = key
        self.modifiers = modifiers
        let parts: [(EventModifiers, String, String)] = [
            (.control, "⌃", "Control"), (.option, "⌥", "Option"), (.shift, "⇧", "Shift"), (.command, "⌘", "Command")
        ]
        let active = parts.filter { modifiers.contains($0.0) }
        let letter = key == .return ? "Return" : String(key.character).uppercased()
        let word = ["[": "Left bracket", "]": "Right bracket", "/": "Slash", ",": "Comma"][letter] ?? letter
        symbols = active.map(\.1).joined() + letter
        spoken = (active.map(\.2) + [word]).joined(separator: " ")
        let token = ["[": "leftbracket", "]": "rightbracket", "/": "slash", ",": "comma"][letter] ?? letter
        registration = CompanionShortcut(configValue: (active.map(\.2) + [token]).joined(separator: "+"))
    }

    func matches(_ active: CompanionShortcut?) -> Bool {
        guard let active else { return false }
        return registration == active
    }

    struct Group {
        let title: String
        let rows: [Row]
    }

    struct Row {
        let name: String
        let symbols: String
        let spoken: String
    }

    var row: Row { Row(name: name, symbols: symbols, spoken: spoken) }

    static let context = MacShortcut("Chat Context", "k", [.shift, .command])

    static func groups(quickAsk: CompanionShortcut?) -> [Group] {
        func rows(_ commands: [MacCommand]) -> [Row] { commands.map { $0.shortcut(avoiding: quickAsk).row } }
        var chat = rows([.newChat, .search])
        if let quickAsk { chat.append(Row(name: "Quick ask", symbols: quickAsk.symbols, spoken: quickAsk.displayName)) }
        chat += [MacShortcut("Add Files or Photos", "u"), context,
                 MacShortcut("Send Message", .return, []), MacShortcut("New Line", .return, .shift)].map(\.row)
        return [
            Group(title: "Chat", rows: chat),
            Group(title: "Go", rows: rows([.back, .forward, .companion, .tasks, .library, .scheduled, .plugins])),
            Group(title: "Window", rows: rows([.newWindow, .sidebar]) + [MacShortcut("Settings", ",").row]),
            Group(title: "More", rows: [MacShortcut("Add Schedule", "n", [.shift, .command]).row,
                                      MacShortcut("Save", "s").row] + rows([.shortcuts]))
        ]
    }
}

struct MacWindowActions {
    let collapsed: Bool
    let canGoBack: Bool
    let canGoForward: Bool
    let perform: (MacCommand) -> Void

    func title(_ command: MacCommand) -> String {
        if command == .sidebar { return collapsed ? "Show Sidebar" : "Hide Sidebar" }
        return command.shortcut.name
    }

    func enabled(_ command: MacCommand) -> Bool {
        switch command {
        case .back: canGoBack
        case .forward: canGoForward
        default: true
        }
    }
}

private struct MacWindowKey: FocusedValueKey {
    typealias Value = MacWindowActions
}

private struct ChatContextKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

extension FocusedValues {
    var chatContextPresented: Binding<Bool>? {
        get { self[ChatContextKey.self] }
        set { self[ChatContextKey.self] = newValue }
    }

    var macWindowActions: MacWindowActions? {
        get { self[MacWindowKey.self] }
        set { self[MacWindowKey.self] = newValue }
    }
}

struct MacCommands: Commands {
    let quickAsk: CompanionShortcut?
    @FocusedValue(\.macWindowActions) private var window
    @FocusedValue(\.chatContextPresented) private var context
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item(.newChat)
            item(.newWindow)
        }
        CommandGroup(after: .sidebar) {
            item(.search)
            if let context {
                Button(MacShortcut.context.name) {
                    guard NSApp.modalWindow == nil, NSApp.keyWindow?.sheetParent == nil, NSApp.keyWindow?.attachedSheet == nil else { return }
                    context.wrappedValue.toggle()
                }
                .keyboardShortcut(MacShortcut.context.key, modifiers: MacShortcut.context.modifiers)
            }
            item(.sidebar)
        }
        CommandMenu("Go") {
            item(.back)
            item(.forward)
            Divider()
            item(.companion)
            item(.tasks)
            item(.library)
            item(.scheduled)
            item(.plugins)
        }
        CommandGroup(after: .help) {
            item(.shortcuts)
        }
    }

    private func item(_ command: MacCommand) -> some View {
        let shortcut = command.shortcut(avoiding: quickAsk)
        return Button(window?.title(command) ?? shortcut.name) {
            guard NSApp.modalWindow == nil, NSApp.keyWindow?.sheetParent == nil, NSApp.keyWindow?.attachedSheet == nil else { return }
            if let window { window.perform(command) }
            else if command == .newWindow { openWindow(id: "main") }
        }
        .keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
        .disabled(!(window?.enabled(command) ?? (command == .newWindow)))
    }
}

struct MacShortcutList: View {
    let quickAsk: CompanionShortcut?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let groups = MacShortcut.groups(quickAsk: quickAsk)
        VStack(alignment: .leading, spacing: 22) {
            Text(MacCommand.shortcuts.shortcut.name)
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 32) {
                VStack(alignment: .leading, spacing: 21) {
                    section(groups[0])
                    section(groups[2])
                }
                VStack(alignment: .leading, spacing: 21) {
                    section(groups[1])
                    section(groups[3])
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(24)
        .frame(width: 612)
        .background(Theme.bg)
        .onExitCommand { dismiss() }
    }

    private func section(_ group: MacShortcut.Group) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(group.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                .accessibilityAddTraits(.isHeader)
            ForEach(group.rows, id: \.name) { row in
                HStack {
                    Text(row.name)
                    Spacer(minLength: 8)
                    Text(row.symbols)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 5))
                }
                .font(.system(size: 13))
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isStaticText)
                .accessibilityLabel(row.name)
                .accessibilityValue(row.spoken)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
