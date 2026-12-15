import AppKit
import Darwin
import Foundation
import Synchronization
import SwiftUI

enum IdleMeasureCounts {
    private static let on = Atomic<Bool>(false)
    private static let parses = Atomic<Int>(0)
    private static let frames = Atomic<Int>(0)

    static func start() {
        on.store(true, ordering: .relaxed)
    }

    static func parsed() {
        guard on.load(ordering: .relaxed) else { return }
        _ = parses.add(1, ordering: .relaxed)
    }

    static func stepped() {
        guard on.load(ordering: .relaxed) else { return }
        _ = frames.add(1, ordering: .relaxed)
    }

    static var parseCount: Int { parses.load(ordering: .relaxed) }
    static var frameCount: Int { frames.load(ordering: .relaxed) }
}

private struct CompanionHostVisibleOverrideKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    var companionHostVisibleOverride: Bool? {
        get { self[CompanionHostVisibleOverrideKey.self] }
        set { self[CompanionHostVisibleOverrideKey.self] = newValue }
    }
}

@MainActor
final class IdleMeasureHost {
    let window: NSWindow
    let view: NSView

    init<Content: View>(_ root: Content, size: CGSize) {
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApplication.shared.appearance
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        self.window = window
        self.view = hosting
    }

    func force() {
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
}

@MainActor
enum IdleMeasureTools {
    static let fixtureFlag = "--idle-fixture"
    static let itemsFlag = "--items"
    static let waitingFlag = "--waiting"
    static let undeliverableFlag = "--undeliverable"
    static let unprojectedFlag = "--unprojected"
    static let conversationsFlag = "--conversations"
    static let repliesFlag = "--replies"
    static let announceFlag = "--announce"
    static let figureFlag = "--figure-frames"
    static let sizeFlag = "--size"
    static let announcePrefix = "idle-measure: ANNOUNCE"
    static let figurePrefix = "idle-measure: FIGURE"
    static let fixtureEngine = try! NativeTaskEngineIdentity(URL(string: "https://work.test/api")!)
    static let announceGap = Duration.milliseconds(50)
    static let windowSize = CGSize(width: 1180, height: 760)

    struct FixturePlan: Equatable {
        var items = 0
        var waiting = 0
        var undeliverable = 0
        var unprojected = 0
        var conversations = 1
        var replies = 4
    }

    struct FixtureCensus: Equatable {
        var conversations = 0
        var replies = 0
        var finished = 0
        var waiting = 0
        var undeliverable = 0
        var unprojected = 0

        init() {}

        init(_ plan: FixturePlan) {
            let work = plan.items + plan.waiting + plan.undeliverable + plan.unprojected
            conversations = plan.conversations + 1 + (plan.conversations == 0 && work > 0 ? 1 : 0)
            replies = (plan.conversations + 1) * plan.replies
            finished = plan.items
            waiting = plan.waiting
            undeliverable = plan.undeliverable
            unprojected = plan.unprojected
        }
    }

    struct AnnounceRequest {
        let count: Int
        let settle: Double
    }

    struct FigureRequest {
        let frames: Int
        let size: CGFloat
        let seconds: Double
    }

    struct AnnounceReading {
        var count = 0
        var wall = 0.0
        var cpu = 0.0
        var parses = 0
        var quietCPU = 0.0
        var quietParses = 0
        var shown = 0
    }

    struct FigureReading {
        let size: CGFloat
        let seconds: Double
        let stepped: Int
        let liveCPU: Double
        let frames: Int
        let directCPU: Double
        let directWall: Double
    }

    static func stop(_ error: Error) -> Never {
        if let refused = error as? SavedRunShot.Refused {
            FileHandle.standardError.write(Data((refused.description + "\n").utf8))
            exit(refused.code)
        }
        FileHandle.standardError.write(Data("The measurement couldn't start.\n".utf8))
        exit(1)
    }

    static func whole(_ flag: String, in arguments: [String], default fallback: Int, least: Int = 0) throws -> Int {
        guard arguments.contains(flag) else { return fallback }
        guard let raw = NativeToolEval.value(flag, in: arguments), let value = Int(raw), value >= least, value <= 100_000 else {
            throw SavedRunShot.Refused(description: "\(flag) takes a whole number of at least \(least).")
        }
        return value
    }

    static func fixturePlan(_ arguments: [String]) throws -> FixturePlan {
        FixturePlan(items: try whole(itemsFlag, in: arguments, default: 0),
                    waiting: try whole(waitingFlag, in: arguments, default: 0),
                    undeliverable: try whole(undeliverableFlag, in: arguments, default: 0),
                    unprojected: try whole(unprojectedFlag, in: arguments, default: 0),
                    conversations: try whole(conversationsFlag, in: arguments, default: 1),
                    replies: try whole(repliesFlag, in: arguments, default: 4))
    }

    static func announceRequest(_ arguments: [String]) throws -> AnnounceRequest {
        if arguments.contains(IdleMeasure.windowFlag) {
            throw SavedRunShot.Refused(description: "\(announceFlag) draws the window out of sight, so it can't be used with \(IdleMeasure.windowFlag).")
        }
        guard arguments.contains(announceFlag) else {
            throw SavedRunShot.Refused(description: "Pass \(announceFlag) with how many store changes to send.")
        }
        return AnnounceRequest(count: try whole(announceFlag, in: arguments, default: 1, least: 1),
                               settle: try IdleMeasure.number(IdleMeasure.settleFlag, in: arguments, default: 5))
    }

    static func figureRequest(_ arguments: [String]) throws -> FigureRequest {
        let size = try IdleMeasure.number(sizeFlag, in: arguments, default: 76)
        guard size <= 400 else { throw SavedRunShot.Refused(description: "\(sizeFlag) takes a size in points up to 400.") }
        return FigureRequest(frames: try whole(figureFlag, in: arguments, default: 1, least: 1), size: CGFloat(size),
                             seconds: try IdleMeasure.number(IdleMeasure.secondsFlag, in: arguments, default: 5))
    }

    static func fixtureTarget(_ path: String) throws -> String {
        guard !path.isEmpty, let target = SavedRunShot.destination(path) else {
            throw SavedRunShot.Refused(description: "The folder for \(path) doesn't exist, so nothing was written.")
        }
        if SavedRunShot.refusesPicture(path) {
            throw SavedRunShot.Refused(description: "\(path) is inside the app's own settings or data, so nothing was written. Pick a scratch folder.")
        }
        if AppLocations.databaseSiblingSuffixes.contains(where: { AppLocations.fileType(target + $0) != nil }) {
            throw SavedRunShot.Refused(description: "\(path) already exists, so nothing was written. Pick a new file name.")
        }
        return target
    }

    static func writeFixture(_ arguments: [String]) -> Never {
        do {
            let root = try IdleMeasure.isolated()
            guard let path = NativeToolEval.value(fixtureFlag, in: arguments), !path.isEmpty, !path.hasPrefix("--") else {
                throw SavedRunShot.Refused(description: "Pass \(fixtureFlag) with the path of a new conversation file to write.")
            }
            let plan = try fixturePlan(arguments)
            let target = try fixtureTarget(path)
            let scratch = root.appendingPathComponent("idle-fixture-\(UUID().uuidString.lowercased())", isDirectory: true)
            let made = try writeStore(to: AppLocations.checkedOutput(target), plan: plan, scratch: scratch)
            print("idle-measure: wrote \(path) with \(made.conversations) conversations, \(made.replies) replies, \(made.finished) finished saved work items, "
                + "\(made.waiting) waiting for an answer, \(made.undeliverable) that can't be delivered, \(made.unprojected) whose card has no saved state")
            exit(0)
        } catch let refused as SavedRunShot.Refused {
            FileHandle.standardError.write(Data((refused.description + "\n").utf8))
            exit(refused.code)
        } catch {
            FileHandle.standardError.write(Data("The conversation file couldn't be written.\n".utf8))
            exit(1)
        }
    }

    static func writeStore(to file: URL, plan: FixturePlan, scratch: URL) throws -> FixtureCensus {
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let repository = try LocalChatRepository(url: file, artifactDirectory: scratch.appendingPathComponent("artifacts", isDirectory: true),
                                                 projectsDirectory: scratch.appendingPathComponent("projects", isDirectory: true))
        do {
            try fill(repository, plan: plan)
            let made = try census(repository)
            try repository.database.close()
            return made
        } catch {
            try? repository.database.close()
            for suffix in AppLocations.databaseSiblingSuffixes { try? FileManager.default.removeItem(atPath: file.path + suffix) }
            throw error
        }
    }

    static func census(_ repository: LocalChatRepository) throws -> FixtureCensus {
        var found = FixtureCensus()
        let conversations = try repository.listConversations()
        found.conversations = conversations.count
        for conversation in conversations {
            found.replies += try repository.messages(conversationID: conversation.id)
                .filter { $0.role == .assistant && $0.text.contains("<details type=\"tool_calls\"") }.count
        }
        for reference in try repository.taskReferences(conversationID: nil) {
            if reference.snapshot?.state == .completed { found.finished += 1 }
            if reference.snapshot?.state == .needsDecision { found.waiting += 1 }
            if reference.deliveryState == .pending && reference.lastDeliveryError != nil { found.undeliverable += 1 }
            if let snapshot = reference.snapshot, !snapshot.state.isTerminal, let projection = try repository.taskProjection(id: reference.id),
               projection.snapshot == nil {
                found.unprojected += 1
            }
        }
        return found
    }

    static func fill(_ repository: LocalChatRepository, plan: FixturePlan) throws {
        let now = Date()
        var chats: [String] = []
        for index in 0..<plan.conversations {
            let id = UUID().uuidString
            let at = now.addingTimeInterval(-Double(index + 1) * 3600)
            try repository.saveConversation(Conversation(id: id, title: "Garden notes \(index + 1)", messages: [], updatedAt: at))
            try replies(repository, conversationID: id, count: plan.replies, label: index + 1, at: at)
            chats.append(id)
        }
        let companionAt = now.addingTimeInterval(-Double(plan.conversations + 1) * 3600)
        let companion = UUID().uuidString
        try repository.saveConversation(Conversation(id: companion, title: "Companion", messages: [], updatedAt: companionAt,
                                                     originType: ChatStore.companionThreadOriginType, originID: ChatStore.companionThreadOriginID))
        try replies(repository, conversationID: companion, count: plan.replies, label: 0, at: companionAt)
        let work = plan.items + plan.waiting + plan.undeliverable + plan.unprojected
        if chats.isEmpty && work > 0 {
            let id = UUID().uuidString
            try repository.saveConversation(Conversation(id: id, title: "Saved work", messages: [], updatedAt: now))
            chats.append(id)
        }
        var slot = 0
        func next() -> String {
            defer { slot += 1 }
            return chats[slot % chats.count]
        }
        let engineStore = NativeTaskStore(database: repository.database)
        for index in 0..<plan.items {
            try finished(repository, engineStore: engineStore, conversationID: next(), index: index, at: now)
        }
        for index in 0..<plan.waiting {
            try waiting(repository, engineStore: engineStore, conversationID: next(), index: index, at: now)
        }
        for index in 0..<plan.undeliverable {
            try undeliverable(repository, conversationID: next(), index: index, at: now)
        }
        for index in 0..<plan.unprojected {
            try unprojected(repository, conversationID: next(), index: index, at: now)
        }
    }

    static func replies(_ repository: LocalChatRepository, conversationID: String, count: Int, label: Int, at: Date) throws {
        var ordinal = try repository.messages(conversationID: conversationID).count
        for index in 0..<count {
            let asked = Message(role: .user, text: "Can you go through the garden notes, part \(index + 1)?",
                                createdAt: at.addingTimeInterval(Double(index) * 60))
            let said = Message(role: .assistant, text: reply(index, label: label),
                               createdAt: at.addingTimeInterval(Double(index) * 60 + 5), state: .complete)
            try repository.saveMessage(asked, conversationID: conversationID, ordinal: ordinal)
            try repository.saveMessage(said, conversationID: conversationID, ordinal: ordinal + 1)
            ordinal += 2
        }
    }

    static func reply(_ index: Int, label: Int) -> String {
        """
        Here is part \(index + 1) of the garden notes.

        The **north bed** gets about six hours of light in midsummer, so leafy crops do well there. The *south bed* is warmer and drains faster, which suits herbs and tomatoes. Both beds were turned over in early spring and topped with a thin layer of compost.

        <details type="tool_calls" done="true" id="call_\(label)_\(index)" name="web_search" arguments="{&quot;query&quot;: &quot;companion planting tomatoes basil&quot;}">
        <summary>Tool Executed</summary>
        &quot;Basil and tomatoes are often grown side by side.&quot;
        </details>

        - Water the north bed every second morning.
        - Mulch the south bed before the first hot week.
        - Check the soil temperature before sowing beans.

        | Bed | Light | Best for |
        |---|---|---|
        | North | Partial | Lettuce, chard |
        | South | Full | Tomatoes, basil |

        To finish, keep a short log of what was sown and when, so next season's plan starts from what actually happened rather than from memory.
        """
    }

    static func report(_ index: Int) -> String {
        let parts = (1...6).map { part in
            """
            ## Visit \(part)

            Bed \(index + 1) was checked on visit \(part). The soil held moisture well after rain, and the **compost layer** had broken down evenly. Seedlings along the east edge were a little leggy, which usually means they want more light in the first weeks. [1]

            - Raise the shade cloth by a hand's width.
            - Thin the row to one plant every ten centimetres.
            - Note the first flowers in the log. [2]

            A second reading a week later showed steady growth, with no sign of the yellowing seen last season. The drip line ran on time and the mulch kept the surface from crusting. [3]
            """
        }
        return "# Soil and growth notes for bed \(index + 1)\n\n" + parts.joined(separator: "\n\n")
            + "\n\n## Sources\n[1] Garden guide: https://example.com/garden/soil\n[2] Seed notes: https://example.org/seeds\n[3] Watering guide: https://example.net/water"
    }

    static let sources: [[String: Any]] = [
        ["n": 1, "title": "Garden guide", "url": "https://example.com/garden/soil"],
        ["n": 2, "title": "Seed notes", "url": "https://example.org/seeds"],
        ["n": 3, "title": "Watering guide", "url": "https://example.net/water"],
    ]

    static func workOrigin(_ repository: LocalChatRepository, conversationID: String, asked: String, at: Date) throws -> NativeTaskOrigin {
        let ordinal = try repository.messages(conversationID: conversationID).count
        let user = Message(role: .user, text: asked, createdAt: at)
        let answer = Message(role: .assistant, text: "I'll look into that and bring back what I find.", createdAt: at.addingTimeInterval(2), state: .complete)
        try repository.saveMessage(user, conversationID: conversationID, ordinal: ordinal)
        try repository.saveMessage(answer, conversationID: conversationID, ordinal: ordinal + 1)
        return NativeTaskOrigin(conversationID: conversationID, userMessageID: user.id, assistantMessageID: answer.id)
    }

    static func workRequest(_ index: Int, kind: String) throws -> NativeResearchTaskRequest {
        try NativeResearchTaskRequest(objective: "Compare soil mixes for raised bed \(index + 1) (\(kind))", deliverables: ["A short cited comparison"],
                                      workerType: "research", title: "Raised bed \(index + 1) soil")
    }

    static func engineSnapshot(_ engineStore: NativeTaskStore, reference: NativeTaskReference, step: NativeTaskStepResult) throws -> NativeTaskSnapshot {
        let body = try NativeTaskStore.object(reference.body)
        guard let workerType = body["worker_type"] as? String, let payload = body["payload"] as? [String: Any],
              let key = body["idempotency_key"] as? String else {
            throw SavedRunShot.Refused(description: "A fixture work item couldn't be started.", code: 1)
        }
        let created = try engineStore.create(workerType: workerType, payload: try NativeTaskStore.canonical(payload), idempotencyKey: key)
        guard let claimed = try engineStore.claim(workerTypes: [workerType]), claimed.id == created.id else {
            throw SavedRunShot.Refused(description: "A fixture work item couldn't be started.", code: 1)
        }
        let record = try engineStore.commitStep(created.id, generation: claimed.generation, step: step)
        return try JSONDecoder().decode(NativeTaskSnapshot.self, from: try record.snapshotJSON())
    }

    static func finished(_ repository: LocalChatRepository, engineStore: NativeTaskStore, conversationID: String, index: Int, at: Date) throws {
        let request = try workRequest(index, kind: "finished")
        let origin = try workOrigin(repository, conversationID: conversationID, asked: request.objective, at: at.addingTimeInterval(Double(index)))
        let reference = try repository.prepareTaskReference(origin: origin, engine: NativeTaskLocalEngine.identity, request: request, profile: nil)
        let result = try NativeTaskStore.canonical(["kind": "research_report", "query": request.objective, "report": report(index), "sources": sources],
                                                   limit: NativeTaskStore.maximumResultBytes)
        let snapshot = try engineSnapshot(engineStore, reference: reference,
                                          step: NativeTaskStepResult(state: .completed, checkpoint: NativeTaskStore.emptyObject, result: result, event: "completed"))
        _ = try repository.acknowledgeTaskReference(id: reference.id, snapshot: snapshot)
        _ = try repository.projectTask(id: reference.id, snapshot: snapshot)
    }

    static func waiting(_ repository: LocalChatRepository, engineStore: NativeTaskStore, conversationID: String, index: Int, at: Date) throws {
        let request = try workRequest(index, kind: "waiting")
        let origin = try workOrigin(repository, conversationID: conversationID, asked: request.objective, at: at.addingTimeInterval(Double(index)))
        let reference = try repository.prepareTaskReference(origin: origin, engine: NativeTaskLocalEngine.identity, request: request, profile: nil)
        let decision = try NativeTaskStore.canonical(["prompt": "The search service didn't answer. Try this step again?", "choices": ["retry"]])
        let snapshot = try engineSnapshot(engineStore, reference: reference,
                                          step: NativeTaskStepResult(state: .needsDecision, checkpoint: try NativeTaskStore.canonical(["phase": "gather"]),
                                                                     decision: decision))
        _ = try repository.acknowledgeTaskReference(id: reference.id, snapshot: snapshot)
        _ = try repository.projectTask(id: reference.id, snapshot: snapshot)
    }

    static func undeliverable(_ repository: LocalChatRepository, conversationID: String, index: Int, at: Date) throws {
        let request = try workRequest(index, kind: "not sent")
        let origin = try workOrigin(repository, conversationID: conversationID, asked: request.objective, at: at.addingTimeInterval(Double(index)))
        let reference = try repository.prepareTaskReference(origin: origin, engine: fixtureEngine, request: request, profile: nil)
        _ = try repository.failTaskDelivery(id: reference.id, permanent: false, message: NativeTaskError.engineChanged.localizedDescription)
    }

    static func unprojected(_ repository: LocalChatRepository, conversationID: String, index: Int, at: Date) throws {
        let request = try workRequest(index, kind: "no card state")
        let origin = try workOrigin(repository, conversationID: conversationID, asked: request.objective, at: at.addingTimeInterval(Double(index)))
        let reference = try repository.prepareTaskReference(origin: origin, engine: fixtureEngine, request: request, profile: nil)
        let queued = try NativeTaskDeliverySelftest.snapshot(reference, remote: UUID().uuidString, state: "queued")
        _ = try repository.acknowledgeTaskReference(id: reference.id, snapshot: queued)
        _ = try repository.projectTask(id: reference.id, snapshot: nil)
    }

    nonisolated static func threadCPUSeconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
    }

    static func window(_ store: ChatStore, config: ConfigStore) -> some View {
        let companionPresence = CompanionPresence(store: store)
        return ContentView()
            .environmentObject(store)
            .environmentObject(config)
            .environmentObject(UpdateChecker())
            .environmentObject(TandemLogoPresence(store: store))
            .environment(\.companionName, store.companionDisplayName)
            .environment(\.companionAppearance, config.companionAppearance)
            .environment(\.companionLiveState, companionPresence.state)
            .environmentObject(CompanionCoordinator(store: store, config: config, presence: companionPresence))
            .frame(width: windowSize.width, height: windowSize.height)
    }

    static func show(_ store: ChatStore, companion: Bool) {
        if companion {
            store.openCompanionThread()
            return
        }
        var chosen: (id: String, count: Int)?
        for conversation in store.conversations.prefix(20) where !store.isCompanionThread(conversation.id) {
            store.loadMessagesIfNeeded(conversation.id)
            let count = store.conversations.first { $0.id == conversation.id }?.messages.count ?? 0
            if count > (chosen?.count ?? 0) { chosen = (conversation.id, count) }
        }
        if let chosen { store.select(chosen.id) }
    }

    static func sample(_ host: IdleMeasureHost, change: () -> Void) async -> (wall: Double, cpu: Double, parses: Int) {
        let parses = IdleMeasureCounts.parseCount
        let cpu = threadCPUSeconds()
        let started = ProcessInfo.processInfo.systemUptime
        change()
        host.force()
        let wall = ProcessInfo.processInfo.systemUptime - started
        try? await Task.sleep(for: announceGap)
        return (wall, threadCPUSeconds() - cpu, IdleMeasureCounts.parseCount - parses)
    }

    static func announceLine(_ reading: AnnounceReading) -> String {
        let count = Double(max(reading.count, 1))
        return String(format: "\(announcePrefix) %d announcements, %.2f ms main-thread wall and %.2f ms main-thread CPU each, "
                      + "%.1f ms wall and %.1f ms CPU in all, %.1f reply parses each; with no announcement %.2f ms CPU and %.1f reply parses a pass; %d messages shown",
                      reading.count, reading.wall / count * 1000, reading.cpu / count * 1000, reading.wall * 1000, reading.cpu * 1000,
                      Double(reading.parses) / count, reading.quietCPU / count * 1000, Double(reading.quietParses) / count, reading.shown)
    }

    static func announce(_ request: AnnounceRequest) async {
        guard let context = IdleMeasure.context else { exit(2) }
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        let store = IdleMeasure.measuredStore(context)
        await store.connect()
        let host = IdleMeasureHost(window(store, config: context.config), size: windowSize)
        show(store, companion: context.companion)
        host.force()
        try? await Task.sleep(for: .seconds(max(request.settle, 0.2)))
        host.force()
        IdleMeasureCounts.start()
        var reading = AnnounceReading(count: request.count)
        for _ in 0..<request.count {
            let quiet = await sample(host) {}
            reading.quietCPU += quiet.cpu
            reading.quietParses += quiet.parses
            let loud = await sample(host) { store.objectWillChange.send() }
            reading.wall += loud.wall
            reading.cpu += loud.cpu
            reading.parses += loud.parses
        }
        reading.shown = store.selected?.messages.count ?? 0
        print(announceLine(reading))
        withExtendedLifetime(host) {}
        exit(0)
    }

    static func directFrames(_ request: FigureRequest) -> (cpu: Double, wall: Double) {
        let appearance = CompanionAppearance.default
        let state = CompanionState.ready
        let motion = CompanionMotion.of(state)
        let input = CompanionAttentionInput(active: true)
        let frame = CGRect(x: 0, y: 0, width: request.size, height: request.size)
        var attention = CompanionAttentionMotion()
        let begin = ProcessInfo.processInfo.systemUptime
        let cpu = threadCPUSeconds()
        for index in 0..<request.frames {
            let elapsed = Double(index) * CompanionAvatarView.conversationFrameInterval
            attention.step(now: begin + elapsed, input: input, frame: frame, state: state, enabled: true, random: { Double.random(in: 0...1) })
            var eyes = motion.eyes.pose(at: elapsed)
            eyes.sy = attention.blink
            let figure = CompanionFigure(appearance: appearance, bodyPose: attention.body(motion.body.pose(at: elapsed)),
                                         face: CompanionAttentionMotion.containedFace(attention.face(motion.face.pose(at: elapsed)), eyes: eyes,
                                                                                     shape: appearance.shape),
                                         eyes: eyes, size: request.size, prop: CompanionProp.of(state), propPose: motion.prop.pose(at: elapsed))
            let renderer = ImageRenderer(content: figure)
            renderer.scale = 2
            _ = renderer.cgImage
        }
        return (threadCPUSeconds() - cpu, ProcessInfo.processInfo.systemUptime - begin)
    }

    static func figureReading(_ request: FigureRequest) async -> FigureReading {
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        let live = CompanionAvatarView(appearance: .default, state: .ready, size: request.size, reduceMotion: false)
            .environment(\.companionAttentionInput, CompanionAttentionInput(active: true))
            .environment(\.companionHostVisibleOverride, true)
        let host = IdleMeasureHost(live, size: CGSize(width: request.size, height: request.size))
        IdleMeasureCounts.start()
        host.force()
        try? await Task.sleep(for: .milliseconds(200))
        let framesBefore = IdleMeasureCounts.frameCount
        let cpuBefore = IdleMeasure.cpuSeconds()
        let started = ProcessInfo.processInfo.systemUptime
        try? await Task.sleep(for: .seconds(request.seconds))
        let seconds = ProcessInfo.processInfo.systemUptime - started
        let stepped = IdleMeasureCounts.frameCount - framesBefore
        let liveCPU = IdleMeasure.cpuSeconds() - cpuBefore
        withExtendedLifetime(host) {}
        let direct = directFrames(request)
        return FigureReading(size: request.size, seconds: seconds, stepped: stepped, liveCPU: liveCPU,
                             frames: request.frames, directCPU: direct.cpu, directWall: direct.wall)
    }

    static func figureLines(_ reading: FigureReading) -> [String] {
        let live: String
        if reading.stepped > 0 {
            live = String(format: "\(figurePrefix) live %.0f pt figure stepped %d frames in %.1f seconds, %.3f ms of process CPU a frame, %.1f%% of one core",
                          Double(reading.size), reading.stepped, reading.seconds, reading.liveCPU / Double(reading.stepped) * 1000,
                          reading.seconds > 0 ? reading.liveCPU / reading.seconds * 100 : 0)
        } else {
            live = String(format: "\(figurePrefix) live %.0f pt figure stepped %d frames in %.1f seconds: its timeline doesn't tick in a window that isn't on screen, so only the direct timing below applies",
                          Double(reading.size), reading.stepped, reading.seconds)
        }
        let frames = Double(max(reading.frames, 1))
        let direct = String(format: "\(figurePrefix) direct %d frames of the per-frame work timed directly (one attention step and one offscreen render of the %.0f pt figure), not the live timeline: %.3f ms main-thread CPU and %.3f ms wall a frame",
                            reading.frames, Double(reading.size), reading.directCPU / frames * 1000, reading.directWall / frames * 1000)
        return [live, direct]
    }

    static func figure(_ request: FigureRequest) async {
        let reading = await figureReading(request)
        for line in figureLines(reading) { print(line) }
        exit(0)
    }
}
