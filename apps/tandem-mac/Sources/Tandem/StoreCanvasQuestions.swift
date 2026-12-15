import Foundation

struct NativeCanvasReply {
    var waiting: String?
    var inChat: Bool?

    static let placement = "Write the piece directly in the chat reply because the person explicitly specified that destination, without a separate document or Canvas."

    static func writing(_ item: Artifact, revisingDocument: Bool) -> Bool {
        if revisingDocument { return true }
        switch item.type {
        case .markdown, .html, .unknown: return true
        case .code: return ["text", "plaintext", "txt", "html"].contains(item.language.lowercased())
        case .svg, .mermaid: return false
        }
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
        if declined && snapshot.activities.allSatisfy({ NativeToolActivityText.isDeclined($0) }) {
            return NativeDocumentWorker.declinedMessage
        }
        guard NativeCanvasReply.hasOpening(snapshot.content) else { return snapshot.content }
        let opened = Artifact.opened(snapshot.content)
        let parts = Artifact.parse(opened)
        let revision = revising.flatMap { try? artifactRepository?.artifact($0) }?.kind == .document
        let writing = parts.artifacts.contains { NativeCanvasReply.writing($0, revisingDocument: revision) }
        if writing && !declined && !answered && pending.inChat == nil {
            pending.inChat = !said.isEmpty && turn.companionEvent == nil
                ? (try? await authorizer.confirms(said: said, action: NativeCanvasReply.placement, earlier: nil)) == true : false
            try await ensureTurnCurrent(turn)
        }
        if !declined && !answered && !askFirst && pending.inChat != true, case .act = canvasDecision(turn, said: said).decision { return opened }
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
        var status: String?
        let declined = execution.declinedDocument
        for item in parts.artifacts {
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
            let outcome = canvasDecision(turn, said: said)
            if outcome.decision == .handOff {
                status = NativeDocumentWorker.notAllowedMessage
                continue
            }
            if askFirst || outcome.decision.requiresConfirmation {
                let ok = try await askAboutCanvas(item, turn: turn, spoken: askFirst || outcome.rule != nil, revising: revising)
                try await ensureTurnCurrent(turn)
                guard ok else {
                    status = execution.declinedDocument ? NativeDocumentWorker.declinedMessage : "The document wasn't saved."
                    continue
                }
                guard canvasDecision(turn, said: said).decision != .handOff else {
                    status = NativeDocumentWorker.notAllowedMessage
                    continue
                }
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
            message.text = inline.joined(separator: "\n\n")
            message.ask = nil
        } else {
            (message.text, message.ask) = TandemAsk.parse(parts.clean)
        }
        message.artifacts = allowed
        conversations[location.conversation].messages[location.reply] = message
        if let latest = allowed.last { openArtifact(latest) }
    }

    func askAboutCanvas(_ item: Artifact, turn: NativeConversationTurn, spoken: Bool, revising: String?) async throws -> Bool {
        let arguments: [String: NativeJSONValue] = ["worker_type": .string("document"), "title": .string(item.title),
            "objective": .string(item.title), NativeTaskTools.placeKey: .string(NativeTaskTools.asDocument)]
        let activity = NativeToolActivity(id: UUID().uuidString, toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName,
                                          title: NativeTaskTools.title, round: 1, request: try NativeToolLoop.serializedResult(.object(arguments)),
                                          result: nil, state: .pending, confirmationRequired: true)
        let words = NativeTaskTools.summary(arguments) ?? item.title
        let subject = NativeCardSubject(action: .documents, toolID: NativeTaskTools.toolID, toolTitle: NativeActionClass.documents.title,
                                        phrase: words.prefix(1).lowercased() + words.dropFirst())
        return await awaitTurnConfirmation(activity, turn: turn, subject: spoken ? NativeSpokenAskCard.subject(subject) : subject,
                                           start: NativeDocumentHoldStart(canvas: item, revising: revising))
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
        if !message.artifacts.contains(item) { message.artifacts.append(item) }
        do {
            try repository.saveMessage(message, conversationID: hold.conversationID, ordinal: index)
        } catch {
            chatConfigurationError = "The document couldn't be saved."
            return false
        }
        if let i = conversations.firstIndex(where: { $0.id == hold.conversationID }),
           let j = conversations[i].messages.firstIndex(where: { $0.id == messageID }) {
            conversations[i].messages[j] = message
        }
        recordCanvasArtifacts(message.artifacts, conversationID: hold.conversationID, messageID: messageID.uuidString,
                              sources: message.sources, revising: hold.start?.revising)
        _ = try? holds.settle(id: hold.id)
        if selectedID == hold.conversationID { openArtifact(item) }
        return true
    }
}
