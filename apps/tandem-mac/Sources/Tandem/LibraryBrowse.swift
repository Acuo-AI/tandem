import Foundation

enum LibrarySort: String, CaseIterable, Identifiable {
    case lastOpened, name, made

    var id: Self { self }

    var title: String {
        switch self {
        case .lastOpened: return "Last opened"
        case .name: return "Name"
        case .made: return "Date made"
        }
    }

    static func lastActive(_ record: ArtifactRecord) -> Date {
        record.openedAt ?? record.updatedAt
    }

    func sorted(_ records: [ArtifactRecord], title: (ArtifactRecord) -> String = \.title) -> [ArtifactRecord] {
        records.sorted { left, right in
            switch self {
            case .lastOpened:
                let a = Self.lastActive(left), b = Self.lastActive(right)
                if a != b { return a > b }
            case .name:
                let order = title(left).localizedStandardCompare(title(right))
                if order != .orderedSame { return order == .orderedAscending }
            case .made:
                if left.createdAt != right.createdAt { return left.createdAt > right.createdAt }
            }
            return left.id < right.id
        }
    }
}

enum LibraryLayout: String, CaseIterable {
    case grid, list

    static let preferenceKey = "libraryLayout"
}

enum LibraryTime {
    static func ago(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "Just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h ago" }
        if seconds < 7 * 86_400 { return "\(Int(seconds / 86_400))d ago" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let style = Date.FormatStyle(date: .omitted, time: .omitted).month(.abbreviated).day()
        return sameYear ? date.formatted(style) : date.formatted(style.year())
    }

    static func moment(_ record: ArtifactRecord) -> (verb: String, date: Date) {
        if let opened = record.openedAt, opened >= record.updatedAt { return ("Opened", opened) }
        if record.versionCount > 1 || record.updatedAt > record.createdAt { return ("Changed", record.updatedAt) }
        return ("Made", record.createdAt)
    }

    static func activity(_ record: ArtifactRecord, now: Date = Date(), calendar: Calendar = .current) -> String {
        let (verb, date) = moment(record)
        let when = ago(date, now: now, calendar: calendar)
        return when == "Just now" ? "\(verb) just now" : "\(verb) \(when)"
    }

    static func card(_ record: ArtifactRecord, now: Date = Date(), calendar: Calendar = .current) -> String {
        ago(moment(record).date, now: now, calendar: calendar)
    }
}

extension ArtifactLibrarySelection {
    mutating func openItem(_ id: String, in records: [ArtifactRecord]) -> Bool {
        guard openedID != id, records.contains(where: { $0.id == id }) else { return false }
        selectedID = id
        openedID = id
        return true
    }

    mutating func closeItem() {
        openedID = nil
    }

    func opened(in records: [ArtifactRecord]) -> ArtifactRecord? {
        guard let openedID else { return nil }
        return records.first { $0.id == openedID }
    }

    func browsed(_ records: [ArtifactRecord], companionName: String? = nil, companionThreadID: String? = nil,
                 title: (ArtifactRecord) -> String = \.title) -> [ArtifactRecord] {
        sort.sorted(visible(records, companionName: companionName, companionThreadID: companionThreadID, title: title), title: title)
    }

    static let emptyLine = "Nothing in your Library yet."
    static let noMatchLine = "Nothing matches your search or filters."
}
