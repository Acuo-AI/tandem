import Foundation

enum MemoryListSectionKind: Hashable, Sendable {
    case group(NativeMemoryGroup)
    case notInUse

    var id: String {
        switch self {
        case .group(let group): group.rawValue
        case .notInUse: "not-in-use"
        }
    }

    var title: String {
        switch self {
        case .group(let group): MemoryScreenCopy.groupName(group)
        case .notInUse: MemoryScreenCopy.notInUse
        }
    }

    var foldedByDefault: Bool { self == .notInUse }
}

struct MemoryListSection: Identifiable, Sendable {
    let kind: MemoryListSectionKind
    let records: [NativeMemoryRecord]
    let upcoming: [NativeUpcomingSubject]

    var id: String { kind.id }
    var title: String { kind.title }
    var isEmpty: Bool { records.isEmpty && upcoming.isEmpty }
}

enum MemoryStateLine: Equatable, Sendable {
    case problem(String, settingsLink: Bool)
    case quiet(String)

    var text: String {
        switch self {
        case .problem(let text, _), .quiet(let text): text
        }
    }

    var settingsLink: Bool {
        if case .problem(_, let link) = self { return link }
        return false
    }

    var isProblem: Bool {
        if case .problem = self { return true }
        return false
    }
}

enum MemoryEmptyState: Equatable, Sendable {
    case nothingRemembered
    case noMatch(String)
    case nothingInProject

    var text: String {
        switch self {
        case .nothingRemembered: MemoryScreenCopy.emptyLibrary
        case .noMatch(let query): MemoryScreenCopy.noMatch(query)
        case .nothingInProject: MemoryScreenCopy.noMatchInProject
        }
    }
}

enum MemoryListModel {
    static func libraryFilter(query: String, project: String?, status: NativeMemoryStatus) -> NativeMemoryLibraryFilter {
        NativeMemoryLibraryFilter(query: query, status: status, project: project)
    }

    static func visibleUpcoming(_ subjects: [NativeUpcomingSubject], query: String, project: String?, now: Date = Date()) -> [NativeUpcomingSubject] {
        guard project == nil else { return [] }
        let filter = libraryFilter(query: query, project: nil, status: .approved)
        return subjects.compactMap { subject in
            guard filter.matches(subject, now: now) else { return nil }
            return NativeUpcomingSubject(entityID: subject.entityID, scope: subject.scope, label: subject.label,
                                         entries: filter.matchingEntries(subject, now: now), sources: subject.sources)
        }
    }

    static func sections(records: [NativeMemoryRecord], upcoming: [NativeUpcomingSubject], query: String, project: String?,
                         now: Date = Date()) -> [MemoryListSection] {
        let inUse = libraryFilter(query: query, project: project, status: .approved)
        let stopped = libraryFilter(query: query, project: project, status: .suppressed)
        let approved = records.filter { inUse.matches($0, now: now) }
        let planned = visibleUpcoming(upcoming, query: query, project: project, now: now)
        var sections = NativeMemoryGroup.allCases.map { group in
            MemoryListSection(kind: .group(group), records: approved.filter { $0.libraryGroup == group },
                              upcoming: planned.filter { $0.libraryGroup == group })
        }
        sections.append(MemoryListSection(kind: .notInUse, records: records.filter { stopped.matches($0, now: now) }, upcoming: []))
        return sections.filter { !$0.isEmpty }
    }

    static func hasAnything(records: [NativeMemoryRecord], upcoming: [NativeUpcomingSubject]) -> Bool {
        !upcoming.isEmpty || records.contains { $0.status == .approved || $0.status == .suppressed }
    }

    static func emptyState(sections: [MemoryListSection], records: [NativeMemoryRecord], upcoming: [NativeUpcomingSubject],
                           query: String, project: String?, loaded: Bool = true) -> MemoryEmptyState? {
        guard sections.isEmpty, loaded else { return nil }
        guard hasAnything(records: records, upcoming: upcoming) else { return .nothingRemembered }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return .noMatch(trimmed) }
        return project == nil ? .nothingRemembered : .nothingInProject
    }

    static func isExpanded(_ kind: MemoryListSectionKind, toggled: Set<String>) -> Bool {
        toggled.contains(kind.id) ? kind.foldedByDefault : !kind.foldedByDefault
    }

    static func toggling(_ kind: MemoryListSectionKind, in toggled: Set<String>) -> Set<String> {
        var next = toggled
        if next.contains(kind.id) { next.remove(kind.id) } else { next.insert(kind.id) }
        return next
    }

    static func changed(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return MemoryScreenCopy.changedToday }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return MemoryScreenCopy.changedYesterday
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "MMM d" : "MMM d, yyyy"
        return MemoryScreenCopy.updated(formatter.string(from: date))
    }

    static func reviewEntry(_ proposals: [NativeMemoryProposal]) -> String? {
        proposals.isEmpty ? nil : MemoryScreenCopy.changesToReview(proposals.count)
    }

    static func freelyEditable(_ record: NativeMemoryRecord) -> Bool {
        record.domainEntityID == nil
    }

    static func canRestore(_ record: NativeMemoryRecord) -> Bool {
        record.status == .suppressed && record.domainEntityID == nil
    }

    static func stateLine(_ state: NativeMemoryServiceState, progress: NativeMemoryIndexingProgress?,
                          groom: NativeMemoryGroomOutcome?) -> MemoryStateLine? {
        switch state {
        case .off, .maintenanceNeeded:
            return .problem(MemoryScreenCopy.detail(state), settingsLink: false)
        case .setupRequired, .unreachable, .retrievalUnavailable, .failed:
            return .problem(MemoryScreenCopy.detail(state), settingsLink: true)
        case .notice:
            return .problem(state.label, settingsLink: false)
        case .indexing:
            return .quiet(progress?.label ?? state.label)
        case .ready, .pendingReview:
            if let progress { return .quiet(progress.label) }
            if let groom, groom.error != nil { return .quiet(groom.label) }
            return nil
        }
    }

    static func rowAccessibilityLabel(_ record: NativeMemoryRecord, now: Date) -> String {
        var parts = [record.title, record.summary, changed(record.updatedAt, now: now)]
        if record.sensitiveConsent == true { parts.append(MemoryScreenCopy.sensitive) }
        if record.domainEntityID != nil { parts.append(MemoryScreenCopy.workedOut) }
        return parts.joined(separator: ", ")
    }
}
