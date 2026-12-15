import SwiftUI

@MainActor
enum MacCommandsSelftest {
    static func run() throws {
        let require = NativeTaskFixture.require
        let expected = ["⌘N", "⌥⌘N", "⌘K", "⌃⌘S", "⌘[", "⌘]", "⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⌘/"]
        let commands = MacCommand.allCases
        let shown = commands.map { $0.shortcut.symbols }
        try require(shown == expected && Set(shown).count == commands.count, "Each menu command has its own shortcut")
        try require(commands.allSatisfy { !$0.shortcut.name.isEmpty && $0.shortcut.spoken.contains("Command") },
                    "The menu and shortcut list provide accessible names")
        let groups = MacShortcut.groups(quickAsk: .default)
        let listed = groups.flatMap(\.rows).map(\.symbols)
        try require(Set(shown).isSubset(of: Set(listed)) && Set(listed).count == listed.count,
                    "The list covers every menu key once and leaves the existing shortcuts available")
        try require(listed.contains("⌥⇧Space") && listed.contains("⇧⌘K") && listed.contains("⇧⌘N") && listed.contains("⌘U"),
                    "Quick ask, Context, Add Schedule and attachments keep their keys")
        try require(!MacShortcut.groups(quickAsk: nil).flatMap(\.rows).contains { $0.name == "Quick ask" },
                    "An unregistered global shortcut is not shown as active")
        let occupied = ["command+n", "option+command+n", "command+k", "control+command+s",
                        "command+leftbracket", "command+rightbracket", "command+1", "command+2",
                        "command+3", "command+4", "command+5", "command+slash"]
        for (taken, token) in zip(commands, occupied) {
            guard let active = CompanionShortcut(configValue: token) else {
                throw NativeTaskFixture.Failure.assertion("Invalid test shortcut")
            }
            let menu = commands.map { $0.shortcut(avoiding: active) }
            let help = MacShortcut.groups(quickAsk: active).flatMap(\.rows)
            try require(zip(commands, menu).allSatisfy { command, value in
                let changed = value.symbols != command.shortcut.symbols
                return changed == (command == taken) && !value.matches(active)
                    && help.contains { $0.name == value.name && $0.symbols == value.symbols && $0.spoken == value.spoken }
            }, "Only the conflicting key changes and its menu and Help agree")
            try require(Set(help.map(\.symbols)).count == help.count && help.contains { $0.name == "Quick ask" && $0.symbols == active.symbols },
                        "A custom Quick ask stays available without taking another command")
        }
        let activeSearch = CompanionShortcut(configValue: "command+k")
        try require(MacCommand.search.shortcut(avoiding: activeSearch).symbols == "⌥⌘K"
                    && MacCommand.search.shortcut(avoiding: .default).symbols == "⌘K"
                    && MacCommand.search.shortcut(avoiding: nil).symbols == "⌘K",
                    "Search follows the active shortcut and restores its key as soon as it is free")
        var calls: [MacCommand] = []
        let window = MacWindowActions(collapsed: true, canGoBack: false, canGoForward: true) { calls.append($0) }
        for command in commands where window.enabled(command) { window.perform(command) }
        try require(!calls.contains(.back) && calls.contains(.forward) && calls.contains(.search),
                    "The focused window supplies the directions and search action")
        try require(window.title(.sidebar) == "Show Sidebar" && window.title(.companion) == "Companion",
                    "The collapsed menu and companion have clear names")
        let store = ChatStore()
        store.newConversation()
        let original = store.selectedID
        store.draft = "Keep this draft"
        store.newConversation()
        try require(store.selectedID == original && store.draft == "Keep this draft", "The new chat action preserves an unsent draft")
        print("  Mac shortcuts OK")
    }
}
