import Foundation

@MainActor
extension SelfTest {
    static func runSidebarDestinations() throws {
        let require = NativeTaskFixture.require
        let headerRoom = TandemSidebar.contextWidth - 2 * SidebarRoundButtonStyle.size - 16 - 3 * 8
        try require(SidebarBrandHeader.titleSize > 16 && headerRoom >= SidebarBrandHeader.markSize + 100,
                    "The larger Tandem name and logo fit beside search and new chat")
        let primary = SidebarDestination.primary
        let secondary = SidebarDestination.secondary
        try require(primary == [.chats, .tasks, .library, .scheduled, .integrations], "The global rail lists Home, the work list, Library, Scheduled and Plugins")
        try require(secondary == [.projects, .memory], "The More menu lists Projects and Memory")
        try require(!SidebarDestination.allCases.map(\.title).contains { ["Pulse", "Workflows", "Activity"].contains($0) },
                    "Pulse, Workflows and Activity are no longer destinations")
        try require(Set(primary).isDisjoint(with: secondary), "No destination appears in both the rail and the More menu")
        try require(Set(primary).union(secondary) == Set(SidebarDestination.allCases) && primary.count + secondary.count == SidebarDestination.allCases.count, "Every destination is reachable exactly once")

        let reachable = AppSection.allCases
        for section in reachable {
            try require(SidebarDestination.library.isSelected(section: section) == (section == .artifacts), "Library is selected only for the library section")
            try require(SidebarDestination.chats.isSelected(section: section) == (section == .chat), "Chats is selected only for the chats section")
            let selected = SidebarDestination.allCases.filter { $0.isSelected(section: section) }.count + (section == .companion ? 1 : 0)
            try require(selected == 1, "Exactly one sidebar row is selected for \(section.rawValue)")
        }

        try require(!SidebarDestination.chats.isSelected(section: .chat, showingConversation: true), "Chats steps aside while a listed conversation row is selected")
        for section in reachable {
            let shown = SidebarDestination.allCases.filter { $0.isSelected(section: section, showingConversation: true) }.count
                + (section == .companion ? 1 : 0) + (section == .chat ? 1 : 0)
            try require(shown == 1, "Exactly one sidebar row is selected for \(section.rawValue) while a conversation row is shown")
        }
        try require(SidebarDestination.allCases.allSatisfy { !$0.title.isEmpty && $0.glyph.image != nil }, "Every destination has a title and an icon")
        for section in [AppSection.chat, .companion, .projects] {
            try require(SidebarDestination.primary.filter { $0.isRailSelected(section: section) } == [.chats],
                        "Home stays selected through ordinary, companion and project navigation")
        }
        try require(AppSection.artifacts.title == "Library", "The artifacts section is called Library")
    }
}
