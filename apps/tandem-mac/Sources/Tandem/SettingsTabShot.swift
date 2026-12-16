import AppKit
import SwiftUI

@MainActor
enum SettingsTabShot {
    static let prefix = "settings-tab-"

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        var name = String(view.dropFirst(prefix.count))
        let window = name.hasSuffix("-window")
        if window { name = String(name.dropLast("-window".count)) }
        let refused = name.hasSuffix("-refused")
        if refused { name = String(name.dropLast("-refused".count)) }
        let filled = name.hasSuffix("-filled")
        let tab = filled ? String(name.dropLast("-filled".count)) : name
        var seededFiles: [URL] = []
        if refused {
            let folder = NativeCapabilityTools.defaultDirectory
            AppLocations.refuseRealData(folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let samples = [
                "garden.json": #"{"name":"garden_log","title":"Garden log","description":"Adds a line to the garden log.","endpoint":"https://garden.example/log","method":"POST","confirmation":"required","parameters":{"type":"object","properties":{"line":{"type":"string","pattern":"^[a-z]+$"}},"required":["line"],"additionalProperties":false}}"#,
                "plans.json": #"{"name":"schedule_task","title":"Plans","description":"Lists plans.","endpoint":"https://plans.example/list","method":"GET","confirmation":"none","parameters":{"type":"object","properties":{},"required":[],"additionalProperties":false}}"#,
            ]
            for (file, text) in samples {
                let url = folder.appendingPathComponent(file)
                try? Data(text.utf8).write(to: url)
                seededFiles.append(url)
            }
        }
        defer { for url in seededFiles { try? FileManager.default.removeItem(at: url) } }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("settings-tab-shot-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let passageViews = ["file-search", "passage", "passage-changed"]
        let local = passageViews.contains(tab)
            ? try? LocalChatRepository(inMemory: true, artifactDirectory: directory, projectsDirectory: directory) : nil
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: local,
                              attachmentStore: NativeAttachmentStore(directory: directory))
        if let local, let project = store.createProject(name: "Garden") {
            let folder = directory.appendingPathComponent("Maintenance notes")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            store.addProjectFolder(project.id, url: folder)
            try? PassageCatalog(repository: local).set(PassageScope.project(project)[0], enabled: true)
        }
        var seed: [String: Any] = [:]
        if filled {
            setenv("TANDEM_API_BASE", "http://my-api-host:8089", 1)
            setenv(NativeImageTools.envName, "http://my-comfyui-host:8188", 1)
            setenv(NativeWebSearch.envName, "http://my-search-host:8088", 1)
            seed = ["tandem_api_base": "http://my-api-host:8089", NativeImageTools.configKey: "http://my-comfyui-host:8188",
                    NativeWebSearch.configKey: "http://my-search-host:8088", "assistant_name": "Ada", "owner_name": "Sam"]
        }
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { seed }, writeConfiguration: { _ in })
        if filled {
            config.addNativeProfile()
            config.activeProfileBinding(\.name).wrappedValue = "Home model server"
            config.activeProfileBinding(\.baseURL).wrappedValue = "https://models.example/v1"
            config.cacheDiscoveredModels(["qwen3-30b-a3b", "gemma-3-12b", "small-helper"])
            config.selectNativeModel("qwen3-30b-a3b")
        }
        let updates = UpdateChecker()
        let companion = CompanionCoordinator(store: store, config: config)
        let presence = TandemLogoPresence(store: store)
        let height: CGFloat = ["model", "memory", "tools", "persona"].contains(tab) ? 1500 : 760
        let size = tab == "vault-review" ? NSSize(width: 506, height: 466) :
            tab.hasPrefix("vault-edit-") ? NSSize(width: 506, height: tab == "vault-edit-login" ? 363 : 558) :
            tab == "passage" || tab == "passage-changed"
            ? NSSize(width: 540, height: tab == "passage" ? 360 : 124)
            : NSSize(width: 860, height: window ? 640 : height)
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let content: AnyView
        switch tab {
        case "vault-review":
            let order = PrivateOrder(items: [.init(name: "Linen notebook", quantity: 2), .init(name: "Gift wrap", quantity: 1)],
                                     currency: "USD", total: "32.60", account: "studio@example.com",
                                     delivery: "Studio, 12 Oak Street", billing: "12 Oak Street", payment: "Visa •••• 4242", version: "")
            let review = PrivateReview(merchant: "https://stationery.example", action: .payments, purpose: "purchase",
                                       account: order.account, payment: order.payment, delivery: order.delivery, billing: order.billing, order: order)
            content = AnyView(PrivateReviewView(prompt: .review(review)) { _ in })
        case let name where name.hasPrefix("vault"):
            guard let preview = try? VaultSettingsSelftest.preview(name, root: directory, store: store, config: config) else { exit(1) }
            content = preview
        case "endpoints": content = AnyView(ConnectionTab())
        case "model": content = AnyView(ModelTab())
        case "persona": content = AnyView(PersonaTab())
        case "memory": content = AnyView(NativeMemorySettingsTab())
        case "tools": content = AnyView(NativeToolsTab())
        case "image": content = AnyView(ImageTab())
        case "image-nearby":
            guard let server = NearbyModelServer(name: "Studio", type: "_comfyui._tcp.", host: "studio.local.", port: 8188,
                                                 txt: [:], kind: .image) else { exit(1) }
            content = AnyView(ImageTab(preview: [server]))
        case "search", "file-search": content = AnyView(SearchTab())
        case "passage", "passage-changed":
            let source = PassageCatalog.Location(title: "Pond pump manual.pdf", page: 8,
                passage: "Rinse the filter in a bucket of pond water. Keep the foam wet until you put it back in the housing.",
                path: directory.appendingPathComponent("Pond pump manual.pdf"),
                before: "Cleaning the filter\n\nDisconnect the pump and lift it out of the water. Release the two clips on the filter housing and slide the foam out.\n\n",
                after: "\n\nClose both clips. Set the pump back in the pond and check the flow after you reconnect it.")
            content = AnyView(PassageSheet(inspection: PassageInspection(id: "manual", chat: "pond", original: tab == "passage" ? source : nil)))
        case "identity": content = AnyView(IdentityTab())
        case "about": content = AnyView(AboutTab())
        default: exit(1)
        }
        let root = content
            .environmentObject(store).environmentObject(config)
            .environmentObject(updates).environmentObject(companion).environmentObject(presence)
            .environment(\.colorScheme, scheme)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(Theme.bg)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let host = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        host.appearance = NSApplication.shared.appearance
        host.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { exit(1) }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        do { try data.write(to: AppLocations.checkedOutput(path)); print("wrote \(path)"); exit(0) }
        catch { exit(1) }
    }
}
