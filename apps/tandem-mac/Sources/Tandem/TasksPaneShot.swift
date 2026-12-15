import AppKit
import SwiftUI

@MainActor
enum TasksPaneShot {
    static let views: Set<String> = ["companion-work-pane", "companion-work-pane-detail", "companion-work-pane-empty", "companion-work-pane-narrowest"]

    static func store(empty: Bool) -> (store: ChatStore, working: UUID?) {
        let store = ChatStore(tandemAPI: TandemAPIClient(base: OngoingWorkFixture.engineBase), nativeConfig: nil, nativeTransport: nil,
                              repository: try? LocalChatRepository(inMemory: true), nativeTaskClient: .live)
        store.companionDefaults = AppLocations.scratchPreferences()
        store.conversations.insert(Conversation(id: TasksShot.chat, title: "Garden plans", messages: [], updatedAt: Date()), at: 0)
        NativeDotShotFixture.populate(store, paused: false, setupCompleted: true)
        guard !empty else {
            store.nativeTaskReferences = []
            return (store, nil)
        }
        let references = TasksShot.listReferences()
        store.nativeTaskReferences = references.all
        store.nativeTaskEngine.set(OngoingWorkFixture.engineBase)
        return (store, references.working)
    }

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let seeded = store(empty: view == "companion-work-pane-empty")
        let store = seeded.store
        let picked = view == "companion-work-pane-detail" ? seeded.working : nil
        let size = CGSize(width: view == "companion-work-pane-narrowest" ? 920 : 1180, height: 760)
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        let hosting = NSHostingView(rootView: ShotView(store: store, section: .companion, dotHeader: false,
                                                       companionPanel: CompanionOverviewFixture.model(name: store.companion.leading),
                                                       companionTasksOpen: true, companionTasksPicked: picked,
                                                       height: size.height, width: size.width)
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
            FileHandle.standardError.write(Data("Pane render failed\n".utf8))
            exit(1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("Pane render failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: AppLocations.checkedOutput(path))
            print("wrote \(path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Pane image couldn't be saved\n".utf8))
            exit(1)
        }
    }
}
