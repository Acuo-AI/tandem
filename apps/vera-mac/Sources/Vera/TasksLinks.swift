import SwiftUI

enum TasksLinks {
    static let openInTasks = "Open in Tasks"

    static func label(_ title: String?) -> String {
        let named = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return named.isEmpty ? openInTasks : openInTasks + ", " + named
    }

    static func listed(_ id: UUID, references: [NativeTaskReference], removed: Set<UUID>) -> Bool {
        !removed.contains(id) && references.contains { $0.id == id && TasksList.included($0) }
    }

    static func cardTarget(_ cardID: String, references: [NativeTaskReference], removed: Set<UUID>) -> UUID? {
        guard let id = UUID(uuidString: cardID), listed(id, references: references, removed: removed) else { return nil }
        return id
    }

    static func cardOpens(_ cardID: String, link: TasksCardLink?, hidden: Bool) -> UUID? {
        hidden ? nil : link?.target(cardID)
    }

    static func shown(_ target: UUID?, hidden: Bool) -> UUID? {
        hidden ? nil : target
    }

    static func deliveredTarget(_ message: Message, references: [NativeTaskReference], removed: Set<UUID>) -> UUID? {
        guard message.role == .assistant, message.contentType == .deliveredLine || message.contentType == .deliveredResult,
              let delivery = message.delivery,
              delivery.kind == NativeDeliveredMessage.result || delivery.kind == NativeDeliveredMessage.line,
              let id = UUID(uuidString: delivery.referenceID),
              !message.displayBlocks.contains(where: { TasksMarksStore.showsCard($0, id: id) }),
              listed(id, references: references, removed: removed) else { return nil }
        return id
    }
}

struct TasksLinksHiddenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var tasksLinksHidden: Bool {
        get { self[TasksLinksHiddenKey.self] }
        set { self[TasksLinksHiddenKey.self] = newValue }
    }
}

struct TasksCardLink {
    let target: (String) -> UUID?
    let open: (UUID) -> Void
}

extension ChatStore {
    func openInTasks(_ id: UUID?) {
        closeTaskChat()
        tasksTab = .all
        selectedSuggestionID = nil
        section = .tasks
        selectedTaskID = id
    }

    func tasksTarget(card cardID: String) -> UUID? {
        TasksLinks.cardTarget(cardID, references: nativeTaskReferences, removed: taskRowsCache.marks.removed)
    }

    func tasksTarget(delivered message: Message) -> UUID? {
        TasksLinks.deliveredTarget(message, references: nativeTaskReferences, removed: taskRowsCache.marks.removed)
    }

    var tasksCardLink: TasksCardLink {
        TasksCardLink(target: { [weak self] in self?.tasksTarget(card: $0) }, open: { [weak self] in self?.openInTasks($0) })
    }

    func tasksCardLink(companionConversation: Bool) -> TasksCardLink? {
        companionConversation ? nil : tasksCardLink
    }
}

struct TasksQuietLink: View {
    let title: String
    var label: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: TasksMainLook.metaSize, weight: .medium))
                .foregroundStyle(Theme.sage)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(label ?? title)
        .accessibilityLabel(label ?? title)
    }
}
