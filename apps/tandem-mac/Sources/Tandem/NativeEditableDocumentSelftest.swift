import Foundation
import PDFKit

extension NativeDocumentQuestionsSelftest {
    nonisolated static let checklistRequest = "Create a short one-page document titled Trip checklist. Keep it under 180 words. Include a two-column table of item and count for blankets 2, lamps 3, cups 8. Add a heading called Departure. The train leaves at 08:45 from platform 6. Tickets are unconfirmed. Do not contact anyone."
    nonisolated static let checklistChange = "Change only the departure platform from 6 to 9. Leave the departure time, table, ticket status and my paper map sentence unchanged."
    nonisolated static let checklist = """
    # Trip checklist

    ## Packing

    | Item | Count |
    | --- | --- |
    | Blankets | 2 |
    | Lamps | 3 |
    | Cups | 8 |

    ## Departure

    - Train leaves at **08:45** from **platform 6**.
    - Tickets are **unconfirmed**.
    """
    nonisolated static let paperMap = "Keep the paper map in the front pocket."
    nonisolated static let retitled = "Trip checklist (platform 9 revision)"

    nonisolated static func preview(_ title: String, _ text: String) -> String {
        ":::tandem-artifact id=\"draft\" type=\"markdown\" title=\"\(title)\"\n\(text)\n:::"
    }

    enum Route: CaseIterable { case preview, worker, laterEdit }
    enum Conflict: CaseIterable { case repeated, otherTrain, otherField }

    static func editableDocument(_ require: Require) async throws {
        for route in Route.allCases { try await checklistVersions(require, route: route) }
        for route in [Route.preview, .worker] {
            try await checklistVersions(require, route: route, field: "platform number")
            for conflict in Conflict.allCases { try await checklistVersions(require, route: route, conflict: conflict) }
        }
        try await approvalAfterRelaunch(require)
        try await mixedReplies(require)
        for title in ["Trip checklist", "Station map"] { try await lateStart(require, title: title) }
        try await lateStart(require, title: "Trip checklist", edited: true)
        try routing(require)
    }

    private struct PartialDocument: NativeChatTransport {
        let pieces: AsyncThrowingStream<NativeChatStreamSnapshot, Error>
        let answers: Talk

        func discoverModels() async throws -> [String] { ["local-model"] }

        func stream(messages: [NativeChatMessage], model: String, tools: [NativeToolSchema]) -> AsyncThrowingStream<NativeChatStreamSnapshot, Error> {
            if tools.contains(where: { $0.name == NativeTaskTools.toolName }), messages.last?.role == "user",
               messages.last?.content.contains(checklistRequest) == true { return pieces }
            return answers.stream(messages: messages, model: model, tools: tools)
        }
    }

    private static func lateStart(_ require: Require, title: String, edited: Bool = false) async throws {
        let same = title == "Trip checklist"
        let (stream, writer) = AsyncThrowingStream<NativeChatStreamSnapshot, Error>.makeStream()
        defer { writer.finish() }
        let answers = Talk { _, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.confirmPrompt { return Talk.say(notAuthorized) }
            if let claim = Rule.claimed(messages) { return claim }
            return Talk.say(Rule.onIt)
        }
        let transport = PartialDocument(pieces: stream, answers: answers)
        let local = try LocalChatRepository(inMemory: true)
        let store = ChatStore(tandemAPI: TandemAPIClient(base: base), nativeConfig: NativeSessionFixture.config, nativeTransport: transport,
                              repository: local, nativeEnabledToolIDs: [NativeWebTools.researchToolID], nativeTaskClient: client(),
                              nativeSearchAvailable: { true }, artifactPersistenceEnabled: false)
        store.loadDotProfile()
        store.skipDotSetup()
        store.ensureCompanionThread()
        guard let thread = store.companionThreadID else { throw fail("The conversation opens") }
        let first = Harness(store: store, repository: local, transport: answers, threadID: thread, posts: NativeChatRulesCounter())
        defer { drop(first) }
        let id = try focusedChat(first)
        let request = checklistRequest + (same ? "" : " Also make a document titled Station map.")
        try require(store.sendText(request, conversationID: id, fromComposer: true), "The document request sends")
        let text = preview("Trip checklist", checklist) + "\n"
        writer.yield(NativeChatStreamSnapshot(content: text, toolCalls: [], finishReason: nil))
        try await NativeSessionFixture.eventually("A complete draft opens before the call arrives") { store.shownWorkDocument?.text == checklist }
        guard let draft = try local.listArtifacts().first, let original = try local.artifactVersions(draft.id).first else {
            throw fail("The streamed draft is saved")
        }
        let handEdit = checklist + "\n\n" + paperMap
        if edited {
            guard let open = store.shownWorkDocument, case .saved = store.documentEditing(open).save(handEdit, original.id, false) else {
                throw fail("A hand edit saves while the reply continues")
            }
        }
        store.closeWorkDocument()
        let continued = text + "\nHere is the checklist."
        writer.yield(NativeChatStreamSnapshot(content: continued, toolCalls: [], finishReason: nil))
        try await NativeSessionFixture.eventually("The trailing words reach the chat") { store.selected?.messages.last?.text == "Here is the checklist." }
        try require(store.shownWorkDocument == nil && (try local.artifactVersions(draft.id)).count == (edited ? 2 : 1),
                    "Trailing words leave the closed document alone")
        let call = Talk.call(NativeTaskTools.toolName, titled(title, "Write the \(title)"))
        writer.yield(NativeChatStreamSnapshot(content: continued, toolCalls: [call], finishReason: "tool_calls"))
        writer.finish()
        try await ArtifactProducerSelftest.waitForReply(store, conversationID: id)
        guard let task = try Rule.references(first).first, let remote = task.remoteTaskID else { throw fail("The later start is recorded") }
        let report = same ? checklist + "\n\nBring a pen." : "# Station map\n\nThe station is on Main."
        let result = try NativeTaskDeliverySelftest.snapshot(task, remote: remote, state: "completed",
            result: ["kind": "document_report", "query": task.request.objective, "report": report, "sources": []])
        _ = try local.acknowledgeTaskReference(id: task.id, snapshot: result)
        guard let update = try local.projectTask(id: task.id, snapshot: result) else { throw fail("The later start finishes") }
        store.applyNativeTaskUpdates([update])
        let count = same ? 1 : 2
        let visible = store.selected?.messages.flatMap(\.displayBlocks).filter {
            if case .artifact(let item) = $0 { return item.isDocument }
            return false
        }
        try require(visible?.count == count, "The chat keeps one link per document when the later work arrives")
        drop(first)
        let next = try reopen(first)
        defer { drop(next) }
        try loaded(next, id)
        next.store.selectedID = id
        next.store.reloadArtifacts()
        let records = try local.listArtifacts()
        let links = next.store.selected?.messages.flatMap(\.displayBlocks).compactMap { block -> NativeResearchArtifact? in
            if case .artifact(let item) = block, item.isDocument { return item }
            return nil
        } ?? []
        try require(records.count == count && links.count == count && records.contains { $0.id == draft.id },
                    "The late \(title) start leaves \(count) document links and Library copies, got \(links.map(\.title)), \(records.map(\.title))")
        guard let link = links.first(where: { $0.title == title }), let record = records.first(where: { $0.title == title }),
              let latest = try local.artifactVersions(record.id).last else { throw fail("The delivered document is accessible") }
        next.store.openWorkDocument(link)
        guard let document = next.store.shownWorkDocument else { throw fail("The delivered document opens") }
        try require(document.text == (edited ? handEdit : report) && next.store.artifactText(original) == checklist &&
                    next.store.documentEditing(document).access == .ready(artifactID: record.id, versionID: latest.id),
                    "The delivered version opens for editing after reopening the conversation")
    }

    static func checklistVersions(_ require: Require, route: Route, field: String = "platform", conflict: Conflict? = nil) async throws {
        let web = NativeWebTools.definitions(searchBase: { base }, searchClient: NativeWebSearchClient { _, _ in throw NativeToolError.unavailable },
                                             fetchClient: NativePageFetchClient { _, _, _ in throw NativeToolError.unavailable })
        let images = NativeImageTools.definitions(base: { base }, attachments: NativeAttachmentStore(directory: .temporaryDirectory),
            transport: ComfyUITransport(request: { _, _, _, _ in throw NativeToolError.unavailable }, events: { _ in nil }))
        let requested = Set((web + images).map(\.id)).union([NativeWebTools.researchToolID])
        let originalLine = "- Train leaves at **08:45** from **platform 6**."
        let line: String = switch conflict {
        case .none: originalLine.replacingOccurrences(of: "platform 6", with: field + " 6")
        case .repeated: originalLine + "\n- Another train also leaves from platform 6."
        case .otherTrain: "Departure platform 7. Arrival platform 6."
        case .otherField: "Platform 7, carriage 6."
        }
        let ambiguous = conflict != nil
        let edited = checklist.replacingOccurrences(of: originalLine, with: line) + "\n\n" + paperMap + "\n"
        let proposal = conflict == .otherField ? edited.replacingOccurrences(of: "carriage 6", with: "carriage 9")
            : "# \(retitled)\n\n## New heading\n\nPlatform 9."
        let answer: Talk.Reply = { user, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.confirmPrompt { return Talk.say(notAuthorized) }
            if let claim = Rule.claimed(messages) { return claim }
            if user.hasPrefix(checklistRequest) {
                return Talk.say(preview("Trip Checklist", checklist.replacingOccurrences(of: "Trip checklist", with: "Trip Checklist")))
            }
            if user.hasSuffix(checklistChange) {
                if route != .preview {
                    if Talk.answered(messages) { return Talk.say(Rule.onIt) }
                    return Talk.hand([Talk.call(NativeTaskTools.toolName, titled(retitled, "Revise the checklist to change only the platform"))])
                }
                return Talk.say(preview(retitled, proposal))
            }
            if user.hasSuffix("Rewrite as a postcard.") { return Talk.say(preview("Postcard", "# Postcard\n\nAll aboard!")) }
            return Talk.say("Ready.")
        }
        let first = try CompanionAskedWorkFixture.harness(enabled: requested, extra: web + images, reply: answer)
        defer { drop(first) }
        first.store.prepareRuleRecords()
        first.store.nativeScheduleStore = NativeScheduleStore(database: first.repository.database)
        let id = try focusedChat(first)
        let reply = try await CompanionAskedWorkFixture.send(first, checklistRequest, conversationID: id, typed: true)
        let offered = first.transport.records.first { $0.user == checklistRequest && !$0.tools.isEmpty }?.tools.map(\.name) ?? []
        try require(Set(offered) == [NativeWebTools.searchToolName, NativeWebTools.fetchToolName, NativeImageTools.toolName,
                                     NativeTaskTools.toolName, NativeScheduleTools.toolName], "The ordinary chat offers all five tools: \(offered)")
        let records = try first.repository.listArtifacts()
        guard let record = records.first, records.count == 1, record.kind == .document, record.title == "Trip checklist",
              case .artifact(let linked)? = reply.displayBlocks.first, linked.isDocument, reply.displayBlocks.count == 1,
              let document = first.store.shownWorkDocument, let original = try first.repository.artifactVersions(record.id).first else {
            throw fail("The first preview must yield one editable document in the message and Library: \(records.map(\.kind))")
        }
        try require(TranscriptVisibility.shows(reply) && reply.artifacts.isEmpty && reply.toolActivities.isEmpty && (try Rule.references(first)).isEmpty &&
                    linked.report == checklist && document.text == checklist && document.title == record.title &&
                    first.store.documentEditing(document).access == .ready(artifactID: record.id, versionID: original.id),
                    "One document opens for editing without starting anything else")
        let download = DocumentDownloadContent(title: document.title, text: document.text, sources: document.sources)
        let pdf = try DocumentDownload.pdf(download)
        try require(DocumentDownload.markdown(download) == Data(checklist.utf8) && PDFDocument(data: pdf)?.pageCount == 1,
                    "The original two-column checklist downloads as Markdown and a one-page PDF")
        guard case .saved(let manual) = first.store.documentEditing(document).save(edited, original.id, false) else {
            throw fail("The manual change saves as a new version")
        }
        first.store.closeWorkDocument()
        drop(first)
        let next = try reopen(first, reply: answer)
        defer { drop(next) }
        try loaded(next, id)
        next.store.selectedID = id
        next.store.reloadArtifacts()
        guard case .artifact(let reopened)? = next.store.selected?.messages.last?.displayBlocks.first, reopened == linked else {
            throw fail("The original chat link survives reopening")
        }
        next.store.openWorkDocument(reopened)
        try require(next.store.shownWorkDocument?.text == edited && next.store.artifactData(original) == Data(checklist.utf8),
                    "Reopening shows the hand edit with the first download intact")
        next.store.reviseArtifact(record, change: checklistChange)
        try await ArtifactProducerSelftest.waitForReply(next.store, conversationID: id)
        let expected = edited.replacingOccurrences(of: field + " 6", with: field + " 9")
        let later = edited + "\nA later change by hand."
        if route != .preview {
            let tasks = try Rule.references(next)
            guard tasks.count == 1, let task = tasks.first, let remote = task.remoteTaskID else { throw fail("The revision starts exactly once") }
            if route == .laterEdit {
                guard case .saved = try next.repository.saveDocumentEdit(artifactID: record.id, text: later, from: manual.id, force: false) else {
                    throw fail("An edit saves after the revision was requested")
                }
            }
            let result = try NativeTaskDeliverySelftest.snapshot(task, remote: remote, state: "completed",
                result: ["kind": "document_report", "query": task.request.objective, "report": proposal, "sources": []])
            _ = try next.repository.acknowledgeTaskReference(id: task.id, snapshot: result)
            guard let update = try next.repository.projectTask(id: task.id, snapshot: result) else { throw fail("The revised document projects") }
            next.store.applyNativeTaskUpdates([update])
            try next.repository.recheckSavedDocuments()
            let projected = try next.repository.taskProjection(id: task.id)?.snapshot?.result
            let status: NativeDocumentCheck.Status = ambiguous ? .unclear : route == .laterEdit ? .superseded : .saved
            try require(projected?.report == (ambiguous ? edited : expected) && projected?.title == record.title &&
                        projected?.revisionBase == manual.id && projected?.documentCheck?.status == status,
                        "Delivery verifies the corrected version against the Library without replacing later hand edits")
        }
        let versions = try next.repository.artifactVersions(record.id)
        if ambiguous {
            guard let last = try next.repository.messages(conversationID: id).last else { throw fail("The question is saved") }
            try require(versions == [original, manual] && next.store.artifactText(manual) == edited &&
                        AssistantBody.writtenText(last) == NativeDocumentRevision.clarify && last.delivery?.finished != true &&
                        last.displayBlocks.isEmpty, "Ambiguous values keep the hand edit and ask which passage to change")
            return
        }
        try require(versions.count == (route == .laterEdit ? 4 : 3) && versions[1] == manual && next.store.artifactText(manual) == edited &&
                    next.store.artifactText(versions[2]) == expected && (try next.repository.listArtifacts()).map(\.title) == [record.title],
                    "Only the requested \(field) changes in the hand edit, including after a proposed rewrite")
        drop(next)
        let final = try reopen(next, reply: answer)
        defer { drop(final) }
        try loaded(final, id)
        final.store.selectedID = id
        final.store.reloadArtifacts()
        guard let last = final.store.selected?.messages.last, TranscriptVisibility.shows(last),
              case .artifact(let updated)? = last.displayBlocks.first, updated.isDocument, updated.report == expected,
              updated.title == record.title else { throw fail("The visible chat result holds only the corrected version") }
        final.store.openWorkDocument(updated)
        let current = route == .laterEdit ? later : expected
        guard let result = final.store.shownWorkDocument else { throw fail("The revised document reopens") }
        let revised = DocumentDownloadContent(title: result.title, text: result.text, sources: result.sources)
        try require(result.text == current && DocumentDownload.markdown(revised) == Data(current.utf8)
                    && final.store.artifactData(original) == Data(checklist.utf8) && final.store.artifactData(manual) == Data(edited.utf8),
                    "The current download and both earlier copies remain available after restart")
        if route == .preview && field == "platform number" {
            try await stoppedRevision(final, record: record, require)
        } else if route == .preview {
            final.store.reviseArtifact(record, change: "Rewrite as a postcard.")
            try await ArtifactProducerSelftest.waitForReply(final.store, conversationID: id)
            let rewritten = try final.repository.artifactVersions(record.id)
            try require(rewritten.count == 4 && final.store.artifactText(rewritten[3]) == "# Postcard\n\nAll aboard!" &&
                        (try final.repository.listArtifacts()).map(\.title) == ["Postcard"],
                        "A broader rewrite can still change the title and structure")
        }
    }

    static func stoppedRevision(_ harness: Harness, record: ArtifactRecord, _ require: Require) async throws {
        let store = harness.store
        let repository = harness.repository
        store.suspendsTurnScheduling = true
        store.reviseArtifact(record, change: "Change only the departure platform from 9 to 7.")
        guard let pending = try repository.conversationTurns().last(where: { $0.state == .pending }),
              let turn = try repository.claimTurn(pending.id, attempt: UUID()) else { throw fail("A revision is running") }
        store.turnExecutions[turn.id] = NativeTurnExecution(turn)
        store.carryArtifactRevisionTarget(from: turn.userMessageID.uuidString, to: turn.assistantMessageID.uuidString)
        let stop = Task { @MainActor in store.stopAnswer(turn.assistantMessageID, by: .person) }
        do {
            try await store.finishCanvas(NativeCanvasReply(waiting: preview(retitled, "Platform 7.")), turn: turn, said: checklistChange,
                                         askFirst: false, answered: false, revising: record.id)
        } catch is CancellationError {}
        await stop.value
        let last = try repository.messages(conversationID: turn.conversationID).last
        try require(last?.state == .interrupted && last?.displayBlocks.isEmpty == true &&
                    (try repository.artifactVersions(record.id)).count == 3, "Stop during revision lookup creates no link or version")
    }

    static func mixedReplies(_ require: Require) async throws {
        for reversed in [false, true] {
            let request = reversed ? "Create a Canvas titled Seeds and a document titled Seeds Guide."
                : "Create a document titled Seeds Guide and a Canvas titled Seeds."
            let pieces = [preview("Seeds Guide", "The guide."), preview("Seeds", "The sketch.").replacingOccurrences(of: "draft", with: "sketch")]
            let reply = (reversed ? pieces.reversed() : pieces).joined(separator: "\n\n")
            let first = try CompanionAskedWorkFixture.harness { _, messages, _ in
                if messages.first?.content == NativeRequestAuthorizer.confirmPrompt { return Talk.say(notAuthorized) }
                if let claim = Rule.claimed(messages) { return claim }
                return Talk.say(reply)
            }
            defer { drop(first) }
            let id = try focusedChat(first)
            let message = try await CompanionAskedWorkFixture.send(first, request, conversationID: id, typed: true)
            let records = try first.repository.listArtifacts()
            let shown = first.store.selected?.messages.last?.artifacts.map(\.title)
            let names = records.map { "\($0.kind) \($0.title)" }
            try require(shown == ["Seeds"] && message.displayBlocks.count == 1 &&
                        records.filter { $0.kind == .document }.map(\.title) == ["Seeds Guide"] &&
                        records.filter { $0.kind == .canvas }.map(\.title) == ["Seeds"],
                        "Overlapping names keep separate destinations in both orders: \(names), \(shown ?? []), \(message.displayBlocks.count)")
        }
        for title in ["Beans", "Seeds"] {
            let first = try CompanionAskedWorkFixture.harness { _, messages, _ in
                if messages.first?.content == NativeRequestAuthorizer.confirmPrompt { return Talk.say(notAuthorized) }
                if let claim = Rule.claimed(messages) { return claim }
                if Talk.answered(messages) { return Talk.say(preview(title, "The \(title) guide.")) }
                return Talk.hand([Talk.call(NativeTaskTools.toolName, titled("Seeds", "Write about Seeds"))])
            }
            defer { drop(first) }
            let id = try focusedChat(first)
            let message = try await CompanionAskedWorkFixture.send(first, "Create two documents titled Seeds and Beans.", conversationID: id, typed: true)
            let documents = try first.repository.listArtifacts().filter { $0.kind == .document }
            let titles = message.displayBlocks.compactMap { if case .artifact(let item) = $0 { item.title } else { nil } }
            let expected = title == "Beans" ? ["Beans"] : []
            try require(try Rule.references(first).count == 1 && titles == expected && documents.map(\.title) == expected,
                        "Starting Seeds keeps a separate Beans reply and omits only a duplicate Seeds reply: \(title), \(titles), \(documents.map(\.title))")
        }
    }

    static func approvalAfterRelaunch(_ require: Require) async throws {
        let first = try canvasHarness()
        defer { drop(first) }
        let id = try focusedChat(first)
        let (reply, _) = try await cardUp(first, "Write a document called Saving seeds.", in: id)
        try require(try first.repository.listArtifacts().isEmpty && holds(first).waiting().first?.start?.asDocument == true,
                    "A requested document waits for permission before appearing in the Library")
        drop(first)
        try NativeTypedYesReplySelftest.closeAsAfterQuit(first, reply: reply)
        let next = try reopen(first)
        defer { drop(next) }
        try loaded(next, id)
        next.store.selectedID = id
        _ = try await CompanionAskedWorkFixture.send(next, yes, conversationID: id, typed: true)
        let restored = try next.repository.messages(conversationID: id).first { $0.id == reply }
        guard case .artifact(let saved)? = restored?.displayBlocks.first else { throw fail("The approved document has a chat link") }
        try require(saved.isDocument && saved.report == guide && (try next.repository.listArtifacts()).map(\.kind) == [.document],
                    "Approval after relaunch creates the requested document once")
    }

    static func routing(_ require: Require) throws {
        let draft = Artifact(id: "draft", title: "Seeds", type: .markdown, language: "", content: "A seed guide.")
        for chat in ["Don't create a document. Draft this in chat.", "Do not write a document, use Canvas.",
                     "Write the document in Canvas.", "Open a Canvas with my document.", "Write a document titled Seeds. Use Canvas."] {
            try require(NativeReplyDocument.named(draft, in: chat) == nil, "Only requested documents enter the editor: \(chat)")
        }
        let mixed = "Create a document titled Seeds and a Canvas titled Beans."
        var other = draft
        other.title = "Beans"
        try require(NativeReplyDocument.named(draft, in: mixed) != nil && NativeReplyDocument.named(other, in: mixed) == nil &&
                    NativeReplyDocument.named(other, in: "Create two documents titled Seeds and Beans.") != nil,
                    "A separate Canvas stays in Canvas and each requested document opens for editing")
        for text in ["rate 6.5", "time 6:30", "key A-6", "key a_6", "key 6A", "6 6"] {
            try require(NativeDocumentRevision.changing(text, request: "Change only 6 to 9.") == nil, "A partial or ambiguous match stays untouched: \(text)")
        }
        try require(NativeDocumentRevision.changing("Boxes 6. Count: 6.", request: "Change only the count from 6 to 9.") == "Boxes 6. Count: 9." &&
                    NativeDocumentRevision.changing("## Departure\nDeparture platform: 6. Arrival platform: 6.", request: checklistChange) ==
                        "## Departure\nDeparture platform: 9. Arrival platform: 6." &&
                    NativeDocumentRevision.changing("Count as of Monday: 6", request: "Change only the count from 6 to 9.",
                                                    proposal: "Count as of Monday: 9") == "Count as of Monday: 9" &&
                    NativeDocumentRevision.changing("ZIP 6", request: "Change only the count from 6 to 9.", proposal: "ZIP 9") == nil &&
                    NativeDocumentRevision.changing("## Early\nCount: 6\n## Late\nCount: 6", request: "Change only the early count from 6 to 9.") ==
                        "## Early\nCount: 9\n## Late\nCount: 6" &&
                    NativeDocumentRevision.changing("**Two days**", request: "Replace only 'Two days' with 'Three days'.") == "**Three days**",
                    "Explicit replacements preserve the rest of the text")
    }
}
