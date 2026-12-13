import Foundation

enum ScheduledSection: String, CaseIterable, Identifiable, Sendable {
    case active, paused, completed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .active: return "Active"
        case .paused: return "Paused"
        case .completed: return "Completed"
        }
    }
}

enum ScheduledStatus: String, CaseIterable, Identifiable, Sendable {
    case all, active, paused

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .active: return "Active"
        case .paused: return "Paused"
        }
    }

    func shows(_ section: ScheduledSection) -> Bool {
        switch self {
        case .all: return true
        case .active: return section == .active
        case .paused: return section != .active
        }
    }
}

enum ScheduledSort: String, CaseIterable, Identifiable, Sendable {
    case standard, nextRun, recentlyUpdated, name

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "Default"
        case .nextRun: return "Next run"
        case .recentlyUpdated: return "Recently updated"
        case .name: return "Name"
        }
    }
}

enum ScheduledList {
    static func section(_ schedule: NativeSchedule, now: Date = Date()) -> ScheduledSection {
        if schedule.enabled { return .active }
        if case .once(let at) = schedule.cadence, at <= now, let outcome = schedule.lastOutcome,
           [NativeScheduleOutcome.completed, .failed, .stopped].contains(outcome) { return .completed }
        return .paused
    }

    static func rows(_ schedules: [NativeSchedule], in section: ScheduledSection, search: String = "", now: Date = Date(),
                     sort: ScheduledSort = .standard, madeHere: [String] = []) -> [NativeSchedule] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = schedules
            .filter { self.section($0, now: now) == section }
            .filter { matches($0, needle) }
        return ordered(matching, sort: sort, madeHere: madeHere)
    }

    static func ordered(_ matching: [NativeSchedule], sort: ScheduledSort, madeHere: [String]) -> [NativeSchedule] {
        switch sort {
        case .standard: return madeHereFirst(matching, madeHere: madeHere)
        case .nextRun: return byNextRun(matching)
        case .recentlyUpdated:
            return matching.sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.createdAt > $1.createdAt }
        case .name:
            return matching.sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.createdAt < $1.createdAt : order == .orderedAscending
            }
        }
    }

    static func madeHereFirst(_ schedules: [NativeSchedule], madeHere: [String]) -> [NativeSchedule] {
        let order = Dictionary(madeHere.enumerated().map { ($1, $0) }, uniquingKeysWith: { _, last in last })
        let fresh = schedules.filter { order[$0.id] != nil }.sorted { (order[$0.id] ?? 0) > (order[$1.id] ?? 0) }
        return fresh + byNextRun(schedules.filter { order[$0.id] == nil })
    }

    static func matches(_ schedule: NativeSchedule, _ search: String) -> Bool {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return schedule.title.range(of: needle, options: options) != nil || schedule.instruction.range(of: needle, options: options) != nil
    }

    static func table(_ schedules: [NativeSchedule], status: ScheduledStatus, search: String = "", now: Date = Date(),
                      sort: ScheduledSort = .standard, madeHere: [String] = []) -> [NativeSchedule] {
        switch sort {
        case .standard, .nextRun:
            return ScheduledSection.allCases.filter(status.shows).flatMap { rows(schedules, in: $0, search: search, now: now, sort: sort, madeHere: madeHere) }
        case .recentlyUpdated, .name:
            let shown = Set(ScheduledSection.allCases.filter(status.shows))
            let matching = schedules.filter { shown.contains(section($0, now: now)) && matches($0, search) }
            return ordered(matching, sort: sort, madeHere: madeHere)
        }
    }

    static let pausedWords = "Paused"
    static let doneWords = "Done"
    static let onceWords = "Once"

    static func scheduledWords(_ cadence: NativeScheduleCadence) -> String {
        repeats(cadence) ?? onceWords
    }

    static func nextRunWords(_ schedule: NativeSchedule, now: Date, locale: Locale = .autoupdatingCurrent,
                             base: Calendar = .autoupdatingCurrent, held: String? = nil) -> String {
        if let held { return held }
        switch section(schedule, now: now) {
        case .completed: return doneWords
        case .paused: return pausedWords
        case .active:
            guard let next = schedule.nextRunAt else { return "" }
            var calendar = base
            calendar.timeZone = schedule.timeZone
            let clock = NativeScheduleClock.formatter("jmm", calendar: calendar, locale: locale)
            let time = NativeScheduleClock.guarded { clock.string(from: next) }
            if calendar.isDate(next, inSameDayAs: now) { return "Today at \(time)" }
            if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(next, inSameDayAs: tomorrow) {
                return "Tomorrow at \(time)"
            }
            let sameYear = calendar.component(.year, from: next) == calendar.component(.year, from: now)
            let day = NativeScheduleClock.formatter(sameYear ? "MMMd" : "yMMMd", calendar: calendar, locale: locale)
            return "\(NativeScheduleClock.guarded { day.string(from: next) }), \(time)"
        }
    }

    static func byNextRun(_ schedules: [NativeSchedule]) -> [NativeSchedule] {
        schedules
            .sorted { first, second in
                switch (first.nextRunAt, second.nextRunAt) {
                case let (one?, two?) where one != two: return one < two
                case (_?, nil): return true
                case (nil, _?): return false
                default: return first.createdAt < second.createdAt
                }
            }
    }

    static func repeats(_ cadence: NativeScheduleCadence) -> String? {
        switch cadence {
        case .daily(let minute): return "Daily at \(NativeScheduleCadence.clock(minute))"
        case .weekdays(let minute): return "Weekdays at \(NativeScheduleCadence.clock(minute))"
        case .weekly(let weekday, let minute): return "\(NativeScheduleCadence.weekdayName(weekday))s at \(NativeScheduleCadence.clock(minute))"
        case .everyHours(let hours): return hours == 1 ? "Hourly" : "Every \(hours) hours"
        case .once: return nil
        }
    }
}
