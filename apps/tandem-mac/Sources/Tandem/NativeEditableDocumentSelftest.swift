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

    enum Route: CaseIterable { case preview, pending, rejected, worker, laterEdit }
    enum Conflict: CaseIterable { case repeated, otherTrain, otherField }
    enum Repetition: CaseIterable { case automatic, allow, decline, stop }

    static func editableDocument(_ require: Require) async throws {
        var failures: [String] = []
        for reply in Narration.allCases {
            do { try await narratedRevision(require, reply: reply) }
            catch { failures.append("\(reply): \(error)") }
        }
        guard failures.isEmpty else { throw fail(failures.joined(separator: "\n")) }
        let repeated = try await laterTitle(require, title: "Monday")
        let distinct = try await laterTitle(require, title: "Tuesday")
        try require(repeated == ["Tuesday B", "Monday A"] && distinct == ["Monday A", "Tuesday B", "Tuesday A"],
                    "Each title keeps its own drafts, got \(repeated) and \(distinct)")
        for route in Route.allCases { try await checklistVersions(require, route: route) }
        for outcome in EarlyResult.allCases { try await workerFirst(require, outcome: outcome) }
        for repetition in Repetition.allCases { try await checklistVersions(require, route: .preview, repetition: repetition) }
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

    private enum Narration: CaseIterable {
        case plain, remembered, comma, concise, restated, unrelated, empty, independent, otherChange, wrongValue, interrupted
        case version, booking, description, recap, wrongTime, wrongStatus, otherWork, negatedStatus, otherTime
        case namedDeparture, severalTimes
    }

    private static func narratedRevision(_ require: Require, reply: Narration) async throws {
        let memory = [.remembered, .comma, .description, .recap].contains(reply)
        let retrying = NativeDocumentQuestionsBox(false)
        let title = reply == .booking ? "Trip booking" : "Trip checklist"
        let request = checklistRequest.replacingOccurrences(of: "Trip checklist", with: title)
        let named = checklist.replacingOccurrences(of: "Trip checklist", with: title)
        let document = switch reply {
        case .negatedStatus: named.replacingOccurrences(of: "unconfirmed", with: "not confirmed")
        case .otherTime: named + "\n\nArrival time: 10:45."
        case .namedDeparture:
            named.replacingOccurrences(of: "Train leaves at **08:45** from **platform 6**.",
                                       with: "Departure time: 08:45. Departure platform 6. The train arrives at 10:45.")
        case .severalTimes: named + "\n\nThe train arrives at 10:45."
        default: named
        }
        let baseText = document + "\n\n" + paperMap + "\n"
        let revised = baseText.replacingOccurrences(of: "platform 6", with: "platform 9")
        let acknowledgement = switch reply {
        case .comma: "Here's the revised checklist, with just the platform updated to 9:"
        case .concise: "Updated the departure platform from 6 to 9."
        case .restated: "The **departure platform** has been changed to **9**, as requested."
        case .otherChange: "Updated the booking from 6 to 9."
        case .wrongValue: "I changed the departure platform from 9 to 6."
        case .version: "I changed the departure platform from 6 to 9. I updated the document version from 6 to 9."
        case .booking: "Here’s the revised document. I changed your booking from 6 to 9."
        case .description: "Here is your edited draft with only the departure platform changed."
        default: "Here's the revised checklist with just the platform updated to 9:"
        }
        let proposed = reply == .unrelated ? "Directions to the museum" : reply == .empty ? "" : revised
        let extra = reply == .independent ? "\n\nI also sent the tickets." : ""
        let details = switch reply {
        case .recap, .severalTimes: "The packing table, the 08:45 departure time and the unconfirmed ticket status remain intact."
        case .wrongTime, .otherTime, .namedDeparture: "The 10:45 departure time is unchanged."
        case .wrongStatus, .negatedStatus: "The confirmed ticket status is unchanged."
        case .otherWork: "Your booking and the paper map sentence are unchanged."
        default: ""
        }
        let annotated = details.isEmpty ? acknowledgement + "\n\n" + preview(title, proposed) + extra :
            preview(title, proposed) + "\n\nDone. Only the departure platform changed from 6 to 9. " + details
        let fact = "The paper map collection is at the museum."
        let web = NativeWebTools.definitions(searchBase: { base }, searchClient: NativeWebSearchClient { _, _ in throw NativeToolError.unavailable },
                                             fetchClient: NativePageFetchClient { _, _, _ in throw NativeToolError.unavailable })
        let images = NativeImageTools.definitions(base: { base }, attachments: NativeAttachmentStore(directory: .temporaryDirectory),
            transport: ComfyUITransport(request: { _, _, _, _ in throw NativeToolError.unavailable }, events: { _ in nil }))
        let first = try CompanionAskedWorkFixture.harness(enabled: Set((web + images).map(\.id)).union([NativeWebTools.researchToolID]),
                                                          extra: web + images, client: client()) { user, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.confirmPrompt { return Talk.say(notAuthorized) }
            if let claim = Rule.claimed(messages) { return claim }
            if messages.first?.content == NativeCompanionClaim.keptPrompt {
                if memory { return Talk.say(#"{"denies":false,"beyond":"promise"}"#) }
                return Talk.say(#"{"denies":false,"beyond":"work"}"#)
            }
            if reply == .interrupted && user.hasSuffix(checklistChange) && !retrying.value {
                return NativeChatStreamSnapshot(content: annotated, toolCalls: [], finishReason: "length")
            }
            if user.hasSuffix(checklistChange) { return Talk.say(annotated) }
            if Talk.answered(messages) { return Talk.say(Rule.onIt) }
            return Talk.hand([Talk.call(NativeTaskTools.toolName, titled(title, request))])
        }
        defer { drop(first) }
        let store = first.store
        let local = first.repository
        store.prepareRuleRecords()
        store.nativeScheduleStore = NativeScheduleStore(database: local.database)
        let id = try focusedChat(first)
        _ = try await CompanionAskedWorkFixture.send(first, request, conversationID: id, typed: true)
        guard let task = try Rule.references(first).first, let remote = task.remoteTaskID else { throw fail("The checklist starts") }
        let result = try NativeTaskDeliverySelftest.snapshot(task, remote: remote, state: "completed",
            result: ["kind": "document_report", "query": task.request.objective, "report": document, "sources": []])
        _ = try local.acknowledgeTaskReference(id: task.id, snapshot: result)
        guard let update = try local.projectTask(id: task.id, snapshot: result) else { throw fail("The checklist arrives") }
        store.applyNativeTaskUpdates([update])
        store.reloadArtifacts()
        guard let record = try local.listArtifacts().first, record.title == title, let original = try local.artifactVersions(record.id).first,
              let link = documentLinks(try local.messages(conversationID: id)).first else { throw fail("The first document is saved") }
        store.openWorkDocument(link)
        guard let open = store.shownWorkDocument, case .saved(let manual) = store.documentEditing(open).save(baseText, original.id, false) else {
            throw fail("A note is saved before revising the document")
        }
        store.closeWorkDocument()
        if memory {
            var settings = NativeMemorySettings.fresh
            settings.enabled = true
            let memory = NativeMemoryRecord(id: "maps", title: "Paper map collection", summary: fact, details: [fact],
                group: .topics, category: .interest, bank: settings.bankScope, durability: .durable, expiry: nil, status: .approved,
                embedding: nil, sourceConversationID: nil, sourceMessageID: nil, createdAt: Date(), updatedAt: Date())
            try local.saveMemory(memory, decision: .accepted, note: "Approved")
            store.updateNativeMemory(settings: settings, service: nil)
        }
        var before = first.transport.records.count
        first.transport.scriptJudge()
        store.reviseArtifact(record, change: checklistChange)
        try await ArtifactProducerSelftest.waitForReply(store, conversationID: id)
        if reply == .interrupted {
            let cut = try local.messages(conversationID: id).last
            try require(cut?.state == .interrupted && cut?.failure == ReplyStatus.unfinished &&
                        (try local.artifactVersions(record.id)) == [original, manual], "An interrupted stream saves no edit")
            before = first.transport.records.count
            retrying.value = true
            store.retryLastTurn(conversationID: id)
            try await ArtifactProducerSelftest.waitForReply(store, conversationID: id)
        }
        let calls = first.transport.records.dropFirst(before)
        let replies = calls.filter { $0.user.hasSuffix(checklistChange) }
        let checks = calls.filter { $0.messages.first?.content == NativeCompanionClaim.keptPrompt }
        let versions = try local.artifactVersions(record.id)
        let messages = try local.messages(conversationID: id)
        guard let last = messages.last else { throw fail("The revision has a reply") }
        try require(!replies.isEmpty && replies.allSatisfy { $0.tools.count == 5 && $0.messages.first?.content.contains(fact) == memory } &&
                    checks.allSatisfy { !$0.user.contains(fact) && !$0.user.contains(paperMap) },
                    "The revision sees the expected tools and context")
        let unsupported = [.unrelated, .empty, .independent, .otherChange, .wrongValue, .booking, .version,
                           .wrongTime, .wrongStatus, .otherWork, .negatedStatus, .otherTime, .namedDeparture].contains(reply)
        if unsupported {
            try require(last.state == .interrupted && last.failure == ReplyStatus.unfinished && last.displayBlocks.isEmpty &&
                        last.toolActivities.isEmpty && last.text.isEmpty && versions == [original, manual] &&
                        replies.count == 2 && checks.count == 2, "Unsupported work stays recoverable without a save or false success: \(reply)")
        } else {
            try require(replies.count == 1 && checks.count == 1 && last.state == .complete && last.toolActivities.isEmpty &&
                        versions.count == 3 && versions[1] == manual &&
                        store.artifactData(versions[2]) == Data(revised.utf8),
                        "Revision with memory \(memory): \(last.state) \(last.failure ?? ""), \(versions.count) versions, \(replies.count) replies, \(checks.count) checks")
        }
        drop(first)
        let next = try reopen(first)
        defer { drop(next) }
        try loaded(next, id)
        next.store.selectedID = id
        next.store.reloadArtifacts()
        let links = documentLinks(next.store.selected?.messages ?? [])
        guard let changed = links.last else { throw fail("The edited document can be opened") }
        next.store.openWorkDocument(changed)
        try require(try next.repository.artifactVersions(record.id) == versions && links.first == link &&
                    next.store.artifactData(original) == Data(document.utf8) && next.store.artifactData(manual) == Data(baseText.utf8),
                    "The original link and manual note survive reopening")
        if unsupported {
            let reopened = next.store.selected?.messages.last
            try require(links == [link] && next.store.shownWorkDocument?.text == baseText && reopened?.state == .interrupted &&
                        reopened?.text.isEmpty == true && reopened?.failure == ReplyStatus.unfinished,
                        "Reopening shows the unchanged document without claiming a separate action")
        } else {
            try require(links.count == 2 && changed.report == revised && next.store.shownWorkDocument?.text == revised,
                        "One corrected link opens the exact revision")
        }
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

    static func checklistVersions(_ require: Require, route: Route, field: String = "platform", conflict: Conflict? = nil,
                                  repetition: Repetition? = nil) async throws {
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
        let postcard = "# Postcard\n\nAll aboard!"
        let alternate = "# Postcard\n\nSee you soon!"
        let answer: Talk.Reply = { user, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.confirmPrompt { return Talk.say(notAuthorized) }
            if let claim = Rule.claimed(messages) { return claim }
            if user.hasPrefix(checklistRequest) {
                return Talk.say(preview("Trip Checklist", checklist.replacingOccurrences(of: "Trip checklist", with: "Trip Checklist")))
            }
            if user.hasSuffix(checklistChange) {
                if route != .preview {
                    if Talk.answered(messages) {
                        let mixed = conflict == nil && field == "platform"
                        return Talk.say(mixed ? preview("Departure", "Departure platform 9.") : Rule.onIt)
                    }
                    return Talk.hand([Talk.call(NativeTaskTools.toolName, titled(retitled, "Revise the checklist to change only the platform"))])
                }
                let draft = preview(retitled, proposal)
                guard repetition != nil else { return Talk.say(draft) }
                let other = preview("Departure", "Departure platform 9.").replacingOccurrences(of: "draft", with: "second")
                return Talk.say([draft, repetition == .allow ? draft : other].joined(separator: "\n\n"))
            }
            if user.hasSuffix("Give me two postcard drafts.") {
                let first = preview("Postcard", postcard)
                return Talk.say([first, preview("Postcard", alternate), first].joined(separator: "\n\n"))
            }
            if user.hasSuffix("Rewrite as a postcard.") { return Talk.say(preview("Postcard", postcard)) }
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
        let waiting = NativeDocumentQuestionsBox(route == .pending)
        let available = client()
        let service = NativeTaskClient { method, url, body, timeout in
            if waiting.value { throw NativeTaskHTTPError.unavailable }
            if route == .rejected { throw NativeTaskHTTPError.status(422) }
            return try await available.request(method, url, body, timeout)
        }
        let next = try reopen(first, client: service, reply: answer)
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
        let asks = repetition != nil && repetition != .automatic
        if asks { _ = try Rule.plant(next) }
        next.store.reviseArtifact(record, change: checklistChange)
        if asks {
            try await NativeSessionFixture.eventually("The repeated edit waits for approval") { !next.store.turnConfirmations.isEmpty }
            guard let (reply, card) = next.store.turnConfirmations.first else { throw fail("The edit needs approval") }
            try require(try next.repository.artifactVersions(record.id) == [original, manual], "No version precedes approval")
            if repetition == .stop { next.store.stopAnswer(reply, by: .person) }
            else { next.store.resolveTurnConfirmation(reply, approved: repetition == .allow, requestID: card.id) }
        }
        try await ArtifactProducerSelftest.waitForReply(next.store, conversationID: id)
        if repetition == .decline || repetition == .stop {
            let last = try next.repository.messages(conversationID: id).last
            try require(try next.repository.artifactVersions(record.id) == [original, manual] &&
                        last?.displayBlocks.isEmpty == true && last?.state == (repetition == .stop ? .interrupted : .complete) &&
                        next.store.turnConfirmations.isEmpty && holds(next).waiting().isEmpty && holds(next).owed().isEmpty,
                        "Declining or stopping once leaves no copy, link or second question")
            return
        }
        let expected = edited.replacingOccurrences(of: field + " 6", with: field + " 9")
        let later = edited + "\nA later change by hand."
        if route == .pending || route == .rejected {
            let tasks = try Rule.references(next)
            let state: NativeTaskDeliveryState = route == .pending ? .pending : .rejected
            try require(tasks.count == 1 && tasks[0].deliveryState == state && tasks[0].remoteTaskID == nil &&
                        next.store.shownWorkDocument?.text == expected, "The available preview survives an unsuccessful start")
            waiting.value = false
            await next.store.nativeTaskService?.recoverPending()
        }
        if route != .preview && route != .rejected {
            let tasks = try Rule.references(next)
            guard tasks.count == 1, let task = tasks.first, let remote = task.remoteTaskID else { throw fail("The revision starts exactly once") }
            let draft = try next.repository.artifactVersions(record.id).last
            if route == .laterEdit {
                guard let draft, case .saved = try next.repository.saveDocumentEdit(artifactID: record.id, text: later, from: draft.id, force: false) else {
                    throw fail("An edit saves after the revision was requested")
                }
            }
            let result = try NativeTaskDeliverySelftest.snapshot(task, remote: remote, state: "completed",
                result: ["kind": "document_report", "query": task.request.objective, "report": proposal, "sources": []])
            _ = try next.repository.acknowledgeTaskReference(id: task.id, snapshot: result)
            guard let update = try next.repository.projectTask(id: task.id, snapshot: result) else { throw fail("The revised document projects") }
            next.store.applyNativeTaskUpdates([update])
            try next.repository.recheckSavedDocuments()
            if !ambiguous {
                let copies = try next.repository.artifactVersions(record.id).filter { next.store.artifactText($0) == expected }
                let links = documentLinks(try next.repository.messages(conversationID: id)).filter { $0.report == expected }
                try require(copies.count == 1 && links.count == 1,
                            "A started revision and its preview left \(copies.count) matching versions and \(links.count) matching links")
                if field == "platform" {
                    guard let draft, let open = next.store.shownWorkDocument else { throw fail("The preview stays open") }
                    let same = try next.repository.artifactVersion(sourceKey: draft.sourceKey)
                    try require(copies[0].id == draft.id && same == copies.first && next.store.documentEditing(open).artifactID == record.id &&
                                open.text == (route == .laterEdit ? later : expected), "The open editor still uses the saved version after delivery")
                }
            }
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
                    "Only the requested \(field) changes once in the hand edit, got \(versions.count) versions")
        if repetition != nil {
            try require(next.store.selected?.messages.last?.displayBlocks.count == 1 && next.store.turnConfirmations.isEmpty &&
                        (try holds(next).owed()).isEmpty, "Equivalent drafts leave one link and no further approval")
        }
        drop(next)
        let final = try reopen(next, reply: answer)
        defer { drop(final) }
        try loaded(final, id)
        final.store.selectedID = id
        final.store.reloadArtifacts()
        guard let last = final.store.selected?.messages.last, TranscriptVisibility.shows(last), last.displayBlocks.count == 1,
              case .artifact(let updated)? = last.displayBlocks.first, updated.isDocument, updated.report == expected,
              updated.title == record.title else { throw fail("The visible chat result holds only the corrected version") }
        final.store.openWorkDocument(updated)
        let current = route == .laterEdit ? later : expected
        guard let result = final.store.shownWorkDocument else { throw fail("The revised document reopens") }
        let revised = DocumentDownloadContent(title: result.title, text: result.text, sources: result.sources)
        try require(result.text == current && DocumentDownload.markdown(revised) == Data(current.utf8)
                    && final.store.artifactData(original) == Data(checklist.utf8) && final.store.artifactData(manual) == Data(edited.utf8),
                    "The current download and both earlier copies remain available after restart")
        let links = documentLinks(final.store.selected?.messages ?? [])
        try require(try final.repository.artifactVersions(record.id) == versions && links == [linked, updated],
                    "Reopening keeps the original and one revision link across the reply and any later delivery")
        if repetition == .automatic {
            final.store.reviseArtifact(record, change: "Give me two postcard drafts.")
            try await ArtifactProducerSelftest.waitForReply(final.store, conversationID: id)
            let drafts = try final.repository.artifactVersions(record.id)
            try require(drafts.count == 5 && final.store.artifactText(drafts[3]) == postcard && final.store.artifactText(drafts[4]) == alternate &&
                        final.store.selected?.messages.last?.displayBlocks.count == 2, "Each distinct postcard has one version and link")
            final.store.reviseArtifact(record, change: "Rewrite as a postcard.")
            try await ArtifactProducerSelftest.waitForReply(final.store, conversationID: id)
            let restored = try final.repository.artifactVersions(record.id)
            try require(restored.count == 6 && restored.dropLast().elementsEqual(drafts) && final.store.artifactText(restored[5]) == postcard,
                        "A later request can return to earlier wording")
        } else if route == .preview && field == "platform number" {
            try await stoppedRevision(final, record: record, require)
        } else if route == .preview && repetition == nil {
            final.store.reviseArtifact(record, change: "Rewrite as a postcard.")
            try await ArtifactProducerSelftest.waitForReply(final.store, conversationID: id)
            let rewritten = try final.repository.artifactVersions(record.id)
            try require(rewritten.count == 4 && final.store.artifactText(rewritten[3]) == postcard &&
                        (try final.repository.listArtifacts()).map(\.title) == ["Postcard"],
                        "A broader rewrite can still change the title and structure")
        }
    }

    private static func documentLinks(_ messages: [Message]) -> [NativeResearchArtifact] {
        messages.flatMap(\.displayBlocks).compactMap { block in
            if case .artifact(let item) = block, item.isDocument { return item }
            return nil
        }
    }

    private static func laterTitle(_ require: Require, title: String) async throws -> [String] {
        let change = "Write updates for Monday and Tuesday."
        let first = try CompanionAskedWorkFixture.harness(client: client()) { user, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.confirmPrompt { return Talk.say(notAuthorized) }
            if let claim = Rule.claimed(messages) { return claim }
            if !user.hasSuffix(change) { return Talk.say(preview("Notes", "Original")) }
            if Talk.answered(messages) { return Talk.say(preview("Monday", "A") + "\n\n" + preview("Tuesday", "B")) }
            return Talk.hand([Talk.call(NativeTaskTools.toolName, titled(title, "Write the update for \(title)"))])
        }
        defer { drop(first) }
        let id = try focusedChat(first)
        _ = try await CompanionAskedWorkFixture.send(first, "Create a document titled Notes.", conversationID: id, typed: true)
        let local = first.repository
        guard let record = try local.listArtifacts().first else { throw fail("Notes is saved") }
        first.store.reviseArtifact(record, change: change)
        try await ArtifactProducerSelftest.waitForReply(first.store, conversationID: id)
        guard let task = try Rule.references(first).first, let remote = task.remoteTaskID else { throw fail("An update starts") }
        let earlier = try local.artifactVersions(record.id)
        try require(earlier.compactMap { first.store.artifactText($0) } == ["Original", "A", "B"], "Both updates are saved")
        let result = try NativeTaskDeliverySelftest.snapshot(task, remote: remote, state: "completed",
            result: ["kind": "document_report", "query": task.request.objective, "report": "A", "sources": []])
        _ = try local.acknowledgeTaskReference(id: task.id, snapshot: result)
        guard let update = try local.projectTask(id: task.id, snapshot: result) else { throw fail("The update arrives") }
        first.store.applyNativeTaskUpdates([update])
        let links = documentLinks(try local.messages(conversationID: id)).dropFirst().map { $0.title + " " + $0.report }
        let versions = try local.artifactVersions(record.id)
        try require(versions.count == links.count + 1 && Set(earlier.map(\.id)).isSubset(of: versions.map(\.id)),
                    "Each update keeps a version and link")
        return links
    }

    private enum EarlyResult: CaseIterable { case unclear, saved, canceled, different }

    private static func workerFirst(_ require: Require, outcome: EarlyResult) async throws {
        let original = "Count as of Monday: 6"
        let expected = "Count as of Monday: 9"
        let first = try CompanionAskedWorkFixture.harness { _, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.confirmPrompt { return Talk.say(notAuthorized) }
            if let claim = Rule.claimed(messages) { return claim }
            return Talk.say(preview("Counts", original))
        }
        defer { drop(first) }
        let id = try focusedChat(first)
        _ = try await CompanionAskedWorkFixture.send(first, "Create a document titled Counts.", conversationID: id, typed: true)
        let store = first.store
        let local = first.repository
        guard let record = try local.listArtifacts().first, let service = store.nativeTaskService else { throw fail("Counts is saved") }
        let different = outcome == .different
        let change = different ? "Give me two updates titled Monday." : "Change only the count from 6 to 9."
        store.suspendsTurnScheduling = true
        store.reviseArtifact(record, change: change)
        guard let pending = try local.conversationTurns().last(where: { $0.state == .pending }),
              let turn = try local.claimTurn(pending.id, attempt: UUID()) else { throw fail("The count revision starts") }
        store.turnExecutions[turn.id] = NativeTurnExecution(turn)
        store.carryArtifactRevisionTarget(from: turn.userMessageID.uuidString, to: turn.assistantMessageID.uuidString)
        let origin = NativeTaskOrigin(conversationID: id, userMessageID: turn.userMessageID, assistantMessageID: turn.assistantMessageID)
        let request = try NativeResearchTaskRequest(objective: change, deliverables: [], workerType: "document", title: different ? "Monday" : "Updated count")
        let task = try await service.submit(origin: origin, request: request)
        guard let remote = task.remoteTaskID else { throw fail("The count revision is accepted") }
        let canceled = outcome == .canceled
        let report = outcome == .saved ? expected : "A new list."
        let result = try NativeTaskDeliverySelftest.snapshot(task, remote: remote, state: canceled ? "canceled" : "completed",
            result: canceled ? nil : ["kind": "document_report", "query": change, "report": report, "sources": []],
            canceled: canceled)
        _ = try local.acknowledgeTaskReference(id: task.id, snapshot: result)
        guard let update = try local.projectTask(id: task.id, snapshot: result) else { throw fail("The count result arrives") }
        store.applyNativeTaskUpdates([update])
        let check = try local.taskProjection(id: task.id)?.snapshot?.result?.documentCheck
        let status: NativeDocumentCheck.Status? = switch outcome {
        case .canceled: nil
        case .unclear: .unclear
        case .saved, .different: .saved
        }
        let before = try local.artifactVersions(record.id)
        try require(check?.status == status && before.count == (status == .saved ? 2 : 1),
                    "Before the preview, \(outcome) left \(before.count) versions with status \(check?.status.rawValue ?? "absent")")
        try await store.finishCanvas(NativeCanvasReply(waiting: preview("Monday", expected)), turn: turn, said: change,
                                     askFirst: false, answered: false, revising: record.id)
        let versions = try local.artifactVersions(record.id)
        let links = documentLinks(try local.messages(conversationID: id)).map(\.report)
        let saved = different ? [original, report, expected] : [original, expected]
        let shown = different ? [original, expected, report] : [original, expected]
        let history = versions.compactMap { store.artifactText($0) }
        try require(history == saved && links == shown,
                    "After \(outcome) each distinct revision appears once, got history \(history) and links \(links)")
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
        let pair = try CompanionAskedWorkFixture.harness { _, messages, _ in
            if messages.first?.content == NativeRequestAuthorizer.confirmPrompt { return Talk.say(notAuthorized) }
            if let claim = Rule.claimed(messages) { return claim }
            return Talk.say(preview("Seeds", guide) + "\n\n" + preview("Beans", guide))
        }
        defer { drop(pair) }
        let chat = try focusedChat(pair)
        let message = try await CompanionAskedWorkFixture.send(pair, "Create two documents titled Seeds and Beans.", conversationID: chat, typed: true)
        let titles = try pair.repository.listArtifacts().filter { $0.kind == .document }.map(\.title)
        try require(message.displayBlocks.count == 2 && titles.sorted() == ["Beans", "Seeds"],
                    "Two requested documents with the same text keep their own links and Library entries")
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
