import Foundation

@MainActor
enum TasksPaneSelftest {
    static let require = NativeTaskFixture.require

    static func run() throws {
        try require(TasksPane.headerTop() + 12 == WindowStripMetrics.centre, "The pane and chat controls line up")
        try onlyInCompanion()
        try exclusive()
        try remembered()
        let store = seeded()
        try picking(store)
        try sameList(store)
        try chatTarget(store)
        CompanionShotFixture.removeLeftovers()
        print("  work pane OK (companion only, one side pane, remembered, pick and back, same list, chat target)")
    }

    static func seeded() -> ChatStore {
        let store = CompanionShotFixture.store()
        store.conversations.insert(Conversation(id: TasksShot.chat, title: "Garden plans", messages: [], updatedAt: Date()), at: 0)
        store.nativeTaskReferences = TasksShot.listReferences().all
        store.openCompanionThread()
        return store
    }

    static func onlyInCompanion() throws {
        try require(ConversationTopBarModel.showsTasks(companion: true) && !ConversationTopBarModel.showsTasks(companion: false),
                    "Only the companion conversation's bar has the list button")
        let store = CompanionShotFixture.store()
        store.newConversation()
        let focused = CompanionProfileState.available(section: store.section, companionThread: store.isCompanionThread(store.selectedID))
        store.openCompanionThread()
        let companion = CompanionProfileState.available(section: store.section, companionThread: store.isCompanionThread(store.selectedID))
        try require(!focused && companion, "The pane is offered in the companion conversation and not in an ordinary chat")
        var state = CompanionProfileState(launchedAt: Date(timeIntervalSince1970: 1_800_000_000))
        state.openTasks(now: Date())
        try require(CompanionSidePane.shown(state, available: true) == .tasks && CompanionSidePane.shown(state, available: false) == nil,
                    "An open pane never shows outside the companion conversation")
    }

    static func exclusive() throws {
        let launch = Date(timeIntervalSince1970: 1_800_000_000)
        var state = CompanionProfileState(launchedAt: launch)
        state.open()
        state.openTasks(now: launch.addingTimeInterval(60))
        try require(state.tasksOpen && !state.isOpen && state.pane == .tasks, "Opening the list closes the profile")
        try require(state.lastClosed == launch.addingTimeInterval(60), "Replacing the profile counts as closing it")
        state.toggle(now: launch.addingTimeInterval(120))
        try require(state.isOpen && !state.tasksOpen, "Opening the profile closes the list")
        try require(state.lastClosed == launch.addingTimeInterval(60), "Closing the list does not move the profile's last close")
        state.toggleTasks(now: launch.addingTimeInterval(180))
        try require(state.tasksOpen && !state.isOpen, "The list button replaces the open profile")
        state.toggleTasks(now: launch.addingTimeInterval(240))
        try require(!state.sideOpen && state.lastClosed == launch.addingTimeInterval(180), "Pressing the list button again closes it")
    }

    static func remembered() throws {
        let launch = Date(timeIntervalSince1970: 1_800_000_000)
        var state = CompanionProfileState(launchedAt: launch)
        try require(!state.sideOpen, "Both panes start closed")
        state.toggleTasks(now: launch)
        let kept = state
        try require(kept.tasksOpen && kept == state, "The open pane is kept in the same state as the profile's")
        state.close(now: launch.addingTimeInterval(30))
        try require(!state.sideOpen && state.lastClosed == launch, "Leaving the companion conversation closes the pane like the profile")
        state.close(now: launch.addingTimeInterval(60))
        try require(!state.sideOpen && state.lastClosed == launch, "Closing again changes nothing")
    }

    static func picking(_ store: ChatStore) throws {
        let rows = store.taskRows()
        guard let first = rows.first else { throw NativeTaskFixture.Failure.assertion("The pane has work to pick") }
        try require(TasksPane.shown(first.id, rows: rows) == first, "Picking a row shows that work's detail")
        try require(TasksPane.shown(nil, rows: rows) == nil, "Back returns to the list")
        try require(TasksPane.shown(UUID(), rows: rows) == nil, "Work that is gone falls back to the list")
        let ids = rows.map(\.id)
        try require(TasksList.returnTarget(ids, selected: nil) == ids.first,
                    "Return with nothing highlighted opens the first row")
        try require(TasksList.returnTarget(ids, selected: UUID()) == ids.first,
                    "Return with the highlight filtered out opens the first row")
        try require(TasksList.returnTarget(ids, selected: ids.last) == ids.last, "Return opens the highlighted row")
        try require(TasksList.returnTarget([], selected: ids.first) == nil, "Return does nothing on an empty list")
        var pane = TasksPaneState()
        try require(pane.list == TasksListState() && pane.list.folded == TasksGroup.foldedAtFirst && pane.list.filter == .all
                    && pane.list.sort == .needsYouFirst, "The pane's list starts like the full screen's")
        pane.list.filter = .working
        pane.list.sort = .recent
        pane.list.searching = true
        pane.list.search = "plums"
        pane.list.folded = [.done]
        let before = pane.list
        pane.open(first.id)
        try require(pane.picked == first.id && pane.highlight == first.id, "Picking a row opens it and highlights it")
        pane.back()
        try require(pane.picked == nil && pane.highlight == first.id && pane.list == before,
                    "Back returns to the list as it was, with the picked row still highlighted")
    }

    static func sameList(_ store: ChatStore) throws {
        let rows = store.taskRows()
        let screen = TasksList.listing(store.taskRows(), filter: .all, sort: .needsYouFirst, search: "", name: store.companionName)
        let pane = TasksList.listing(rows, filter: .all, sort: .needsYouFirst, search: "", name: store.companionName)
        try require(screen == pane, "The pane lists the same work in the same groups as the full screen")
        guard case .grouped(let sections) = pane else { throw NativeTaskFixture.Failure.assertion("The pane groups its list") }
        let groups = Set(sections.map(\.group))
        try require(groups.isSuperset(of: [.needsYou, .working, .done, .stopped]),
                    "The pane shows waiting, working, done and stopped work")
    }

    static func chatTarget(_ store: ChatStore) throws {
        guard let row = store.taskRows().first else { throw NativeTaskFixture.Failure.assertion("The pane has work to open") }
        try require(TasksPane.chat(row, companionThreadID: store.companionThreadID, conversations: store.conversations) == .openChat,
                    "Work from an ordinary chat opens that chat")
        try require(TasksPane.chat(row, companionThreadID: row.reference.origin.conversationID, conversations: store.conversations) == .showHere,
                    "Work from the companion conversation is shown in the conversation beside the pane")
        try require(TasksPane.chat(row, companionThreadID: store.companionThreadID, conversations: []) == nil,
                    "With its chat gone there is nothing to open")
    }
}
