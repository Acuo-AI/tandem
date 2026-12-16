import AppKit
import SwiftUI

@MainActor
enum ComposerShot {
    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        let reviewing = view.contains("screenshot-review")
        let skills = view == "composer-skills" || view == "composer-skill-edit"
        let projectNote = view.contains("project-note")
        let size = skills ? NSSize(width: 520, height: 484) : projectNote ? NSSize(width: 580, height: 514) : reviewing ? NSSize(width: 620, height: 464)
            : view.contains("confirm") ? NSSize(width: 440, height: 240)
            : NSSize(width: view.hasSuffix("narrow") ? 380 : 1000, height: view.contains("project") ? 620 : 320)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("composer-shot-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let guidance = view.contains("sharing")
        let capture = view.contains("screenshot")
        let repository = projectNote
            ? try? LocalChatRepository(url: directory.appendingPathComponent("notes.sqlite"), artifactDirectory: directory, projectsDirectory: directory)
            : view.contains("companion") || capture || guidance || view.contains("skill") ? try? LocalChatRepository(inMemory: true) : nil
        let draft = """
        ## Decisions
        Plant basil in the south bed on Friday. Keep mint in pots.

        ## Open question
        Who can water over the weekend?
        """
        let transport = CompanionAskedWorkTransport { _, _, _ in
            NativeChatStreamSnapshot(content: draft, toolCalls: [], finishReason: "stop")
        }
        let chat = NativeChatConfig(baseURL: URL(string: "https://chat.example/v1")!, apiKey: nil,
                                    model: "chat", chatTemplateKwargs: nil)
        let bridge = VisionBridgeConfig(baseURL: URL(string: "https://images.example/v1")!, apiKey: nil, model: "vision")
        var profile = view.contains("bridge") ? ModelCapabilityProfile.textOnly : .vision
        if capture && guidance && profile.acceptsImages { profile.maxImagesPerRequest = 1 }
        let store = ChatStore(nativeConfig: capture || projectNote ? chat : nil, nativeTransport: projectNote ? transport : nil, repository: repository,
                              nativeCapabilityOverrides: ["chat": profile],
                              visionBridgeConfig: capture ? bridge : nil,
                              attachmentStore: NativeAttachmentStore(directory: directory))
        store.newConversation()
        if view.contains("companion") {
            store.ensureCompanionThread()
            store.openCompanionThread()
        }
        let seedlings = directory.appendingPathComponent("Seedlings", isDirectory: true)
        let journal = directory.appendingPathComponent("Journal", isDirectory: true)
        try? FileManager.default.createDirectory(at: seedlings, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        if view.contains("project") {
            let grants = view.contains("folders") ? [FolderGrant(path: seedlings.path)] : []
            let project = ProjectRecord(id: "garden", name: "Spring garden", instructions: "", grants: grants, files: [], createdAt: Date(), updatedAt: Date())
            store.projects = [project]
            store.newConversation(inProject: project.id)
            if projectNote, let repository, let id = store.selectedID {
                do {
                    try repository.saveProject(project)
                    var conversation = Conversation(id: id, title: "Spring planting", messages: [], updatedAt: Date())
                    conversation.projectID = project.id
                    try repository.saveConversation(conversation)
                    try repository.saveMessage(Message(role: .user, text: "Plant basil in the south bed on Friday. Keep mint in pots. Who can water over the weekend?"),
                                               conversationID: id, ordinal: 0)
                    if view.hasSuffix("notes") {
                        _ = try repository.saveNote(source: repository.noteSource(id), replacing: nil, title: conversation.title,
                                                    body: draft, included: true)
                    }
                } catch { exit(1) }
            }
        } else if view.contains("folders"), let index = store.conversations.firstIndex(where: { $0.id == store.selectedID }) {
            store.conversations[index].grants = [FolderGrant(path: journal.path)]
        }
        if view.contains("multiline") {
            store.draft = "Compare the two plans.\nInclude the materials, timing and tradeoffs.\nKeep the final recommendation brief."
        }
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        var preview: NSImage?
        if capture {
            let made = ChatContextShot.budget("context-panel-soon")
            let panel = ChatContextPanel(reading: ChatContextReading(made.budget, chosen: nil), still: true,
                                         onChoose: { _ in }, onCompact: {})
                .padding(18).background(Theme.surface).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: panel)
            renderer.scale = 2
            guard let data = renderer.nsImage?.pngData, let image = try? ScreenshotImage(data: data),
                  let target = store.screenshotTarget(in: nil) else { exit(1) }
            if reviewing {
                preview = image.image
            } else {
                store.addScreenshot(image, to: target)
                store.draft = "What’s taking up the most space?"
            }
        }
        let example = WorkflowDraft(name: "Compare reports", purpose: "Find changes between two reports.",
                                    inputs: "Last month’s report and this month’s report",
                                    steps: "1. Match rows by account name.\n2. Check for missing accounts.\n3. Sort the changes by size and flag the biggest ones.")
        if view.contains("skill"), let repository, let id = store.selectedID {
            guard let item = try? repository.saveWorkflow(example) else { exit(1) }
            _ = try? repository.saveWorkflow(WorkflowDraft(name: "Meeting notes", purpose: "Summarize decisions and follow-ups.",
                                                          inputs: "Meeting transcript", steps: "List decisions, then actions and owners."))
            if skills, let index = store.conversations.firstIndex(where: { $0.id == id }) {
                store.conversations[index].messages = [Message(role: .user, text: "Compare these two reports and show the biggest changes.")]
            }
            if !skills {
                store.workflowSelections[id] = item
                store.draft = "Compare April and May."
            }
        }
        let route = SharedWindowRoute(chat: chat, vision: view.contains("bridge") ? bridge : nil)
        if guidance, let target = store.screenshotTarget(in: nil) {
            store.sharedWindow = SharedWindow(origin: target, route: route, title: "Garden plan", windowID: 1, processID: getpid())
            if view.contains("dictation"), let session = store.sharedWindow {
                store.draft = ""
                var recording = WindowDictation(share: session.id, source: WindowMicrophone())
                recording.phase = .listening
                recording.partial = "Wait, use the other column."
                store.windowDictation = recording
            } else if view.contains("control"), let session = store.sharedWindow {
                store.windowControl = WindowControlSession(session.id)
                store.draft = "Freeze the first row."
            } else {
                store.draft = "How do I freeze the first row?"
            }
        }
        let hosting = NSHostingView(rootView: Group {
            if guidance && view.contains("confirm") {
                WindowShareSheet(title: "Garden plan", destination: store.windowDestination(route), cancel: {}, share: {})
            } else if view.hasSuffix("project-notes") {
                ProjectFilesEditor(projectID: "garden")
            } else if projectNote, let id = store.selectedID {
                ProjectNoteEditor(conversation: id)
            } else if skills, let id = store.selectedID {
                WorkflowPicker(conversation: id, reviewing: view == "composer-skill-edit" ? example : nil)
            } else if let preview {
                ScreenshotReviewSheet(image: preview, issue: store.screenshotIssue(adding: true),
                                      cancel: {}, add: {})
            } else if view.contains("project-empty") { EmptyChatView() }
            else { ComposerField() }
        }
            .environmentObject(store).environmentObject(config)
            .padding(reviewing || projectNote || skills ? 0 : 24).frame(width: size.width, height: size.height)
            .background(Theme.conversationBackground).environment(\.colorScheme, scheme))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApplication.shared.appearance
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        hosting.layoutSubtreeIfNeeded()
        if let editor = window.firstResponder as? NSTextView {
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        }
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { exit(1) }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        do { try data.write(to: AppLocations.checkedOutput(path)); print("Rendered composer") }
        catch { exit(1) }
    }
}
