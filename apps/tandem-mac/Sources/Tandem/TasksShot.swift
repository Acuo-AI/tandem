import AppKit
import SwiftUI

@MainActor
enum TasksShot {
    static let views: Set<String> = ["work-list", "work-empty", "work-detail-stopped", "work-actions", "work-mark-done", "work-marked-done", "work-steps-done", "work-steps-failed",
                                     "work-open-chat", "work-reply"]
    static let shownName = "Apple pruning notes"
    static let chat = "work-list-shot"
    static let waitingQuestion: [String: Any] = ["id": "sample", "prompt": "Did the cedar kit sample arrive?",
                                                 "choices": ["it_happened", "it_did_not"]]
    static let recorded = ["Searched for nurseries near you", "Read the Fernhollow Nursery page", "Compared bare root prices"]

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let store = ChatStore(tandemAPI: TandemAPIClient(base: OngoingWorkFixture.engineBase), nativeConfig: nil, nativeTransport: nil,
                              repository: try? LocalChatRepository(inMemory: true), nativeTaskClient: .live)
        store.adoptAssistantName("")
        store.conversations.insert(Conversation(id: chat, title: "Garden plans", messages: [], updatedAt: Date()), at: 0)
        store.section = .tasks
        switch view {
        case "work-list":
            let references = listReferences()
            store.nativeTaskReferences = references.all
            store.selectedTaskID = references.working
        case "work-empty":
            store.nativeTaskReferences = []
        case "work-detail-stopped":
            let references = listReferences()
            store.nativeTaskReferences = references.all
            store.selectedTaskID = references.stopped
        case "work-actions":
            let references = listReferences()
            store.nativeTaskReferences = references.all
            store.selectedTaskID = references.done
            if let done = references.done { name(done, in: store) }
        case "work-steps-done", "work-steps-failed":
            let extra = stepReferences()
            store.nativeTaskReferences = listReferences().all + [extra.done, extra.failed].compactMap { $0 }
            store.selectedTaskID = view == "work-steps-done" ? extra.done?.id : extra.failed?.id
        case "work-mark-done":
            let references = listReferences()
            store.nativeTaskReferences = references.all
            store.selectedTaskID = references.stopped
        case "work-marked-done":
            let references = listReferences()
            store.nativeTaskReferences = references.all
            store.selectedTaskID = references.stopped
            if let stopped = references.stopped { markDone(stopped, in: store) }
        case "work-open-chat":
            let references = listReferences()
            store.nativeTaskReferences = references.all
            store.selectedTaskID = references.working
            if let working = references.all.first(where: { $0.id == references.working }) {
                seedChat(working, in: store)
                if let row = store.taskRows().first(where: { $0.id == working.id }) { store.openTaskChat(row) }
            }
        case "work-reply":
            store.nativeTaskReferences = listReferences().all
            store.selectedTaskID = store.taskRows().first { $0.group == .needsYou }?.id
        default:
            FileHandle.standardError.write(Data("Unknown work list view\n".utf8))
            exit(1)
        }
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        let size = CGSize(width: 1180, height: 760)
        let transcript = view == "work-open-chat" ? store.selected?.messages : nil
        let hosting = NSHostingView(rootView: ShotView(store: store, section: .tasks, transcript: transcript, width: size.width)
            .environment(\.renderSafe, true)
            .environment(\.companionName, nil)
            .environmentObject(store)
            .environmentObject(config)
            .frame(width: size.width, height: size.height)
            .background(Theme.bg)
            .environment(\.colorScheme, scheme))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApplication.shared.appearance
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            FileHandle.standardError.write(Data("Work list render failed\n".utf8))
            exit(1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("Work list render failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: AppLocations.checkedOutput(path))
            print("wrote \(path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Work list image couldn't be saved\n".utf8))
            exit(1)
        }
    }

    static func stepReferences() -> (done: NativeTaskReference?, failed: NativeTaskReference?) {
        let fixture = OngoingWorkFixture.self
        let now = Date().timeIntervalSince1970
        let lines = ["Searched for mulch suppliers near you", "Read two supplier price pages", "Compared delivery fees"]
        let steps: [[String: Any]] = lines.map { ["tool": "web_search", "line": $0] }
        let done = try? fixture.reference(conversationID: chat, title: "Price out a mulch delivery", workerType: "companion", state: "completed",
                                          result: TasksSelftest.answer("Price out a mulch delivery"), updatedAt: now - 3 * 3600,
                                          checkpoint: ["steps": steps])
        let failed = try? fixture.reference(conversationID: chat, title: "Find a rain barrel in stock", workerType: "companion", state: "failed",
                                            updatedAt: now - 1800, checkpoint: ["steps": ["Searched garden stores for rain barrels", "Checked stock at two stores nearby"].map { ["tool": "web_search", "line": $0] }])
        return (done, failed)
    }

    static func seedChat(_ reference: NativeTaskReference, in store: ChatStore) {
        guard let index = store.conversations.firstIndex(where: { $0.id == chat }),
              let display = try? NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot) else { return }
        let start = Date().addingTimeInterval(-1800)
        let ask = Message(id: reference.origin.userMessageID, role: .user, text: "Find a nursery near me with bare root plums in stock.",
                          createdAt: start)
        var reply = Message(id: reference.origin.assistantMessageID, role: .assistant,
                            text: "I'll look for a nursery near you with bare root plums in stock.", createdAt: start.addingTimeInterval(4))
        reply.displayBlocks = [.taskCard(display.card)]
        store.conversations[index].messages = [ask, reply]
        store.nativeTaskEngine.set(OngoingWorkFixture.engineBase)
    }

    static func markDone(_ id: UUID, in store: ChatStore) {
        guard let local = store.repository as? LocalChatRepository else { return }
        try? local.database.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO native_task_outbox(id, intent_key, conversation_id, reference_json) VALUES (?, ?, ?, NULL)",
                           arguments: [id.uuidString, id.uuidString, chat])
        }
        try? local.setTaskDone(id: id, at: Date())
        store.reloadTaskMarks()
    }

    static func name(_ id: UUID, in store: ChatStore) {
        guard let local = store.repository as? LocalChatRepository else { return }
        try? local.database.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO native_task_outbox(id, intent_key, conversation_id, reference_json) VALUES (?, ?, ?, NULL)",
                           arguments: [id.uuidString, id.uuidString, chat])
        }
        _ = try? local.setTaskName(id: id, name: shownName)
        store.reloadTaskMarks()
    }

    static func listReferences() -> (all: [NativeTaskReference], working: UUID?, stopped: UUID?, done: UUID?) {
        let fixture = OngoingWorkFixture.self
        let now = Date()
        func at(_ hoursAgo: Double) -> Double { now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 }
        let steps: [[String: Any]] = recorded.map { ["tool": "web_search", "line": $0] }
        let soilSteps: [[String: Any]] = ["Searched for soil testing labs near you", "Read the county extension lab's page",
                                          "Compared test prices and turnaround"].map { ["tool": "web_search", "line": $0] }
        let waiting = try? fixture.reference(conversationID: chat, title: "Compare raised bed kits", state: "needs_decision",
                                             decision: waitingQuestion, updatedAt: at(2), checkpoint: ["phase": "synthesize"])
        let working = try? fixture.reference(conversationID: chat, title: "Find a nursery with bare root plums", workerType: "companion",
                                             state: "running", updatedAt: at(0.2), checkpoint: ["steps": steps])
        let stopped = try? fixture.reference(conversationID: chat, title: "Book a soil test", workerType: "companion",
                                             state: "canceled", updatedAt: at(5), checkpoint: ["steps": soilSteps])
        let ready = try? fixture.reference(conversationID: chat, title: "Spring planting plan", workerType: "document", state: "completed",
                                           result: fixture.documentResult("Spring planting plan"), updatedAt: at(26))
        let done = try? fixture.reference(conversationID: chat, title: "When to prune apple trees", workerType: "companion", state: "completed",
                                          result: TasksSelftest.answer("When to prune apple trees"), updatedAt: at(50))
        let all = [done, ready, stopped, waiting, working].compactMap { $0 }
        return (all, working?.id, stopped?.id, done?.id)
    }
}
