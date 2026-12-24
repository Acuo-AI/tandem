import Foundation

enum TasksGroup: String, CaseIterable, Identifiable, Sendable {
    case needsYou, working, ready, done, stopped, failed, archived

    var id: String { rawValue }

    var title: String {
        switch self {
        case .needsYou: return "Needs your answer"
        case .working: return "Working"
        case .ready: return OngoingWork.readyToOpen
        case .done: return "Done"
        case .stopped: return "Stopped"
        case .failed: return NativeTaskCardPresentation.Status.failed.title
        case .archived: return "Archived"
        }
    }

    static let foldedAtFirst: Set<TasksGroup> = [.archived]
}

enum TasksFilter: String, CaseIterable, Identifiable, Sendable {
    case all, needsYou, working, ready, done, stopped, failed, archived

    var id: String { rawValue }

    var group: TasksGroup? {
        switch self {
        case .all: return nil
        case .needsYou: return .needsYou
        case .working: return .working
        case .ready: return .ready
        case .done: return .done
        case .stopped: return .stopped
        case .failed: return .failed
        case .archived: return .archived
        }
    }

    var title: String { group?.title ?? "All" }

    func shows(_ group: TasksGroup) -> Bool { self.group.map { $0 == group } ?? true }

    func unfolding(_ folded: Set<TasksGroup>) -> Set<TasksGroup> {
        guard let group else { return folded }
        return folded.subtracting([group])
    }
}

enum TasksSort: String, CaseIterable, Identifiable, Sendable {
    case needsYouFirst, recent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .needsYouFirst: return "Needs you first"
        case .recent: return "Recent"
        }
    }
}

struct TasksRow: Identifiable, Equatable {
    let reference: NativeTaskReference
    let card: NativeTaskCardPresentation
    let artifact: NativeResearchArtifact?
    let group: TasksGroup
    let changed: Date?
    let order: Int
    var marks = TasksMarks()

    var id: UUID { reference.id }
    var title: String { marks.name ?? card.title }
    var icon: InterfaceIcon { card.statusIcon }
    var state: String { card.statusTitle }
    var line: CompanionLine { TasksStepsModel.addsToStatus(card) ? card.milestoneLine : .literal(card.statusTitle) }

    func plainLine(name: String?) -> String { line.plain(name: name) }
}

struct TasksSection: Identifiable, Equatable {
    let group: TasksGroup
    let rows: [TasksRow]

    var id: String { group.id }
}

enum TasksListing: Equatable {
    case grouped([TasksSection])
    case flat([TasksRow])
}

enum TasksEmpty: Equatable {
    case nothingYet
    case nothingInFilter
    case noMatch(String)
}

enum TasksList {
    static let nothingYet = "Work you start in a chat shows up here."
    static let nothingInFilter = "Nothing here right now."
    static let clearSearch = "Clear search"
    static let searchTitle = "Search"
    static let filterHeading = "Filter by"
    static let showTitle = "Show"
    static let sortTitle = "Sort by"

    static func noMatch(_ search: String) -> String { "No matches for \u{201C}\(search)\u{201D}" }

    static func included(_ reference: NativeTaskReference) -> Bool {
        reference.request.scheduleID == nil && reference.replacedBy == nil && reference.correctionMessageID == nil
    }

    static func group(_ computed: TasksGroup, marks: TasksMarks) -> TasksGroup {
        if marks.archived { return .archived }
        if marks.done { return .done }
        return computed
    }

    static func group(card: NativeTaskCardPresentation, artifact: NativeResearchArtifact?) -> TasksGroup {
        if card.status == .needsInput || card.completion == .needsYou { return .needsYou }
        switch card.status {
        case .needsInput: return .needsYou
        case .preparing, .queued, .working, .stopping, .setAside, .newer: return .working
        case .completed:
            if let stop = card.stoppedStep, stop.reason != NativeTaskStop.left { return .stopped }
            return artifact != nil ? .ready : .done
        case .stopped: return .stopped
        case .failed: return .failed
        }
    }

    static func changed(_ reference: NativeTaskReference, messageTime: (NativeTaskReference) -> Date?) -> Date? {
        reference.snapshot.map { Date(timeIntervalSince1970: $0.updatedAt) } ?? messageTime(reference)
    }

    static func row(_ reference: NativeTaskReference, order: Int, newFlow: Set<UUID> = [], marks: TasksMarks = TasksMarks(),
                    messageTime: (NativeTaskReference) -> Date? = { _ in nil }) -> TasksRow {
        let display = try? NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot)
        let card = display?.card ?? NativeTaskCardPresentation(
            id: reference.id.uuidString, title: NativeTaskDelivery.workTitle(reference, snapshot: reference.snapshot),
            status: .preparing, milestone: "", workerType: reference.createRequest.workerType)
        let artifact = newFlow.contains(reference.id) ? nil : display?.artifact
        return TasksRow(reference: reference, card: card, artifact: artifact, group: group(group(card: card, artifact: artifact), marks: marks),
                        changed: changed(reference, messageTime: messageTime), order: order, marks: marks)
    }

    static func rows(_ references: [NativeTaskReference], newFlow: Set<UUID> = [], marks: TasksMarksTable = TasksMarksTable(),
                     messageTime: (NativeTaskReference) -> Date? = { _ in nil }) -> [TasksRow] {
        references.enumerated()
            .filter { included($0.element) && !marks.removed.contains($0.element.id) }
            .map { row($0.element, order: $0.offset, newFlow: newFlow, marks: marks.marks[$0.element.id] ?? TasksMarks(), messageTime: messageTime) }
    }

    static func matches(_ row: TasksRow, search: String, name: String?) -> Bool {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return row.title.range(of: needle, options: options) != nil || row.plainLine(name: name).range(of: needle, options: options) != nil
    }

    static func newestFirst(_ rows: [TasksRow]) -> [TasksRow] {
        rows.sorted { first, second in
            let one = first.changed ?? .distantPast
            let two = second.changed ?? .distantPast
            return one != two ? one > two : first.order > second.order
        }
    }

    static func visible(_ rows: [TasksRow], filter: TasksFilter, search: String, name: String?) -> [TasksRow] {
        rows.filter { filter.shows($0.group) && matches($0, search: search, name: name) }
    }

    static func listing(_ rows: [TasksRow], filter: TasksFilter = .all, sort: TasksSort = .needsYouFirst,
                        search: String = "", name: String? = nil) -> TasksListing {
        let shown = newestFirst(visible(rows, filter: filter, search: search, name: name))
        switch sort {
        case .recent:
            return .flat(shown)
        case .needsYouFirst:
            return .grouped(TasksGroup.allCases.compactMap { group in
                let inGroup = shown.filter { $0.group == group }
                return inGroup.isEmpty ? nil : TasksSection(group: group, rows: inGroup)
            })
        }
    }

    static func ordered(_ listing: TasksListing, folded: Set<TasksGroup> = []) -> [TasksRow] {
        switch listing {
        case .flat(let rows): return rows
        case .grouped(let sections): return sections.filter { !folded.contains($0.group) }.flatMap(\.rows)
        }
    }

    static func empty(_ rows: [TasksRow], filter: TasksFilter, search: String, name: String?) -> TasksEmpty? {
        if rows.isEmpty { return .nothingYet }
        let inFilter = rows.filter { filter.shows($0.group) }
        if inFilter.isEmpty { return .nothingInFilter }
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !inFilter.contains(where: { matches($0, search: needle, name: name) }) { return .noMatch(needle) }
        return nil
    }

    static func step(_ ids: [UUID], from current: UUID?, by offset: Int) -> UUID? {
        guard !ids.isEmpty else { return current }
        guard let current, let index = ids.firstIndex(of: current) else { return offset < 0 ? ids.last : ids.first }
        return ids[min(max(index + offset, 0), ids.count - 1)]
    }

    static func accessibilityLabel(_ row: TasksRow, now: Date) -> String {
        [row.title, row.state, row.changed.map { TasksTime.ago($0, now: now) }].compactMap { $0 }.joined(separator: ", ")
    }

    static func groupLabel(_ group: TasksGroup, count: Int) -> String { "\(group.title), \(count)" }
}

struct TasksRowsKey: Equatable {
    let references: [NativeTaskReference]
    let newFlow: Set<UUID>
    let times: [UUID: Date]
    var marks = TasksMarksTable()
}

struct TasksRowsCache {
    var marks = TasksMarksTable()
    var busy: Set<UUID> = []
    var problems: [UUID: String] = [:]
    var chat: TasksChatTarget?
    var suggestions: [TasksSuggestion] = []
    var selectedSuggestion: UUID?
    var tab: TasksTab = .all
    var proposing = false
    var proposeFailed = false
    var startProblems: [UUID: String] = [:]
    var starting: Set<UUID> = []
    var suggestionStarter: (@MainActor (TasksSuggestion) async -> TasksSuggestionStart)?
    var suggestionModel: NativeRequestAuthorizer.Transport?
    private(set) var key: TasksRowsKey?
    private(set) var rows: [TasksRow] = []
    private(set) var builds = 0

    mutating func rows(for key: TasksRowsKey) -> [TasksRow] {
        if key == self.key { return rows }
        rows = TasksList.rows(key.references, newFlow: key.newFlow, marks: key.marks) { key.times[$0.id] }
        self.key = key
        builds += 1
        return rows
    }
}

enum TasksTime {
    static let justNow = "Just now"
    static let yesterday = "Yesterday"

    static func ago(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return justNow }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h ago" }
        if let previous = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: previous) { return yesterday }
        let days = Int(seconds / 86400)
        if days < 7 { return "\(days)d ago" }
        return ArtifactDateLabel.text(date, now: now, calendar: calendar)
    }

    static func updated(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let shown = ago(date, now: now, calendar: calendar)
        return "Updated " + (shown == justNow || shown == yesterday ? shown.lowercased() : shown)
    }
}

struct TasksStep: Identifiable, Equatable {
    enum State: Equatable, Sendable { case done, current, waiting, stopped, failed, upcoming }

    let id: Int
    let title: String
    var detail: CompanionLine? = nil
    let state: State

    var spoken: String {
        switch state {
        case .done: return TasksGroup.done.title
        case .current: return "Current step"
        case .waiting: return NativeTaskCardPresentation.Status.needsInput.title
        case .stopped: return "Stopped here"
        case .failed: return NativeTaskCardPresentation.Status.failed.title
        case .upcoming: return "Not started yet"
        }
    }

    var icon: InterfaceIcon? {
        switch state {
        case .done: return .tick
        case .current: return nil
        case .waiting: return .question
        case .stopped: return .stopped
        case .failed: return .failed
        case .upcoming: return nil
        }
    }
}

struct TasksSteps: Equatable {
    let steps: [TasksStep]
    let folded: Int

    var earlier: [TasksStep] { Array(steps.prefix(folded)) }
    var shown: [TasksStep] { Array(steps.dropFirst(folded)) }

    static func earlierTitle(_ count: Int) -> String { count == 1 ? "1 earlier step" : "\(count) earlier steps" }
    static let hideTitle = "Hide steps"

    static func foldLabel(_ count: Int, open: Bool) -> String {
        open ? (count == 1 ? "Hide 1 earlier step" : "Hide \(count) earlier steps") : earlierTitle(count)
    }
}

struct TasksResult: Equatable {
    let title: String
    let text: String
}

struct TasksDetail: Equatable {
    let title: String
    let summary: CompanionLine?
    let state: String
    let icon: InterfaceIcon
    let waitsOn: CompanionLine?
    let changed: Date?
    let steps: TasksSteps
    let result: TasksResult?
}

enum TasksStepsModel {
    static let researchTitles = ["Plan the research", "Gather sources", "Check saved knowledge", "Write the report"]
    static let outlineTitle = "Plan the outline"
    static let finishTitle = "Put it together"
    static let excerptCharacters = 400

    enum Kind: Equatable { case companion, research, document }

    static func kind(_ card: NativeTaskCardPresentation) -> Kind {
        card.isCompanion ? .companion : card.isDocument ? .document : .research
    }

    static func stoppedOrFailed(_ card: NativeTaskCardPresentation) -> Bool {
        card.status == .stopped || card.status == .failed || card.completion == .stopped
    }

    static func endState(_ card: NativeTaskCardPresentation) -> TasksStep.State? {
        switch card.status {
        case .stopped: return .stopped
        case .failed: return .failed
        case .needsInput: return .waiting
        case .completed: return nil
        case .preparing, .queued, .working, .stopping, .setAside, .newer: return .current
        }
    }

    static func currentDetail(_ card: NativeTaskCardPresentation, state: TasksStep.State) -> CompanionLine? {
        guard state != .waiting, state != .done, state != .upcoming, addsToStatus(card) else { return nil }
        return card.milestoneLine
    }

    static func addsToStatus(_ card: NativeTaskCardPresentation) -> Bool {
        !card.milestone.isEmpty && card.milestone != NativeTaskProjection.stoppedLine
            && !NativeTaskCardPresentation.repeatsStatus(card.milestone, status: card.statusTitle)
    }

    static func staged(_ titles: [String], current: Int, card: NativeTaskCardPresentation) -> [TasksStep] {
        let end = endState(card)
        return titles.enumerated().map { index, title in
            guard let end else { return TasksStep(id: index, title: title, state: .done) }
            let state: TasksStep.State = index < current ? .done : index == current ? end : .upcoming
            return TasksStep(id: index, title: title, detail: index == current ? currentDetail(card, state: state) : nil, state: state)
        }
    }

    static func researchIndex(_ phase: String?) -> Int {
        switch phase.flatMap(NativeResearchPhase.init(rawValue:)) {
        case .plan, nil: return 0
        case .gather: return 1
        case .rag: return 2
        case .condense, .synthesize: return 3
        }
    }

    static func companion(_ row: TasksRow) -> [TasksStep] {
        let card = row.card
        let recorded = row.reference.snapshot?.checkpoint.steps.map(\.shown) ?? []
        var steps = recorded.enumerated().map { TasksStep(id: $0.offset, title: $0.element, state: .done) }
        switch card.status {
        case .completed:
            if let stop = card.stoppedStep {
                steps.append(TasksStep(id: steps.count, title: stop.step, detail: StoppedStepCopy.line(stop.reason, why: card.why),
                                       state: stop.reason == NativeTaskStop.left ? .waiting : .stopped))
            }
        case .needsInput:
            steps.append(TasksStep(id: steps.count, title: card.statusTitle, state: .waiting))
        default:
            if let end = endState(card) {
                steps.append(TasksStep(id: steps.count, title: card.statusTitle, detail: currentDetail(card, state: end), state: end))
            }
        }
        return steps
    }

    static func documentPosition(_ checkpoint: NativeTaskCheckpoint) -> (current: Int, revised: Set<Int>) {
        let planned = checkpoint.outline.count
        guard planned > 0 else { return (0, []) }
        switch checkpoint.phase.flatMap(NativeDocumentPhase.init(rawValue:)) {
        case .outline, .condense, nil:
            return (0, [])
        case .draft:
            return (1 + min(checkpoint.drafts.count, planned - 1), [])
        case .revise:
            let revisedCount = min(checkpoint.revisions.count, planned)
            if let first = checkpoint.rewrite?.first, first < revisedCount {
                return (1 + first, Set((0..<revisedCount).filter { $0 != first }.map { $0 + 1 }))
            }
            return (1 + min(revisedCount, planned - 1), [])
        case .tighten, .assemble:
            return (planned + 1, [])
        }
    }

    static func document(_ row: TasksRow) -> [TasksStep] {
        let card = row.card
        guard let checkpoint = row.reference.snapshot?.checkpoint, !checkpoint.outline.isEmpty else {
            return staged([outlineTitle], current: 0, card: card)
        }
        let titles = [outlineTitle] + checkpoint.outline.map(\.heading) + [finishTitle]
        let position = documentPosition(checkpoint)
        return staged(titles, current: position.current, card: card).map { step in
            guard position.revised.contains(step.id), step.state == .upcoming else { return step }
            return TasksStep(id: step.id, title: step.title, state: .done)
        }
    }

    static func steps(_ row: TasksRow) -> TasksSteps {
        let steps: [TasksStep]
        switch kind(row.card) {
        case .companion: steps = companion(row)
        case .document: steps = document(row)
        case .research: steps = staged(researchTitles, current: researchIndex(row.reference.snapshot?.checkpoint.phase), card: row.card)
        }
        return TasksSteps(steps: steps, folded: folded(steps, card: row.card))
    }

    static func folded(_ steps: [TasksStep], card: NativeTaskCardPresentation) -> Int {
        if stoppedOrFailed(card) { return 0 }
        if card.status == .completed { return max(0, steps.count - 1) }
        if let current = steps.firstIndex(where: { $0.state != .done }) { return current }
        return max(0, steps.count - 1)
    }

    static func excerpt(_ report: String, title: String) -> String {
        let plain = report.strippedMarkdown(droppingTitle: title)
        guard plain.count > excerptCharacters else { return plain }
        let cut = plain.prefix(excerptCharacters)
        let trimmed = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return String(trimmed) + "..."
    }

    static func summaryText(_ row: TasksRow) -> String? {
        if let notice = row.reference.snapshot?.result?.verificationNote { return notice }
        let summary = row.reference.snapshot?.result?.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return summary.isEmpty ? nil : summary
    }

    static func waitsOn(_ card: NativeTaskCardPresentation) -> CompanionLine? {
        if card.status == .needsInput, !card.milestone.isEmpty { return card.milestoneLine }
        guard card.completion == .needsYou else { return nil }
        if let stop = card.stoppedStep { return StoppedStepCopy.line(stop.reason, why: card.why) }
        return card.why.map { CompanionLine.literal(RefusalCopy.label($0)) }
    }

    static func result(_ row: TasksRow, summary: String?) -> TasksResult? {
        let card = row.card
        guard card.status == .completed, card.completion != .stopped else { return nil }
        let finished = row.reference.snapshot?.result
        let named = finished?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = row.artifact?.title ?? (named.isEmpty ? card.title : named)
        let own = summaryText(row)
        let text: String
        if let notice = finished?.verificationNote {
            text = notice == summary ? "" : notice
        } else if let own, own != summary {
            text = own
        } else if let report = finished?.report, !report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = excerpt(report, title: title)
        } else {
            text = card.answer.map { excerpt($0, title: title) } ?? ""
        }
        guard !text.isEmpty || row.artifact != nil else { return nil }
        return TasksResult(title: title, text: text)
    }

    static func detail(_ row: TasksRow) -> TasksDetail {
        let card = row.card
        let waits = waitsOn(card)
        let summary: CompanionLine? = summaryText(row).map { CompanionLine.literal($0) } ?? (addsToStatus(card) ? card.milestoneLine : nil)
        let shownSummary = summary == waits ? nil : summary
        let plainSummary: String? = shownSummary.map { $0.plain(name: nil) }
        return TasksDetail(title: row.title, summary: shownSummary, state: card.statusTitle, icon: card.statusIcon,
                           waitsOn: waits, changed: row.changed, steps: steps(row), result: result(row, summary: plainSummary))
    }
}
