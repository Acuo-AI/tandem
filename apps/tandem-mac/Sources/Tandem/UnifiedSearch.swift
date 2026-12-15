import Foundation
import MarkdownUI

actor UnifiedSearch {
    enum Scope: String, CaseIterable {
        case all = "All", chats = "Chats", companion = "Companion", documents = "Documents"
    }

    enum Kind: String, CaseIterable {
        case projects = "Projects", chats = "Chats", messages = "Messages", companion = "Companion", documents = "Documents"
    }

    enum Target: Hashable {
        case project(String)
        case chat(String)
        case message(String, UUID)
        case document(String)
    }

    struct Row: Identifiable {
        let id: Target
        let kind: Kind
        let title: String
        var detail: String?
    }

    struct Results {
        var rows: [Row] = []
        var incomplete = false
    }

    struct Source {
        let conversations: [Conversation]
        let companionID: String?
        let companionTitle: String
        let projects: [ProjectRecord]
        let documents: [ArtifactRecord]
        let runs: Set<String>
        let repository: (any ChatRepository)?

        @MainActor init(_ store: ChatStore) {
            conversations = store.conversations
            companionID = store.companionThreadID
            companionTitle = store.companion.threadTitle
            projects = store.projects
            documents = store.artifactRecords
            runs = store.scheduleRunReferences
            repository = store.repository
        }
    }

    private struct Transcript {
        let conversation: Conversation
        let runs: Set<String>
        let companion: Bool
        let lines: [(UUID, String)]
    }

    private var cache: [String: Transcript] = [:]

    private func lines(_ conversation: Conversation, in source: Source) throws -> [(UUID, String)] {
        let companion = conversation.id == source.companionID
        let runs = conversation.originType == ChatStore.scheduleOriginType ? source.runs : []
        if let saved = cache[conversation.id], saved.conversation == conversation, saved.runs == runs, saved.companion == companion {
            return saved.lines
        }
        var messages = conversation.messages
        if messages.isEmpty, conversation.isPersisted, let repository = source.repository {
            messages = try repository.messages(conversationID: conversation.id)
        }
        var lines: [(UUID, String)] = []
        for message in messages.reversed() {
            try Task.checkCancellation()
            guard TranscriptVisibility.shows(message, in: conversation),
                  !ScheduledRunLines.folded(message, runs: runs),
                  !companion || NativeTaskTranscript.showsCompanionMessage(message, awaitingDecision: false) else { continue }
            let text = Self.visibleText(message)
            if !text.isEmpty { lines.append((message.id, text)) }
        }
        cache[conversation.id] = Transcript(conversation: conversation, runs: runs, companion: companion, lines: lines)
        return lines
    }

    static func visibleText(_ message: Message) -> String {
        guard message.role == .assistant else { return message.text }
        func prose(_ text: String) -> String {
            let formatted = MarkdownRepair.apply(SourceFormatter.apply(text))
            return MarkdownContent(formatted).renderPlainText()
        }
        func chart(_ spec: ChartSpec) -> [String] {
            var fields = [spec.title]
            for series in spec.series {
                if spec.series.count > 1 { fields.append(series.name) }
                fields.append(contentsOf: series.points.map(\.x))
            }
            return fields
        }
        func stats(_ cards: [StatCard]) -> [String] {
            cards.flatMap { [$0.value, $0.label, $0.sub].compactMap { $0 } }
        }
        var fields: [String] = []
        if let card = message.pulse {
            fields.append(card.title)
            for block in pulseBlocks(PulseMarkers.stripSourcesSection(card.body), images: card.inlineImages) {
                switch block {
                case .paragraph(_, let text, _): fields.append(prose(text))
                case .image(let image): fields.append(image.caption)
                case .chart(_, let spec): fields += chart(spec)
                case .stats(_, let cards): fields += stats(cards)
                }
            }
        } else {
            if let document = NativeTaskDelivery.onlyDocument(message) {
                fields.append(document.title)
            } else {
                let shown = AssistantBody.shownText(message)
                if TandemBlocks.hasBlocks(shown) {
                    for block in TandemBlocks.segments(shown) {
                        switch block {
                        case .prose(_, let text): fields.append(prose(text))
                        case .chart(_, let spec): fields += chart(spec)
                        case .stats(_, let cards): fields += stats(cards)
                        }
                    }
                } else {
                    fields.append(prose(shown))
                }
            }
            if let ask = message.ask {
                fields.append(ask.question)
                if message.answered {
                    if let answer = message.answerText { fields.append(answer) }
                } else {
                    for option in ask.options { fields += [option.label, option.description] }
                }
            }
            fields += message.artifacts.map(ArtifactChip.displayTitle)
        }
        return fields.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func range(of text: String, in value: String) -> Range<String.Index>? {
        value.range(of: text, options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func excerpt(_ value: String, at match: Range<String.Index>) -> String {
        var start = value.index(match.lowerBound, offsetBy: -40, limitedBy: value.startIndex) ?? value.startIndex
        var end = value.index(match.upperBound, offsetBy: 72, limitedBy: value.endIndex) ?? value.endIndex
        if start != value.startIndex, let space = value[start..<match.lowerBound].firstIndex(where: \.isWhitespace) {
            start = value.index(after: space)
        }
        if end != value.endIndex, let space = value[match.upperBound..<end].lastIndex(where: \.isWhitespace) {
            end = space
        }
        let line = value[start..<end].split(whereSeparator: \.isNewline).joined(separator: " ")
        return (start == value.startIndex ? "" : "…") + line + (end == value.endIndex ? "" : "…")
    }

    func results(_ source: Source, text: String, scope: Scope) throws -> Results {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return Results() }
        func matches(_ value: String) -> Bool { Self.range(of: query, in: value) != nil }
        var groups: [Kind: [Row]] = [:]
        var incomplete = false
        let chats = scope == .all || scope == .chats
        let companion = scope == .all || scope == .companion
        var projectNames: [String: String] = [:]
        if chats {
            for project in source.projects {
                projectNames[project.id] = project.name
                if matches(project.name) {
                    groups[.projects, default: []].append(Row(id: .project(project.id), kind: .projects, title: project.name))
                }
            }
        }
        var titles: [String: String] = [:]
        for chat in source.conversations.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            try Task.checkCancellation()
            guard titles[chat.id] == nil else { continue }
            let isCompanion = source.companionID == chat.id
            let title = isCompanion ? source.companionTitle : chat.title
            titles[chat.id] = title
            guard isCompanion ? companion : chats else { continue }
            let project = chat.projectID.flatMap { projectNames[$0] }
            if !isCompanion, chat.isPersisted || !chat.messages.isEmpty || project != nil,
               matches(title) || project.map(matches) == true {
                groups[.chats, default: []].append(Row(id: .chat(chat.id), kind: .chats, title: title, detail: project))
            }
            let kind: Kind = isCompanion ? .companion : .messages
            do {
                for (id, body) in try lines(chat, in: source) {
                    try Task.checkCancellation()
                    if let match = Self.range(of: query, in: body) {
                        groups[kind, default: []].append(Row(id: .message(chat.id, id), kind: kind,
                                                            title: Self.excerpt(body, at: match), detail: isCompanion ? nil : title))
                    }
                }
            } catch {
                try Task.checkCancellation()
                incomplete = true
            }
        }
        cache = cache.filter { titles[$0.key] != nil }
        if scope == .all || scope == .documents {
            for document in source.documents where document.kind == .document && matches(document.title) {
                let origin = document.conversationID.flatMap { titles[$0] }
                groups[.documents, default: []].append(Row(id: .document(document.id), kind: .documents, title: document.title, detail: origin))
            }
        }
        return Results(rows: Kind.allCases.flatMap { groups[$0] ?? [] }, incomplete: incomplete)
    }

    static func next(in rows: [Row], selected: Target?, offset: Int) -> Target? {
        guard let current = rows.firstIndex(where: { $0.id == selected }) else { return rows.first?.id }
        return rows[max(0, min(rows.count - 1, current + offset))].id
    }
}

extension ChatStore {
    func openSearchResult(_ target: UnifiedSearch.Target, from pane: UUID, document: (String) -> Void) -> Bool {
        switch target {
        case .project(let id):
            guard project(id) != nil else { return false }
            section = .projects
        case .document(let id):
            guard artifactRecords.contains(where: { $0.id == id && $0.kind == .document }) else { return false }
            document(id)
            section = .artifacts
        case .chat(let id), .message(let id, _):
            guard conversations.contains(where: { $0.id == id }) else { return false }
            if case .message(_, let messageID) = target {
                loadMessagesIfNeeded(id)
                guard let conversation = conversations.first(where: { $0.id == id }),
                      transcriptMessages(conversation).contains(where: { $0.id == messageID }) else { return false }
            }
            if openWorkDocument?.pane == pane, openWorkDocument?.conversationID == id { closeWorkDocument() }
            select(id)
            if case .message(_, let messageID) = target {
                pendingTaskReveal = nil
                pendingScrollMessageID = nil
                pendingHighlightMessageID = messageID
                ownReveal(pane)
            }
        }
        return true
    }
}
