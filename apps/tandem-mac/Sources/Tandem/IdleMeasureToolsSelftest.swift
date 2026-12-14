import Foundation

@MainActor
enum IdleMeasureToolsSelftest {
    static func numbers(_ line: Substring) -> [Double] {
        line.split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }.filter(\.isFinite)
    }

    static func refuses(_ work: () throws -> Void) -> Bool {
        do {
            try work()
            return false
        } catch is SavedRunShot.Refused {
            return true
        } catch {
            return false
        }
    }

    static func run() async throws {
        let require = NativeTaskFixture.require
        try await IdleMeasureSelftest.quietTicks()
        let folder = (AppLocations.headlessRoot ?? AppLocations.scratchParent(ProcessInfo.processInfo.environment))
            .appendingPathComponent("tandem-idle-tools-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let asked = ["--idle-measure", IdleMeasureTools.fixtureFlag, "x.sqlite", IdleMeasureTools.itemsFlag, "4", IdleMeasureTools.waitingFlag, "2"]
        try require(try IdleMeasureTools.fixturePlan(asked) == IdleMeasureTools.FixturePlan(items: 4, waiting: 2),
                    "Counts left out keep their defaults")
        try require(refuses { _ = try IdleMeasureTools.fixturePlan([IdleMeasureTools.itemsFlag, "-1"]) }, "A negative count is refused")
        try require(refuses { _ = try IdleMeasureTools.announceRequest([IdleMeasureTools.announceFlag, "0"]) }, "Announcing nothing is refused")
        try require(refuses { _ = try IdleMeasureTools.announceRequest([IdleMeasureTools.announceFlag, "3", IdleMeasure.windowFlag]) },
                    "Announcing in a shown window is refused")

        let file = folder.appendingPathComponent("idle.sqlite")
        let plan = IdleMeasureTools.FixturePlan(items: 2, waiting: 1, undeliverable: 1, unprojected: 1, conversations: 2, replies: 2)
        let written = try IdleMeasureTools.writeStore(to: file, plan: plan, scratch: folder.appendingPathComponent("work", isDirectory: true))
        try require(written == IdleMeasureTools.FixtureCensus(plan), "The written file holds what was asked for, found \(written)")
        let reread = try LocalChatRepository(url: file, artifactDirectory: folder.appendingPathComponent("artifacts", isDirectory: true),
                                             projectsDirectory: folder.appendingPathComponent("projects", isDirectory: true))
        let census = try IdleMeasureTools.census(reread)
        let calls = try reread.listConversations().flatMap { try reread.messages(conversationID: $0.id) }
            .filter { $0.role == .assistant }.map { ToolCallParser.parse($0.text).calls.count }.reduce(0, +)
        try reread.database.close()
        try require(census == written, "Reading the file back finds the same counts, found \(census)")
        try require(calls == census.replies, "Each fixture reply carries one tool call block the reply parser finds, found \(calls)")
        try require(refuses { _ = try IdleMeasureTools.fixtureTarget(file.path) }, "A file that already exists is not written over")
        try require(refuses { _ = try IdleMeasureTools.fixtureTarget(folder.appendingPathComponent("missing/idle.sqlite").path) },
                    "A file in a folder that doesn't exist is refused")

        let measured = try OwnSettingsSelftest.spawn([IdleMeasure.mode, IdleMeasure.storeFlag, file.path, IdleMeasureTools.announceFlag, "2",
                                                      IdleMeasure.settleFlag, "0"], environment: [:])
        let announced = measured.printed.split(separator: "\n").first { $0.hasPrefix(IdleMeasureTools.announcePrefix) }
        try require(measured.status == 0 && announced != nil, "The measuring mode opens the written file and announces offscreen: \(measured.status) \(measured.errors)")
        try require(numbers(announced ?? "").count >= 9 && numbers(announced ?? "").first == 2, "The announcement line reads as numbers: \(announced ?? "")")

        let drawn = try OwnSettingsSelftest.spawn([IdleMeasure.mode, IdleMeasureTools.figureFlag, "3", IdleMeasure.secondsFlag, "0.2"], environment: [:])
        let figures = drawn.printed.split(separator: "\n").filter { $0.hasPrefix(IdleMeasureTools.figurePrefix) }
        try require(drawn.status == 0 && figures.count == 2, "The figure measurement runs offscreen: \(drawn.status) \(drawn.errors)")
        try require(figures.allSatisfy { numbers($0).count >= 3 }, "The figure lines read as numbers: \(figures)")
        print("  idle measure tools OK (a fixture file with every state, the announcement cost offscreen, the figure frame cost)")
    }
}
