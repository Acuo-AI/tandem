import AppKit
import SwiftUI

@MainActor
enum DocumentEditSelftest {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(description: "Document editing: " + message) }
    }

    static func run() async throws {
        try repository()
        try await store()
        try access()
        try held()
        try failing()
        try await reopened()
        try await controls()
        print("  document editing OK (an edit is the newest version and marked as yours, earlier versions stay, the title stays, sources follow the markers left in, an unchanged save adds nothing, a save over a newer version asks first, a revision asked before the edit lands one version back, the pane and its download show the edit after reopening and after a relaunch, a running, stopped or failed document can't be edited and its pane shows Edit unavailable with the reason, typed text is kept while the pane is closed, a failed save keeps the text)")
    }

    static let sources = [
        PulseSource(n: 1, title: "Light for houseplants", url: "https://example.org/light"),
        PulseSource(n: 2, title: "Watering houseplants", url: "https://example.com/watering"),
    ]
    static let title = "Houseplant care"
    static let original = "# Houseplant care\n\nPut the fern in bright indirect light [1].\n\nWater when the top of the soil is dry [2].\n"
    static let edited = "# Houseplant care\n\nKeep the fern in bright indirect light, away from the radiator [1].\n\nWater when the top of the soil is dry [2].\n"

    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tandem-document-edit-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func draft(_ text: String, key: String, sources: [PulseSource] = sources, messageID: String? = nil,
                      askedAt: Date? = nil) -> ArtifactDraft {
        var draft = ArtifactDraft(kind: .document, title: title, conversationID: nil, originTitle: nil, messageID: messageID,
                                  sourceKey: key, data: Data(text.utf8), mime: "text/markdown", fileExtension: "md",
                                  details: ArtifactDetails(sources: sources))
        draft.askedAt = askedAt
        return draft
    }

    static func saved(_ outcome: DocumentEditOutcome, _ message: String) throws -> ArtifactVersion {
        guard case .saved(let version) = outcome else { throw Failure(description: "Document editing: \(message), got \(outcome)") }
        return version
    }

    static func repository() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: directory)
        func text(_ version: ArtifactVersion) -> String? { LocalChatRepository.versionText(version, directory: directory) }
        let first = try repository.recordArtifact(draft(original, key: "test:houseplants:1"), revising: nil)
        let id = first.artifactID
        let mine = try saved(try repository.saveDocumentEdit(artifactID: id, text: edited, from: first.id, force: false), "an edit saves")
        let versions = try repository.artifactVersions(id)
        try check(versions.count == 2 && versions.last?.id == mine.id && mine.details.edited && !first.details.edited,
                  "an edit is a new version, the newest, and marked as yours: \(versions.map(\.ordinal))")
        try check(text(versions[0]) == original && text(mine) == edited, "the earlier version keeps its text and the edit has the new text")
        let record = try repository.artifact(id)
        try check(record?.title == title && record?.kind == .document, "the title stays: \(record?.title ?? "none")")
        try check(mine.details.sources == sources, "both markers left in keep both sources: \(mine.details.sources.map(\.n))")

        let fewerText = edited.replacingOccurrences(of: " [2]", with: "")
        let fewer = try saved(try repository.saveDocumentEdit(artifactID: id, text: fewerText, from: mine.id, force: false), "a second edit saves")
        try check(fewer.details.sources.map(\.n) == [1], "a removed marker drops only its source: \(fewer.details.sources.map(\.n))")

        let same = try repository.saveDocumentEdit(artifactID: id, text: fewerText, from: fewer.id, force: false)
        let afterSame = try repository.artifactVersions(id).count
        try check(same == .unchanged && afterSame == 3, "saving the same text adds nothing: \(same) \(afterSame)")

        let stale = "# Houseplant care\n\nThe fern likes a shady bathroom.\n"
        let refused = try repository.saveDocumentEdit(artifactID: id, text: stale, from: first.id, force: false)
        let afterRefused = try repository.artifactVersions(id).count
        try check(refused == .changed && afterRefused == 3, "a save from an older version asks first and adds nothing: \(refused) \(afterRefused)")
        let forced = try saved(try repository.saveDocumentEdit(artifactID: id, text: stale, from: first.id, force: true), "a forced save saves")
        let afterForced = try repository.artifactVersions(id)
        try check(afterForced.count == 4 && afterForced.last?.id == forced.id && text(forced) == stale,
                  "saving yours anyway puts it on top: \(afterForced.map(\.ordinal))")

        let asked = Date().addingTimeInterval(-60)
        let late = try repository.recordArtifact(
            draft("# Houseplant care\n\nRevised on request.\n", key: "test:houseplants:revise", messageID: "revise-reply", askedAt: asked),
            revising: id)
        let landed = try repository.artifactVersions(id)
        try check(landed.count == 5 && landed.last?.id == forced.id && landed[landed.count - 2].id == late.id,
                  "a revision asked before the edit lands one version back and the edit stays newest: \(landed.map(\.sourceKey))")

        let plain = try repository.recordArtifact(draft("# Fern notes\n\nBright light.\n", key: "test:houseplants:plain"), revising: nil)
        let kept = try saved(try repository.saveDocumentEdit(artifactID: plain.artifactID, text: "# Fern notes\n\nBright, indirect light.\n",
                                                             from: plain.id, force: false), "an edit without markers saves")
        try check(kept.details.sources == sources, "a document that cited none of its sources keeps all of them: \(kept.details.sources.map(\.n))")
        let partly = try repository.recordArtifact(draft("# Ivy notes\n\nBright light [1].\n", key: "test:houseplants:partly"), revising: nil)
        let worded = try saved(try repository.saveDocumentEdit(artifactID: partly.artifactID, text: "# Ivy notes\n\nBright, indirect light [1].\n",
                                                               from: partly.id, force: false), "an edit of a partly cited document saves")
        try check(worded.details.sources == sources, "a source that never had a marker stays when a word changes: \(worded.details.sources.map(\.n))")

        let picture = try repository.recordArtifact(ArtifactDraft(
            kind: .canvas, title: "Sketch", conversationID: nil, originTitle: nil, messageID: nil, sourceKey: "test:houseplants:canvas",
            data: Data("Text".utf8), mime: "text/markdown", fileExtension: "md"), revising: nil)
        var refusedCanvas = false
        do { _ = try repository.saveDocumentEdit(artifactID: picture.artifactID, text: "Other", from: picture.id, force: false) } catch {
            refusedCanvas = true
        }
        try check(refusedCanvas, "only a document can be edited this way")
    }

    static func finishedStore(_ repository: LocalChatRepository, directory: URL, conversationID: String) async -> ChatStore {
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              attachmentStore: NativeAttachmentStore(directory: directory), artifactPersistenceEnabled: false)
        await store.connect()
        store.select(conversationID)
        store.reloadNativeTaskReferences()
        store.reloadArtifacts()
        return store
    }

    static func open(_ store: ChatStore, _ work: NativeTaskDeliverySelftest.Work) -> WorkDocument? {
        store.select(work.conversationID)
        store.openWorkDocument(card: work.reference.id.uuidString)
        return store.shownWorkDocument
    }

    static func store() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: directory)
        let work = try NativeTaskDeliverySelftest.libraryDocument(repository, conversationID: UUID().uuidString, title: title, report: original)
        let store = await finishedStore(repository, directory: directory, conversationID: work.conversationID)
        guard let document = open(store, work), document.finished else { throw Failure(description: "Document editing: the finished document opens") }
        try check(document.text == original, "the pane starts with the Library's text: \(document.text)")
        let editing = store.documentEditing(document)
        guard case .ready(let id, let from) = editing.access else {
            throw Failure(description: "Document editing: a finished document in the Library can be edited, got \(editing.access)")
        }
        try check(editing.artifactID == id && from == store.artifactVersions(id).last?.id, "editing starts from the newest version")

        let edits = DocumentEdits()
        edits.begin(artifactID: id, text: document.text, from: from)
        edits.update(artifactID: id, text: edited)
        store.closeWorkDocument()
        let back = open(store, work)
        try check(edits.held[id]?.text == edited && back.map { store.documentEditing($0) }?.artifactID == id,
                  "typed text is still there after closing the pane and opening it again")

        let reviser = try OngoingWorkFixture.reference(conversationID: work.conversationID, title: title, workerType: "document", state: "running")
        store.setArtifactRevisionTarget(messageID: reviser.origin.userMessageID.uuidString, artifactID: id)
        store.nativeTaskReferences.append(reviser)
        try check(back.map { store.documentEditing($0) }?.access == .revising, "a document being revised can't be started on")
        store.nativeTaskReferences.removeAll { $0.id == reviser.id }
        try check(back.map { store.documentEditing($0) }?.access == .ready(artifactID: id, versionID: from), "once the revision is done it can be edited")

        let outcome = editing.save(edited, from, false)
        _ = try saved(outcome, "saving from the pane works")
        edits.discard(artifactID: id)
        try check(edits.held[id] == nil, "discarding forgets the typed text")
        let shown = store.shownWorkDocument
        try check(shown?.text == edited && shown?.title == title, "the pane shows the edit at once: \(shown?.text ?? "none")")
        try check(shown.map { WorkDocumentPane(document: $0, onClose: {}).download.text } == edited, "Download gives the edited text")
        store.closeWorkDocument()
        try check(open(store, work)?.text == edited, "the edit is there when the pane is opened again")
        let newest = store.artifactVersions(id).last
        try check(newest?.details.edited == true && store.artifactVersions(id).count == 2, "the edit is the newest version in the Library")
        try check(store.saveDocumentEdit(artifactID: id, text: edited, from: newest?.id ?? "", force: false) == .unchanged,
                  "saving the same text again changes nothing")
        let stale = store.saveDocumentEdit(artifactID: id, text: "# Houseplant care\n\nOther.\n", from: from, force: false)
        try check(stale == .changed && store.artifactVersions(id).count == 2, "a save from an older version asks first: \(stale)")
    }

    static func access() throws {
        let store = ChatStore()
        store.conversations.insert(Conversation(id: "plants", title: "Plants", messages: [], updatedAt: Date()), at: 0)
        store.selectedID = "plants"
        let checkpoint: [String: Any] = ["phase": "draft", "outline": WorkDocumentSelftest.outline, "drafts": ["Bright light."]]
        let running = try OngoingWorkFixture.reference(conversationID: "plants", title: title, workerType: "document", state: "running",
                                                       checkpoint: checkpoint)
        store.nativeTaskReferences = [running]
        store.openWorkDocument(card: running.id.uuidString)
        let writing = store.shownWorkDocument.map { store.documentEditing($0) }
        try check(writing?.access == .writing && writing?.access.reason == DocumentEditCopy.writing,
                  "a document still being written can't be edited: \(String(describing: writing?.access))")
        store.nativeTaskReferences[0].snapshot = try WorkDocumentSelftest.snapshot(running, state: "canceled", checkpoint: checkpoint)
        let stopped = store.shownWorkDocument.map { store.documentEditing($0) }
        try check(stopped?.access == .stopped && stopped?.access.reason == DocumentEditCopy.stopped,
                  "a stopped document can't be edited: \(String(describing: stopped?.access))")
        store.nativeTaskReferences[0].snapshot = try WorkDocumentSelftest.snapshot(running, state: "failed", checkpoint: checkpoint)
        let failed = store.shownWorkDocument.map { store.documentEditing($0) }
        try check(failed?.access == .stopped && failed?.access.reason == DocumentEditCopy.stopped,
                  "a document that couldn't finish can't be edited and says it stopped: \(String(describing: failed?.access))")
        var finished = running
        finished.snapshot = try OngoingWorkFixture.snapshot(running, state: "completed", result: OngoingWorkFixture.documentResult(title))
        store.nativeTaskReferences = [finished]
        let unsaved = store.shownWorkDocument.map { store.documentEditing($0) }
        try check(unsaved?.access == .unsaved && unsaved?.artifactID == nil, "a finished document not in the Library yet can't be edited")
        try check(DocumentEditAccess.ready(artifactID: "a", versionID: "v").reason == nil && DocumentEditAccess.revising.reason == DocumentEditCopy.revising
                  && DocumentEditAccess.unsaved.reason == DocumentEditCopy.unsaved, "each reason reads as plain words")
        let reply = UUID(), request = UUID(), other = UUID()
        let targets = [request: "a", other: "b"]
        try check(DocumentEditAccess.revising("a", asked: [[reply, request]]) { targets[$0] }, "a reply revising the document counts while it runs")
        try check(!DocumentEditAccess.revising("a", asked: [[other, request]]) { targets[$0] }
                  && !DocumentEditAccess.revising("a", asked: [[reply]]) { targets[$0] }
                  && !DocumentEditAccess.revising("a", asked: []) { targets[$0] },
                  "a reply about another document, or about none, doesn't hold this one")
    }

    static func held() throws {
        let edits = DocumentEdits()
        edits.begin(artifactID: "a", text: "One", from: "v1")
        edits.begin(artifactID: "a", text: "Two", from: "v2")
        try check(edits.held["a"] == DocumentEdits.Held(text: "One", from: "v1"), "starting again keeps what was typed")
        edits.markFailed(artifactID: "a")
        edits.update(artifactID: "a", text: "One more")
        try check(edits.held["a"]?.text == "One more" && edits.held["a"]?.failed == false, "typing clears a failed save line")
        edits.markChanged(artifactID: "a")
        try check(edits.held["a"]?.changed == true, "a changed document is remembered")
        edits.update(artifactID: "b", text: "Nothing")
        try check(edits.held["b"] == nil, "typing into a document that isn't being edited does nothing")
        edits.discard(artifactID: "a")
        try check(edits.held.isEmpty, "Cancel forgets the typed text")
    }

    static func failing() throws {
        let store = ChatStore()
        try check(store.saveDocumentEdit(artifactID: "a", text: "Text", from: "v", force: false) == .failed,
                  "a save with nowhere to save reports a failure")
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: NativeTaskDeliverySelftest.scratch)
        let stored = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                               attachmentStore: NativeAttachmentStore(directory: NativeTaskDeliverySelftest.scratch), artifactPersistenceEnabled: false)
        try check(stored.saveDocumentEdit(artifactID: "missing", text: "Text", from: "v", force: false) == .failed,
                  "a save the Library can't take reports a failure")
    }

    static func reopened() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("chat.sqlite")
        let work = try NativeTaskDeliverySelftest.libraryDocument(try LocalChatRepository(url: url, artifactDirectory: directory),
                                                                  conversationID: UUID().uuidString, title: title, report: original)
        let first = await finishedStore(try LocalChatRepository(url: url, artifactDirectory: directory), directory: directory,
                                        conversationID: work.conversationID)
        guard let document = open(first, work), case .ready(let id, let from) = first.documentEditing(document).access else {
            throw Failure(description: "Document editing: the finished document can be edited before a relaunch")
        }
        _ = try saved(first.saveDocumentEdit(artifactID: id, text: edited, from: from, force: false), "an edit saves before a relaunch")
        let again = await finishedStore(try LocalChatRepository(url: url, artifactDirectory: directory), directory: directory,
                                        conversationID: work.conversationID)
        let shown = open(again, work)
        try check(shown?.text == edited, "after the app is opened again the pane shows the edit: \(shown?.text ?? "none")")
        try check(again.artifactVersions(id).last?.details.edited == true, "after the app is opened again the edit is still marked as yours")
    }

    static func editControl(_ pane: WorkDocumentPane, store: ChatStore, config: ConfigStore) -> (enabled: Bool?, help: String, hint: String)? {
        let root = pane.environmentObject(store).environmentObject(config).frame(width: 640, height: 240)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 240)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        MenuAccessSelftest.settle()
        hosting.layoutSubtreeIfNeeded()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        guard let button = DocumentDownloadSelftest.buttonElements(window).first(where: {
            (MenuAccessSelftest.send($0, "accessibilityLabel") as? String) == DocumentEditCopy.edit
        }) else { return nil }
        let enabled = (button as? any NSAccessibilityProtocol)?.isAccessibilityEnabled()
            ?? (button.responds(to: NSSelectorFromString("isAccessibilityEnabled")) ? button.value(forKey: "accessibilityEnabled") as? Bool : nil)
        return (enabled,
                (MenuAccessSelftest.send(button, "accessibilityHelp") as? String) ?? "",
                (button.accessibilityAttributeValue(NSAccessibility.Attribute(rawValue: "AXHint")) as? String)
                    ?? (MenuAccessSelftest.send(button, "accessibilityHint") as? String) ?? "")
    }

    static func press(_ label: String, _ pane: WorkDocumentPane, store: ChatStore, config: ConfigStore) -> Bool {
        let root = pane.environmentObject(store).environmentObject(config).frame(width: 640, height: 240)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 240)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        MenuAccessSelftest.settle()
        hosting.layoutSubtreeIfNeeded()
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        guard let button = DocumentDownloadSelftest.buttonElements(window).first(where: {
            (MenuAccessSelftest.send($0, "accessibilityLabel") as? String) == label
        }) else { return false }
        _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
        MenuAccessSelftest.settle()
        return true
    }

    static func pressed(document: WorkDocument, store: ChatStore, config: ConfigStore) throws {
        let edits = DocumentEdits()
        var saves: [(text: String, from: String, force: Bool)] = []
        var outcome = DocumentEditOutcome.changed
        let editing = DocumentEditing(access: .ready(artifactID: "a", versionID: "v"), artifactID: "a", save: { text, from, force in
            saves.append((text, from, force))
            return outcome
        })
        func pane() -> WorkDocumentPane { WorkDocumentPane(document: document, onClose: {}, editing: editing, edits: edits) }
        try check(press(DocumentEditCopy.edit, pane(), store: store, config: config) && edits.held["a"]?.text == document.text
                  && edits.held["a"]?.from == "v", "pressing Edit opens the editor on the document's text")
        try check(press(DocumentEditCopy.cancel, pane(), store: store, config: config) && edits.held.isEmpty && saves.isEmpty,
                  "pressing Cancel leaves the editor and saves nothing")
        _ = press(DocumentEditCopy.edit, pane(), store: store, config: config)
        edits.update(artifactID: "a", text: "Typed")
        try check(press(DocumentEditCopy.save, pane(), store: store, config: config) && saves.count == 1 && saves[0].text == "Typed"
                  && saves[0].from == "v" && !saves[0].force && edits.held["a"]?.changed == true && edits.held["a"]?.text == "Typed",
                  "pressing Save on a document that changed keeps the text and asks: \(saves.count)")
        outcome = .failed
        try check(press(DocumentEditCopy.saveMine, pane(), store: store, config: config) && saves.count == 2 && saves[1].force
                  && edits.held["a"]?.failed == true && edits.held["a"]?.text == "Typed", "a save that fails keeps the text and says so")
        outcome = .saved(ArtifactVersion(id: "n", artifactID: "a", ordinal: 2, sourceKey: "edit:n", fileName: "n.md", mime: "text/markdown",
                                         byteSize: 5, contentHash: "h", messageID: nil, details: ArtifactDetails(edited: true), createdAt: Date()))
        try check(press(DocumentEditCopy.saveMine, pane(), store: store, config: config) && saves.count == 3 && edits.held.isEmpty,
                  "saving mine as newest leaves the editor")
        _ = press(DocumentEditCopy.edit, pane(), store: store, config: config)
        edits.update(artifactID: "a", text: "  ")
        _ = press(DocumentEditCopy.save, pane(), store: store, config: config)
        try check(saves.count == 3 && edits.held["a"] != nil, "a blank editor saves nothing and keeps the editor open")
        try check(press(DocumentEditCopy.discardMine, { edits.markChanged(artifactID: "a"); return pane() }(), store: store, config: config)
                  && edits.held.isEmpty, "Discard mine leaves the editor")
    }

    static func endedPanes(store: ChatStore, config: ConfigStore) throws {
        let shown = ChatStore()
        shown.conversations.insert(Conversation(id: "ended", title: "Plants", messages: [], updatedAt: Date()), at: 0)
        shown.selectedID = "ended"
        let checkpoint: [String: Any] = ["phase": "draft", "outline": WorkDocumentSelftest.outline, "drafts": ["Bright light."]]
        let running = try OngoingWorkFixture.reference(conversationID: "ended", title: title, workerType: "document", state: "running",
                                                       checkpoint: checkpoint)
        for (name, state) in [("a stopped document", "canceled"), ("a document that couldn't finish", "failed")] {
            var ended = running
            ended.snapshot = try WorkDocumentSelftest.snapshot(running, state: state, checkpoint: checkpoint)
            shown.nativeTaskReferences = [ended]
            shown.openWorkDocument(card: ended.id.uuidString)
            guard let document = shown.shownWorkDocument, !document.finished, !document.text.isEmpty else {
                throw Failure(description: "Document editing: \(name) opens with what was written")
            }
            let editing = shown.documentEditing(document)
            try check(editing.access == .stopped, "\(name) can't be edited: \(editing.access)")
            let edits = DocumentEdits()
            let labels = DocumentDownloadSelftest.paneControls(WorkDocumentPane(document: document, onClose: {}, editing: editing, edits: edits),
                                                               store: store, config: config).buttons
            try check(labels.count == 3 && Set(labels) == [DocumentEditCopy.edit, WorkDocumentPane.downloadTitle, WorkDocument.closeTitle],
                      "\(name) shows Edit beside Download and Close: \(labels)")
            guard let control = editControl(WorkDocumentPane(document: document, onClose: {}, editing: editing, edits: edits),
                                            store: store, config: config) else {
                throw Failure(description: "Document editing: \(name) draws an Edit button")
            }
            try check(control.enabled == false, "\(name) draws Edit unavailable: \(String(describing: control.enabled))")
            try check(control.help == DocumentEditCopy.stopped || control.hint == DocumentEditCopy.stopped,
                      "\(name) says why Edit is unavailable: \(control.help) \(control.hint)")
            try check(edits.held.isEmpty, "nothing starts editing \(name)")
        }
    }

    static func controls() async throws {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApplication.shared.accessibilityAttributeValue(enhanced) ?? false
        NSApplication.shared.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApplication.shared.accessibilitySetValue(previous, forAttribute: enhanced) }
        MenuAccessSelftest.settle()
        let store = ChatStore()
        let disk = EndpointEditorFixtureDisk()
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { disk.contents },
                                 nativeMCP: NativeMCPManager(servers: []), writeConfiguration: { disk.contents = $0 })
        let document = WorkDocument(id: "d", title: title, text: original, sources: [], finished: true, status: "")
        let edits = DocumentEdits()
        let ready = DocumentEditing(access: .ready(artifactID: "a", versionID: "v"), artifactID: "a", save: { _, _, _ in .unchanged })
        let waiting = DocumentEditing(access: .writing, artifactID: nil, save: { _, _, _ in .failed })
        func labels(_ pane: WorkDocumentPane) -> [String] {
            DocumentDownloadSelftest.paneControls(pane, store: store, config: config).buttons.filter { !$0.isEmpty }
        }
        let wide = labels(WorkDocumentPane(document: document, onClose: {}, editing: ready, edits: edits))
        try check(wide.count == 3 && Set(wide) == [DocumentEditCopy.edit, WorkDocumentPane.downloadTitle, WorkDocument.closeTitle],
                  "the pane has Edit beside Download and Close: \(wide)")
        let narrow = labels(WorkDocumentPane(document: document, fills: true, onClose: {}, editing: ready, edits: edits))
        try check(narrow.count == 3 && Set(narrow) == [WorkDocument.backTitle, DocumentEditCopy.edit, WorkDocumentPane.downloadTitle],
                  "the narrow pane has Back to chat, Edit and Download: \(narrow)")
        let unready = labels(WorkDocumentPane(document: document, onClose: {}, editing: waiting, edits: edits))
        try check(unready.count == 3 && unready.contains(DocumentEditCopy.edit), "Edit stays in place while it can't be used: \(unready)")
        try endedPanes(store: store, config: config)
        let empty = WorkDocument(id: "e", title: title, text: "", sources: [], finished: true, status: "")
        let none = labels(WorkDocumentPane(document: empty, onClose: {}, editing: ready, edits: edits))
        try check(none.contains(DocumentEditCopy.edit) && !none.contains(WorkDocumentPane.downloadTitle),
                  "a document with no text yet still shows Edit, without Download: \(none)")
        let blankWaiting = labels(WorkDocumentPane(document: empty, onClose: {}, editing: waiting, edits: edits))
        try check(blankWaiting.contains(DocumentEditCopy.edit), "Edit shows before the first section is written: \(blankWaiting)")
        try pressed(document: document, store: store, config: config)

        edits.begin(artifactID: "a", text: original, from: "v")
        let typing = labels(WorkDocumentPane(document: document, onClose: {}, editing: ready, edits: edits))
        try check(typing.count == 3 && Set(typing) == [DocumentEditCopy.cancel, DocumentEditCopy.save, WorkDocument.closeTitle],
                  "while editing the pane has Cancel, Save and Close, and no Download: \(typing)")
        let typingNarrow = labels(WorkDocumentPane(document: document, fills: true, onClose: {}, editing: ready, edits: edits))
        try check(typingNarrow.count == 3 && Set(typingNarrow) == [WorkDocument.backTitle, DocumentEditCopy.cancel, DocumentEditCopy.save],
                  "while editing the narrow pane has Back to chat, Cancel and Save: \(typingNarrow)")
        edits.markChanged(artifactID: "a")
        let changed = labels(WorkDocumentPane(document: document, onClose: {}, editing: ready, edits: edits))
        try check(changed.count == 5 && Set(changed) == [DocumentEditCopy.cancel, DocumentEditCopy.save, WorkDocument.closeTitle,
                                                          DocumentEditCopy.saveMine, DocumentEditCopy.discardMine],
                  "a changed document offers Save mine as newest and Discard mine: \(changed)")
        edits.discard(artifactID: "a")
        let plain = labels(WorkDocumentPane(document: document, onClose: {}, edits: edits))
        try check(plain == [WorkDocumentPane.downloadTitle, WorkDocument.closeTitle], "without editing the pane is unchanged: \(plain)")
        for line in [DocumentEditCopy.edit, DocumentEditCopy.save, DocumentEditCopy.cancel, DocumentEditCopy.writing, DocumentEditCopy.revising,
                     DocumentEditCopy.stopped, DocumentEditCopy.unsaved, DocumentEditCopy.changedLine, DocumentEditCopy.saveMine,
                     DocumentEditCopy.discardMine, DocumentEditCopy.failedLine, DocumentEditCopy.libraryEdited] {
            try check(!line.localizedCaseInsensitiveContains(AppLocationsSelftest.previousName), "the words never name the app's old name: \(line)")
        }
    }
}
