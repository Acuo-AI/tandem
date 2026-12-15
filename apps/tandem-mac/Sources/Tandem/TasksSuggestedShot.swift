import AppKit
import SwiftUI

@MainActor
enum TasksSuggestedShot {
    static let views: Set<String> = ["work-suggested", "work-suggested-detail", "work-suggested-memory-off", "work-suggested-proposing"]
    static let errands = "work-suggested-errands"
    static let on = NativeMemorySettings(enabled: true, embeddingsModel: "", extractionModel: "", bankScope: "all",
                                         searchPastChats: true, generateFromChats: false)

    static func suggestions(now: Date = Date()) -> [TasksSuggestion] {
        [
            TasksSuggestion(title: "Order mulch before the spring rush",
                            reason: "You priced three suppliers last week, and the cheapest delivery slots fill up by March.",
                            source: TasksSuggestionSource(chatID: TasksShot.chat, chatTitle: "Garden plans"),
                            steps: ["Compare the three supplier quotes", "Pick a delivery week in late February",
                                    "Work out how many cubic yards the beds need", "Draft the order for you to send"],
                            created: now.addingTimeInterval(-600)),
            TasksSuggestion(title: "Lay out the raised bed planting plan",
                            reason: "The kit arrives Saturday and you wanted tomatoes where the afternoon sun lands.",
                            source: TasksSuggestionSource(chatID: TasksShot.chat, chatTitle: "Garden plans"),
                            steps: ["List what you want to grow", "Match each plant to sun and spacing",
                                    "Sketch the bed layout", "Note what to sow first"],
                            created: now.addingTimeInterval(-1200)),
            TasksSuggestion(title: "Plan around the seed swap",
                            reason: "The library seed swap is on your calendar for next Sunday, and your seed list isn't sorted yet.",
                            source: TasksSuggestionSource(chatID: errands, chatTitle: "Weekend errands", service: "Calendar"),
                            steps: ["Check the swap time and place", "Sort seeds to trade from seeds to keep",
                                    "List the varieties you're hoping to find"],
                            created: now.addingTimeInterval(-1800)),
        ]
    }

    static func store(memoryOn: Bool) -> ChatStore {
        let store = ChatStore(tandemAPI: TandemAPIClient(base: OngoingWorkFixture.engineBase), nativeConfig: nil, nativeTransport: nil,
                              repository: try? LocalChatRepository(inMemory: true), nativeMemorySettings: memoryOn ? on : .fresh,
                              nativeTaskClient: .live)
        store.conversations.insert(Conversation(id: errands, title: "Weekend errands", messages: [], updatedAt: Date()), at: 0)
        store.conversations.insert(Conversation(id: TasksShot.chat, title: "Garden plans", messages: [], updatedAt: Date()), at: 0)
        store.section = .tasks
        store.nativeTaskReferences = TasksShot.listReferences().all
        if memoryOn, let local = store.repository as? LocalChatRepository {
            try? local.saveTaskSuggestions(suggestions())
        }
        store.reloadSuggestions()
        store.tasksTab = .suggested
        return store
    }

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let store = store(memoryOn: view != "work-suggested-memory-off")
        switch view {
        case "work-suggested":
            store.selectedSuggestionID = store.openSuggestions().first?.id
        case "work-suggested-detail":
            store.selectedSuggestionID = store.openSuggestions().last?.id
        case "work-suggested-proposing":
            store.taskRowsCache.proposing = true
        case "work-suggested-memory-off":
            break
        default:
            FileHandle.standardError.write(Data("Unknown suggested view\n".utf8))
            exit(1)
        }
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        let size = CGSize(width: 1180, height: 760)
        let hosting = NSHostingView(rootView: ShotView(store: store, section: .tasks, width: size.width)
            .environment(\.renderSafe, true)
            .environment(\.companionName, store.companionDisplayName)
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
            FileHandle.standardError.write(Data("Suggested render failed\n".utf8))
            exit(1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("Suggested render failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: AppLocations.checkedOutput(path))
            print("wrote \(path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Suggested image couldn't be saved\n".utf8))
            exit(1)
        }
    }
}
