import SwiftUI
import AppKit

struct PassageSettings: View {
    @EnvironmentObject private var store: ChatStore
    @State private var choices: [String: String] = [:]
    @State private var attached: Set<String> = []
    @State private var error: String?
    @State private var selection = ""

    private struct Group: Identifiable {
        let id: String
        let name: String
        let scopes: [PassageScope]
    }

    private var groups: [Group] {
        let projects = store.projects.map { Group(id: "project/" + $0.id, name: $0.name, scopes: PassageScope.project($0)) }
        let chats = store.conversations.compactMap { chat -> Group? in
            let hasAttachments = attached.contains(chat.id) || chat.messages.contains { !$0.attachments.isEmpty } || choices["chat/" + chat.id + "/files"] != nil
            guard !chat.grants.isEmpty || hasAttachments else { return nil }
            let choices = PassageScope.chat(chat.id, grants: chat.grants).filter { !$0.attachments || hasAttachments }
            return Group(id: "chat/" + chat.id, name: chat.title, scopes: choices)
        }
        return projects + chats
    }

    private func change(_ scope: PassageScope, enabled: Bool, embedding: String? = nil) {
        guard let local = store.repository as? LocalChatRepository else { return }
        let catalog = PassageCatalog(repository: local)
        do {
            try catalog.set(scope, enabled: enabled, embedding: embedding)
            choices = try catalog.choices()
            error = nil
        } catch {
            self.error = "Couldn’t save the file search settings."
        }
    }

    var body: some View {
        if let local = store.repository as? LocalChatRepository {
            settings.onAppear {
                let catalog = PassageCatalog(repository: local)
                do {
                    choices = try catalog.choices()
                    attached = try catalog.attachmentChats()
                } catch {
                    self.error = "Couldn’t read the file search settings."
                }
            }
        }
    }

    @ViewBuilder private var settings: some View {
        let options = groups
        if let group = options.first(where: { $0.id == selection }) ?? options.first {
            Section("File search") {
                if options.count > 1 {
                    Picker("Project or chat", selection: Binding(get: { group.id }, set: { selection = $0 })) {
                        ForEach(options) { option in Text(option.name).tag(option.id) }
                    }
                } else {
                    Text(group.name).font(.headline)
                }
                ForEach(group.scopes) { scope in
                    Toggle(scope.label, isOn: Binding(get: { choices[scope.id] != nil }, set: { change(scope, enabled: $0) }))
                    if choices[scope.id] != nil, let model = store.passageEmbeddings(enabled: true) {
                        Toggle("Send passages to \(model.service.embeddingsModelName) for semantic search", isOn: Binding(
                            get: { choices[scope.id] == model.key },
                            set: { change(scope, enabled: true, embedding: $0 ? model.key : nil) }))
                            .padding(.leading)
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
        } else if let error {
            Text(error).foregroundStyle(.red)
        }
    }
}

struct PassageSheet: View {
    @EnvironmentObject private var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    let inspection: PassageInspection
    @State private var stale = false

    private func passage(_ source: PassageCatalog.Location) -> AttributedString {
        var selected = AttributedString(source.passage)
        selected.backgroundColor = Color.accentColor.opacity(0.25)
        return AttributedString(source.before) + selected + AttributedString(source.after)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let original = inspection.original, !stale {
                HStack {
                    Text(original.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if original.page > 0 { Text("Page \(original.page)").foregroundStyle(.secondary) }
                }
                ScrollView {
                    Text(passage(original)).font(.body).lineSpacing(4).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 380)
            } else {
                Text("The file changed or is no longer available.").font(.headline)
            }
            HStack {
                if inspection.original != nil && !stale {
                    Button("Show in Finder") {
                        Task {
                            guard let local = store.repository as? LocalChatRepository,
                                  let source = await PassageCatalog(repository: local).inspect(inspection.id, chat: inspection.chat),
                                  store.selectedID == inspection.chat else { stale = true; return }
                            NSWorkspace.shared.activateFileViewerSelecting([source.path])
                        }
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 540)
    }
}
