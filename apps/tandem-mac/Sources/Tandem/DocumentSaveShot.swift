import AppKit
import SwiftUI

@MainActor
enum DocumentSaveShot {
    static let views: Set<String> = ["document-save-ask", "document-save-declined", "document-scheduled-ask",
                                     "document-scheduled-declined", "document-restored-ask", "document-canvas-ask"]
    static let said = "Ask me before you write documents."
    static let heard = "Got it. I'll ask before writing any document."
    static let objective = "Work out a planting plan for the spring beds"
    static let asked = objective + "."
    static let taken = "I'll work out a planting plan for the spring beds."
    static let title = "Spring planting plan"
    static let summary = "Start the peas and spinach in the north bed in early March, then move the tomatoes in after the last frost."
    static let written = "# \(title)\n\n\(summary)\n\n## North bed\n\nPeas along the trellis, spinach in the front row.\n\n## South bed\n\nTomatoes and basil once the soil is warm."
    static let scheduledConversationID = "document-scheduled-shot"
    static let chatID = "document-restored-shot"

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let store = ChatStore()
        store.adoptAssistantName("")
        store.prepareRuleRecords()
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        let size = CGSize(width: 1180, height: 1040)
        let content: AnyView
        switch view {
        case "document-save-ask", "document-save-declined":
            seedCompanion(store, declined: view == "document-save-declined")
            let model = CompanionOverviewModel.build(name: store.companion.leading, profile: store.dotProfile,
                                                     rules: store.companionRulesSummary, activity: [], results: [])
            content = AnyView(ShotView(store: store, section: .companion, companionPanel: model, height: size.height))
        case "document-scheduled-ask", "document-scheduled-declined":
            seedScheduled(store, declined: view == "document-scheduled-declined")
            content = AnyView(ShotView(store: store, section: .chat, dotHeader: false, height: size.height,
                                       transcript: store.selected?.messages ?? [], width: size.width)
                .environment(\.scheduleChat, true))
        case "document-restored-ask", "document-canvas-ask":
            guard let chat = ordinaryChat(store, canvas: view == "document-canvas-ask") else {
                FileHandle.standardError.write(Data("The restored question could not be built\n".utf8))
                exit(1)
            }
            content = AnyView(ShotView(store: store, section: .chat, height: size.height, cardChat: chat, width: size.width))
        default:
            FileHandle.standardError.write(Data("Unknown document save view\n".utf8))
            exit(1)
        }
        let hosting = NSHostingView(rootView: content
            .environment(\.renderSafe, true)
            .environment(\.companionName, nil)
            .environmentObject(store)
            .environmentObject(config)
            .frame(width: size.width, height: size.height)
            .background(Theme.bg)
            .environment(\.colorScheme, scheme))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApplication.shared.appearance
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            FileHandle.standardError.write(Data("Document save render failed\n".utf8))
            exit(1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("Document save render failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: AppLocations.checkedOutput(path))
            print("wrote \(path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Document save image couldn't be saved\n".utf8))
            exit(1)
        }
    }

    struct Ran: Sendable {
        let state: String
        let decision: Data?
        let checkpoint: Data
        let result: Data?
    }

    static func runWork(declined: Bool) -> Ran? {
        let made = CompanionTalkBox<Ran?>(nil)
        let finished = CompanionTalkBox(false)
        Task { @MainActor in
            do { made.value = try await work(declined: declined) } catch { print("The work didn't finish: \(error)") }
            finished.value = true
        }
        let limit = Date().addingTimeInterval(30)
        while !finished.value && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return made.value
    }

    static func work(declined: Bool) async throws -> Ran {
        let reply = written
        let harness = try NativeCompanionHarness(rules: [:]) { _ in .text(reply) }
        harness.model.classifier { .text("{\"keep\": true}") }
        try harness.setRecords([NativeSpokenAsk.record(.documents, conversationID: harness.thread.current, messageID: "spoken-documents", quote: said)])
        _ = try harness.create(objective)
        var record = try await harness.runUntilSettled()
        if declined, record.state == .needsDecision {
            try harness.reply(record, NativeDocumentWorker.declineChoice)
            record = try await harness.runUntilSettled()
        }
        return Ran(state: record.state.rawValue, decision: record.decision, checkpoint: record.checkpoint, result: record.result)
    }

    static func seedCompanion(_ store: ChatStore, declined: Bool) {
        store.ensureCompanionThread()
        store.dotProfile = NativeDotProfile(state: .active, setupCompleted: true)
        store.openCompanionThread()
        guard let threadID = store.companionThreadID, let index = store.conversations.firstIndex(where: { $0.id == threadID }) else { return }
        if let records = store.nativeRuleRecordStore {
            _ = try? NativeSpokenAsk.save([.documents], conversationID: threadID, messageID: UUID().uuidString.lowercased(), quote: said, store: records)
            store.reloadRuleRecords()
        }
        guard let ran = runWork(declined: declined),
              let request = try? ChatStore.companionRequest(objective),
              let reference = try? OngoingWorkFixture.reference(
                conversationID: threadID, title: objective, workerType: "companion", state: ran.state,
                result: ran.result.flatMap { try? NativeTaskStore.object($0) },
                decision: ran.decision.flatMap { try? NativeTaskStore.object($0) },
                checkpoint: (try? NativeTaskStore.object(ran.checkpoint)) ?? [:], request: request),
              let snapshot = reference.snapshot,
              var display = try? NativeTaskProjection.display(reference: reference, snapshot: snapshot) else { return }
        store.nativeTaskEngine.set(OngoingWorkFixture.engineBase)
        store.nativeTaskReferences = [reference]
        var message = Message(role: .assistant, text: taken)
        var after: [Message] = []
        if declined {
            if NativeTaskDelivery.showsCard(reference: reference, snapshot: snapshot) {
                message.displayBlocks = [.taskCard(display.card)] + (display.artifact.map { [NativeDisplayBlock.artifact($0)] } ?? [])
            }
            after = [NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: false)].compactMap { $0 }
        } else {
            display.card.choices = snapshot.decision?.choices.filter { NativeTaskCardPresentation.choiceTitle($0) != nil }
            message.displayBlocks = [.taskCard(display.card)]
        }
        store.conversations[index].messages = [
            Message(role: .user, text: said), Message(role: .assistant, text: heard), Message(role: .user, text: asked), message,
        ] + after
    }

    static func seedScheduled(_ store: ChatStore, declined: Bool) {
        let calendar = Calendar.autoupdatingCurrent
        let now = Date()
        let start = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: now) ?? now
        let landed = start.addingTimeInterval(2 * 60)
        if let records = store.nativeRuleRecordStore {
            _ = try? NativeSpokenAsk.save([.documents], conversationID: "earlier-chat", messageID: UUID().uuidString.lowercased(), quote: said, store: records)
            store.reloadRuleRecords()
        }
        guard let repository = try? LocalChatRepository(inMemory: true),
              let schedule = try? NativeSchedule(id: "shot-planting", owner: .conversation, conversationID: scheduledConversationID,
                                                 workerType: "document", title: title, instruction: asked,
                                                 cadence: .weekly(weekday: 2, minuteOfDay: 6 * 60), timeZone: calendar.timeZone,
                                                 nextRunAt: calendar.date(byAdding: .day, value: 7, to: start)),
              let request = try? schedule.taskRequest() else { return }
        let prompt = NativeDocumentWorker.askQuestion(NativeResearchTaskPayload(request: request))
        let decision: [String: Any] = ["id": "planting-document", "prompt": prompt,
                                       "choices": [NativeDocumentWorker.declineChoice, NativeDocumentWorker.approveChoice]]
        guard let reference = try? OngoingWorkFixture.reference(
                conversationID: scheduledConversationID, title: title, workerType: "document",
                state: declined ? "failed" : "needs_decision", decision: declined ? nil : decision,
                checkpoint: declined ? ["failure_reason": NativeDocumentWorker.declinedReason] : [:], request: request),
              let snapshot = reference.snapshot else { return }
        let scheduleStore = NativeScheduleStore(database: repository.database)
        try? scheduleStore.save(schedule)
        try? scheduleStore.saveRun(NativeScheduleRun(scheduleID: schedule.id, scheduledFor: start, startedAt: start,
                                                     finishedAt: declined ? landed : nil, outcome: declined ? .failed : .waiting,
                                                     detail: declined ? "" : CompanionSavedText.sanitized(SavedWording.question(prompt)),
                                                     conversationID: scheduledConversationID, taskReferenceID: reference.id.uuidString))
        store.nativeScheduleStore = scheduleStore
        store.reloadSchedules()
        var origin = Message(id: reference.origin.userMessageID, role: .user, text: schedule.instruction, createdAt: start)
        origin.contentType = .runOrigin
        var reply = Message(id: reference.origin.assistantMessageID, role: .assistant, text: "", createdAt: start)
        reply.contentType = .runOrigin
        var messages: [Message] = []
        store.nativeTaskEngine.set(OngoingWorkFixture.engineBase)
        store.nativeTaskReferences = [reference]
        if declined {
            messages = [origin, reply] + [NativeTaskDelivery.resultMessage(reference: reference, snapshot: snapshot, scheduled: true,
                                                                           scheduleChat: true, now: landed)].compactMap { $0 }
        } else {
            if var display = try? NativeTaskProjection.display(reference: reference, snapshot: snapshot) {
                display.card.choices = snapshot.decision?.choices.filter { NativeTaskCardPresentation.choiceTitle($0) != nil }
                var envelope = reply.nativeEnvelope
                envelope.reconcile(card: display.card, artifact: display.artifact)
                reply.displayBlocks = envelope.displayBlocks
            }
            messages = [origin, reply]
        }
        let conversation = Conversation(id: scheduledConversationID, title: title, messages: messages, updatedAt: landed,
                                        originType: ChatStore.scheduleOriginType, originID: schedule.id, titleSource: .user)
        store.conversations.insert(conversation, at: 0)
        store.selectedID = scheduledConversationID
        store.section = .chat
    }

    static func ordinaryChat(_ store: ChatStore, canvas: Bool) -> CardShotChat? {
        guard let repository = store.repository as? LocalChatRepository else { return nil }
        let conversation = Conversation(id: chatID, title: "Garden plans", messages: [], updatedAt: Date())
        try? repository.saveConversation(conversation)
        store.conversations.insert(conversation, at: 0)
        store.selectedID = chatID
        store.section = .chat
        if let records = store.nativeRuleRecordStore {
            _ = try? NativeSpokenAsk.save([.documents], conversationID: chatID, messageID: UUID().uuidString.lowercased(), quote: said, store: records)
            store.reloadRuleRecords()
        }
        let definitions = DocumentAskShot.definitions()
        let definition = definitions.first { $0.name == NativeTaskTools.toolName }
        let arguments: [String: Any] = ["worker_type": "document", "objective": canvas ? title : objective, "title": title,
                                        NativeTaskTools.placeKey: NativeTaskTools.asDocument]
        let body = (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let activity = NativeToolActivity(id: "document-start", toolID: NativeTaskTools.toolID, name: NativeTaskTools.toolName,
                                          title: definition?.title ?? "", round: 1, request: body, result: nil, state: .pending,
                                          confirmationRequired: true)
        var live = NativeToolConfirmationRequest(activity: activity)
        guard let subject = ChatStore.cardSubject(for: activity, definitions: definitions,
                                                  spoken: store.ruleResolver(for: chatID, requestText: asked)) else { return nil }
        live.subject = subject
        live.choices = NativeCardChoices.offered(subject, place: .chat(conversationID: chatID))
        live.covers = NativeCardChoices.covers(subject)
        let earlier = Date().addingTimeInterval(-3600)
        let ask = Message(role: .user, text: said, createdAt: earlier)
        let heardReply = Message(role: .assistant, text: heard, createdAt: earlier.addingTimeInterval(3))
        let request = Message(role: .user, text: asked, createdAt: earlier.addingTimeInterval(60))
        var reply = Message(role: .assistant, text: "", createdAt: earlier.addingTimeInterval(63), state: .interrupted)
        if canvas {
            reply.state = .streaming
            store.turnConfirmations[reply.id] = live
            return CardShotChat(messages: [ask, heardReply, request, reply], confirmation: live, grants: [])
        }
        reply.toolActivities = [activity]
        let saved = [ask, heardReply, request, reply]
        for (ordinal, message) in saved.enumerated() { try? repository.saveMessage(message, conversationID: chatID, ordinal: ordinal) }
        let turn = NativeConversationTurn(id: UUID(), conversationID: chatID, userMessageID: request.id, assistantMessageID: reply.id,
                                          mode: .chat, profile: "", enabledToolIDs: [], persona: "", userScope: "", instructions: "",
                                          grounding: [], memorySettings: .fresh, createdAt: request.createdAt, history: [])
        store.openDocumentQuestion(live, turn: turn)
        store.restoreDocumentQuestions()
        guard let restored = store.restoredDocumentQuestions[reply.id] else { return nil }
        let shown = (try? repository.messages(conversationID: chatID)) ?? saved
        if let index = store.conversations.firstIndex(where: { $0.id == chatID }) { store.conversations[index].messages = shown }
        return CardShotChat(messages: shown, confirmation: restored, grants: [])
    }
}
