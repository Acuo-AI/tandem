import SwiftUI

struct TasksChatTarget: Equatable {
    let taskID: UUID
    let conversationID: String
    let messageID: UUID?
}

struct TasksReply: Equatable {
    let text: String
    let quote: PendingReply?
}

enum TasksChat {
    static let openTitle = "Open chat"
    static let backTitle = "Back"
    static let backLabel = "Back to the details"
    static let replyTitle = "Reply"
    static let sendLabel = "Send reply"
    static let sendFailed = "That couldn't be sent. Try again."

    static func target(_ reference: NativeTaskReference, conversations: [Conversation]) -> TasksChatTarget? {
        let origin = reference.origin
        guard let conversation = conversations.first(where: { $0.id == origin.conversationID }) else { return nil }
        let owner = OngoingWork.owningMessageID(taskID: reference.id.uuidString, fallback: origin.assistantMessageID, in: conversation.messages)
        return TasksChatTarget(taskID: reference.id, conversationID: conversation.id, messageID: owner)
    }

    static func showing(_ open: TasksChatTarget?, selected: UUID?) -> TasksChatTarget? {
        guard let open, open.taskID == selected else { return nil }
        return open
    }

    static func message(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func canSend(_ text: String) -> Bool { message(text) != nil }

    static func quote(_ title: String, card: Message?) -> String {
        let source = card.map(MessageReplyQuote.source) ?? ""
        return source.isEmpty ? MessageReplyQuote.cut(title) : source
    }

    static func reply(_ text: String, title: String, target: TasksChatTarget, card: Message?) -> TasksReply? {
        guard let message = Self.message(text) else { return nil }
        let pending = target.messageID.map { PendingReply(messageID: $0, quote: Self.quote(title, card: card)) }
        return TasksReply(text: message, quote: pending)
    }
}

extension ChatStore {
    func taskChatTarget(_ row: TasksRow) -> TasksChatTarget? {
        TasksChat.target(row.reference, conversations: conversations)
    }

    var shownTaskChat: TasksChatTarget? {
        TasksChat.showing(taskRowsCache.chat, selected: selectedTaskID)
    }

    @discardableResult
    func openTaskChat(_ row: TasksRow, toCard: Bool = true) -> Bool {
        loadMessagesIfNeeded(row.reference.origin.conversationID)
        guard let target = taskChatTarget(row) else { return false }
        if selectedID != target.conversationID {
            if let current = selectedID {
                if draft.isEmpty { drafts.removeValue(forKey: current) } else { drafts[current] = draft }
            }
            selectedID = target.conversationID
            draft = drafts[target.conversationID] ?? ""
        }
        pendingScrollMessageID = toCard ? target.messageID : nil
        objectWillChange.send()
        taskRowsCache.chat = target
        return true
    }

    func closeTaskChat() {
        guard taskRowsCache.chat != nil else { return }
        objectWillChange.send()
        taskRowsCache.chat = nil
    }

    @discardableResult
    func replyToTask(_ row: TasksRow, text: String) -> Bool {
        loadMessagesIfNeeded(row.reference.origin.conversationID)
        guard let target = taskChatTarget(row) else { return false }
        let card = target.messageID.flatMap { id in
            conversations.first { $0.id == target.conversationID }?.messages.first { $0.id == id }
        }
        guard let reply = TasksChat.reply(text, title: row.title, target: target, card: card),
              sendText(reply.text, conversationID: target.conversationID, fromComposer: true, reply: reply.quote) else { return false }
        return openTaskChat(row, toCard: false)
    }
}

struct TasksChatPane: View {
    @EnvironmentObject var store: ChatStore
    let target: TasksChatTarget
    var column: AnyView? = nil
    let onBack: () -> Void

    private var title: String? {
        guard !store.isVeraThread(target.conversationID) else { return nil }
        return store.conversations.first { $0.id == target.conversationID }?.title
    }

    var body: some View {
        VStack(spacing: 0) {
            TasksChatBar(title: title, onBack: onBack)
            if let column { column } else { ChatPane(companion: false) }
        }
        .environment(\.tasksLinksHidden, true)
        .background(Theme.conversationBackground)
    }
}

struct TasksChatBar: View {
    @Environment(\.conversationSidebar) private var sidebar
    let title: String?
    let onBack: () -> Void

    private var leadingClearance: CGFloat {
        guard let sidebar else { return 0 }
        return WindowStripMetrics.titleClearance(sidebarWide: !sidebar.collapsed, fullScreen: sidebar.fullScreen)
    }

    var body: some View {
        HStack(alignment: .top, spacing: ConversationTopBarMetrics.gap) {
            Color.clear.frame(width: max(0, leadingClearance - ConversationTopBarMetrics.edge), height: ConversationTopBarMetrics.height)
            VStack(alignment: .leading, spacing: 4) {
                TasksBackButton(label: TasksChat.backLabel, action: onBack)
                if let title {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.warmTextPrimary)
                        .lineLimit(1).truncationMode(.tail)
                        .padding(.horizontal, 8)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ConversationTopBarMetrics.edge)
        .padding(.top, ConversationTopBarMetrics.top)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.conversationBackground)
    }
}

struct TasksReplyBox: View {
    @Environment(\.renderSafe) private var renderSafe
    let onSend: (String) -> Bool
    @State private var text = ""
    @State private var failed = false

    private typealias Look = TasksMainLook

    private var canSend: Bool { TasksChat.canSend(text) }

    private func send() {
        guard canSend else { return }
        if onSend(text) {
            text = ""
            failed = false
        } else {
            failed = true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if failed { TasksProblemLine(line: TasksChat.sendFailed) }
            HStack(alignment: .bottom, spacing: 8) {
                field
                Button(action: send) {
                    ComposerControlGlyph(kind: .send(active: canSend, generating: false))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help(TasksChat.sendLabel)
                .accessibilityLabel(TasksChat.sendLabel)
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: ConversationMetrics.composerRadius, style: .continuous).fill(Theme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: ConversationMetrics.composerRadius, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
        }
        .frame(maxWidth: Look.maxWidth, alignment: .leading)
        .padding(.horizontal, Look.horizontal)
        .padding(.top, 6)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder private var field: some View {
        if renderSafe {
            Text(TasksChat.replyTitle)
                .font(.system(size: ConversationMetrics.bodySize))
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: ComposerControlGlyph.sendSize, alignment: .leading)
        } else {
            TextField(TasksChat.replyTitle, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: ConversationMetrics.bodySize))
                .foregroundStyle(Theme.warmTextPrimary)
                .lineLimit(1...6)
                .padding(.vertical, 6)
                .frame(minHeight: ComposerControlGlyph.sendSize)
                .accessibilityLabel(TasksChat.replyTitle)
                .onSubmit(send)
                .onChange(of: text) { failed = false }
        }
    }
}

struct TasksBackButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                InterfaceIconView(icon: .back, size: InterfaceIconSize.small)
                Text(TasksChat.backTitle).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(label)
        .accessibilityLabel(label)
        .frame(minHeight: ConversationTopBarMetrics.height, alignment: .leading)
    }
}
