import Foundation

@MainActor
enum TasksSelftest {
    static let chat = "work-list-chat"
    static let choice: [String: Any] = ["id": "pick", "prompt": "Which supplier should I compare first?", "choices": ["stop"]]

    static func steps(_ lines: [String]) -> [[String: Any]] {
        lines.map { ["tool": "web_search", "line": $0] }
    }

    static func answer(_ title: String, stop: String? = nil) -> [String: Any] {
        var result: [String: Any] = ["kind": "companion_report", "query": title, "report": "Here is what I found about \(title).",
                                     "sources": [], "shape": NativeCompanionShape.answer]
        if let stop { result["stop"] = ["reason": stop, "step": "Place the order"] }
        return result
    }

    static func outline(_ headings: [String]) -> [[String: Any]] {
        headings.map { ["heading": $0, "instructions": "Cover \($0)."] }
    }

    static func run() throws {
        let require = NativeTaskFixture.require
        let fixture = OngoingWorkFixture.self

        var notStarted = try fixture.reference(conversationID: chat, title: "Saved request", state: nil)
        notStarted.lastDeliveryError = NativeTaskProjection.waitingToReconnectNote
        let cases: [(NativeTaskReference, TasksGroup)] = [
            (try fixture.reference(conversationID: chat, title: "Preparing", state: nil), .working),
            (notStarted, .working),
            (try fixture.reference(conversationID: chat, title: "Queued", state: "queued"), .working),
            (try fixture.reference(conversationID: chat, title: "Blocked", state: "blocked"), .working),
            (try fixture.reference(conversationID: chat, title: "Researching", state: "running"), .working),
            (try fixture.reference(conversationID: chat, title: "Writing", workerType: "document", state: "running"), .working),
            (try fixture.reference(conversationID: chat, title: "Stopping", state: "running", cancelRequested: true), .working),
            (try fixture.reference(conversationID: chat, title: "Put aside", workerType: "companion", state: "paused"), .working),
            (try fixture.reference(conversationID: chat, title: "From a newer app", workerType: "companion", state: "archived_later"), .working),
            (try fixture.reference(conversationID: chat, title: "Asks a question", state: "needs_decision", decision: choice), .needsYou),
            (try fixture.reference(conversationID: chat, title: "Order the trees", workerType: "companion", state: "completed",
                                   result: answer("Order the trees", stop: NativeTaskStop.left)), .needsYou),
            (try fixture.reference(conversationID: chat, title: "Workshop plan", workerType: "document", state: "completed",
                                   result: fixture.documentResult("Workshop plan")), .ready),
            (try fixture.reference(conversationID: chat, title: "Quick answer", workerType: "companion", state: "completed",
                                   result: answer("Quick answer")), .done),
            (try fixture.reference(conversationID: chat, title: "Declined step", workerType: "companion", state: "completed",
                                   result: answer("Declined step", stop: NativeTaskStop.declined)), .stopped),
            (try fixture.reference(conversationID: chat, title: "Failed", state: "failed"), .failed),
            (try fixture.reference(conversationID: chat, title: "Canceled", state: "canceled"), .stopped),
            (try fixture.reference(conversationID: chat, title: "Companion stopped", workerType: "companion", state: "canceled"), .stopped),
        ]
        for (reference, group) in cases {
            let row = TasksList.row(reference, order: 0)
            try require(row.group == group, "\(row.title) belongs in \(group.title), got \(row.group.title) for \(row.card.status.rawValue)")
            let display = try? NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot)
            if let display {
                try require(row.state == display.card.statusTitle && row.icon == display.card.statusIcon && row.title == display.card.title,
                            "\(row.title) uses the card's own title, state and icon")
            }
        }
        let ready = TasksList.row(cases[11].0, order: 0)
        try require((ready.artifact != nil) == (OngoingWork.item(cases[11].0).state == OngoingWork.readyToOpen),
                    "Ready to open uses the same test as the Ongoing work panel")
        try require(TasksList.row(cases[11].0, order: 0, newFlow: [cases[11].0.id]).group == .done,
                    "A result already delivered in its chat follows the panel and is not offered to open")

        let scheduledRequest = try NativeResearchTaskRequest(objective: "Weekly prices", deliverables: ["A short summary"],
                                                             title: "Weekly prices", scheduleID: "weekly-prices")
        let scheduled = try fixture.reference(conversationID: chat, title: "Weekly prices", state: "running", request: scheduledRequest)
        var replaced = try fixture.reference(conversationID: chat, title: "Replaced", state: "running")
        replaced.replacedBy = UUID()
        let kept = try fixture.reference(conversationID: chat, title: "Kept", state: "running")
        let listed = TasksList.rows([scheduled, replaced, kept])
        try require(listed.map(\.id) == [kept.id], "Scheduled work and work replaced by a change are left out")

        let now = Date()
        func at(_ hoursAgo: Double) -> Double { now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 }
        let oldWaiting = try fixture.reference(conversationID: chat, title: "Older question", state: "needs_decision", decision: choice, updatedAt: at(5))
        let newWaiting = try fixture.reference(conversationID: chat, title: "Newer question", state: "needs_decision", decision: choice, updatedAt: at(1))
        let working = try fixture.reference(conversationID: chat, title: "Lumber prices", state: "running", updatedAt: at(0.51))
        let finished = try fixture.reference(conversationID: chat, title: "Garden plan", workerType: "document", state: "completed",
                                             result: fixture.documentResult("Garden plan"), updatedAt: at(3))
        let failed = try fixture.reference(conversationID: chat, title: "Seed order", state: "failed", updatedAt: at(0.1))
        let rows = TasksList.rows([oldWaiting, newWaiting, working, finished, failed])

        guard case .grouped(let sections) = TasksList.listing(rows, sort: .needsYouFirst) else {
            throw NativeTaskFixture.Failure.assertion("Needs you first groups the list")
        }
        try require(sections.map(\.group) == [.needsYou, .working, .ready, .failed],
                    "Groups follow Needs your answer, Working, Ready to open, and a group with nothing in it isn't shown")
        try require(TasksGroup.allCases == [.needsYou, .working, .ready, .done, .stopped, .failed, .archived]
                    && TasksGroup.stopped.title == "Stopped" && TasksGroup.failed.title == NativeTaskCardPresentation.Status.failed.title,
                    "Stopped work and work that couldn't finish each have their own group after Done")
        let quick = try fixture.reference(conversationID: chat, title: "Quick answer", workerType: "companion", state: "completed",
                                          result: answer("Quick answer"), updatedAt: at(2))
        let halted = try fixture.reference(conversationID: chat, title: "Halted", state: "canceled", updatedAt: at(4))
        guard case .grouped(let ended) = TasksList.listing(TasksList.rows([failed, halted, quick]), sort: .needsYouFirst) else {
            throw NativeTaskFixture.Failure.assertion("Ended work groups the list")
        }
        try require(ended.map(\.group) == [.done, .stopped, .failed] && ended.map { $0.rows.map(\.title) } == [["Quick answer"], ["Halted"], ["Seed order"]],
                    "Finished work is Done, stopped work is Stopped, and failed work is in its own group, in that order")
        try require(sections.first?.rows.map(\.title) == ["Newer question", "Older question"], "Inside a group the newest change comes first")
        guard case .flat(let recent) = TasksList.listing(rows, sort: .recent) else {
            throw NativeTaskFixture.Failure.assertion("Recent is one list")
        }
        try require(recent.map(\.title) == ["Seed order", "Lumber prices", "Newer question", "Garden plan", "Older question"],
                    "Recent puts the most recently changed first, got \(recent.map(\.title))")

        guard case .grouped(let doneOnly) = TasksList.listing(rows, filter: .failed) else {
            throw NativeTaskFixture.Failure.assertion("A filter keeps the groups")
        }
        try require(doneOnly.map(\.group) == [.failed] && doneOnly.first?.rows.map(\.title) == ["Seed order"], "Filtering by a group shows only that group")
        try require(TasksFilter.done.unfolding([.done, .working]) == [.working], "Choosing a group opens it")

        try require(TasksList.visible(rows, filter: .all, search: "LUMBER", name: nil).map(\.title) == ["Lumber prices"],
                    "Search matches the title without regard to case")
        try require(Set(TasksList.visible(rows, filter: .all, search: "which SUPPLIER", name: nil).map(\.title)) == ["Older question", "Newer question"],
                    "Search matches the short line without regard to case")
        try require(TasksList.visible(rows, filter: .working, search: "seed", name: nil).isEmpty, "Search stays inside the chosen filter")

        try require(TasksList.empty([], filter: .all, search: "", name: nil) == .nothingYet, "No work at all has its own line")
        try require(TasksList.empty(TasksList.rows([working]), filter: .done, search: "", name: nil) == .nothingInFilter,
                    "An empty filter has its own line")
        try require(TasksList.empty(rows, filter: .all, search: " zzz ", name: nil) == .noMatch("zzz"), "A search with no match names what was searched")
        try require(TasksList.empty(rows, filter: .all, search: "", name: nil) == nil, "A list with rows shows no empty line")
        try require(TasksList.noMatch("zzz") == "No matches for \u{201C}zzz\u{201D}", "The no match line quotes the search")

        let unsent = try fixture.reference(conversationID: chat, title: "Unsent", state: nil)
        let sentAt = now.addingTimeInterval(-600)
        try require(TasksList.rows([unsent], messageTime: { _ in sentAt }).first?.changed == sentAt,
                    "Work with no progress yet uses the time of its message")
        try require(abs((TasksList.rows([working]).first?.changed ?? .distantPast).timeIntervalSince1970 - at(0.51)) < 0.01, "Progress uses its last change")

        try require(TasksTime.ago(now.addingTimeInterval(-30), now: now) == "Just now", "Under a minute reads Just now")
        try require(TasksTime.ago(now.addingTimeInterval(-300), now: now) == "5m ago", "Minutes read short")
        try require(TasksTime.ago(now.addingTimeInterval(-7200), now: now) == "2h ago", "Hours read short")
        try require(TasksTime.updated(now.addingTimeInterval(-7200), now: now) == "Updated 2h ago", "The detail says when it last changed")

        let ids = rows.map(\.id)
        try require(TasksList.step(ids, from: nil, by: 1) == ids.first && TasksList.step(ids, from: nil, by: -1) == ids.last,
                    "Arrow keys start at the top or the bottom")
        try require(TasksList.step(ids, from: ids[1], by: 1) == ids[2] && TasksList.step(ids, from: ids.last, by: 1) == ids.last,
                    "Arrow keys move one row and stop at the ends")
        let foldedOrder = TasksList.ordered(TasksList.listing(rows), folded: [.needsYou]).map(\.title)
        try require(!foldedOrder.contains("Newer question") && foldedOrder.first == "Lumber prices", "Arrow keys skip a folded group")
        try require(TasksList.accessibilityLabel(rows[2], now: now) == "Lumber prices, Researching, 30m ago", "A row reads its title, state and time")
        try require(TasksList.groupLabel(.ready, count: 2) == "Ready to open, 2", "A group's fold button reads its name and count")

        try runSteps(require)

        let store = ChatStore()
        store.selectedID = chat
        store.section = .tasks
        store.selectedTaskID = working.id
        try require(store.selectedID == chat, "Picking work in the list leaves the chat selection alone")
        store.section = .chat
        try require(store.selectedTaskID == nil && store.selectedID == chat, "Leaving the list clears its selection and nothing else")

        store.nativeTaskReferences = [working, failed]
        let first = store.taskRows()
        store.selectedTaskID = working.id
        let second = store.taskRows()
        try require(first == second && store.taskRowsCache.builds == 1, "Selection and repeated reads reuse the rows built once")
        var changed = working
        changed.cancelRequested = true
        store.nativeTaskReferences = [changed, failed]
        let third = store.taskRows()
        try require(store.taskRowsCache.builds == 2 && third.first?.card.status == .stopping, "Changed work builds the rows again")
    }

    static func runSteps(_ require: (Bool, String) throws -> Void) throws {
        let fixture = OngoingWorkFixture.self
        let recorded = ["Searched the web", "Read the nursery page", "Compared prices"]

        let running = TasksList.row(try fixture.reference(conversationID: chat, title: "Compare nurseries", workerType: "companion", state: "running",
                                                          checkpoint: ["steps": steps(recorded)]), order: 0)
        let live = TasksStepsModel.steps(running)
        try require(live.steps.map(\.title) == recorded + [running.state] && live.steps.dropLast().allSatisfy { $0.state == .done }
                    && live.steps.last?.state == .current, "Recorded steps stay done and the work's own state is its own current marker")
        try require(live.folded == 3 && live.shown.map(\.title) == [running.state] && TasksSteps.earlierTitle(live.folded) == "3 earlier steps",
                    "Earlier steps fold behind a count while the current one shows")

        let done = TasksList.row(try fixture.reference(conversationID: chat, title: "Quick answer", workerType: "companion", state: "completed",
                                                       result: answer("Quick answer"), checkpoint: ["steps": steps(recorded)]), order: 0)
        let finished = TasksStepsModel.steps(done)
        try require(finished.steps.allSatisfy { $0.state == .done } && finished.folded == 2 && finished.shown.count == 1,
                    "Finished work folds everything except the last step")

        let stopped = TasksList.row(try fixture.reference(conversationID: chat, title: "Stopped work", workerType: "companion", state: "canceled",
                                                          checkpoint: ["steps": steps(recorded)]), order: 0)
        let kept = TasksStepsModel.steps(stopped)
        try require(stopped.state == NativeTaskCardPresentation.workStopped, "Stopped work reads as the card does")
        try require(kept.folded == 0 && kept.shown.count == recorded.count + 1 && kept.steps.prefix(recorded.count).allSatisfy { $0.state == .done }
                    && kept.steps.last?.state == .stopped && kept.steps.last?.title == NativeTaskCardPresentation.workStopped,
                    "Stopped work keeps every step visible, its finished steps stay done and the stop is its own marker")
        let stoppedDetail = TasksStepsModel.detail(stopped)
        try require(stoppedDetail.summary == nil && stoppedDetail.steps.steps.last?.detail == nil,
                    "Stopped work says it stopped once in the detail, with no line that only repeats it")
        let runningWork = TasksList.row(try fixture.reference(conversationID: chat, title: "Running work", workerType: "companion", state: "running",
                                                          checkpoint: ["steps": steps(recorded)]), order: 0)
        let runningDetail = TasksStepsModel.detail(runningWork)
        try require(runningDetail.summary == nil && runningDetail.steps.steps.last?.detail == nil,
                    "Running work with no progress line of its own doesn't repeat that it's working")

        let failedWork = TasksList.row(try fixture.reference(conversationID: chat, title: "Failed work", workerType: "companion", state: "failed",
                                                             checkpoint: ["steps": steps(recorded)]), order: 0)
        let failedSteps = TasksStepsModel.steps(failedWork)
        try require(failedSteps.steps.prefix(recorded.count).allSatisfy { $0.state == .done } && failedSteps.steps.last?.state == .failed
                    && failedSteps.steps.count == recorded.count + 1 && failedSteps.folded == 0,
                    "A search that succeeded stays done when the work fails later")

        let declined = TasksList.row(try fixture.reference(conversationID: chat, title: "Declined step", workerType: "companion", state: "completed",
                                                           result: answer("Declined step", stop: NativeTaskStop.declined),
                                                           checkpoint: ["steps": steps(recorded)]), order: 0)
        let declinedSteps = TasksStepsModel.steps(declined)
        try require(declinedSteps.steps.count == recorded.count + 1 && declinedSteps.steps.last?.title == "Place the order"
                    && declinedSteps.steps.last?.state == .stopped && declinedSteps.folded == 0,
                    "Where it stopped is the last step and nothing folds")

        let waiting = TasksList.row(try fixture.reference(conversationID: chat, title: "Order the trees", workerType: "companion", state: "completed",
                                                          result: answer("Order the trees", stop: NativeTaskStop.left),
                                                          checkpoint: ["steps": steps(recorded)]), order: 0)
        let waitingDetail = TasksStepsModel.detail(waiting)
        try require(waitingDetail.steps.steps.last?.state == .waiting && waitingDetail.waitsOn != nil,
                    "Work left for the person says what it waits on")

        let gathering = TasksList.row(try fixture.reference(conversationID: chat, title: "Lumber prices", state: "running",
                                                            checkpoint: ["phase": "gather"]), order: 0)
        let research = TasksStepsModel.steps(gathering)
        try require(research.steps.map(\.title) == TasksStepsModel.researchTitles, "Research shows its four phases")
        try require(research.steps.map(\.state) == [.done, .current, .upcoming, .upcoming] && research.folded == 1,
                    "The current research phase is marked and earlier ones fold")

        let researchStopped = TasksList.row(try fixture.reference(conversationID: chat, title: "Stopped research", state: "canceled",
                                                                  checkpoint: ["phase": "rag"]), order: 0)
        let stoppedPhases = TasksStepsModel.steps(researchStopped)
        try require(stoppedPhases.steps.map(\.state) == [.done, .done, .stopped, .upcoming] && stoppedPhases.folded == 0,
                    "Stopped research marks the phase it stopped in and keeps its phases visible")

        let asking = TasksList.row(try fixture.reference(conversationID: chat, title: "Asks a question", state: "needs_decision", decision: choice,
                                                         checkpoint: ["phase": "synthesize"]), order: 0)
        let askingDetail = TasksStepsModel.detail(asking)
        try require(askingDetail.steps.steps.last?.state == .waiting && askingDetail.waitsOn == asking.card.milestoneLine && askingDetail.summary == nil,
                    "A question shows once, as what the work waits on")

        let headings = ["Tools", "Blades", "Storage"]
        let drafting = TasksList.row(try fixture.reference(conversationID: chat, title: "Tool guide", workerType: "document", state: "running",
                                                           checkpoint: ["phase": "draft", "outline": outline(headings), "drafts": ["Clean every tool."]]), order: 0)
        let sections = TasksStepsModel.steps(drafting)
        try require(sections.steps.map(\.title) == [TasksStepsModel.outlineTitle] + headings + [TasksStepsModel.finishTitle], "A document lists its sections")
        try require(sections.steps.map(\.state) == [.done, .done, .current, .upcoming, .upcoming] && sections.folded == 2,
                    "The section being drafted is current and drafted ones fold")

        let drafts = ["Clean every tool.", "Sharpen the blades.", "Hang them up."]
        func document(_ state: String, _ checkpoint: [String: Any]) throws -> TasksSteps {
            var shaped = checkpoint
            shaped["outline"] = outline(headings)
            return TasksStepsModel.steps(TasksList.row(try fixture.reference(conversationID: chat, title: "Tool guide", workerType: "document",
                                                                             state: state, checkpoint: shaped), order: 0))
        }
        let revising = try document("running", ["phase": "revise", "drafts": drafts, "revisions": ["Clean every tool well."]])
        try require(revising.steps.map(\.state) == [.done, .done, .current, .upcoming, .upcoming],
                    "While revising, the section under revision is current even though every section has a draft")
        let rewriting = try document("running", ["phase": "revise", "drafts": drafts, "revisions": drafts, "rewrite": [0]])
        try require(rewriting.steps.map(\.state) == [.done, .current, .done, .done, .upcoming] && rewriting.folded == 1,
                    "Writing a section again marks that section, not the last one")
        let stoppedRewrite = try document("canceled", ["phase": "revise", "drafts": drafts, "revisions": drafts, "rewrite": [0]])
        try require(stoppedRewrite.steps.map(\.state) == [.done, .stopped, .done, .done, .upcoming],
                    "A stop during a rewrite marks the section being rewritten")
        let assembling = try document("running", ["phase": "assemble", "drafts": drafts, "revisions": drafts])
        try require(assembling.steps.map(\.state) == [.done, .done, .done, .done, .current], "Putting it together comes after every section")

        try require(TasksStep(id: 0, title: "", state: .upcoming).spoken == "Not started yet"
                    && TasksStep(id: 0, title: "", state: .stopped).spoken == "Stopped here"
                    && TasksStep(id: 0, title: "", state: .failed).spoken == NativeTaskCardPresentation.Status.failed.title
                    && TasksStep(id: 0, title: "", state: .done).spoken == "Done"
                    && TasksStep(id: 0, title: "", state: .current).spoken == "Current step",
                    "Each step says its state in plain words")
        try require(TasksSteps.foldLabel(3, open: false) == "3 earlier steps" && TasksSteps.foldLabel(3, open: true) == "Hide 3 earlier steps"
                    && TasksSteps.foldLabel(1, open: true) == "Hide 1 earlier step", "The fold button says how many steps it holds")

        let written = TasksList.row(try fixture.reference(conversationID: chat, title: "Workshop plan", workerType: "document", state: "completed",
                                                          result: fixture.documentResult("Workshop plan")), order: 0)
        let writtenDetail = TasksStepsModel.detail(written)
        try require(writtenDetail.result?.title == "Workshop plan" && writtenDetail.result?.text == "The plan is ready to read.",
                    "A finished document shows its title and opening text, read only")
        try require(writtenDetail.steps.folded == max(0, writtenDetail.steps.steps.count - 1), "A finished document folds all but its last step")
    }
}
