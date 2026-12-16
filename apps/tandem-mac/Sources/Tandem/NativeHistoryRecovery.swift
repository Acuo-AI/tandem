import GRDB
import SwiftUI

struct NativeHistoryFit: Sendable {
    let history: [NativeChatMessage]
    let budget: NativeChatBudget
    var missing: [UUID] = []

    static let tooLarge = "The request and required messages don't fit. Use a larger context or shorten the request, then try again."

    static func prepare(_ messages: [NativeChatMessage], required: Set<UUID>, rules: Int,
                        measure: ([NativeChatMessage]) -> NativeChatBudget) throws -> Self {
        let initial = measure(messages)
        let ids = Set(messages.compactMap(\.historyID))
        guard required.isSubset(of: ids) else { throw NativeChatClient.ClientError.server(tooLarge) }
        guard let room = initial.room, initial.over else { return Self(history: messages, budget: initial) }
        var omitted: [UUID] = []
        var kept: [NativeChatMessage] = []
        var cost = initial.used
        let latest = NativePreferenceBeside.latestRequest(messages) ?? 0
        var index = 0
        while index < latest && cost > room {
            let item = messages[index]
            if item.role == "system" {
                kept.append(item)
                index += 1
                continue
            }
            var end = index + 1
            while end < latest && messages[end].role != "user" && messages[end].role != "system" { end += 1 }
            let exchange = messages[index..<end]
            if let id = item.historyID, required.contains(id) {
                kept += exchange
            } else {
                if let id = item.historyID { omitted.append(id) }
                cost -= exchange.reduce(0) { $0 + NativeChatBudget.cost($1) }
            }
            index = end
        }
        kept += messages[index...]
        let final = measure(kept)
        guard !final.over else {
            throw NativeChatClient.ClientError.server(rules > 0 && required.isEmpty ? NativeRulePrompt.tooLargeMessage : tooLarge)
        }
        return Self(history: kept, budget: final, missing: omitted)
    }
}

struct NativeHistoryLoss: Equatable, Sendable {
    let first: UUID
    let last: UUID
    var reviewed: Bool

    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE chat_history_loss(
                conversation_id TEXT PRIMARY KEY NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                first_message TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
                last_message TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
                reviewed INTEGER NOT NULL
            )
            """)
    }
}

extension LocalChatRepository {
    func historyLosses() throws -> [String: NativeHistoryLoss] {
        try database.read { db in
            guard try db.tableExists("chat_history_loss") else { return [:] }
            let rows = try Row.fetchAll(db, sql: """
                SELECT l.* FROM chat_history_loss l
                JOIN messages f ON f.id = l.first_message AND f.conversation_id = l.conversation_id
                JOIN messages t ON t.id = l.last_message AND t.conversation_id = l.conversation_id
                """)
            var losses: [String: NativeHistoryLoss] = [:]
            for row in rows {
                guard let first = UUID(uuidString: row["first_message"]), let last = UUID(uuidString: row["last_message"]) else { continue }
                losses[row["conversation_id"]] = NativeHistoryLoss(first: first, last: last, reviewed: row["reviewed"])
            }
            return losses
        }
    }

    func recordHistoryLoss(_ loss: NativeHistoryLoss?, in conversation: String) throws {
        try database.write { db in
            guard let loss else {
                try db.execute(sql: "DELETE FROM chat_history_loss WHERE conversation_id = ?", arguments: [conversation])
                return
            }
            try db.execute(sql: """
                INSERT INTO chat_history_loss(conversation_id, first_message, last_message, reviewed) VALUES (?, ?, ?, ?)
                ON CONFLICT(conversation_id) DO UPDATE SET first_message=excluded.first_message,
                last_message=excluded.last_message, reviewed=excluded.reviewed
                """, arguments: [conversation, loss.first.uuidString, loss.last.uuidString, loss.reviewed])
        }
    }
}

@MainActor
extension ChatStore {
    func reportHistoryFit(_ missing: [UUID], turn: NativeConversationTurn) {
        guard turnOwned(turn), let location = turnLocation(turn) else { return }
        let id = turn.conversationID
        guard let execution = turnExecutions[turn.id] else { return }
        let earlier = historyLosses[id]
        for message in missing where !execution.missingHistory.contains(message) { execution.missingHistory.append(message) }
        if let first = execution.missingHistory.first, let last = execution.missingHistory.last {
            guard earlier?.first != first || earlier?.last != last else { return }
            let messages = conversations[location.conversation].messages
            guard messages.contains(where: { $0.id == first }), messages.contains(where: { $0.id == last }) else { return }
            historyLosses[id] = NativeHistoryLoss(first: first, last: last, reviewed: false)
        } else {
            guard earlier != nil else { return }
            historyLosses[id] = nil
        }
        try? (repository as? LocalChatRepository)?.recordHistoryLoss(historyLosses[id], in: id)
    }

    func reviewHistory(_ id: String) {
        guard var loss = historyLosses[id],
              let conversation = conversations.first(where: { $0.id == id }),
              conversation.messages.contains(where: { $0.id == loss.first }) else { return }
        loss.reviewed = true
        historyLosses[id] = loss
        try? (repository as? LocalChatRepository)?.recordHistoryLoss(loss, in: id)
        pendingHighlightMessageID = loss.first
    }
}

struct HistoryLossRow: View {
    let review: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            InterfaceIconView(icon: .warning, size: InterfaceIconSize.small)
            Text("Some earlier messages didn’t fit in this reply.").fixedSize(horizontal: false, vertical: true)
            Button("Review", action: review).accessibilityLabel("Review earlier messages")
        }
        .font(.system(size: ConversationMetrics.metaSize))
        .foregroundStyle(Theme.textSecondary)
    }
}
