import SwiftUI

struct WorkflowPicker: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let conversation: String
    let continuing: WorkflowContinuation?
    @State private var items: [ReviewedWorkflow] = []
    @State private var filter = ""
    @State private var edit: ReviewedWorkflow?
    @State private var draft: WorkflowDraft
    @State private var enabled = true
    @State private var editing: Bool
    @State private var removing = false
    @State private var proposing: Task<Void, Never>?
    @State private var problem: String?

    init(conversation: String, reviewing: WorkflowDraft? = nil, continuing: WorkflowContinuation? = nil) {
        self.conversation = conversation
        self.continuing = continuing
        _draft = State(initialValue: reviewing ?? WorkflowDraft())
        _editing = State(initialValue: reviewing != nil)
    }

    private var results: [ReviewedWorkflow] {
        if let continuing { return items.filter { $0.id == continuing.previous.id } }
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            query.isEmpty || item.draft.fields.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var instructions: [String] {
        guard let chat = store.conversations.first(where: { $0.id == conversation }) else { return [] }
        return WorkflowDraft.instructions(chat.messages)
    }

    private func change(_ work: (LocalChatRepository) throws -> Void) {
        do {
            guard let repository = store.repository as? LocalChatRepository else { throw WorkflowProblem.missing }
            try work(repository)
            problem = nil
        } catch {
            if case WorkflowProblem.changed = error, let repository = store.repository as? LocalChatRepository,
               let current = try? repository.workflows() { items = current }
            problem = (error as? WorkflowProblem ?? .missing).localizedDescription
        }
    }

    private func review(_ item: ReviewedWorkflow?, proposal: WorkflowDraft? = nil) {
        edit = item
        draft = item?.draft ?? proposal ?? WorkflowDraft()
        enabled = item?.enabled ?? true
        problem = nil
        editing = true
    }

    private func save() {
        change { repository in
            let saved = try repository.saveWorkflow(draft, replacing: edit?.link, enabled: enabled)
            items = try repository.workflows()
            if continuing == nil, store.workflowSelections[conversation]?.id == saved.id {
                store.workflowSelections[conversation] = saved.enabled ? saved : nil
            }
            filter = ""
            editing = false
        }
    }

    private func remove() {
        guard let edit else { return }
        change { repository in
            try repository.removeWorkflow(edit.link)
            items.removeAll { $0.id == edit.id }
            if store.workflowSelections[conversation]?.id == edit.id { store.workflowSelections[conversation] = nil }
            editing = false
        }
    }

    private func propose() {
        guard let model = store.compactionModel() else { problem = WorkflowProblem.disconnected.localizedDescription; return }
        let lines = instructions
        let config = store.currentNativeConfig
        problem = nil
        proposing = Task {
            defer { proposing = nil }
            do {
                let proposal = try await WorkflowDraft.propose(lines, transport: model.transport, model: model.name)
                try Task.checkCancellation()
                guard store.selectedID == conversation, store.currentNativeConfig == config else { throw WorkflowProblem.draft }
                review(nil, proposal: proposal)
            } catch {
                if !Task.isCancelled { problem = (error as? WorkflowProblem ?? .draft).localizedDescription }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(editing ? (edit == nil ? "New skill" : "Edit skill") : continuing == nil ? "Skills" : "Continue document")
                .font(.system(size: 20, weight: .semibold))
            if editing { editor } else { list }
            if let problem {
                Text(problem).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if editing {
                    if let edit {
                        Button("Remove…", role: .destructive) { removing = true }
                            .confirmationDialog("Remove “\(edit.draft.name)”?", isPresented: $removing) {
                                Button("Remove", role: .destructive, action: remove)
                                Button("Cancel", role: .cancel) {}
                            }
                    }
                    Spacer()
                    Button("Cancel") { editing = false; problem = nil }.keyboardShortcut(.cancelAction)
                    Button("Save", action: save).keyboardShortcut(.defaultAction)
                        .disabled(draft.fields.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                } else {
                    if let proposing {
                        ProgressView().controlSize(.small)
                        Button("Stop") { proposing.cancel() }.keyboardShortcut(.cancelAction)
                    } else if continuing != nil {
                        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    } else {
                        Button("New Skill") { review(nil) }
                        if !instructions.isEmpty {
                            Button("Draft from Chat", action: propose)
                                .help("Use your messages in this chat to draft steps for review")
                        }
                        Spacer()
                        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 520, height: 484, alignment: .topLeading)
        .background(Theme.conversationBackground)
        .onAppear { change { items = try $0.workflows() } }
        .onDisappear { proposing?.cancel() }
        .onChange(of: store.selectedID) { _, current in if current != conversation { dismiss() } }
    }

    private var list: some View {
        VStack(spacing: 10) {
            if continuing == nil, !items.isEmpty {
                TextField("Find a skill", text: $filter).textFieldStyle(.roundedBorder)
            }
            if results.isEmpty {
                Text(continuing != nil ? "This skill was removed. Your written sections are saved." : items.isEmpty ? "No saved skills" : "No matching skills")
                    .foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(results) { item in
                            HStack(spacing: 12) {
                                Button { review(item) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.draft.name).fontWeight(.semibold)
                                        Text(item.draft.purpose).foregroundStyle(Theme.textSecondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button("Edit") { review(item) }.accessibilityLabel("Edit \(item.draft.name)")
                                if item.enabled {
                                    Button(continuing == nil ? "Use" : "Continue") {
                                        change { repository in
                                            let selected = try repository.workflow(item.link)
                                            if let continuing { store.continueWorkflow(continuing, using: selected.link) }
                                            else { store.workflowSelections[conversation] = selected }
                                            dismiss()
                                        }
                                    }.accessibilityLabel(continuing == nil ? "Use \(item.draft.name)" : "Continue with \(item.draft.name)")
                                } else {
                                    Text("Off").foregroundStyle(Theme.textSecondary)
                                }
                            }
                            .padding(14)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
            }
        }.disabled(proposing != nil)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Name", $draft.name)
            field("Purpose", $draft.purpose)
            field("Inputs", $draft.inputs)
            VStack(alignment: .leading, spacing: 6) {
                Text("Steps").fontWeight(.medium)
                TextEditor(text: $draft.steps)
                    .font(.body).lineSpacing(4)
                    .scrollContentBackground(.hidden)
                    .padding(7).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("Steps")
            }
            if edit != nil { Toggle("Enabled", isOn: $enabled) }
        }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).fontWeight(.medium)
            TextField("", text: text).textFieldStyle(.plain)
                .padding(9).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel(label)
        }
    }
}

struct WorkflowSelection: View {
    @EnvironmentObject var store: ChatStore
    let conversation: String
    let item: ReviewedWorkflow
    let inspect: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: inspect) {
                HStack(spacing: 6) {
                    InterfaceIconView(icon: .list, size: InterfaceIconSize.small).foregroundStyle(Theme.accent)
                    Text(item.draft.name).lineLimit(1)
                }
            }
            Button { store.workflowSelections[conversation] = nil } label: {
                InterfaceIconView(icon: .close, size: InterfaceIconSize.small)
            }
            .accessibilityLabel("Remove \(item.draft.name) from this message")
        }
        .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.surfaceHover, in: Capsule())
    }
}
