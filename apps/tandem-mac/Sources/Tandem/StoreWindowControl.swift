import AppKit
import ApplicationServices
import CryptoKit

extension ChatStore {
    nonisolated static let guidanceOnly = "For control, choose a model with tool calling in Settings. You can still ask for directions."

    func allowWindowControl(_ id: UUID) {
        guard let sharedWindow, sharedWindow.id == id, sharingIsCurrent(id, in: selectedID), windowControl == nil else { return }
        guard activeCapabilityResolution?.profile.supportsTools == true else {
            attachmentError = Self.guidanceOnly
            return
        }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            attachmentError = WindowInputError.permission.localizedDescription
            return
        }
        attachmentError = nil
        windowControl = WindowControlSession(id)
    }

    func endWindowControl() {
        guard let session = windowControl else { return }
        session.stop()
        windowControl = nil
        for turn in conversationTurns where turn.sharedWindow?.control == session.id && (turn.state == .pending || turn.state == .running) {
            stopAnswer(turn.assistantMessageID, reason: WindowInputError.takeover.localizedDescription)
        }
    }

    func resumeWindowControl(_ turn: NativeConversationTurn, sharing: SharedWindowReference?,
                             confirm: (String) -> NativeEffectObservation) throws -> SharedWindowReference {
        guard let original = turn.sharedWindow, original.control != nil, var sharing, original.source == sharing.source,
              let control = windowControl, control.share == sharing.id, control.active, control.owner == nil,
              sharingIsCurrent(sharing.id, in: turn.conversationID), let local = repository as? LocalChatRepository,
              turn.state == .interrupted || turn.state == .stopped, turnExecutions[turn.id] == nil else {
            throw NativeToolError.failed(Self.resumeControlMessage)
        }
        let ledger = NativeEffectLedgerStore(database: local.database, now: chatEffectClock)
        let earlier = try ledger.records(turnID: turn.id.uuidString)
        guard earlier.allSatisfy({ $0.proposal.toolID == WindowStep.service && $0.state != .admitted }) else {
            throw WindowInputError.unverified
        }
        for action in earlier where WindowStep.pendingCheck(action) {
            let answer = confirm(action.proposal.target ?? "Last step")
            guard answer != .unknown else { throw CancellationError() }
            guard windowControl === control, control.active, sharingIsCurrent(sharing.id, in: turn.conversationID) else {
                throw WindowInputError.takeover
            }
            try ledger.observe(digest: action.digest, answer)
        }
        sharing.guardedActions = (sharing.guardedActions ?? []).union(original.guardedActions ?? [])
        if original.needsPersonalPayment { sharing.personalPayment = true }
        sharing.control = control.id
        return sharing
    }

    nonisolated static let windowContinue = "Paused after the last confirmed step."
    nonisolated static let resumeControlMessage = "Share the same window and allow control to continue."

    static func checkWindowAction(_ label: String) -> NativeEffectObservation {
        let alert = NSAlert()
        alert.messageText = "Did this step finish?"
        alert.informativeText = label
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Already Done")
        alert.addButton(withTitle: "Didn’t Happen")
        switch alert.runModal() {
        case .alertSecondButtonReturn: return .applied(.object(["outcome": .string("Confirmed: " + label)]))
        case .alertThirdButtonReturn: return .absent
        default: return .unknown
        }
    }

    func controlLedger(for turn: NativeConversationTurn) throws -> NativeChatEffectLedger {
        guard let local = repository as? LocalChatRepository, let attempt = turn.attempt else { throw WindowInputError.takeover }
        return NativeChatEffectLedger(ledger: NativeEffectLedgerStore(database: local.database, now: chatEffectClock),
                                      rules: nativeRuleSource, grants: nativeGrantSource, records: nativeRuleRecordStore,
                                      conversationID: turn.conversationID, turnID: turn.id.uuidString,
                                      attempt: attempt.uuidString, userMessageID: turn.userMessageID)
    }

    func runWindowControl(_ session: SharedWindow, turn: NativeConversationTurn, question: String, history: [NativeChatMessage],
                          chat: any NativeChatTransport, vision: VisionBridge?, imageLimit: Int, required: Set<UUID>, openingRules: String?,
                          readRules: @escaping @Sendable () throws -> String?) async throws -> String {
        guard let control = windowControl, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WindowInputError.takeover
        }
        try control.begin(turn)
        defer { control.finish(turn) }
        let ledger = try controlLedger(for: turn)
        let prior = try ledger.ledger.records(turnID: ledger.turnID).filter { $0.proposal.toolID == WindowStep.service }
        guard !prior.contains(where: WindowStep.pendingCheck) else { throw WindowInputError.unverified }
        var completed = prior.compactMap(WindowStep.observed)
        var confirmed = Set<String>()
        for record in prior where record.state == .completed {
            let keys = try JSONDecoder().decode([String: String].self, from: Data(record.proposal.argumentsJSON.utf8))
            confirmed.formUnion(keys.values)
        }
        let stop: @MainActor @Sendable () -> Void = { [weak self, weak control] in
            guard let self, let control, self.windowControl === control else { return }
            self.endWindowControl()
        }
        let current: @MainActor @Sendable () async throws -> Void = { [weak self] in
            try Task.checkCancellation()
            guard let self, self.windowControl === control, control.active, control.owner == turn.assistantMessageID,
                  self.sharedWindow === session, self.sharingIsCurrent(session.id, in: turn.conversationID),
                  await self.turnCurrency(turn) == .current, await self.turnMemoryIsCurrent(turn),
                  self.windowControl === control, control.active else { throw WindowInputError.takeover }
            guard self.activeCapabilityResolution?.profile.supportsTools == true else {
                throw NativeChatClient.ClientError.server(Self.guidanceOnly)
            }
            guard try readRules() == openingRules else { throw NativeChatClient.ClientError.server(NativeRulePrompt.unavailableMessage) }
        }
        var probe = try await control.arm(stop)
        try await current()
        try await control.device.activate(session, probe)
        var lastDispatch: UUID?
        var confirmedEdit = false
        for round in 1...NativeToolLoop.maximumRounds {
            try await current()
            try probe.check()
            guard let pixels = session.current else { throw WindowGuidance.failure }
            let snapshotGuard = probe
            let validate: @MainActor @Sendable () async throws -> Void = {
                _ = try await session.matching(pixels, probe: snapshotGuard, validate: current)
            }
            let plan: @MainActor @Sendable ([NativeChatMessage]) async throws -> WindowStep = { [weak self] input in
                let window = NativeModelContext.shared.reading(session.route.chat).effective
                let rules = openingRules?.utf8.count ?? 0
                let output = NativeTaskConfiguration.outputLimit(session.route.chat.options)
                let fit = try NativeHistoryFit.prepare(input, required: required.union([turn.userMessageID]), rules: rules) {
                    NativeChatBudget.measure($0, schemas: [WindowStep.tool], ruleBytes: rules, window: window, outputTokens: output)
                }
                var calls = [NativeChatToolCall]()
                try await validate()
                for try await snapshot in chat.stream(messages: fit.history, model: session.route.chat.model,
                                                      tools: [WindowStep.tool], validateRequest: validate) {
                    try Task.checkCancellation()
                    guard snapshot.finishReason == nil || ["tool_calls", "stop"].contains(snapshot.finishReason) else { throw WindowStep.invalid }
                    calls = snapshot.toolCalls
                }
                try await validate()
                self?.noteChatBudget(fit.budget, conversationID: turn.conversationID)
                self?.reportHistoryFit(fit.missing, turn: turn)
                return try WindowStep.decode(calls)
            }
            let step: WindowStep
            let observed: SharedWindowPixels
            do {
                step = try await WindowStep.next(frame: pixels.imageURL(), observation: pixels.id, question: question,
                                                 history: history, chat: plan, vision: vision, imageLimit: imageLimit,
                                                 completed: completed, validate: validate)
                observed = try await session.matching(pixels, probe: probe, validate: current)
            } catch let error as NativeChatClient.ClientError where error == WindowGuidance.changed && lastDispatch == pixels.id {
                lastDispatch = nil
                continue
            }
            if step.kind == .done {
                if confirmedEdit { session.finishedRequest(turn.userMessageID) }
                return completed.isEmpty ? "I didn’t change anything." : completed.joined(separator: "\n")
            }
            if step.kind == .ask { return (completed + [step.value ?? ""]).joined(separator: "\n") }
            let prepared = try control.device.prepare(session, step, probe)
            let revisions = ledger.revisions()
            let windowTitle = prepared.windowTitle ?? session.title
            let actions = step.categories(label: prepared.label, question: question, window: windowTitle,
                                          guarded: turn.sharedWindow?.guardedActions ?? [], editField: prepared.editField)
            let resolver = nativeRuleSource.resolver(for: turn.conversationID, requestText: question)
            let personal = turn.sharedWindow?.needsPersonalPayment == true ||
                WindowStep.personalPayment(label: prepared.label, request: question, window: windowTitle)
            guard !(personal && actions.contains(.payments)),
                  let action = actions.first, actions.allSatisfy({ resolver.decision(for: $0) != .handOff }) else {
                throw WindowInputError.protectedField
            }
            let decision = NativeRuleDecision.ask
            let description = step.title(in: session.title, label: prepared.label)
            let detail = step.kind == .type ? step.value ?? "" : session.title
            var activity = NativeToolActivity(id: UUID().uuidString, toolID: WindowStep.service, name: WindowStep.service, title: description,
                                              round: round, request: detail, state: .pending, confirmationRequired: decision == .ask)
            let signature = step.signature(source: session.reference.source, fingerprint: prepared.fingerprint)
            guard !confirmed.contains(signature) else { continue }
            var keys = ["step": NativeJSONValue.string(signature)]
            if let typed = prepared.typedResult {
                keys["typed"] = .string(step.signature(source: session.reference.source, fingerprint: typed))
            }
            let arguments = NativeEffectProposal.canonicalArguments(.object(keys))
            let proposal = NativeEffectProposal(id: UUID().uuidString, taskID: NativeEffectProposal.turnTaskID(ledger.turnID),
                generation: 0, toolID: WindowStep.service, function: WindowStep.service, argumentsJSON: arguments, target: description,
                action: action, rulesRevision: revisions.rules, grantsRevision: revisions.grants,
                conversationID: turn.conversationID, expiresAtMilliseconds: NativeEffectProposal.expiry(from: ledger.ledger.now()),
                idempotencyKey: NativeChatEffects.idempotencyKey(turnID: ledger.turnID, attempt: ledger.attempt, round: round, call: activity.id),
                turnID: ledger.turnID, turnAttempt: ledger.attempt)
            let record = try ledger.ledger.propose(proposal)
            let ticket = NativeChatEffectTicket(digest: record.digest, proposal: proposal, activityID: activity.id)
            var answer: NativeCardAnswer?
            if decision.requiresConfirmation {
                try probe.check()
                control.disarm()
                try session.show(WindowGuidance(observation: observed.id, text: description, target: step.target))
                if session.inputPID != getpid() { NSApp.activate() }
                let choice = await awaitTurnAnswer(activity, turn: turn, subject: nil, digest: ticket.digest)
                session.clear()
                guard choice.byPerson, choice.kind == .allowOnce else {
                    await ledger.decline(ticket, answer: choice)
                    throw WindowInputError.declined
                }
                answer = choice
                try await current()
                probe = try await control.arm(stop)
                try await control.device.activate(session, probe)
                try await current()
            }
            try probe.check()
            _ = try await session.matching(pixels, probe: probe, validate: current)
            let checked = try control.device.prepare(session, step, probe)
            guard checked.fingerprint == prepared.fingerprint, revisions == ledger.revisions(), ledger.ledger.now() < proposal.expiresAt else {
                throw WindowInputError.moved
            }
            guard await markTurnDispatchOffMain(activity, turn: turn) else { throw WindowInputError.takeover }
            guard await ledger.admit(ticket, decision: decision, answer: answer) == .admitted else { throw WindowInputError.moved }
            var started = false
            do {
                _ = try await session.matching(pixels, probe: probe, validate: current)
                let dispatch = try control.device.prepare(session, step, probe)
                try probe.check()
                guard dispatch.fingerprint == prepared.fingerprint, revisions == ledger.revisions(),
                      ledger.ledger.now() < proposal.expiresAt else { throw WindowInputError.moved }
                turnExecutions[turn.id]?.sentActions.insert(activity.id)
                started = true
                lastDispatch = session.current?.id
                try dispatch.execute(probe)
                guard try await dispatch.verify(probe) else { throw WindowInputError.unverified }
                let result = step.result(label: prepared.label)
                try ledger.ledger.settle(digest: ticket.digest, receipt: .object(["outcome": .string(result)]), modelClaim: nil)
                completed.append(result)
                if step.kind == .type || step.kind == .click || (step.kind == .key && step.value == "save") { confirmedEdit = true }
                activity.state = .succeeded
                activity.result = result
                try await current()
                if let location = turnLocation(turn) {
                    conversations[location.conversation].messages[location.reply].text = completed.joined(separator: "\n")
                }
                guard await markTurnDispatchOffMain(activity, turn: turn) else { throw WindowInputError.takeover }
                if round < NativeToolLoop.maximumRounds, let priorFrame = lastDispatch {
                    try await session.captureAfterInput(previous: priorFrame, probe: probe)
                }
            } catch {
                if activity.state != .succeeded {
                    await ledger.settle(ticket, started ? .uncertain("interrupted") : .absent("stopped"))
                }
                throw error
            }
        }
        throw NativeChatClient.ClientError.server(Self.windowContinue)
    }
}

extension WindowStep {
    static let service = "shared_window"

    static func pendingCheck(_ record: NativeEffectRecord) -> Bool {
        record.state == .admitted || record.state == .uncertain && !NativeCompanionWorker.observedAbsent(record)
    }

    static func observed(_ record: NativeEffectRecord) -> String? {
        guard record.state == .completed, case let .object(fields)? = record.receipt else { return nil }
        if case let .string(value)? = fields["outcome"] { return value }
        if case let .object(result)? = fields["receipt"], case let .string(value)? = result["outcome"] { return value }
        return nil
    }

    func signature(source: Data, fingerprint: String) -> String {
        var fields = [kind.rawValue, value ?? "", fingerprint]
        if kind == .click, let target {
            fields += [String(target.x + target.width / 2), String(target.y + target.height / 2)]
        }
        let step = fields.joined(separator: "\n")
        return nativeTaskDigest(source + Data(step.utf8))
    }

    func title(in window: String, label: String) -> String {
        let object = label.isEmpty ? window : label
        switch kind {
        case .click: return "Click \(object)"
        case .type: return "Type in \(object)"
        case .key where value == "save": return "Save \(window)"
        case .key: return "Press \(keyName) in \(window)"
        case .scroll: return "Scroll \(value ?? "") in \(window)"
        default: return window
        }
    }

    var keyName: String {
        switch value {
        case "backtab": "Shift-Tab"
        case "selectAll": "Command-A"
        case "pageUp": "Page Up"
        case "pageDown": "Page Down"
        default: value?.capitalized ?? ""
        }
    }

    func result(label: String) -> String {
        switch kind {
        case .click: return label.isEmpty ? "Clicked the selected control." : "Clicked \(label)."
        case .type: return label.isEmpty ? "Entered the text." : "Entered the text in \(label)."
        case .key where value == "save": return "Saved the changes."
        case .key: return "Pressed \(keyName)."
        case .scroll: return "Scrolled \(value ?? "")."
        default: return ""
        }
    }

    func categories(label: String, question: String, window: String = "", guarded: Set<NativeActionClass> = [],
                    editField: Bool = false) -> [NativeActionClass] {
        if kind == .scroll || kind == .key && ["tab", "backtab", "escape", "up", "down", "left", "right", "home", "end", "pageUp", "pageDown", "selectAll"].contains(value ?? "") {
            return [.otherChanges]
        }
        var actions = Self.matches(label: label, request: question)
        let activating = kind == .click || kind == .key && (value == "return" || value == "space")
        let control = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let namesControl = !control.isEmpty && question.lowercased().contains(control)
        let leaving = namesControl && ["cancel", "back", "close", "dismiss", "no", "go back"].contains(control)
        let generic = control.isEmpty || ["text field", "text area", "field", "input"].contains(control)
        let sensitive = control.contains(#/\b(code|token|secret|digits?|verification|authentication)\b/#)
        let newField = namesControl && !generic && !sensitive
        if activating && !leaving && !(kind == .click && editField && newField) {
            for action in guarded.sorted(by: { $0.rawValue < $1.rawValue }) where !actions.contains(action) { actions.append(action) }
            if !namesControl || kind == .key || control.contains(#/\b(confirm|authorize|accept|approve|ok|yes|continue|submit|proceed|finish|done|next|send|complete)\b/#) {
                for action in Self.matches(label: "", request: window) where !actions.contains(action) { actions.append(action) }
            }
        }
        if kind == .type && guarded.contains(.credentialEntry) && !actions.contains(.credentialEntry) {
            let suppliedText = value.map { !$0.isEmpty && question.contains($0) } ?? false
            if !newField || !suppliedText { actions.append(.credentialEntry) }
        }
        return actions.isEmpty ? [.otherChanges] : actions
    }

    static func personalPayment(label: String, request: String, window: String = "") -> Bool {
        let combined = (label + "\n" + request + "\n" + window).lowercased()
        if transfer(label: label, request: request + "\n" + window) { return true }
        if combined.contains(#/\b(?:repay|reimburse|pay[^\n]*\bback|payments? to|pay \p{Sc}?\d[\d,.]*(?: \w+)? to)\b/#) { return true }
        if combined.contains(#/\bpay[ \t]+(?!(?:for|with|using|via|by|at|on|in|now|button|and)\b|(?:(?:a|the|my|this) )?(?:order|invoice|merchant|purchase|balance|total)\b)\p{L}/#) { return true }
        return combined.contains(#/\bpay(?:ments?)?\b/#)
            && !combined.contains(#/\b(?:checkout|check out|buy|purchase|cart|basket|order|invoice|merchant)\b/#)
    }

    private static func transfer(label: String, request: String) -> Bool {
        let text = (label + "\n" + request).lowercased()
        return text.contains(#/\b(?:(?:money|bank|wire|funds) transfers?|transfer (?:the )?(?:money|funds)|send money|(?:make|authorize|approve|submit|confirm|complete|send|schedule|process) (?:a |the |my |this )?transfer)\b/#)
            || text.contains(#/\b(?:transfer|wire|send|deposit|withdraw)\b[^\n]*?(?:\p{Sc}|\d[\d,.]*\s*(?:dollars?|euros?|pounds?|usd|gbp|eur)\b)/#)
            || label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().contains(#/^transfer(?: now)?$/#)
    }

    static func matches(label: String, request: String) -> [NativeActionClass] {
        var matches = [NativeActionClass]()
        let text = (label + "\n" + request).lowercased()
        if text.contains(#/\b(password|passphrase|passcode|credentials?|one[ -]?time[ -]?(?:code|password|passcode)|otp|2fa|mfa|two[ -]factor|authenticator|card number|credit card|debit card|cvv|cvc|pin|api key|access token)\b/#)
            || text.contains(#/\b(?:security|authentication|auth|login|verification|sign[ -]?in|backup|recovery|confirmation) (?:pin|code)\b/#) { matches.append(.credentialEntry) }
        if text.contains(#/\b(pay|purchase(?! (?:orders?|history|date|price|records?|reports?)\b)|checkout|buy|place (?:the |my )?order|(?:make|authorize|approve|submit|confirm|complete|send|schedule|process) (?:a |the |my |this )?payments?)\b/#)
            || transfer(label: label, request: request) { matches.append(.payments) }
        let destructive = text.contains(#/\b(delet(?:e|ing|ion)|remov(?:e|ing|al)|discard|destroy|purge)\b/#)
        let irreversible = text.contains(#/\b(permanent(?:ly)?|forever|for good|immediately|without recovery|irreversib(?:ly|le)|cannot be undone|can’t be undone|can't be undone)\b/#)
        if destructive && irreversible || text.contains(#/\b(erase|shred|purge|empty (?:the |my )?(?:trash|bin|recycle bin))\b/#) {
            matches.append(.permanentDeletion)
        }
        if text.contains(#/\b(send|submit|post|publish|share|forward|email|upload)\b/#) { matches.append(.networkSends) }
        return matches
    }
}
