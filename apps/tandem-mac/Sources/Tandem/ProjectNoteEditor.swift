import SwiftUI

extension ChatStore {
    func draftProjectNote(_ conversation: String) async throws -> (ProjectNoteSource, String) {
        guard let local = repository as? LocalChatRepository else { throw ProjectNoteProblem.unavailable }
        let source = try await Task.detached { try local.noteSource(conversation) }.value
        guard let config = currentNativeConfig, let model = compactionModel() else { throw ProjectNoteProblem.disconnected }
        await prepareModelContext()
        try Task.checkCancellation()
        let context = NativeModelContext.room(base: config.baseURL, model: config.model, ceiling: config.options.contextCeiling)
        let room = ProjectNoteSummary.room(context: context, output: NativeTaskConfiguration.outputLimit(config.options))
        let links = source.links
        let validate: @Sendable () async throws -> Void = { [weak self] in
            try Task.checkCancellation()
            guard await self?.currentNativeConfig == config else { throw ProjectNoteProblem.disconnected }
            let current = try local.noteSource(conversation)
            guard current.project == source.project, current.links == links, current.incomplete == source.incomplete else {
                throw ProjectNoteProblem.source
            }
        }
        let transport = model.transport.withThinkingOff()
        let draft = try await ProjectNoteSummary.make(source, room: room) { request in
            var text = ""
            for try await snapshot in transport.stream(messages: request, model: model.name, tools: [], validateRequest: validate) {
                try Task.checkCancellation()
                guard snapshot.finishReason == nil || snapshot.finishReason == "stop" else { throw ProjectNoteProblem.incomplete }
                text = snapshot.content
            }
            return text
        }
        try await validate()
        return (source, draft)
    }

    func openNoteSource(_ conversation: String, project: String, message: UUID) throws {
        guard let local = repository as? LocalChatRepository,
              let live = try? local.noteSource(conversation), live.project == project,
              live.entries.contains(where: { $0.id == message }),
              conversations.contains(where: { $0.id == conversation && $0.projectID == project }) else {
            throw ProjectNoteProblem.source
        }
        NativePiNativeContext.presentation.isSelected = false
        classicChatRequest += 1
        select(conversation)
        pendingHighlightMessageID = message
    }
}

struct ProjectNoteEditor: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let conversation: String
    let note: ProjectNote?
    let onOpen: () -> Void
    @State private var source: ProjectNoteSource?
    @State private var title: String
    @State private var markdown: String
    @State private var included: Bool
    @State private var error: String?
    @State private var retry = 0
    @State private var showingSource = false
    @State private var confirmingDelete = false
    @State private var pendingMessage: UUID?
    @State private var confirmOpen = false

    init(conversation: String, note: ProjectNote? = nil, onOpen: @escaping () -> Void = {}) {
        self.conversation = conversation
        self.note = note
        self.onOpen = onOpen
        _title = State(initialValue: note?.title ?? "")
        _markdown = State(initialValue: note?.body ?? "")
        _included = State(initialValue: note?.included ?? false)
    }

    private var ready: Bool { note != nil || source != nil }
    private var unsaved: Bool { title != note?.title || markdown != note?.body || included != note?.included }
    private var local: LocalChatRepository? { store.repository as? LocalChatRepository }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(note == nil ? "Save project note" : note?.available == false ? title : "Edit project note")
                    .font(.system(size: 20, weight: .semibold))
                Spacer()
                if ready {
                    Button("View source") { showingSource = true }
                        .popover(isPresented: $showingSource) {
                            ProjectNoteReferences(conversation: conversation, source: source, note: note) { message in
                                showingSource = false
                                pendingMessage = message
                                if unsaved { confirmOpen = true } else { openMessage() }
                            }
                        }
                }
            }
            if let note, !note.available {
                Text("Couldn’t read this note.").foregroundStyle(Theme.textSecondary)
            } else if ready {
                TextField("Title", text: $title)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("Note title")
                TextEditor(text: $markdown)
                    .font(.system(size: 14)).scrollContentBackground(.hidden)
                    .padding(10).frame(height: 250)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Note in Markdown")
                if source?.incomplete ?? note?.incomplete ?? false {
                    Text("Some parts of the conversation couldn't be included.").foregroundStyle(Theme.textSecondary)
                }
                Toggle("Use in project chats", isOn: $included)
            } else if error == nil {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Preparing note…")
                }.frame(height: 56)
            }
            if let error { Text(error).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if note != nil {
                    Button("Delete note", role: .destructive) { confirmingDelete = true }.buttonStyle(.plain)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if let note, !note.available {
                    if note.included { Button("Stop using in chats") { disable(note) } }
                } else if ready {
                    Button("Save", action: save).keyboardShortcut(.defaultAction)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else if error != nil {
                    Button("Try again") { retry += 1 }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .font(.system(size: 13)).padding(22).frame(width: 540)
        .foregroundStyle(Theme.textPrimary).background(Theme.surface)
        .task(id: retry) {
            guard !ready else { return }
            error = nil
            do {
                let (current, draft) = try await store.draftProjectNote(conversation)
                try Task.checkCancellation()
                title = current.title
                markdown = draft
                source = current
            } catch {
                if !Task.isCancelled { self.error = (error as? ProjectNoteProblem)?.errorDescription ?? "Couldn't prepare the note. Try again." }
            }
        }
        .confirmationDialog("Discard your edits and open the source message?", isPresented: $confirmOpen, titleVisibility: .visible) {
            Button("Discard and open", role: .destructive, action: openMessage)
            Button("Keep editing", role: .cancel) {}
        }
        .confirmationDialog("Delete this note and its earlier versions?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func openMessage() {
        guard let project = note?.project ?? source?.project, let pendingMessage else { return }
        do {
            try store.openNoteSource(conversation, project: project, message: pendingMessage)
            dismiss()
            onOpen()
        } catch {
            self.error = "This message is no longer in the project."
        }
    }

    private func save() {
        do {
            guard let local else { throw ProjectNoteProblem.unavailable }
            _ = try local.saveNote(source: source, replacing: note, title: title, body: markdown, included: included)
            store.reloadArtifacts()
            dismiss()
        } catch {
            self.error = (error as? ProjectNoteProblem)?.errorDescription ?? "Couldn't save the note. Try saving again."
        }
    }

    private func disable(_ note: ProjectNote) {
        do {
            guard let local else { throw ProjectNoteProblem.unavailable }
            try local.disableNote(note)
            dismiss()
        } catch {
            self.error = (error as? ProjectNoteProblem)?.errorDescription ?? "Couldn't update the note. Try again."
        }
    }

    private func remove() {
        do {
            guard let local, let note else { throw ProjectNoteProblem.unavailable }
            try local.deleteNote(note)
            store.reloadArtifacts()
            dismiss()
        } catch {
            self.error = (error as? ProjectNoteProblem)?.errorDescription ?? "Couldn't delete the note. Try again."
        }
    }
}

private struct ProjectNoteReferences: View {
    @EnvironmentObject private var store: ChatStore
    let conversation: String
    let source: ProjectNoteSource?
    let note: ProjectNote?
    let open: (UUID) -> Void
    @State private var current: ProjectNoteSource?
    @State private var links: [ProjectNoteSource.Link] = []
    @State private var entries: [UUID: ProjectNoteSource.Entry] = [:]
    @State private var changed: Set<UUID> = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let current, !entries.isEmpty {
                Text(current.title).font(.headline)
                if entries.count != links.count { Text("Some messages are no longer available.").foregroundStyle(.secondary) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(links) { link in
                            if let entry = entries[link.id] {
                                Button { open(link.id) } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        if changed.contains(link.id) { Text("Edited since the note was prepared").foregroundStyle(.secondary) }
                                        Text(entry.excerpt).lineLimit(entry.preview == nil ? 3 : nil).multilineTextAlignment(.leading)
                                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Divider()
                            }
                        }
                    }
                }.frame(maxHeight: 290)
            } else if loaded {
                Text("The source messages are no longer available in this project.")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(16).frame(width: 350)
        .task {
            defer { loaded = true }
            guard let local = store.repository as? LocalChatRepository else { return }
            let id = conversation
            guard let live = try? await Task.detached(operation: { try local.noteSource(id) }).value,
                  live.project == (note?.project ?? source?.project) else { return }
            let saved = note?.links ?? source?.links ?? []
            let evidence = note?.evidence(in: live) ?? ProjectNote.evidence(saved, in: live)
            let available = live.entries.filter { evidence[$0.id] != nil }
            entries = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0) })
            changed = Set(evidence.keys.filter { evidence[$0] == .changed })
            links = saved
            current = live
        }
    }
}
