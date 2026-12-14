import Foundation

@MainActor
enum MemoryScreenSelftest {
    private static func record(_ id: String, _ title: String, _ summary: String, _ group: NativeMemoryGroup, _ category: NativeMemoryCategory,
                               status: NativeMemoryStatus = .approved, updated: Date = Date()) -> NativeMemoryRecord {
        NativeMemoryRecord(id: id, title: title, summary: summary, details: [summary], group: group, category: category, bank: "personal",
                           durability: .durable, expiry: nil, status: status, embedding: nil, sourceConversationID: nil,
                           sourceMessageID: nil, createdAt: updated, updatedAt: updated)
    }

    private static var library: [NativeMemoryRecord] {
        [record("coffee", "Coffee", "Drinks coffee black", .profile, .preference),
         record("sourdough", "Sourdough", "Bakes rye sourdough on weekends", .topics, .interest),
         record("maya", "Maya", "Sister, lives in Denver", .people, .relationship),
         record("kitchen", "Kitchen", "Redoing the kitchen this winter", .areas, .project),
         record("gym", "Weekday gym", "Lifts at 6 am on weekdays", .topics, .goal, status: .suppressed)]
    }

    static func run() async throws {
        try dates()
        try grouping()
        try await restoring()
        try await changeBox()
        print("  memory screen OK (dates in plain words, group order, empty groups dropped, search, no match, not in use, use again, change box, derived records)")
    }

    private static func dates() throws {
        let require = NativeTaskFixture.require
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        }
        let now = at(2026, 11, 20, 15)
        let shown = [at(2026, 11, 20, 8), at(2026, 11, 19, 23), at(2026, 11, 16, 9), at(2025, 11, 16, 9)]
            .map { MemoryListModel.changed($0, now: now, calendar: calendar) }
        try require(shown == ["Updated today", "Updated yesterday", "Updated Nov 16", "Updated Nov 16, 2025"],
                    "When a memory changed reads in plain words: \(shown)")
        try require(shown.allSatisfy { !$0.contains(":") }, "No time of day is shown: \(shown)")
    }

    private static func grouping() throws {
        let require = NativeTaskFixture.require
        let records = library
        let all = MemoryListModel.sections(records: records, upcoming: [], query: "", project: nil)
        try require(all.map(\.kind) == [.group(.profile), .group(.topics), .group(.people), .group(.projects), .notInUse],
                    "Groups follow the library order, empty ones are dropped and Not in use comes last: \(all.map(\.id))")
        try require(all.first?.title == "You", "The first heading reads You")
        try require(all.first { $0.kind == .notInUse }?.records.map(\.id) == ["gym"]
                        && !all.filter { $0.kind != .notInUse }.flatMap(\.records).contains { $0.id == "gym" },
                    "A stopped memory shows only under Not in use")
        try require(all.first { $0.kind == .group(.projects) }?.records.map(\.id) == ["kitchen"], "A project memory sits under Projects")
        let searched = MemoryListModel.sections(records: records, upcoming: [], query: "denver", project: nil)
        try require(searched.map(\.kind) == [.group(.people)] && searched.first?.records.map(\.id) == ["maya"],
                    "Search narrows the list to what matches: \(searched.map(\.id))")
        let stoppedSearch = MemoryListModel.sections(records: records, upcoming: [], query: "lifts", project: nil)
        try require(stoppedSearch.map(\.kind) == [.notInUse], "Search reaches stopped memories too")
        let missing = MemoryListModel.sections(records: records, upcoming: [], query: "piano lessons", project: nil)
        try require(missing.isEmpty && MemoryListModel.emptyState(sections: missing, records: records, upcoming: [], query: " piano lessons ", project: nil)
                        == .noMatch("piano lessons"),
                    "A search with no match says so and names the search")
        try require(MemoryListModel.emptyState(sections: [], records: [], upcoming: [], query: "", project: nil) == .nothingRemembered
                        && MemoryListModel.emptyState(sections: all, records: records, upcoming: [], query: "", project: nil) == nil,
                    "An empty library says nothing is remembered, and a full one shows no empty line")
        try require(MemoryListModel.emptyState(sections: [], records: [], upcoming: [], query: "", project: nil, loaded: false) == nil,
                    "A library that failed to load is not described as empty")
        var scoped = records
        scoped[0].projectID = "garden"
        let inProject = MemoryListModel.sections(records: scoped, upcoming: [], query: "", project: "garden")
        try require(inProject.map(\.kind) == [.group(.profile)]
                        && MemoryListModel.emptyState(sections: [], records: scoped, upcoming: [], query: "", project: "other") == .nothingInProject,
                    "Choosing a project shows only its memories")
        try require(!MemoryListModel.isExpanded(.notInUse, toggled: []) && MemoryListModel.isExpanded(.group(.profile), toggled: [])
                        && !MemoryListModel.isExpanded(.group(.profile), toggled: MemoryListModel.toggling(.group(.profile), in: []))
                        && MemoryListModel.isExpanded(.notInUse, toggled: MemoryListModel.toggling(.notInUse, in: [])),
                    "Groups start open, Not in use starts folded, and each header flips its own group")
        var derived = records[0]
        derived.domainEntityID = UUID()
        try require(MemoryListModel.freelyEditable(records[0]) && !MemoryListModel.freelyEditable(derived),
                    "A memory calculated from records is never freely editable")
        derived.status = .suppressed
        try require(!MemoryListModel.canRestore(derived) && MemoryListModel.canRestore(records[4]),
                    "Only a stopped memory that isn't calculated can be put back in use")
        let pending = NativeMemoryProposal(id: "p", kind: .create, title: "Tea", summary: "Drinks tea", details: ["Drinks tea"], group: .profile,
                                           category: .preference, bank: "personal", durability: .durable, expiry: nil, targetIDs: [],
                                           sourceConversationID: nil, sourceMessageID: nil, createdAt: Date(), status: .pending)
        try require(MemoryListModel.reviewEntry([]) == nil && MemoryListModel.reviewEntry([pending]) == "1 change to review"
                        && MemoryListModel.reviewEntry([pending, pending, pending]) == "3 changes to review",
                    "The review entry shows only with changes waiting and counts them in plain words")
        try require(MemoryListModel.stateLine(.ready, progress: nil, groom: nil) == nil
                        && MemoryListModel.stateLine(.pendingReview(2), progress: nil, groom: nil) == nil
                        && MemoryListModel.stateLine(.off, progress: nil, groom: nil) == .problem(MemoryScreenCopy.offDetail, settingsLink: false)
                        && MemoryListModel.stateLine(.setupRequired, progress: nil, groom: nil)?.settingsLink == true
                        && MemoryListModel.stateLine(.unreachable(0), progress: nil, groom: nil)?.settingsLink == true,
                    "A healthy library shows no state line and each problem gets one line with its next step")
    }

    private static func restoring() async throws {
        let require = NativeTaskFixture.require
        let repository = try LocalChatRepository(inMemory: true)
        for memory in library {
            try repository.saveMemory(memory, decision: memory.status == .approved ? .accepted : .suppressed, note: "Selftest memory")
        }
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              nativeMemorySettings: settings, nativeMemoryService: SelfTestMemoryService())
        store.reloadNativeMemory()
        guard let stopped = store.memoryRecords.first(where: { $0.id == "gym" }) else {
            throw NativeTaskFixture.Failure.assertion("The stopped memory loads")
        }
        try require(stopped.status == .suppressed, "The stopped memory loads as not in use")
        try require(store.restoreNativeMemory(stopped), "Use again puts a stopped memory back: \(store.memoryServiceState)")
        let after = MemoryListModel.sections(records: store.memoryRecords, upcoming: [], query: "", project: nil)
        try require(store.memoryRecords.first { $0.id == "gym" }?.status == .approved
                        && after.first { $0.kind == .group(.topics) }?.records.contains { $0.id == "gym" } == true
                        && !after.contains { $0.kind == .notInUse },
                    "A memory put back in use returns to its group and Not in use disappears: \(after.map(\.id))")
        try require(!store.restoreNativeMemory(store.memoryRecords.first { $0.id == "coffee" }!), "A memory already in use is left alone")
    }

    private static func changeBox() async throws {
        let require = NativeTaskFixture.require
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: try LocalChatRepository(inMemory: true),
                              nativeMemorySettings: settings, nativeMemoryService: SelfTestMemoryService())
        store.reloadNativeMemory()
        store.requestMemoryChange("Remember that I prefer window seats")
        try await NativeSessionFixture.eventually("A change request becomes a change to review") { !store.memoryProposals.isEmpty }
        try require(store.memoryRecords.filter { $0.status == .approved }.isEmpty,
                    "A change request adds nothing to memory until it is accepted")
        try require(MemoryListModel.reviewEntry(store.memoryProposals) == "1 change to review", "The review entry counts the request")
        guard let proposal = store.memoryProposals.first else { throw NativeTaskFixture.Failure.assertion("The change waits for review") }
        try require(store.acceptMemoryProposal(proposal), "Accepting the change works: \(store.memoryServiceState)")
        try require(store.memoryRecords.filter { $0.status == .approved }.count == 1 && store.memoryProposals.isEmpty,
                    "Accepting the change adds one memory and clears the review entry")
    }
}
