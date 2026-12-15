import Foundation

@MainActor
enum UnifiedSearchSelftest {
    static func run() async throws {
        let require = NativeTaskFixture.require
        let pending = UnifiedSearchPanel.Request(query: "chairs", scope: .all, revision: 0)
        try require(pending.sameSearch(as: .init(query: "chairs", scope: .all, revision: 1))
                    && !pending.sameSearch(as: .init(query: "tables", scope: .all, revision: 1))
                    && !pending.sameSearch(as: .init(query: "chairs", scope: .chats, revision: 1)),
                    "Return waits through data updates but never opens a different search")
        var question = Message(role: .assistant, text: "", ask: TandemAsk(question: "Where should we meet?",
                               options: [TandemAskOption(label: "Footbridge", description: "Beside the river")]))
        try require(UnifiedSearch.visibleText(question) == "Where should we meet?\nFootbridge\nBeside the river",
                    "A question with no prose includes its visible options")
        question.answered = true
        question.answerText = "West gate"
        try require(UnifiedSearch.visibleText(question) == "Where should we meet?\nWest gate", "A completed question shows only its answer")
        let summary = Message(role: .assistant, text: """
        ```tandem:stats
        {"cards":[{"label":"Tables","value":"Three","hidden":"unlisted"}]}
        ```
        ```tandem:chart
        {"type":"bar","title":"Visitors","series":[{"name":"unlisted","points":[{"x":"Monday","y":24}]}]}
        ```
        """)
        try require(UnifiedSearch.visibleText(summary) == "Three\nTables\nVisitors\nMonday",
                    "Only the displayed chart and number card labels enter results")
        let link = "See https://example.invalid/private-link?view=hidden"
        try require(UnifiedSearch.visibleText(Message(role: .assistant, text: link)) == "See example.invalid"
                    && UnifiedSearch.visibleText(Message(role: .user, text: link)) == link,
                    "An assistant link shows only the name displayed in chat and the person's text stays literal")
        let store = ChatStore()
        guard let repository = store.repository else { throw NativeTaskFixture.Failure.assertion("Local history unavailable") }
        store.ensureCompanionThread()
        guard let thread = store.companionThreadID else { throw NativeTaskFixture.Failure.assertion("Missing companion conversation") }
        let project = ProjectRecord(id: "summer", name: "Summer concert", instructions: "private rehearsal", grants: [], files: [],
                                    createdAt: Date(), updatedAt: Date())
        store.projects = [project]
        let chat = Conversation(id: "plans", title: "Picnic by the lake", messages: [], updatedAt: Date(),
                                isPersisted: true, projectID: project.id)
        let old = Message(role: .user, text: "Where are the picnic tables?")
        let answer = Message(role: .assistant, text: "Use the **north** gate for the picnic.")
        try repository.saveConversation(chat)
        try repository.saveMessage(old, conversationID: chat.id, ordinal: 0)
        try repository.saveMessage(answer, conversationID: chat.id, ordinal: 1)
        let recent = Message(role: .user, text: "Which entrance?")
        let hidden = Message(role: .user, text: "private cue", contentType: .runOrigin)
        let formatted = Message(role: .assistant, text: "[Directions](https://example.invalid/private-link)")
        let note = Message(role: .user, text: String(repeating: "Please remember the basket. ", count: 12) + "Picnic on Friday")
        store.conversations[0].messages = [note]
        store.conversations += [chat, chat, Conversation(id: "other", title: "Routes", messages: [recent, hidden, formatted], updatedAt: Date())]
        let search = UnifiedSearch()
        func matches(_ text: String, _ scope: UnifiedSearch.Scope = .all) async throws -> [UnifiedSearch.Row] {
            try await search.results(UnifiedSearch.Source(store), text: text, scope: scope).rows
        }
        let before = try await matches("  PICNIC  ")
        try require(before.map(\.id) == [.chat(chat.id), .message(chat.id, answer.id), .message(chat.id, old.id), .message(thread, note.id)],
                    "One title and each matching message appear once, including saved history and the companion")
        try require(before.last?.title.contains("Picnic on Friday") == true && before.first?.detail == project.name,
                    "The excerpt contains the match and project chats show their project")
        try require(store.conversations[1].messages.isEmpty, "Searching saved messages leaves lazy loading intact")
        let privateRows = try await matches("private")
        let formattedRows = try await matches("north gate")
        try require(privateRows.isEmpty && formattedRows.map(\.id) == [.message(chat.id, answer.id)],
                    "Match displayed text without instructions, link destinations or hidden messages")
        let projects = try await matches("concert", .chats)
        try require(projects.map(\.id) == [.project(project.id), .chat(chat.id)], "Project names find the folder and its chats")
        let companion = try await matches("picnic", .companion)
        let chats = try await matches("picnic", .chats)
        try require(companion.map(\.id) == [.message(thread, note.id)] && chats.count == 3, "The chat and companion filters stay separate")
        let doc = ArtifactRecord(id: "list", kind: .document, title: "Picnic checklist", conversationID: thread, createdAt: Date(),
                                 updatedAt: Date(), versionCount: 1)
        var picture = doc
        picture.id = "photo"
        picture.kind = .image
        store.artifactRecords = [doc, picture]
        let documents = try await matches("picnic", .documents)
        let all = try await matches("picnic")
        try require(documents.map(\.id) == [.document(doc.id)] && all.last?.id == .document(doc.id),
                    "A new document is immediately available by title, with no image matches")
        try require(UnifiedSearch.next(in: all, selected: all[0].id, offset: 1) == all[1].id
                    && UnifiedSearch.next(in: all, selected: all[1].id, offset: -1) == all[0].id
                    && UnifiedSearch.next(in: [], selected: nil, offset: 1) == nil, "Arrows move between groups and handle empty results")
        store.conversations.remove(at: 2)
        store.select("other")
        store.draft = "Keep these words"
        let pane = UUID()
        var requestedDocument: String?
        func open(_ target: UnifiedSearch.Target) -> Bool {
            store.openSearchResult(target, from: pane, document: { requestedDocument = $0 })
        }
        try require(open(.message(chat.id, old.id))
                    && store.selectedID == chat.id && store.pendingHighlightMessageID == old.id && store.revealPane == pane,
                    "An older result loads the right conversation and targets its original message in the requesting window")
        try require(open(.message(thread, note.id))
                    && store.section == .companion && store.pendingHighlightMessageID == note.id, "Open the companion at the matching message")
        store.select("other")
        try require(store.draft == "Keep these words", "Opening results preserves a draft")
        try require(open(.document(doc.id)) && requestedDocument == doc.id && store.requestedArtifactID == nil && store.section == .artifacts,
                    "Open the selected document in Library")
        store.artifactRecords[0].title = "Packing list"
        store.conversations[1].title = "Lunch"
        store.conversations[1].messages = [recent]
        let renamed = try await matches("picnic")
        try require(renamed.map(\.id) == [.message(thread, note.id)], "Renames and edits replace old matches")
        store.conversations.remove(at: 1)
        store.artifactRecords.removeAll()
        let deleted = try await matches("Packing")
        try require(deleted.isEmpty && !open(.document(doc.id))
                    && !open(.chat(chat.id)), "Deleted items cannot be opened")
        print("  Unified search OK")
    }
}
