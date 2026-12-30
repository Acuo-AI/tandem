import Foundation

struct NativeCanvasReply {
    var waiting: String?
    var inChat: Bool?
    var retainedInline: String?
    var savedDrafts: [Int: Artifact] = [:]

    func alreadySaved(_ item: Artifact, at index: Int) -> Bool {
        guard let saved = savedDrafts[index] else { return false }
        return saved.id == item.id && saved.title == item.title && saved.content.utf8.elementsEqual(item.content.utf8)
    }

    static let placement = "Write the piece directly in the chat reply because the person explicitly specified that destination, without a separate document or Canvas."

    static func writing(_ item: Artifact, revisingDocument: Bool) -> Bool {
        if revisingDocument { return true }
        switch item.type {
        case .markdown, .html, .unknown: return true
        case .code: return ["text", "plaintext", "txt", "html"].contains(item.language.lowercased())
        case .svg, .mermaid: return false
        }
    }

    static func openingInProgress(_ text: String) -> Bool {
        guard let last = text.last, last == ":" || ReplyMarker.artifactName.contains(last),
              text.suffix(ReplyMarker.artifactName.count + 1).contains(where: { $0 == ":" || $0 == "\u{60}" || $0 == "~" || $0.isWhitespace }) else { return false }
        let tail = text[(text.lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex)...].trimmingCharacters(in: .whitespaces)
        guard let first = tail.first, first == ":" || first == "\u{60}" || first == "~" else { return false }
        let marker = tail.prefix { $0 == first }
        guard marker.count >= 3 else { return false }
        let partial = tail.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        return (first == ":" || !partial.isEmpty) && partial != ReplyMarker.artifactName && ReplyMarker.artifactName.hasPrefix(partial)
    }

    static func hasOpening(_ text: String) -> Bool {
        text.contains(ReplyMarker.artifactName) &&
            text.range(of: "(?m)^(?::::|\\h*(?:\u{60}{3,}|~{3,})\\h*)\(ReplyMarker.artifactName)", options: .regularExpression) != nil
    }
}

extension ChatStore {
    func canvasDecision(_ turn: NativeConversationTurn, said: String) -> NativeSpokenAskOutcome {
        nativeRuleSource.resolver(for: turn.conversationID, requestText: said)
            .decideUnderSpokenAsk(NativeCompanionWorker.documentQuery, honoringLimitedUse: false)
    }

    func canvasStream(_ snapshot: NativeToolTurnSnapshot, turn: NativeConversationTurn, said: String, authorizer: NativeRequestAuthorizer,
                      askFirst: Bool, answered: Bool, revising: String?, pending: inout NativeCanvasReply) async throws -> String {
        pending.waiting = nil
        let declined = turnExecutions[turn.id]?.declinedDocument == true
        if declined || answered { pending.retainedInline = nil }
        if declined && snapshot.activities.allSatisfy({ NativeToolActivityText.isDeclined($0) }) {
            return NativeDocumentWorker.declinedMessage
        }
        guard NativeCanvasReply.hasOpening(snapshot.content) else {
            if NativeCanvasReply.openingInProgress(snapshot.content) { return "" }
            return snapshot.content
        }
        let opened = Artifact.opened(snapshot.content)
        let parts = Artifact.parse(opened)
        let revision = revising.flatMap { try? artifactRepository?.artifact($0) }?.kind == .document
        let writing = parts.artifacts.contains { NativeCanvasReply.writing($0, revisingDocument: revision) }
        if writing && !declined && !answered && pending.inChat == nil {
            pending.inChat = !said.isEmpty && turn.companionEvent == nil
                ? (try? await authorizer.confirms(said: said, action: NativeCanvasReply.placement, earlier: nil)) == true : false
            try await ensureTurnCurrent(turn)
        }
        let document = revision || (revising == nil && parts.artifacts.contains { NativeReplyDocument.named($0, in: said) != nil })
        if !revision && !declined && !answered && !askFirst && pending.inChat != true, case .act = canvasDecision(turn, said: said).decision {
            if !document { return opened }
            if turn.sharedWindowID == nil && snapshot.activities.isEmpty {
                let rules = nativePreferenceStore?.outputRules() ?? NativeOutputRules()
                let drafts = Artifact.parse(NativeOutputCheck.corrected(opened, rules: rules))
                let documents = drafts.artifacts.compactMap { NativeReplyDocument.named($0, in: said) }
                if !documents.isEmpty && documents.count == drafts.artifacts.count {
                    guard turnOwned(turn), let location = turnLocation(turn) else { throw CancellationError() }
                    for (index, item) in documents.enumerated() where !pending.alreadySaved(item, at: index) {
                        let start = NativeDocumentHoldStart(index: index, canvas: item, asDocument: true)
                        var message = conversations[location.conversation].messages[location.reply]
                        guard saveCanvas(item, start: start, hold: nil, conversationID: turn.conversationID, message: &message, turn: turn)
                        else { return "The document couldn't be saved." }
                        conversations[location.conversation].messages[location.reply].displayBlocks = message.displayBlocks
                        pending.savedDrafts[index] = item
                    }
                    return drafts.clean
                }
            }
        }
        if snapshot.retainsDraft && !declined && !answered && pending.inChat == true {
            let rules = nativePreferenceStore?.outputRules() ?? NativeOutputRules()
            let drafts = Artifact.parse(NativeOutputCheck.corrected(opened, rules: rules)).artifacts
            pending.retainedInline = drafts.filter { NativeCanvasReply.writing($0, revisingDocument: revision) }
                .map(\.content).joined(separator: "\n\n")
        }
        pending.waiting = opened
        return ""
    }

    func finishCanvas(_ pending: NativeCanvasReply, turn: NativeConversationTurn, said: String, askFirst: Bool,
                      answered: Bool, revising: String?) async throws {
        guard let text = pending.waiting, turnOwned(turn), let execution = turnExecutions[turn.id] else { return }
        let rules = nativePreferenceStore?.outputRules() ?? NativeOutputRules()
        let parts = Artifact.parse(NativeOutputCheck.corrected(text, rules: rules))
        let revision = revising.flatMap { try? artifactRepository?.artifact($0) }?.kind == .document
        var allowed: [Artifact] = []
        var inline: [String] = []
        var revisionsByTitle: [String: Set<Data>] = [:]
        var status: String?
        let declined = execution.declinedDocument
        for (index, proposed) in parts.artifacts.enumerated() {
            let document = revision ? proposed : revising == nil ? NativeReplyDocument.named(proposed, in: said) : nil
            var item = document ?? proposed
            guard NativeCanvasReply.writing(item, revisingDocument: revision) else {
                allowed.append(item)
                continue
            }
            if declined || answered {
                status = declined ? NativeDocumentWorker.declinedMessage : "The earlier approval applied only to the document you confirmed."
                continue
            }
            if pending.inChat == true {
                inline.append(item.content)
                continue
            }
            if document != nil, let location = turnLocation(turn) {
                let message = conversations[location.conversation].messages[location.reply]
                if pending.alreadySaved(item, at: index) || (!revision && NativeReplyDocument.started(item, in: message)) { continue }
            }
            var start = NativeDocumentHoldStart(index: document == nil ? allowed.count : index, canvas: item, revising: revising)
            if document != nil {
                start.asDocument = true
                if let revising, let local = repository as? LocalChatRepository {
                    let directory = local.artifactDirectory
                    let (edit, delivered) = try await local.database.read { db in
                        let edit = try NativeDocumentRevision.resolve(db, directory: directory, conversationID: turn.conversationID,
                                                                     reply: turn.assistantMessageID, user: turn.userMessageID,
                                                                     target: revising, proposal: proposed.content)
                        let delivered = try NativeReplyDocument.projectedRevision(db, message: turn.assistantMessageID, target: revising,
                                                                                  title: edit?.title ?? proposed.title,
                                                                                  content: Data((edit?.text ?? proposed.content).utf8))
                        return (edit, delivered)
                    }
                    try await ensureTurnCurrent(turn)
                    if delivered { continue }
                    if let edit {
                        if edit.unclear {
                            status = NativeDocumentRevision.clarify
                            continue
                        }
                        item.content = edit.text
                        item.title = edit.title
                        start.canvas = item
                        start.revisionBase = edit.base.id
                    }
                }
                if revision, !revisionsByTitle[item.title, default: []].insert(Data(item.content.utf8)).inserted { continue }
            }
            let outcome = canvasDecision(turn, said: said)
            if outcome.decision == .handOff {
                status = NativeDocumentWorker.notAllowedMessage
                continue
            }
            var approval: NativeDocumentHold?
            if askFirst || outcome.decision.requiresConfirmation {
                let ok = try await askAboutCanvas(item, turn: turn, spoken: askFirst || outcome.rule != nil,
                                                  start: start)
                try await ensureTurnCurrent(turn)
                guard ok else {
                    status = execution.declinedDocument && parts.artifacts.count == 1 ? NativeDocumentWorker.declinedMessage : "The document wasn't saved."
                    continue
                }
                guard let location = turnLocation(turn) else { throw CancellationError() }
                let message = conversations[location.conversation].messages[location.reply]
                guard let hold = owedDocumentHold(message.id), hold.start?.canvas == item else {
                    status = "The document couldn't be saved."
                    break
                }
                guard canvasDecision(turn, said: said).decision != .handOff else {
                    _ = try? documentHoldStore?.settle(id: hold.id)
                    status = NativeDocumentWorker.notAllowedMessage
                    continue
                }
                approval = hold
            }
            if document != nil || approval != nil {
                guard turnOwned(turn), let location = turnLocation(turn) else { throw CancellationError() }
                var message = conversations[location.conversation].messages[location.reply]
                guard saveCanvas(item, start: start, hold: approval, conversationID: turn.conversationID, message: &message, turn: turn) else {
                    status = "The document couldn't be saved."
                    break
                }
                execution.written = nil
                if document != nil {
                    conversations[location.conversation].messages[location.reply].displayBlocks = message.displayBlocks
                    continue
                }
                conversations[location.conversation].messages[location.reply].artifacts = allowed + [item]
                if selectedID == turn.conversationID { openArtifact(item) }
            }
            allowed.append(item)
        }
        guard turnOwned(turn), let location = turnLocation(turn) else { throw CancellationError() }
        execution.written = nil
        var message = conversations[location.conversation].messages[location.reply]
        if let status {
            message.text = status
            message.ask = nil
        } else if !inline.isEmpty {
            if pending.retainedInline != nil && !parts.clean.isEmpty { inline.append(parts.clean) }
            message.text = inline.joined(separator: "\n\n")
            message.ask = nil
        } else {
            (message.text, message.ask) = TandemAsk.parse(parts.clean)
        }
        message.artifacts = allowed
        conversations[location.conversation].messages[location.reply] = message
        if let latest = allowed.last { openArtifact(latest) }
    }

    func askAboutCanvas(_ item: Artifact, turn: NativeConversationTurn, spoken: Bool, start: NativeDocumentHoldStart) async throws -> Bool {
        await awaitTurnCheckpoint(turn)
        guard turnOwned(turn), let position = turnLocation(turn), let turnRepository else { throw CancellationError() }
        let screened = conversations[position.conversation].messages[position.reply]
        try await Task.detached(priority: .userInitiated) {
            try turnRepository.checkpointTurn(turn, message: screened, ordinal: position.reply)
        }.value
        let arguments: [String: NativeJSONValue] = ["worker_type": .string("document"), "title": .string(item.title),
            "objective": .string(item.title), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
        let activity = NativeToolActivity(id: UUID().uuidString, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName,
                                          title: NativeTaskTools.title, round: 1, request: try NativeToolLoop.serializedResult(.object(arguments)),
                                          result: nil, state: .pending, confirmationRequired: true)
        let words = NativeTaskTools.summary(arguments) ?? item.title
        let subject = NativeCardSubject(action: .documents, toolID: NativeTaskTools.toolID, toolTitle: NativeActionClass.documents.title,
                                        phrase: words.prefix(1).lowercased() + words.dropFirst())
        return await awaitTurnConfirmation(activity, turn: turn, subject: spoken ? NativeSpokenAskCard.subject(subject) : subject,
                                           start: start)
    }

    private func saveCanvas(_ item: Artifact, start: NativeDocumentHoldStart, hold: NativeDocumentHold?, conversationID: String,
                            message: inout Message, restoring ordinal: Int? = nil, turn: NativeConversationTurn? = nil) -> Bool {
        guard let local = repository as? LocalChatRepository, start.canvas == item else { return false }
        if let hold {
            guard hold.start == start, hold.owed, hold.state == .allowed, hold.messageID == message.id.uuidString,
                  hold.conversationID == conversationID else { return false }
        }
        let target = start.revising
        let origin = artifactOriginTitle(conversationID: conversationID)
        let source = start.asDocument == true ? NativeReplyDocument.prefix + "\(message.id.uuidString):\(start.index ?? 0)"
            : "canvas:\(message.id.uuidString):\(start.index ?? 0):\(item.id)"
        do {
            let document = try start.asDocument ?? target.map { try local.artifact($0)?.kind == .document } ?? false
            let directory = local.artifactDirectory
            let current = message
            let blocks = try local.database.write { db -> [NativeDisplayBlock]? in
                if let turn {
                    guard let running = try LocalChatRepository.readTurn(turn.id, db: db), running.state == .running,
                          running.attempt == turn.attempt, running.assistantMessageID == current.id else { throw CancellationError() }
                }
                if let hold, try !NativeDocumentHoldStore.settle(id: hold.id, db: db) { throw NativeRuleRecordError.notFound }
                if let ordinal {
                    try LocalChatRepository.saveMessage(current, conversationID: conversationID, ordinal: ordinal, db: db)
                }
                var draft = Self.canvasArtifactDraft(item, sourceKey: source, conversationID: conversationID, originTitle: origin,
                                                     messageID: current.id.uuidString, asDocument: document, sources: current.sources)
                if target != nil { draft.askedAt = try LocalChatRepository.revisionAsked(db, messageID: current.id.uuidString) }
                if start.asDocument == true {
                    return try LocalChatRepository.saveReplyDocument(db, directory: directory, draft: draft, revising: target,
                                                                      messageID: current.id, base: start.revisionBase)
                }
                _ = try LocalChatRepository.recordArtifact(db, directory: directory, draft: draft, revising: target)
                return nil
            }
            reloadArtifacts()
            if let blocks {
                message.displayBlocks = blocks
                if selectedID == conversationID, let block = blocks.first(where: { $0.id == "artifact:" + source }),
                   case .artifact(let saved) = block { openWorkDocument(saved) }
            }
            return true
        } catch {
            chatConfigurationError = "The document couldn't be saved."
            return false
        }
    }

    func releaseHeldCanvas(_ item: Artifact, hold: NativeDocumentHold, messageID: UUID) -> Bool {
        guard let holds = documentHoldStore, let current = try? holds.hold(id: hold.id), current.owed, current.state == .allowed,
              current.messageID == messageID.uuidString, current.start?.canvas == item,
              !turnExecutions.values.contains(where: { $0.record.assistantMessageID == messageID }),
              let repository, let saved = try? repository.messages(conversationID: hold.conversationID),
              let index = saved.firstIndex(where: { $0.id == messageID }) else { return false }
        let resolver = nativeRuleSource.resolver(for: hold.conversationID, requestText: "")
        if resolver.decideUnderSpokenAsk(NativeCompanionWorker.documentQuery, honoringLimitedUse: false).decision == .handOff {
            _ = try? holds.settle(id: hold.id)
            chatConfigurationError = NativeDocumentWorker.notAllowedMessage
            return false
        }
        var message = saved[index]
        message.failure = nil
        message.state = .complete
        guard let start = current.start else { return false }
        if start.asDocument != true && !message.artifacts.contains(item) { message.artifacts.append(item) }
        guard saveCanvas(item, start: start, hold: current, conversationID: hold.conversationID, message: &message, restoring: index) else { return false }
        if let i = conversations.firstIndex(where: { $0.id == hold.conversationID }),
           let j = conversations[i].messages.firstIndex(where: { $0.id == messageID }) {
            conversations[i].messages[j] = message
        }
        if start.asDocument != true && selectedID == hold.conversationID { openArtifact(item) }
        return true
    }
}
