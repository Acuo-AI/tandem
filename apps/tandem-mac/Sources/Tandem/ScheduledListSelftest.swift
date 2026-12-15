import Foundation
import GRDB

@MainActor
enum ScheduledListSelftest {
    typealias T = ScheduledRunTimeSelftest

    static func run() throws {
        try sections()
        try repeats()
        try lines()
        try menu()
        try opening()
        try companionRow()
        try stopping()
        try staying()
        try filtering()
        try updatedMigration()
        try emptyState()
        try runNowLine()
        try rowFocus()
    }

    static func runNowLine() throws {
        let require = NativeTaskFixture.require
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let started = NativeScheduleRun(scheduleID: "s", scheduledFor: at, startedAt: at, outcome: .running)
        let refused = NativeScheduleRun(scheduleID: "s", scheduledFor: at, finishedAt: at, outcome: .couldNotStart, detail: "No model")
        let skipped = NativeScheduleRun(scheduleID: "s", scheduledFor: at, finishedAt: at, outcome: .skipped)
        try require(ScheduledRunNow.line(started: started, alreadyRunning: false) == nil,
                    "A run that starts shows no line")
        try require(ScheduledRunNow.line(started: nil, alreadyRunning: true) == ScheduledRunNow.alreadyRunning
                    && ScheduledRunNow.alreadyRunning == "This schedule is already running.",
                    "Run now during an open run says it's already running")
        try require([ScheduledRunNow.line(started: nil, alreadyRunning: false), ScheduledRunNow.line(started: refused, alreadyRunning: false),
                     ScheduledRunNow.line(started: skipped, alreadyRunning: false)].allSatisfy { $0 == ScheduledRunNow.couldNotStart }
                    && ScheduledRunNow.couldNotStart == "This schedule couldn't start. Try again in a moment.",
                    "A refused, failed or skipped start says it couldn't start, in plain words")
        let store = ChatStore()
        let own = try schedule("Garden", .daily(minuteOfDay: 60))
        store.schedules = [own]
        store.scheduleRuns = [own.id: [NativeScheduleRun(scheduleID: own.id, scheduledFor: at, startedAt: at, outcome: .running)]]
        store.runScheduleNow(own.id)
        try require(store.scheduleNotice == ScheduledRunNow.alreadyRunning && store.scheduleRuns[own.id]?.count == 1,
                    "Pressing Run now while a run is open says so and starts nothing new")
        let before = store.scheduleNoticeGeneration
        store.setSchedule(own.id, enabled: false)
        try require(store.scheduleNotice == nil && store.scheduleNoticeGeneration != before,
                    "The line goes away on the next action, and a start still pending from before can't bring it back")
        store.scheduleRuns = [own.id: [NativeScheduleRun(scheduleID: own.id, scheduledFor: at, startedAt: at, outcome: .waiting)]]
        store.runScheduleNow(own.id)
        try require(store.scheduleNotice != ScheduledRunNow.alreadyRunning,
                    "A run that is only waiting for an answer doesn't block Run now")
        store.scheduleRuns = [:]
        store.runScheduleNow(own.id)
        try require(store.scheduleNotice == ScheduledRunNow.couldNotStart, "With nothing able to run, Run now says it couldn't start")
        store.openSchedule(own.id)
        try require(store.scheduleNotice == nil, "Opening a schedule clears the line")
        store.scheduleNotice = ScheduledRunNow.couldNotStart
        let pending = store.scheduleNoticeGeneration
        store.openCompanionSchedule(own.id)
        try require(store.scheduleNotice == nil && store.scheduleNoticeGeneration != pending,
                    "Opening a companion schedule clears the line too, so a late result can't bring it back")
    }

    static func rowFocus() throws {
        let require = NativeTaskFixture.require
        try require(!RowFocus.showsMenu(hovering: false, focused: false, menuFocused: false)
                    && RowFocus.showsMenu(hovering: true, focused: false, menuFocused: false)
                    && RowFocus.showsMenu(hovering: false, focused: true, menuFocused: false)
                    && RowFocus.showsMenu(hovering: false, focused: false, menuFocused: true),
                    "A row's menu shows on hover, when the row is focused, and while the menu itself has focus")
        try require(RowFocus.kept("b", in: ["a", "b", "c"]) == "b" && RowFocus.kept("b", in: ["a", "c"]) == nil
                    && RowFocus.kept(nil, in: ["a"]) == nil,
                    "Focus stays on an item that is still listed and lets go of one a filter or search removed")
    }

    static func schedule(_ title: String, _ cadence: NativeScheduleCadence, enabled: Bool = true, next: Date? = nil, last: Date? = nil,
                         owner: NativeScheduleOwner = .conversation, conversation: String? = nil, created: Date = Date(timeIntervalSince1970: 0),
                         outcome: NativeScheduleOutcome? = nil) throws -> NativeSchedule {
        var made = try NativeSchedule(owner: owner, workerType: NativeSchedule.companionWorkerType, title: title, instruction: "Check it.",
                                      cadence: cadence, timeZone: T.chicago)
        made.enabled = enabled
        made.nextRunAt = next
        made.lastRunAt = last
        made.conversationID = conversation
        made.createdAt = created
        made.lastOutcome = outcome
        return made
    }

    static func sections() throws {
        let require = NativeTaskFixture.require
        let now = T.at(2026, 12, 9, 10, 0)
        let on = try schedule("Household inbox health", .everyHours(1), next: T.at(2026, 12, 9, 11, 4))
        let earlier = try schedule("Aurum nightly", .daily(minuteOfDay: 1410), next: T.at(2026, 12, 9, 10, 30))
        let unscheduled = try schedule("Waiting", .daily(minuteOfDay: 60), next: nil)
        let paused = try schedule("Weekly shortlist", .weekly(weekday: 6, minuteOfDay: 540), enabled: false)
        let done = try schedule("Check Crumbl", .once(now), enabled: false, last: now, outcome: .completed)
        let notYet = try schedule("One day", .once(now.addingTimeInterval(86_400)), enabled: false)
        let all = [on, paused, done, notYet, unscheduled, earlier]
        try require(ScheduledList.section(on, now: now) == .active && ScheduledList.section(paused, now: now) == .paused
                    && ScheduledList.section(done, now: now) == .completed && ScheduledList.section(notYet, now: now) == .paused,
                    "On is Active, a one-time schedule that ran and is off is Completed, anything else that is off is Paused")
        try require(ScheduledList.rows(all, in: .active, now: now).map(\.title) == ["Aurum nightly", "Household inbox health", "Waiting"],
                    "Active rows run in order of their next run, with no next run last: \(ScheduledList.rows(all, in: .active).map(\.title))")
        try require(ScheduledList.rows(all, in: .completed, now: now).map(\.title) == ["Check Crumbl"] && ScheduledList.rows(all, in: .paused, now: now).count == 2,
                    "Each schedule is in exactly one section")
        let early = try schedule("Run early", .once(now.addingTimeInterval(7 * 86_400)), enabled: false, last: now, outcome: .completed)
        try require(ScheduledList.section(early, now: now) == .paused, "A one-time schedule that ran early and is off waits under Paused until its date")
        let missed = try schedule("Missed", .once(now.addingTimeInterval(-86_400)), enabled: false, last: now.addingTimeInterval(-86_400), outcome: .missed)
        try require(ScheduledList.section(missed, now: now) == .paused, "A one-time schedule that was missed never ran, so it isn't Completed")
        try require(ScheduledList.rows(all, in: .active, search: "INBOX").map(\.title) == ["Household inbox health"],
                    "Search keeps the schedules whose name matches")
        var reads = try schedule("Weekend reads", .weekly(weekday: 7, minuteOfDay: 540), next: T.at(2026, 12, 12, 9, 0))
        reads.instruction = "Find one long article about lighthouses."
        try require(ScheduledList.rows(all + [reads], in: .active, search: "LIGHTHOUSES").map(\.title) == ["Weekend reads"]
                    && ScheduledList.table(all + [reads], status: .all, search: "lighthouses").map(\.title) == ["Weekend reads"],
                    "Search also keeps the schedules whose instructions match")
        try require(ScheduledPage.title == "Scheduled" && ScheduledPage.addTitle == "Add" && ScheduledPage.searchPrompt == "Search"
                    && ScheduledPage.taskColumn.split(separator: " ").count == 1
                    && [ScheduledPage.nextRunColumn, ScheduledPage.scheduledColumn] == ["Next run", "Scheduled"],
                    "The page reads Scheduled, with Add, Search and the three column headings")
        try require(ScheduledPage.deleteTitle("Garden") == "Delete Garden?"
                    && ScheduledPage.deleteLine.hasPrefix("This will permanently delete the scheduled ")
                    && ScheduledPage.deleteLine.hasSuffix(" and stop future runs") && ScheduledPage.deleteButton.hasPrefix("Delete scheduled "),
                    "Delete asks first, in the reference's words")
    }

    static func repeats() throws {
        let require = NativeTaskFixture.require
        let cases: [(NativeScheduleCadence, String?)] = [
            (.everyHours(1), "Hourly"), (.everyHours(3), "Every 3 hours"), (.daily(minuteOfDay: 1410), "Daily at 11:30 PM"),
            (.weekly(weekday: 6, minuteOfDay: 540), "Fridays at 9:00 AM"), (.weekdays(minuteOfDay: 480), "Weekdays at 8:00 AM"),
            (.once(Date()), nil),
        ]
        for (cadence, expected) in cases {
            let shown = ScheduledList.repeats(cadence).map(T.plain)
            try require(shown == expected, "\(cadence) repeats as \(expected ?? "nothing"): \(shown ?? "nothing")")
        }
    }

    static func lines() throws {
        let require = NativeTaskFixture.require
        let now = T.at(2026, 12, 9, 10, 0)
        let base = T.calendar(T.chicago)
        let cases: [(NativeSchedule, String, String)] = [
            (try schedule("a", .everyHours(1), next: T.at(2026, 12, 9, 11, 4)), "Today at 11:04 AM", "Hourly"),
            (try schedule("b", .daily(minuteOfDay: 1410), next: T.at(2026, 12, 9, 23, 30)), "Today at 11:30 PM", "Daily at 11:30 PM"),
            (try schedule("c", .daily(minuteOfDay: 480), next: T.at(2026, 12, 10, 8, 0)), "Tomorrow at 8:00 AM", "Daily at 8:00 AM"),
            (try schedule("d", .weekly(weekday: 6, minuteOfDay: 540), next: T.at(2026, 12, 11, 9, 0)), "Dec 11, 9:00 AM", "Fridays at 9:00 AM"),
            (try schedule("e", .weekdays(minuteOfDay: 510), next: T.at(2026, 12, 10, 8, 30)), "Tomorrow at 8:30 AM", "Weekdays at 8:30 AM"),
            (try schedule("f", .once(T.at(2027, 2, 8, 10, 0)), next: T.at(2027, 2, 8, 10, 0)), "Feb 8, 2027, 10:00 AM", "Once"),
            (try schedule("g", .once(T.at(2026, 12, 20, 10, 0)), next: T.at(2026, 12, 20, 10, 0)), "Dec 20, 10:00 AM", "Once"),
            (try schedule("h", .daily(minuteOfDay: 1410), enabled: false), "Paused", "Daily at 11:30 PM"),
            (try schedule("i", .once(T.at(2026, 12, 2, 9, 0)), enabled: false, last: T.at(2026, 12, 2, 9, 0), outcome: .completed), "Done", "Once"),
            (try schedule("j", .once(T.at(2026, 12, 2, 9, 0)), enabled: false, last: T.at(2026, 12, 2, 9, 0), outcome: .missed), "Paused", "Once"),
        ]
        for (made, next, repeats) in cases {
            let shown = T.plain(ScheduledList.nextRunWords(made, now: now, locale: T.us, base: base))
            try require(shown == next, "\(made.title) runs next \(next): \(shown)")
            let words = T.plain(ScheduledList.scheduledWords(made.cadence))
            try require(words == repeats, "\(made.title) repeats \(repeats): \(words)")
        }
        let held = try schedule("k", .daily(minuteOfDay: 420), next: T.at(2026, 12, 10, 7, 0))
        try require(ScheduledList.nextRunWords(held, now: now, locale: T.us, base: base, held: "Paused with Ada") == "Paused with Ada",
                    "A schedule waiting on the paused companion says so in place of its next run")
        let on = try schedule("On", .daily(minuteOfDay: 60), next: T.at(2026, 12, 10, 1, 0))
        let off = try schedule("Off", .daily(minuteOfDay: 60), enabled: false)
        let done = cases[8].0
        let all = [done, off, on]
        try require(ScheduledList.table(all, status: .all, now: now).map(\.title) == ["On", "Off", "i"],
                    "All lists running schedules first, then paused, then finished")
        try require(ScheduledList.table(all, status: .active, now: now).map(\.title) == ["On"]
                    && ScheduledList.table(all, status: .paused, now: now).map(\.title) == ["Off", "i"],
                    "Active keeps running schedules, and Paused keeps paused and finished ones")
        let zebra = try schedule("Zebra", .daily(minuteOfDay: 60), next: T.at(2026, 12, 10, 1, 0))
        let apple = try schedule("Apple", .daily(minuteOfDay: 60), enabled: false)
        try require(ScheduledList.table([zebra, apple, done], status: .all, now: now, sort: .name).map(\.title) == ["Apple", "i", "Zebra"],
                    "Sorting by name orders the whole table, paused rows included")
        try require(ScheduledList.table([zebra, apple, done], status: .all, now: now, sort: .standard).map(\.title) == ["Zebra", "Apple", "i"],
                    "The default order keeps running schedules above paused and finished ones")
        try require(ScheduledPage.narrow(500) && !ScheduledPage.narrow(900),
                    "A narrow page folds Next run and Scheduled under the name, and a wide one keeps three columns")
    }

    static func menu() throws {
        let require = NativeTaskFixture.require
        let on = try schedule("On", .daily(minuteOfDay: 60))
        let off = try schedule("Off", .daily(minuteOfDay: 60), enabled: false)
        try require(NativeScheduleControls.controls(for: on, assistantPaused: false) == [.pause, .runNow, .edit]
                    && NativeScheduleControls.controls(for: off, assistantPaused: false) == [.resume, .runNow, .edit],
                    "The menu reads Pause or Resume, Run now, Edit, with Delete after them")
        let symbols = [NativeScheduleControl.pause, .resume, .runNow, .edit].map(ScheduledSidebarLook.icon)
        try require(Set(symbols).count == 4 && !symbols.contains(.tick), "Each menu item has its own icon: \(symbols)")
        let past = try schedule("Past", .once(Date(timeIntervalSince1970: 0)), enabled: false, last: Date(timeIntervalSince1970: 0))
        try require(NativeScheduleControls.controls(for: past, assistantPaused: false) == [.runNow, .edit],
                    "A one-time schedule whose date has passed offers no Resume that could only fail")
    }

    static func opening() throws {
        let require = NativeTaskFixture.require
        let store = ChatStore()
        let chat = Conversation(id: "schedule-chat", title: "Garden", messages: [], updatedAt: Date(),
                                originType: ChatStore.scheduleOriginType, originID: "own")
        store.conversations.insert(chat, at: 0)
        let own = try schedule("Garden", .daily(minuteOfDay: 60), conversation: chat.id)
        let fresh = try schedule("Never ran", .daily(minuteOfDay: 60))
        let companion = try schedule("Companion", .daily(minuteOfDay: 60), owner: .dot)
        store.schedules = [own, fresh, companion]
        store.section = .scheduled
        store.openSchedule(own.id)
        try require(store.section == .scheduled && store.selectedID == chat.id && store.selectedScheduleChat?.id == chat.id,
                    "Clicking a row opens its chat and stays in Scheduled")
        store.openSchedule(fresh.id)
        try require(store.selectedSchedule?.id == fresh.id && store.selectedScheduleChat == nil && store.section == .scheduled,
                    "A schedule that never ran has no chat to open yet")
        store.openSchedule(companion.id)
        try require(store.selectedScheduleChat == nil && store.section == .scheduled, "A schedule whose results go to the companion opens no chat here")
    }

    static func delivered(_ reference: String, _ text: String) -> Message {
        var message = Message(role: .assistant, text: text, state: .complete)
        message.contentType = .deliveredResult
        message.delivery = NativeDeliveredMessage(referenceID: reference, kind: NativeDeliveredMessage.result, title: "", finished: true)
        return message
    }

    static func companionRow() throws {
        let require = NativeTaskFixture.require
        let store = ChatStore()
        let watch = try schedule("Reef watch", .daily(minuteOfDay: 60), owner: .dot)
        let quiet = try schedule("Never ran", .daily(minuteOfDay: 60), owner: .dot)
        let first = delivered("ref-one", "First reef note.")
        let other = delivered("ref-other", "Something else.")
        let latest = delivered("ref-two", "Second reef note.")
        let thread = Conversation(id: "companion-thread", title: "", messages: [first, latest, other], updatedAt: Date())
        store.conversations.insert(thread, at: 0)
        store.schedules = [watch, quiet]
        store.scheduleRuns = [watch.id: [
            NativeScheduleRun(scheduleID: watch.id, scheduledFor: Date(), outcome: .completed, taskReferenceID: "REF-ONE"),
            NativeScheduleRun(scheduleID: watch.id, scheduledFor: Date(), outcome: .completed, taskReferenceID: "ref-two"),
        ]]
        try require(store.latestScheduleMessage(watch.id, in: thread.id) == latest.id,
                    "The thread opens at the newest message that schedule triggered, not a later one from elsewhere")
        try require(store.latestScheduleMessage(quiet.id, in: thread.id) == nil, "A schedule that never ran gives no place to scroll, so the thread opens as usual")
        store.ensureCompanionThread()
        guard let id = store.companionThreadID else { throw NativeTaskFixture.Failure.assertion("The companion thread exists") }
        if let index = store.conversations.firstIndex(where: { $0.id == id }) { store.conversations[index].messages = [first, latest, other] }
        store.openCompanionSchedule(watch.id)
        try require(store.section == .companion && store.selectedID == id && store.pendingScrollMessageID == latest.id,
                    "Clicking a companion schedule that ran opens the companion at its newest message")
        store.pendingScrollMessageID = nil
        store.section = .scheduled
        store.openCompanionSchedule(quiet.id)
        try require(store.section == .companion && store.selectedID == id && store.pendingScrollMessageID == nil,
                    "Clicking a companion schedule that never ran opens the companion the normal way")
    }

    static func stopping() throws {
        let require = NativeTaskFixture.require
        let store = ChatStore()
        let own = try schedule("Garden", .daily(minuteOfDay: 60), conversation: "garden-chat")
        let companion = try schedule("Companion", .daily(minuteOfDay: 60), owner: .dot, conversation: "garden-chat")
        var reply = Message(role: .assistant, text: "", state: .complete)
        reply.contentType = .runOrigin
        store.schedules = [own, companion]
        var running = NativeScheduleRun(scheduleID: own.id, scheduledFor: Date(), startedAt: Date(), outcome: .running,
                                        conversationID: "garden-chat", messageID: reply.id.uuidString, taskReferenceID: UUID().uuidString)
        store.scheduleRuns = [own.id: [running]]
        try require(store.openScheduleRun(in: "garden-chat")?.id == running.id && store.scheduleRunWorking(reply),
                    "A run that is working shows as in progress in its chat, and the message box can stop it")
        try require(store.openScheduleRun(in: "another-chat") == nil, "Stop belongs to the chat the run is in")
        let finished = try OngoingWorkFixture.reference(conversationID: "garden-chat", title: "Garden", workerType: "companion", state: "completed")
        var settling = running
        settling.taskReferenceID = finished.id.uuidString
        store.scheduleRuns = [own.id: [settling]]
        store.nativeTaskReferences = [finished]
        try require(store.openScheduleRun(in: "garden-chat") == nil && !store.scheduleRunWorking(reply),
                    "Stop and the dots go as soon as the work itself has finished, before the run record catches up")
        store.nativeTaskReferences = []
        running.outcome = .completed
        store.scheduleRuns = [own.id: [running]]
        try require(store.openScheduleRun(in: "garden-chat") == nil && !store.scheduleRunWorking(reply),
                    "Once the run settles there is nothing to stop and nothing in progress")
        var waiting = running
        waiting.outcome = .waiting
        store.scheduleRuns = [own.id: [waiting]]
        try require(store.openScheduleRun(in: "garden-chat") == nil && !store.scheduleRunWorking(reply),
                    "A run that waits for an answer shows its card, not Stop or dots")
        let theirs = NativeScheduleRun(scheduleID: companion.id, scheduledFor: Date(), startedAt: Date(), outcome: .running,
                                       conversationID: "garden-chat", messageID: reply.id.uuidString, taskReferenceID: UUID().uuidString)
        store.scheduleRuns = [companion.id: [theirs]]
        try require(store.openScheduleRun(in: "garden-chat") == nil && !store.scheduleRunWorking(reply),
                    "A companion schedule keeps the companion's own stop and look")
    }

    static func staying() throws {
        let require = NativeTaskFixture.require
        let store = ChatStore()
        let garden = Conversation(id: "garden-chat", title: "Garden", messages: [], updatedAt: Date(), originType: ChatStore.scheduleOriginType, originID: "own")
        let other = Conversation(id: "other-chat", title: "Other", messages: [], updatedAt: Date())
        store.conversations = [garden, other]
        let own = try schedule("Garden", .daily(minuteOfDay: 60), conversation: garden.id)
        var fresh = try schedule("Fresh", .daily(minuteOfDay: 60))
        let gone = try schedule("Gone", .daily(minuteOfDay: 60), conversation: "deleted-chat")
        store.schedules = [own, fresh, gone]
        store.section = .scheduled
        store.openSchedule(own.id)
        try require(store.shownScheduleChat?.id == garden.id, "The schedule's own chat is shown")
        try require(store.screenshotTarget(in: nil)?.conversation == garden.id, "A screenshot in the open chat belongs to that conversation")
        store.select(other.id)
        store.section = .scheduled
        try require(store.selectedScheduleID == nil && store.shownScheduleChat == nil,
                    "Opening another chat lets go of the schedule, so coming back never shows its title over that chat")
        try require(store.screenshotTarget(in: nil) == nil, "The schedule list has no screenshot destination")
        store.openSchedule(fresh.id)
        try require(store.shownScheduleChat == nil && store.selectedID == other.id, "A schedule with no chat yet shows nothing from the last chat")
        fresh.conversationID = garden.id
        store.schedules = [own, fresh, gone]
        try require(store.selectedScheduleChat?.id == garden.id && store.shownScheduleChat == nil,
                    "When its first run makes the chat, the open chat doesn't match yet")
        store.openSchedule(fresh.id)
        try require(store.shownScheduleChat?.id == garden.id && store.selectedID == garden.id, "Opening it again shows its new chat")
        store.scheduleError = "Schedules couldn't be saved."
        store.openSchedule(gone.id)
        try require(store.scheduleNotice == "The chat that held this run is gone." && store.shownScheduleChat == nil,
                    "A schedule whose chat was deleted says so instead of looking like it never ran")
        store.openSchedule(own.id)
        try require(store.scheduleNotice == nil && store.scheduleError == "Schedules couldn't be saved." && store.shownScheduleChat?.id == garden.id,
                    "Opening a healthy schedule clears that line and leaves a real save error alone")
        store.newConversation()
        try require(store.selectedScheduleID == nil, "Starting a new chat lets go of the schedule")
        store.section = .scheduled
        store.openSchedule(own.id)
        store.ensureCompanionThread()
        guard let thread = store.companionThreadID else { throw NativeTaskFixture.Failure.assertion("The companion thread exists") }
        store.selectedID = thread
        try require(store.selectedScheduleID == nil, "Opening the companion lets go of the schedule")
        let stop = WindowHistory.Stop(section: .scheduled, conversationID: garden.id, scheduleID: fresh.id)
        try require(stop.scheduleID == fresh.id && WindowHistory.Stop(section: .memory, conversationID: nil, scheduleID: fresh.id).scheduleID == nil,
                    "A Scheduled stop remembers its schedule, even one with no chat yet")
        var history = WindowHistory()
        history.visit(WindowHistory.Stop(section: .scheduled, conversationID: nil, scheduleID: own.id))
        history.visit(WindowHistory.Stop(section: .scheduled, conversationID: nil, scheduleID: fresh.id))
        try require(history.step(forward: false, exists: { _ in true })?.scheduleID == own.id
                    && history.step(forward: true, exists: { _ in true })?.scheduleID == fresh.id,
                    "Back and Forward move between schedules, including one that never ran")
    }

    static func filtering() throws {
        let require = NativeTaskFixture.require
        try require(ScheduledPage.filterTitle == "Filter" && ScheduledPage.statusTitle == "Status" && ScheduledPage.sortTitle == "Sort by"
                    && ScheduledStatus.allCases.map(\.title) == ["All", "Active", "Paused"]
                    && ScheduledSort.allCases.map(\.title) == ["Default", "Next run", "Recently updated", "Name"],
                    "The filter menu reads Status (All, Active, Paused), then Sort by (Default, Next run, Recently updated, Name)")
        try require(ScheduledStatus.all.shows(.paused) && ScheduledStatus.all.shows(.completed) && ScheduledStatus.active.shows(.active)
                    && !ScheduledStatus.active.shows(.paused) && !ScheduledStatus.active.shows(.completed)
                    && ScheduledStatus.paused.shows(.paused) && ScheduledStatus.paused.shows(.completed) && !ScheduledStatus.paused.shows(.active),
                    "Active shows running schedules, Paused shows paused and finished ones, and All shows every one")
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        var zebra = try schedule("Zebra check", .daily(minuteOfDay: 60), next: base.addingTimeInterval(300), created: base)
        var apple = try schedule("apple tally", .daily(minuteOfDay: 60), next: base.addingTimeInterval(600), created: base.addingTimeInterval(10))
        var mango = try schedule("Mango watch", .daily(minuteOfDay: 60), next: base.addingTimeInterval(100), created: base.addingTimeInterval(20))
        zebra.updatedAt = base.addingTimeInterval(900)
        apple.updatedAt = base.addingTimeInterval(10)
        mango.updatedAt = base.addingTimeInterval(500)
        let all = [zebra, apple, mango]
        let order = { (sort: ScheduledSort) in ScheduledList.rows(all, in: .active, now: base, sort: sort).map(\.title) }
        try require(order(.standard) == ["Mango watch", "Zebra check", "apple tally"] && order(.nextRun) == order(.standard),
                    "Default and Next run both order by next run: \(order(.standard))")
        let made = { (ids: [String]) in ScheduledList.rows(all, in: .active, now: base, sort: .standard, madeHere: ids).map(\.title) }
        try require(made([apple.id]) == ["apple tally", "Mango watch", "Zebra check"],
                    "Default puts a schedule made in this session first, then the rest by next run: \(made([apple.id]))")
        try require(made([zebra.id, apple.id]) == ["apple tally", "Zebra check", "Mango watch"],
                    "Default puts the newest of the schedules made in this session first: \(made([zebra.id, apple.id]))")
        try require(ScheduledList.rows(all, in: .active, now: base, sort: .nextRun, madeHere: [apple.id]).map(\.title) == ["Mango watch", "Zebra check", "apple tally"],
                    "Next run ignores which schedules were just made")
        try require(order(.recentlyUpdated) == ["Zebra check", "Mango watch", "apple tally"], "Recently updated puts the latest change first: \(order(.recentlyUpdated))")
        try require(order(.name) == ["apple tally", "Mango watch", "Zebra check"], "Name orders by name, ignoring case: \(order(.name))")
        let fresh = try NativeSchedule(owner: .conversation, workerType: NativeSchedule.companionWorkerType, title: "New", instruction: "Check it.",
                                       cadence: .daily(minuteOfDay: 60), timeZone: T.chicago, createdAt: base)
        try require(fresh.updatedAt == base, "A new schedule starts with its updated time at its created time")
    }

    static func updatedMigration() throws {
        let require = NativeTaskFixture.require
        let queue = try DatabaseQueue()
        try LocalChatRepository.migrator().migrate(queue, upTo: NativeScheduleStore.projectMigration)
        let created = 1_800_000_000.0
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO native_schedules(id, owner, worker_type, title, instruction, cadence_json, time_zone, enabled, next_run_at, created_at)
                VALUES('before-updated', 'conversation', 'companion', 'Before', 'Check it.', '{"kind":"daily","minute":60}', 'UTC', 1, ?, ?)
                """, arguments: [created + 3600, created])
        }
        try LocalChatRepository.migrator().migrate(queue)
        guard let kept = try NativeScheduleStore(database: queue).all().first else {
            throw NativeTaskFixture.Failure.assertion("The schedule from before survives the migration")
        }
        try require(kept.updatedAt.timeIntervalSince1970 == created && kept.createdAt.timeIntervalSince1970 == created
                    && kept.title == "Before" && kept.enabled && kept.nextRunAt?.timeIntervalSince1970 == created + 3600,
                    "An existing schedule gets its created time as its updated time and nothing else changes")
        var edited = kept
        edited.updatedAt = Date(timeIntervalSince1970: created + 60)
        try NativeScheduleStore(database: queue).save(edited)
        try require(try NativeScheduleStore(database: queue).all().first?.updatedAt.timeIntervalSince1970 == created + 60, "The updated time is saved")
    }

    static func emptyState() throws {
        let require = NativeTaskFixture.require
        let picked = ChatStore()
        picked.section = .artifacts
        picked.selectedScheduleID = "somewhere"
        picked.openScheduledTable()
        try require(picked.section == .scheduled && picked.selectedScheduleID == nil && ScheduledMain.shown(picked) == .empty,
                    "Choosing Scheduled shows the table even after a schedule's chat was open")
        try require(ScheduledPage.emptyLine == "Nothing is scheduled yet." && ScheduledPage.noMatchLine == "Nothing scheduled matches.",
                    "An empty page says so in one line, and a search with no match says that instead")
        try require(ScheduleEditor.advancedTitle == "Advanced", "The form keeps where results go under Advanced")
        let store = ChatStore()
        store.section = .scheduled
        try require(ScheduledMain.shown(store) == .empty, "With no schedules, Scheduled shows the empty state")
        let own = try schedule("Garden", .daily(minuteOfDay: 60))
        store.schedules = [own]
        try require(ScheduledMain.shown(store) == .empty, "With schedules but none selected, it still shows the empty state")
        store.openSchedule(own.id)
        try require(ScheduledMain.shown(store) == .titleOnly("Garden"), "Selecting a schedule replaces it")
        store.scheduledTableChoices = ScheduledTableChoices(search: "garden", status: .paused, sort: .name)
        store.section = .companion
        store.section = .scheduled
        try require(store.scheduledTableChoices == ScheduledTableChoices(search: "garden", status: .paused, sort: .name),
                    "The table's search, filter and sort survive leaving Scheduled, so Back returns to the same list")
        store.section = .artifacts
        store.openCompanionSchedules()
        try require(store.section == .scheduled && store.selectedScheduleID == nil && ScheduledMain.shown(store) == .empty,
                    "The companion profile's Scheduled action opens the table, not the last schedule")
    }
}
