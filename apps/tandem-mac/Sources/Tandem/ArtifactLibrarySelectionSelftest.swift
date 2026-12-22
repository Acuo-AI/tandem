import Foundation

enum ArtifactLibrarySelectionSelftest {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    static func record(_ id: String, _ kind: ArtifactKind, _ title: String, conversation: String? = nil, origin: String? = nil) -> ArtifactRecord {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        return ArtifactRecord(id: id, kind: kind, title: title, conversationID: conversation, originTitle: origin,
                              createdAt: date, updatedAt: date, versionCount: 1)
    }

    @MainActor
    static func run() throws {
        let report = record("doc-a", .document, "Heating report", conversation: "garden", origin: "Greenhouse plan")
        let notes = record("doc-b", .document, "Trip notes", conversation: "travel", origin: "Summer trip")
        let dusk = record("img-a", .image, "Greenhouse at dusk", conversation: "garden", origin: "Greenhouse plan")
        let beach = record("img-b", .image, "Beach sketch", conversation: "travel", origin: "Summer trip")
        let beds = record("file-a", .fileChange, "beds.md", conversation: "garden", origin: "Greenhouse plan")
        let calendar = record("canvas-a", .canvas, "Planting calendar")
        let records = [report, notes, dusk, beach, beds, calendar]

        var state = ArtifactLibrarySelection()
        try check(state.visible(records).map(\.id) == records.map(\.id), "With no filters every record is visible in input order")
        let reversed = Array(records.reversed())
        try check(state.visible(reversed).map(\.id) == reversed.map(\.id), "Visible keeps whatever order it is given")
        state.filter = .image
        try check(state.visible(records).map(\.id) == ["img-a", "img-b"], "The image filter keeps images in input order")

        state = ArtifactLibrarySelection()
        state.reconcile([])
        try check(state.selectedID == nil && state.selected(in: []) == nil, "Zero results leave nothing selected")
        state.reconcile([calendar])
        try check(state.selectedID == "canvas-a" && state.selected(in: [calendar])?.id == "canvas-a", "One result is selected")
        state = ArtifactLibrarySelection()
        state.reconcile(records)
        try check(state.selectedID == "doc-a", "Many results select the first visible item")

        state = ArtifactLibrarySelection(selectedID: "img-a")
        state.search = "greenhouse"
        state.reconcile(records)
        try check(state.selectedID == "img-a", "A selection matching the search stays selected")
        state.filter = .image
        state.reconcile(records)
        try check(state.selectedID == "img-a" && state.selected(in: records)?.id == "img-a", "A selection matching the filter stays selected")

        state = ArtifactLibrarySelection(selectedID: "doc-a")
        state.filter = .image
        try check(state.selected(in: records) == nil, "Before reconciling, a hidden document is not shown")
        try check(state.resolved(in: records)?.id == "img-a", "The resolved selection is already the first image")
        state.reconcile(records)
        try check(state.selectedID == "img-a", "Switching a selected document to images selects the first image")
        try check(state.selected(in: records)?.id == "img-a" && state.selected(in: records)?.kind == .image, "The detail shows that image")

        state = ArtifactLibrarySelection(selectedID: "doc-a")
        state.search = "beach"
        state.reconcile(records)
        try check(state.selectedID == "img-b", "A selection excluded by search moves to the first match")

        state = ArtifactLibrarySelection(selectedID: "doc-a")
        state.conversationFilter = "travel"
        state.reconcile(records)
        try check(state.selectedID == "doc-b", "A selection excluded by the conversation filter moves to the first item of that conversation")

        state = ArtifactLibrarySelection(selectedID: "img-a")
        state.conversationFilter = "garden"
        state.reconcile(records)
        try check(state.selectedID == "img-a", "The conversation filter alone keeps a matching image")
        state.filter = .fileChange
        state.reconcile(records)
        try check(state.selectedID == "file-a", "Combining a conversation and kind filter that excludes the selection moves to the first match")

        state.filter = .all
        state.conversationFilter = nil
        state.search = ""
        state.reconcile(records)
        try check(state.selectedID == "file-a", "Clearing filters keeps the current selection")

        state.search = "no such thing"
        state.reconcile(records)
        try check(state.selectedID == nil && state.selected(in: records) == nil && state.resolved(in: records) == nil, "Zero results clear the selection")
        try check(state.visible(records).isEmpty, "Zero results show no rows")
        state.search = ""
        state.filter = .canvas
        state.reconcile(records)
        try check(state.selectedID == "canvas-a", "Loosening the filter selects the first visible item")

        state = ArtifactLibrarySelection(selectedID: "img-a")
        state.reconcile(records)
        let withoutDusk = records.filter { $0.id != "img-a" }
        state.reconcile(withoutDusk)
        try check(state.selectedID == "doc-a", "Removing the selected record selects the first visible item")
        state = ArtifactLibrarySelection(selectedID: "img-b")
        let added = [record("doc-new", .document, "New report")] + records.filter { $0.id != "doc-b" }
        state.reconcile(added)
        try check(state.selectedID == "img-b", "A still-present selection survives other records being added and removed")
        state.filter = .image
        state.reconcile(records.filter { $0.id != "img-b" })
        try check(state.selectedID == "img-a", "Removing the selected image under a filter selects the first remaining image")

        state = ArtifactLibrarySelection(selectedID: "img-a")
        state.conversationFilter = "travel"
        try check(state.selected(in: records) == nil, "A selected record that exists but is hidden is not selected")

        state = ArtifactLibrarySelection(selectedID: "doc-b", conversationFilter: "travel")
        try check(state.open("img-a", in: records), "Opening an existing record succeeds")
        try check(state.conversationFilter == nil && state.selected(in: records)?.id == "img-a", "Opening drops a conversation filter that hides the target")

        state = ArtifactLibrarySelection(selectedID: "img-a", filter: .image, conversationFilter: "garden")
        try check(state.open("file-a", in: records), "Opening under a kind filter succeeds")
        try check(state.filter == .all && state.conversationFilter == "garden", "Opening drops only the kind filter when the conversation still matches")
        try check(state.selected(in: records)?.id == "file-a", "The opened file change is visible and selected")

        state = ArtifactLibrarySelection(selectedID: "img-b", filter: .image, conversationFilter: "travel")
        try check(state.open("doc-a", in: records), "Opening under both filters succeeds")
        try check(state.filter == .all && state.conversationFilter == nil && state.selected(in: records)?.id == "doc-a", "Opening drops both filters that hide the target")

        state = ArtifactLibrarySelection(selectedID: "img-b", search: "beach", filter: .image)
        try check(state.open("img-a", in: records), "Opening with a search active succeeds")
        try check(state.search.isEmpty && state.filter == .image && state.selected(in: records)?.id == "img-a", "Opening clears the search and keeps a compatible kind filter")

        state = ArtifactLibrarySelection(selectedID: "missing", filter: .image)
        try check(!state.open("gone", in: records), "Opening a missing record reports failure")
        try check(state.selectedID == "img-a" && state.selected(in: records)?.id == "img-a", "Opening a missing record leaves a valid reconciled selection")
        state = ArtifactLibrarySelection(search: "no such thing")
        try check(!state.open("gone", in: records) && state.selectedID == nil, "Opening a missing record with no matches selects nothing")

        state = ArtifactLibrarySelection(selectedID: "canvas-a", search: "calendar", filter: .canvas)
        state.adoptConversation("travel", in: records)
        try check(state.conversationFilter == "travel" && state.search.isEmpty && state.filter == .all, "Adopting a conversation clears search and the kind filter")
        try check(state.selectedID == "doc-b" && state.selected(in: records)?.id == "doc-b", "Adopting a conversation selects its first item")

        state = ArtifactLibrarySelection(selectedID: "doc-b", search: "trip")
        state.apply(conversation: "travel", open: "img-a", in: records)
        try check(state.selected(in: records)?.id == "img-a", "An open request arriving with a conversation filter still ends on the opened item")
        try check(state.conversationFilter == nil && state.search.isEmpty, "The conversation filter that would hide the opened item is dropped")

        state = ArtifactLibrarySelection(selectedID: "doc-b")
        state.apply(conversation: "garden", open: "file-a", in: records)
        try check(state.conversationFilter == "garden" && state.selected(in: records)?.id == "file-a", "A compatible conversation filter is kept when both arrive together")

        state = ArtifactLibrarySelection(selectedID: "doc-b")
        state.apply(conversation: "garden", open: "gone", in: records)
        try check(state.conversationFilter == "garden" && state.selected(in: records)?.id == "doc-a", "A missing target with a conversation filter falls back to that conversation's first item")

        state = ArtifactLibrarySelection(selectedID: "doc-b")
        state.apply(conversation: nil, open: nil, in: records)
        try check(state == ArtifactLibrarySelection(selectedID: "doc-b"), "No pending request changes nothing")

        try check(CompanionSentence.plain(ArtifactLibrarySelection.companionFilterTitle, name: nil) == "From your companion",
                  "An unnamed companion is your companion in the filter label")
        try check(CompanionSentence.plain(ArtifactLibrarySelection.companionFilterTitle, name: "Juniper") == "From Juniper", "A chosen name is used in the filter label")

        try check(ArtifactLibrarySelection.companionOriginLabel(name: nil) == "Your companion",
                  "An unnamed companion is your companion in a row and in the detail header")
        try check(ArtifactLibrarySelection.companionOriginLabel(name: "Juniper") == "Juniper", "A chosen name is used in the origin label")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tandem-library-selection-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: directory)
        let store = ChatStore(
            nativeConfig: nil, nativeTransport: nil, repository: repository,
            attachmentStore: NativeAttachmentStore(directory: directory), artifactPersistenceEnabled: false)
        store.ensureCompanionThread()
        guard let companionThread = store.companionThreadID else { throw Failure(description: "The companion thread exists") }
        let companionOutput = record("doc-c", .document, "Morning notes", conversation: companionThread, origin: store.companion.threadTitle)
        try check(store.artifactOriginLabel(companionOutput) == "Your companion",
                  "An item from an unnamed companion never shows the built-in name as its origin")
        try check(store.artifactOriginLabel(report) == "Greenhouse plan", "An item from an ordinary conversation keeps its conversation title")
        try check(store.artifactOriginLabel(calendar).isEmpty, "An item with no conversation names no origin")
        try check(store.artifactOriginLine(calendar, tail: " · Today") == .literal("Today")
                  && store.artifactOriginLine(calendar, lead: "Document · ", tail: " · Today") == .literal("Document · Today"),
                  "An item with no conversation shows its date with no dangling separator")
        try check(store.artifactOriginLine(report, lead: "Document · ", tail: " · Today") == .literal("Document · Greenhouse plan · Today"),
                  "An item from a conversation keeps its origin between the kind and the date")
        var kept = ArtifactDetails()
        kept.contentAvailable = true
        var lost = ArtifactDetails()
        lost.contentAvailable = false
        try check(ArtifactLibrarySelection.contentKept(kind: .fileChange, details: kept) && !ArtifactLibrarySelection.contentKept(kind: .fileChange, details: lost)
                  && ArtifactLibrarySelection.contentKept(kind: .document, details: lost),
                  "Only a file change whose contents weren't kept loses Revise and Save as")
        let titles = ArtifactLibrarySelection.actionTitles
        try check(titles(true, false, false) == ["Open in conversation"],
                  "A linked file change whose contents weren't kept offers only Open in conversation, with no Revise")
        try check(titles(true, true, true) == ["Open in conversation", "Revise", "Save as…", "Reveal in Finder", "Copy"],
                  "A linked piece with its contents keeps every action, in order")
        try check(titles(false, true, false) == ["Save as…", "Copy"] && titles(false, false, true) == ["Reveal in Finder"],
                  "A piece with no conversation never offers Open or Revise")
        try check(AppSection.artifacts.placeholder?.note == "Documents, images and file changes made in your chats are collected here.",
                  "The empty Library says where its pieces come from in plain words")
        try check(CompanionSubject(nil).menuBarLabel(unread: 0) == CompanionSubject(nil).leading
                  && CompanionSubject(nil).menuBarLabel(unread: 2).hasSuffix("2 new replies")
                  && CompanionSubject("Ada").menuBarLabel(unread: 0) == "Ada" && CompanionSubject("Ada").menuBarLabel(unread: 1) == "Ada, 1 new reply",
                  "The menu bar announces the companion and the actual number of new replies")

        try runBrowse()
        print("  artifact library selection OK")
    }

    static func dated(_ id: String, _ kind: ArtifactKind, _ title: String, made: Double, changed: Double, opened: Double? = nil,
                      versions: Int = 1, conversation: String? = nil) -> ArtifactRecord {
        let base = 1_700_000_000.0
        return ArtifactRecord(id: id, kind: kind, title: title, conversationID: conversation, originTitle: nil,
                              createdAt: Date(timeIntervalSince1970: base + made), updatedAt: Date(timeIntervalSince1970: base + changed),
                              versionCount: versions, openedAt: opened.map { Date(timeIntervalSince1970: base + $0) })
    }

    @MainActor
    static func runBrowse() throws {
        let heating = dated("heating", .document, "Heating options", made: 100, changed: 900, opened: 950, versions: 2, conversation: "garden")
        let calendar = dated("calendar", .canvas, "planting calendar", made: 300, changed: 300, opened: 400)
        let dusk = dated("dusk", .image, "Greenhouse at dusk", made: 500, changed: 500, conversation: "garden")
        let beds = dated("beds", .fileChange, "beds.md", made: 200, changed: 700, versions: 2, conversation: "garden")
        let seeds = dated("seeds", .document, "Seed order", made: 600, changed: 600)
        let records = [calendar, dusk, beds, seeds, heating]

        try check(LibrarySort.lastOpened.sorted(records).map(\.id) == ["heating", "beds", "seeds", "dusk", "calendar"],
                  "Last opened puts the most recently opened first, and an item never opened falls back to when it last changed")
        try check(LibrarySort.name.sorted(records).map(\.id) == ["beds", "dusk", "heating", "calendar", "seeds"],
                  "Name sorts alphabetically without regard to case")
        try check(LibrarySort.made.sorted(records).map(\.id) == ["seeds", "dusk", "calendar", "beds", "heating"],
                  "Date made puts the newest first")
        let twins = [dated("b", .document, "Same", made: 1, changed: 1), dated("a", .document, "Same", made: 1, changed: 1)]
        try check(LibrarySort.allCases.allSatisfy { $0.sorted(twins).map(\.id) == ["a", "b"] }, "Ties keep a stable order")

        var state = ArtifactLibrarySelection()
        try check(state.sort == .lastOpened, "Library sorts by last opened unless asked otherwise")
        state.search = "greenhouse"
        state.filter = .image
        state.sort = .name
        try check(state.browsed(records).map(\.id) == ["dusk"], "Search and filter narrow the items together")
        state.filter = .all
        state.search = ""
        state.conversationFilter = "garden"
        state.sort = .made
        try check(state.browsed(records).map(\.id) == ["dusk", "beds", "heating"], "The conversation filter and sort work together")
        state.search = "zucchini"
        try check(state.browsed(records).isEmpty, "A search with no match leaves nothing to show")
        try check(ArtifactLibrarySelection.emptyLine == "Nothing in your Library yet."
                  && ArtifactLibrarySelection.noMatchLine == "Nothing matches your search or filters.",
                  "An empty Library and a search with no match each say so in one line")

        state = ArtifactLibrarySelection(search: "seed", filter: .document)
        try check(state.openItem("seeds", in: records), "Clicking an item opens it")
        try check(state.opened(in: records)?.id == "seeds" && state.search == "seed" && state.filter == .document,
                  "Opening an item keeps the search and filter for when you come back")
        try check(!state.openItem("seeds", in: records), "An item already open is not opened again")
        state.reconcile(records)
        state.reconcile(records.reversed())
        try check(state.openedID == "seeds" && !state.openItem("seeds", in: records),
                  "Refreshing the items never counts as opening one")
        try check(!state.openItem("gone", in: records) && state.openedID == "seeds", "A missing item never opens")
        try check(state.openItem("dusk", in: records) && state.openedID == "dusk", "Opening another item counts as a new open")
        state.closeItem()
        try check(state.opened(in: records) == nil, "Going back shows the Library again")
        try check(state.openItem("dusk", in: records), "Opening the same item after going back counts again")
        try check(ArtifactLibrarySelection(selectedID: "beds", openedID: "beds").opened(in: records)?.id == "beds",
                  "An item asked for from a chat starts open")

        let now = Date(timeIntervalSince1970: 1_700_000_000 + 1_000_000)
        let ago = { (seconds: Double) in LibraryTime.ago(now.addingTimeInterval(-seconds), now: now) }
        try check(ago(20) == "Just now" && ago(5 * 60) == "5m ago" && ago(23 * 3600) == "23h ago" && ago(2 * 86_400) == "2d ago",
                  "Recent times read as minutes, hours or days ago")
        let older = now.addingTimeInterval(-30 * 86_400)
        try check(LibraryTime.ago(older, now: now) == older.formatted(Date.FormatStyle(date: .omitted, time: .omitted).month(.abbreviated).day()),
                  "Older times read as a date")
        let opened = dated("o", .document, "O", made: 0, changed: 10, opened: 1_000_000 - 2 * 86_400)
        let changed = dated("c", .document, "C", made: 0, changed: 1_000_000 - 3600, opened: 5, versions: 2)
        let made = dated("m", .image, "M", made: 1_000_000 - 120, changed: 1_000_000 - 120)
        try check(LibraryTime.activity(opened, now: now) == "Opened 2d ago" && LibraryTime.activity(changed, now: now) == "Changed 1h ago"
                  && LibraryTime.activity(made, now: now) == "Made 2m ago",
                  "A row says when it was last opened, or when it last changed if that came later")
        try check(LibraryTime.card(changed, now: now) == "1h ago", "A card's date is the same moment without the verb")

        try check(LibraryExcerpt.plain("# Heating options\n\n## Summary\n- **Wood** stove [1]\n[Guide](https://example.org) here\nKeeps warm [2, 3].",
                                       title: "Heating options") == "Summary\n• Wood stove\nGuide here\nKeeps warm.",
                  "A preview shows the writing without its title or Markdown marks")
        try check(LibraryExcerpt.plain("| Crop | Start indoors |\n| :--- | ---: |\n| **Tomatoes** | March |\n\n---\n- [x] ~~Order seeds~~",
                                       title: "Planting calendar") == "Crop · Start indoors\nTomatoes · March\n\n• Order seeds",
                  "A preview reads a table as its cells and drops rules and checkboxes")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tandem-library-opened-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repository = try LocalChatRepository(inMemory: true, artifactDirectory: directory)
        let store = ChatStore(
            nativeConfig: nil, nativeTransport: nil, repository: repository,
            attachmentStore: NativeAttachmentStore(directory: directory), artifactPersistenceEnabled: false)
        func draft(_ key: String, _ text: String) -> ArtifactDraft {
            ArtifactDraft(kind: .document, title: "Notes", conversationID: nil, originTitle: nil, messageID: nil, sourceKey: key,
                          data: Data(text.utf8), mime: "text/markdown", fileExtension: "md")
        }
        guard let first = store.recordArtifact(draft("open:1", "first")) else { throw Failure(description: "An item is saved") }
        try check(store.artifactRecords.first?.openedAt == nil, "A new item has never been opened")
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        store.markArtifactOpened(first.artifactID, at: when)
        try check(store.artifactRecords.first?.openedAt == when, "Opening an item records when")
        store.reloadArtifacts()
        store.reloadArtifacts()
        try check(try repository.artifact(first.artifactID)?.openedAt == when && store.artifactRecords.first?.openedAt == when,
                  "The opened time is kept, and reloading the Library never changes it")
        _ = store.recordArtifact(draft("open:2", "second"), revising: first.artifactID)
        try check(store.artifactRecords.first?.openedAt == when && store.artifactRecords.first?.versionCount == 2,
                  "A new version leaves the opened time alone")
    }
}
