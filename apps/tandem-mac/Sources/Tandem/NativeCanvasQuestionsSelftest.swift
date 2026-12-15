import AppKit
import SwiftUI

extension NativeDocumentQuestionsSelftest {
    nonisolated static let canvasPrompt = "Open a new Canvas and write a guide to saving seeds there so I can edit it."
    nonisolated static let inChat = "Write the guide here in chat, even if it's long."
    nonisolated static let guide = "# Saving seeds\n\nLet the seeds dry."
    nonisolated static let canvas = "I saved the guide.\n:::tandem-artifact id=\"guide\" type=\"markdown\" title=\"Saving seeds\"\n" + guide + "\n:::"

    static func canvasHarness() throws -> Harness {
        let harness = try CompanionAskedWorkFixture.harness { user, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.waitingPrompt { return Talk.say(authorized) }
            if messages.first?.content == NativeRequestAuthorizer.confirmPrompt {
                return Talk.say(user.contains(inChat) ? authorized : notAuthorized)
            }
            if let claim = Rule.claimed(messages) { return claim }
            if user.hasPrefix(two) { return Talk.say(canvas + "\n\n:::tandem-artifact id=\"beans\" type=\"markdown\" title=\"Beans\"\nDry the beans.\n:::") }
            if user.hasPrefix(full), !Talk.answered(messages) { return Talk.hand([Rule.document()]) }
            if Talk.answered(messages) { return Talk.say("Press Allow on the card to make the guide.") }
            return Talk.say(canvas)
        }
        harness.store.prepareRuleRecords()
        _ = try Rule.plant(harness)
        return harness
    }

    static func visibleCard(_ store: ChatStore, _ id: UUID, _ require: Require) async throws {
        guard let message = store.selected?.messages.first(where: { $0.id == id }),
              let question = store.turnConfirmations[id] ?? store.restoredDocumentQuestions[id] else { throw fail("The pending reply is selected") }
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        let setValue = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        for key in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
            _ = NSApplication.shared.perform(setValue, with: NSNumber(value: true), with: key)
        }
        let row = MessageRow(message: message, pendingConfirmation: question, onToolDecision: { _, _ in })
            .environmentObject(store).environmentObject(config)
        let hosting = NSHostingView(rootView: row)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 500)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil }
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let labels = ConversationLoadSelftest.labels(in: hosting)
        try require(labels.filter { $0 == "Decline" }.count == 1 && labels.filter { $0 == "Allow" }.count == 1
                    && !labels.contains("Working on your answer"),
                    "An ordinary chat shows one pair of approval buttons, got \(labels)")
    }

    static func canvasQuestions(_ require: Require) async throws {
        let harness = try canvasHarness()
        defer { drop(harness) }
        let id = try focusedChat(harness)
        let store = harness.store
        func noGuide(_ name: String) throws {
            let messages = try harness.repository.messages(conversationID: id)
            try require(store.activeArtifact == nil && store.selected?.messages.last?.artifacts.isEmpty == true &&
                        messages.allSatisfy { $0.artifacts.isEmpty && !$0.text.contains(guide) && !$0.text.contains("I saved") } &&
                        (try harness.repository.listArtifacts()).isEmpty && (try Rule.references(harness)).isEmpty, name)
        }
        let (declined, decline) = try await cardUp(harness, canvasPrompt, in: id)
        try noGuide("A proposed Canvas is absent from the reply and Library while the card waits")
        try Rule.twoChoices(require, decline, "A Canvas under a spoken rule")
        try await visibleCard(store, declined, require)
        try require(NativeToolConfirmationBar.sentence(for: decline, actor: "Tandem").contains("Saving seeds")
                    && NativeToolConfirmationBar.literal(for: decline) == nil, "The question names the guide once")
        store.resolveTurnConfirmation(declined, approved: false, requestID: decline.id)
        try await Rule.settled(harness)
        try noGuide("Declining a Canvas leaves no guide or claim")
        let (stopped, _) = try await cardUp(harness, canvasPrompt, in: id)
        store.stopAnswer(stopped, by: .person)
        try await Rule.settled(harness)
        try noGuide("Stopping the reply leaves no Canvas")
        try require(try holds(harness).waiting().isEmpty, "Stop clears the pending question")
        let (ordinary, worker) = try await cardUp(harness, full, in: id)
        try await visibleCard(store, ordinary, require)
        store.resolveTurnConfirmation(ordinary, approved: false, requestID: worker.id)
        try await Rule.settled(harness)
        let declinedReply = try harness.repository.messages(conversationID: id).last
        try require(declinedReply?.text.contains("Press Allow") == false &&
                    ReplyWorkModel.summary(declinedReply?.toolActivities ?? []) != "Started work",
                    "A declined document neither reopens the question nor claims to have started")
        let inline = try await CompanionAskedWorkFixture.send(harness, inChat, conversationID: id, typed: true)
        try require(inline.text.contains(guide) && !inline.text.contains("I saved") && inline.artifacts.isEmpty &&
                    (try harness.repository.listArtifacts()).isEmpty, "A guide requested in chat stays in the answer")
        let (allowed, allow) = try await cardUp(harness, canvasPrompt, in: id)
        store.resolveTurnConfirmation(allowed, approved: true, requestID: allow.id)
        try await Rule.settled(harness)
        let result = try harness.repository.messages(conversationID: id).last
        let version = try harness.repository.artifactVersion(sourceKey: "canvas:\(allowed.uuidString):0:guide")
        try require(result?.id == allowed && store.activeArtifact?.content == guide, "Allow opens the guide on the asking reply")
        try require(store.selected?.messages.last?.artifacts.map(\.content) == [guide], "The allowed guide appears on that message")
        try require(version.flatMap { LocalChatRepository.versionText($0, directory: harness.repository.artifactDirectory) } == guide,
                    "Library stores the allowed text with the right message")
        try require(try harness.repository.listArtifacts().count == 1 && Rule.references(harness).isEmpty,
                    "Allow releases the proposed guide once without starting separate work")
        let (later, _) = try await cardUp(harness, canvasPrompt, in: id)
        store.stopAnswer(later, by: .person)
        try require(try harness.repository.listArtifacts().count == 1, "Allow once does not apply to the next guide")
        try await canvasTyped(require)
        try await canvasReopened(require, focused: false)
        try await canvasReopened(require, focused: true)
        try await canvasPair(require)
        try await canvasCheckpoint(require)
        try await canvasSaveFailure(require, restored: false)
        try await canvasSaveFailure(require, restored: true)
        try await canvasInterrupted(require)
    }

    static func canvasTyped(_ require: Require) async throws {
        let harness = try canvasHarness()
        defer { drop(harness) }
        let id = harness.threadID
        let (dismissed, dismiss) = try await cardUp(harness, canvasPrompt, in: id)
        harness.store.resolveTurnConfirmation(dismissed, approved: false, requestID: dismiss.id, byPerson: false)
        try await Rule.settled(harness)
        try require(try holds(harness).waiting().isEmpty && harness.repository.listArtifacts().isEmpty, "A dismissed question cannot save a guide")
        let (reply, _) = try await cardUp(harness, canvasPrompt, in: id)
        try require(harness.store.sendText(yes, conversationID: id, fromComposer: true), "A typed answer sends with the card visible")
        try await Rule.settled(harness)
        let version = try harness.repository.artifactVersion(sourceKey: "canvas:\(reply.uuidString):0:guide")
        try require(try version != nil && harness.repository.listArtifacts().count == 1 && Rule.references(harness).isEmpty &&
                    harness.store.turnConfirmations.isEmpty && holds(harness).waiting().isEmpty,
                    "A typed yes answers only the visible Canvas even if the next reply proposes another one")
    }

    static func canvasReopened(_ require: Require, focused: Bool) async throws {
        let first = try canvasHarness()
        let id = focused ? try focusedChat(first) : first.threadID
        let (reply, _) = try await cardUp(first, canvasPrompt, in: id)
        guard let pending = try holds(first).waiting().first else { throw fail("The Canvas question waits") }
        drop(first)
        try NativeTypedYesReplySelftest.closeAsAfterQuit(first, reply: reply)
        let again = try reopen(first, reply: { _, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.waitingPrompt { return Talk.say(authorized) }
            if let claim = Rule.claimed(messages) { return claim }
            return Talk.say(canvas)
        })
        defer { drop(again) }
        try loaded(again, id)
        try require(again.store.restoredDocumentQuestions[reply] != nil && (try again.repository.listArtifacts()).isEmpty,
                    "A restored question keeps the guide out of the Library")
        if focused {
            again.store.selectedID = id
            try await visibleCard(again.store, reply, require)
        }
        _ = try await CompanionAskedWorkFixture.send(again, yes, conversationID: id, typed: true)
        let saved = try again.repository.messages(conversationID: id)
        let answered = try holds(again).hold(id: pending.id)
        let version = try again.repository.artifactVersion(sourceKey: "canvas:\(reply.uuidString):0:guide")
        try require(try saved.first { $0.id == reply }?.state == .complete &&
                    version.flatMap { LocalChatRepository.versionText($0, directory: again.repository.artifactDirectory) } == guide &&
                    again.repository.listArtifacts().count == 1 &&
                    Rule.references(again).isEmpty && answered?.answeredBy == .typed && answered?.start?.canvas == nil,
                    "A typed yes after relaunch releases only that Canvas and clears the pending copy")
    }

    static func canvasPair(_ require: Require) async throws {
        let harness = try canvasHarness()
        defer { drop(harness) }
        let (reply, first) = try await cardUp(harness, two, in: harness.threadID)
        harness.store.resolveTurnConfirmation(reply, approved: true, requestID: first.id)
        try await CompanionTalkControlFixture.eventually("The second Canvas waits for its own answer") {
            harness.store.turnConfirmations[reply].map { $0.id != first.id } == true
        }
        try require(try harness.repository.listArtifacts().count == 1 && holds(harness).waiting().first?.title == "Beans",
                    "The first approval saves its own guide before the second question")
        harness.store.stopAnswer(reply, by: .person)
        let firstVersion = try harness.repository.artifactVersion(sourceKey: "canvas:\(reply.uuidString):0:guide")
        try require(try firstVersion != nil && harness.repository.listArtifacts().count == 1 && holds(harness).waiting().isEmpty,
                    "Stopping at the second card keeps only the approved guide")
    }

    static func canvasCheckpoint(_ require: Require) async throws {
        let output = NativeOutputStubTransport(canvas)
        output.opening = "I saved the guide."
        let (store, repository) = try NativeOutputCheckSelftest.chat(output, nil)
        var rules = NativeRules.defaults
        rules.set(.ask, for: .documents)
        store.updateNativeRules(rules)
        try require(store.sendText(canvasPrompt, fromComposer: true), "The two-part stream starts")
        try await NativeSessionFixture.eventually("The Canvas card appears") { !store.turnConfirmations.isEmpty }
        guard let id = store.selectedID, let reply = store.turnConfirmations.keys.first else { throw fail("The guide waits in the open chat") }
        let saved = try repository.messages(conversationID: id).first { $0.id == reply }
        try require(saved?.text.isEmpty == true && (try repository.listArtifacts()).isEmpty,
                    "The approval card replaces an earlier delivery claim in the saved reply")
        store.resolveTurnConfirmation(reply, approved: false)
        try await NativeSessionFixture.eventually("The declined reply settles") { store.turnExecutions.isEmpty }
    }

    static func canvasSaveFailure(_ require: Require, restored: Bool) async throws {
        let first = try canvasHarness()
        let (reply, _) = try await cardUp(first, canvasPrompt, in: first.threadID)
        guard let waiting = try holds(first).waiting().first else { throw fail("The proposal waits") }
        let again: Harness
        if restored {
            drop(first)
            try NativeTypedYesReplySelftest.closeAsAfterQuit(first, reply: reply)
            again = try reopen(first, reply: { _, messages, _ in
                if messages.first?.content == NativeRequestAuthorizer.waitingPrompt { return Talk.say(authorized) }
                if let claim = Rule.claimed(messages) { return claim }
                return Talk.say(canvas)
            })
            try loaded(again, again.threadID)
        } else {
            again = first
        }
        defer { drop(again) }
        try await again.repository.database.write { db in
            try db.execute(sql: "CREATE TEMP TRIGGER fail_canvas BEFORE INSERT ON artifact_versions BEGIN SELECT RAISE(ABORT, 'Store unavailable'); END")
        }
        let answer = try await CompanionAskedWorkFixture.send(again, yes, typed: true)
        try require(try answer.text.contains("couldn't be saved") && holds(again).owed().first?.start?.canvas?.content == guide &&
                    again.repository.listArtifacts().isEmpty && again.store.activeArtifact == nil &&
                    again.store.turnConfirmations.isEmpty && holds(again).waiting().isEmpty && Rule.references(again).isEmpty,
                    "A failed Library write consumes the typed yes and preserves the approved text without a new card or start")
        try await again.repository.database.write { db in try db.execute(sql: "DROP TRIGGER fail_canvas") }
        let recovered = await again.store.startHeldDocument(waiting, messageID: reply)
        try require(try recovered && holds(again).owed().isEmpty && again.repository.listArtifacts().count == 1,
                    "Recovery saves that guide once")
    }

    static func canvasInterrupted(_ require: Require) async throws {
        let fence = String(repeating: "~", count: 3)
        let fenced = canvas.replacingOccurrences(of: ":::", with: fence)
        for (stopped, text) in [(true, fenced), (false, fenced), (true, "I saved the guide.\n:::tandem-art"),
                                (false, "I saved the guide.\n~~~tandem-art")] {
            let output = NativeOutputStubTransport(text)
            output.breaks = !stopped
            output.waits = stopped
            let (store, repository) = try NativeOutputCheckSelftest.chat(output, nil)
            var rules = NativeRules.defaults
            rules.set(.ask, for: .documents)
            store.updateNativeRules(rules)
            let streamed = NativeDocumentQuestionsBox(false)
            output.between = {
                try? await Task.sleep(for: .milliseconds(350))
                streamed.value = true
            }
            try require(store.sendText(canvasPrompt, fromComposer: true), "A streamed guide starts")
            try await NativeSessionFixture.eventually("The split marker and body arrive") { streamed.value }
            if stopped, let id = store.selected?.messages.last?.id { store.stopAnswer(id, by: .person) }
            try await NativeSessionFixture.eventually("The Canvas reply is interrupted") { store.selected?.messages.last?.state == .interrupted }
            let saved = try repository.messages(conversationID: store.selectedID ?? "").last
            try require(store.activeArtifact == nil && saved?.artifacts.isEmpty == true && saved?.text.contains(guide) == false &&
                        saved?.text.contains("I saved") == false && store.turnConfirmations.isEmpty && (try repository.listArtifacts()).isEmpty,
                        "A split fence cannot leak a guide when the reply is stopped or fails")
        }
    }
}
