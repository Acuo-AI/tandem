import Foundation
import GRDB

@MainActor
enum ProjectNoteSelftest {
    static let require = NativeTaskFixture.require

    static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("notes.sqlite")
        let repository = try LocalChatRepository(url: file, artifactDirectory: root, projectsDirectory: root)
        func chat(_ project: String?) throws -> String {
            let id = UUID().uuidString
            var conversation = Conversation(id: id, title: "Delivery date", messages: [], updatedAt: Date())
            conversation.projectID = project
            try repository.saveConversation(conversation)
            return id
        }
        for id in ["plants", "paint"] {
            try repository.saveProject(ProjectRecord(id: id, name: id, instructions: "", grants: [], files: [], createdAt: Date(), updatedAt: Date()))
        }
        let origin = try chat("plants")
        let other = try chat("paint")
        let outside = try chat(nil)
        let next = try chat("plants")
        let cards = try chat("plants")
        var card = Message(role: .assistant, text: "")
        let options = [TandemAskOption(label: "Friday"), TandemAskOption(label: "Thursday")]
        card.ask = TandemAsk(question: "Which delivery day?", options: options)
        try repository.saveMessage(card, conversationID: cards, ordinal: 0)
        let open = try repository.noteSource(cards)
        try require(open.entries.count == 1 && open.entries[0].text.contains("Which delivery day?") &&
                    open.entries[0].text.contains("Thursday"), "The unanswered choice includes the question and options")
        try require(open.entries[0].excerpt == "Which delivery day?\nFriday\nThursday",
                    "The source preview shows the question and choices in plain language")
        try repository.saveMessage(Message(role: .user, text: "Friday"), conversationID: cards, ordinal: 1)
        let answered = try repository.noteSource(cards)
        try require(answered.entries.count == 2 && answered.entries[1].text == "Friday", "The answer keeps its context")
        card.ask = TandemAsk(question: "Which pickup day?", options: options)
        try repository.saveMessage(card, conversationID: cards, ordinal: 0)
        try require(try repository.noteSource(cards).links.first != open.links.first, "Changing only a choice question changes its evidence")
        let words = ["Deliver Monday.", "Correction, deliver Tuesday.", "The final date is Friday."]
        for (index, word) in words.enumerated() {
            try repository.saveMessage(Message(role: .user, text: word + String(repeating: " Details.", count: 290)),
                                       conversationID: origin, ordinal: index)
        }
        let source = try repository.noteSource(origin)
        try require(source.entries.count == 3, "A source includes all the messages in order")
        let room = ProjectNoteSummary.room(context: 4096, output: 3072)
        try require(room == NativeChatBudget.room(4096, 3072) && ProjectNoteSummary.room(context: nil, output: nil) == NativeResourcePolicy.legacyPromptBytes,
                    "Project notes reserve the configured output")
        let sizes = CompanionTalkBox<[Int]>([])
        _ = try await ProjectNoteSummary.make(source, room: room) { request in
            sizes.value.append(NativeChatBudget.cost(request))
            return "Friday"
        }
        try require(sizes.value.count > 1 && sizes.value.allSatisfy { $0 <= room }, "Every request leaves room for the selected output")
        let recorder = CompanionTalkBox<[String]>([])
        let summary = try await ProjectNoteSummary.make(source, room: 2000) { request in
            let sent = request.map(\.content).joined(separator: "\n")
            recorder.value.append(sent)
            if sent.contains(words[2]) || sent.contains("Previous note\nFriday") { return "Friday" }
            if sent.contains(words[1]) || sent.contains("Previous note\nTuesday") { return "Tuesday" }
            return "Monday"
        }
        try require(summary == "Friday" && recorder.value.count > 3 && words.allSatisfy(recorder.value.joined().contains),
                    "The last correction survives across ordered ranges larger than the model window")
        try require(try repository.projectNotes("plants").isEmpty, "Discarding the draft leaves no document")
        var saved = try repository.saveNote(source: source, replacing: nil, title: "Delivery", body: summary, included: false)
        try require(try repository.noteContext(next).isEmpty, "Saving and sharing with other chats are separate choices")
        try require(try saved.evidence(in: repository.noteSource(origin))[source.entries[0].id] == .available,
                    "Unchanged messages can be reopened from the note")
        try await repository.database.write { db in
            try db.execute(sql: "CREATE TRIGGER rejected_edit BEFORE UPDATE ON project_notes BEGIN SELECT RAISE(ABORT, 'write failed'); END")
        }
        let failed = try? repository.saveNote(source: nil, replacing: saved, title: "Bad edit", body: "lost", included: true)
        try await repository.database.write { db in try db.execute(sql: "DROP TRIGGER rejected_edit") }
        try require(try failed == nil && repository.projectNotes("plants") == [saved] && repository.artifactVersions(saved.id).count == 1,
                    "A failed save leaves the document, inclusion choice and version history unchanged")
        saved = try repository.saveNote(source: nil, replacing: saved, title: saved.title, body: saved.body, included: true)
        let second = try repository.saveNote(source: source, replacing: nil, title: "Plants", body: "Basil", included: true)
        try require(try second.id != saved.id && repository.projectNotes("plants").count == 2, "A chat can supply two distinct notes")
        let version = try repository.artifactVersions(second.id)[0]
        try FileManager.default.removeItem(at: root.appendingPathComponent(version.fileName))
        let missingFileStore = try LocalChatRepository(url: file, artifactDirectory: root, projectsDirectory: root)
        let remaining = try missingFileStore.projectNotes("plants")
        guard let unavailable = remaining.first(where: { $0.id == second.id }) else { throw ProjectNoteProblem.missing }
        try require(try !unavailable.available && missingFileStore.noteContext(next).map(\.id) == [saved.id],
                    "Missing Markdown leaves other notes available to the chat")
        try missingFileStore.disableNote(unavailable)
        guard let disabled = try missingFileStore.projectNotes("plants").first(where: { $0.id == second.id }) else { throw ProjectNoteProblem.missing }
        try require(!disabled.included, "The missing note can be disabled")
        try missingFileStore.deleteNote(disabled)
        let updated = try repository.saveNote(source: nil, replacing: saved, title: saved.title, body: "Friday afternoon", included: true)
        try require(try repository.noteContext(next).map(\.body) == ["Friday afternoon"], "The new project conversation sees the edit")
        try require(try repository.noteContext(other).isEmpty && repository.noteContext(outside).isEmpty, "No note crosses a project boundary")
        try require((try? repository.saveNote(source: nil, replacing: saved, title: "Old", body: "stale", included: true)) == nil,
                    "A stale edit cannot replace a newer one")
        let again = try LocalChatRepository(url: file, artifactDirectory: root, projectsDirectory: root)
        let versions = try again.artifactVersions(saved.id)
        try require(try again.projectNotes("plants").map(\.id) == [saved.id] && versions.count == 2 &&
                    versions.contains { LocalChatRepository.versionText($0, directory: root) == summary },
                    "There is one project document with a recoverable earlier version after relaunch")
        try require(try again.noteContext(next).first == updated, "The inclusion decision survives restart")
        let transport = CompanionAskedWorkTransport { _, _, _ in
            NativeChatStreamSnapshot(content: "Monday", toolCalls: [], finishReason: "length")
        }
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport,
                              repository: again, artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        await store.connect()
        let truncated = try? await store.draftProjectNote(origin)
        try require(try truncated == nil && transport.records.count == 1 && transport.records[0].tools.isEmpty &&
                    again.noteContext(next).first == updated, "A truncated draft cannot perform work or replace the saved note")
        try store.openNoteSource(origin, project: updated.project, message: updated.links[1].id)
        try require(store.selectedID == origin && store.pendingHighlightMessageID == updated.links[1].id,
                    "The note opens the original message after relaunch")
        try again.setConversationProject(origin, projectID: "paint")
        try require(try updated.evidence(in: again.noteSource(origin)).isEmpty && again.noteContext(origin).isEmpty,
                    "A chat moved out of the project exposes neither source text nor the note")
        try again.setConversationProject(origin, projectID: "plants")
        var changed = try again.messages(conversationID: origin)[0]
        changed.text = "Morning delivery."
        try again.saveMessage(changed, conversationID: origin, ordinal: 0)
        try require(try updated.evidence(in: again.noteSource(origin))[changed.id] == .changed, "Changed evidence is marked")
        try require((try? again.saveNote(source: source, replacing: updated, title: saved.title, body: summary, included: true)) == nil,
                    "A draft generated from an older conversation cannot silently replace the note")
        try again.deleteConversation(origin)
        try require(updated.evidence(in: try? again.noteSource(origin)).isEmpty, "A missing source isn't shown as available")
        let removed = try again.saveNote(source: nil, replacing: updated, title: saved.title, body: updated.body, included: false)
        try require(try again.noteContext(next).isEmpty && again.artifactVersions(saved.id).count == 2,
                    "Stopping use keeps existing versions without duplicating the note")
        let reopened = try LocalChatRepository(url: file, artifactDirectory: root, projectsDirectory: root)
        try require(try reopened.noteContext(next).isEmpty, "Turning off use survives relaunch")
        try reopened.deleteNote(removed)
        try require(try again.projectNotes("plants").isEmpty && again.artifact(saved.id) == nil, "The deleted note leaves the project and Library")
    }
}
