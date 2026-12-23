import Foundation

enum SidebarSearchSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Sidebar search: " + message) }
    }

    @MainActor static func run() throws {
        try require(SidebarRoundButtonStyle.size == ConversationTopBarMetrics.height,
                    "Search and new chat match the companion controls")
        try require(SidebarSearch.line("Desk checklist") == "No results for \u{201C}Desk checklist\u{201D}.", "the line names what was searched for")
        let long = SidebarSearch.line(String(repeating: "seedling ", count: 12))
        try require(long.unicodeScalars.count <= SidebarSearch.shownScalars + 20 && long.hasSuffix("...\u{201D}."), "a very long search is cut short in the line")
        for text in [SidebarSearch.line("Desk checklist"), SidebarSearch.clear] {
            try require(!text.localizedCaseInsensitiveContains(AppLocationsSelftest.previousName) && !text.contains("\u{2014}") && !text.contains("\u{2013}"), "the words are plain: \(text)")
        }
    }
}
