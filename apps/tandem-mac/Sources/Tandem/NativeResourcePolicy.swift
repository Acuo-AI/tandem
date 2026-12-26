import Foundation

struct NativeResourcePolicy: Equatable, Hashable, Sendable {
    static let defaultContextTokens = 32_000
    static let charactersPerToken = 3
    static let replyShareDivisor = 4
    static let reasoningShareDivisor = 2
    static let wrapperReserveTokens = 192
    static let messageOverheadBytes = 32
    static let shortestSectionCharacters = 400
    static let maximumShrinks = 2
    static let headingCharacters = 200
    static let instructionCharacters = 500
    static let titleCharacters = 120
    static let condenseShrinkPercent = 90
    static let materialShareDivisor = 2
    static let condenseInputMultiple = 4
    static let legacyMaximumSources = 14
    static let searchResultsPerQuestion = 4
    static let pageCharacters = 2_000
    static let reviewCharacters = 300
    static let urlBytes = 1_024
    static let noteLineCharacters = 100
    static let keptNoteLines = 16
    static let progressSources = 6
    static let wireEncodingMultiple = 2
    static let roundingStep = 10_000
    static let batchJoinBytes = 8
    static let minimumPartBytes = 64
    static let contextLookupSeconds = 4
    static let jobBytes = 1_048_576
    static let jobFrameBytes = 16_384
    static let noteQuestionCharacters = 40
    static let searchQueryWords = 8
    static let searchQueryCharacters = 100
    static let maximumRequestedBullets = 20
    static let legacyPromptBytes = 24_000
    static let legacyResearchReportCharacters = 16_000
    static let legacySourceCharacters = 1_500
    static let companionReportScalars = 40_000
    static let companionNoteScalars = 240
    static let companionStepScalars = 20_000
    static let summaryCharacters = 280
    static let companionCheckpointReserveBytes = 16_384
    static let companionUnknownMessageBytes = 4_096
    static let companionSeparatorBytes = 2
    static let companionMarkerBytes = 64
    static let companionEffects = 64
    static let companionDecisionScalars = 2_000
    static let companionLabelScalars = 120
    static let companionArgumentCharacters = 512
    static let companionCallOverheadBytes = 96
    static let companionToolReserveBytes = 32_768
    static let companionShortestResultBytes = 1_024
    static let companionShortestReportScalars = 1_000
    static let companionClosingReserveBytes = 16_384
    static let companionReplyReserveBytes = 65_536
    static let companionAnswerBytes = 16_384
    static var savedResultBytes: Int { NativeTaskStore.maximumJSONBytes }
    static var savedSnapshotBytes: Int { NativeTaskStore.maximumSnapshotBytes }
    static var requestBytes: Int { NativeTaskStore.maximumJSONBytes - jobFrameBytes }

    static let reasons: [String: String] = [
        "defaultContextTokens": "Used only when neither the endpoint's model list nor the Context length ceiling setting gives a context size.",
        "charactersPerToken": "A cautious count of characters per token, so a prompt sized from tokens still fits.",
        "replyShareDivisor": "With no Max output tokens set, a quarter of the context is left free for the reply.",
        "reasoningShareDivisor": "When reasoning is on, half of the reply room is left for the reasoning.",
        "wrapperReserveTokens": "Room for the JSON wrapper around the text of a reply.",
        "messageOverheadBytes": "Bytes each message adds on the wire beyond its text.",
        "shortestSectionCharacters": "The reply room never counts as less than this, and asking again for shorter notes never asks for less, so the notes stay useful.",
        "maximumShrinks": "How many times one step is asked again on its own, for any reason, before the work pauses with Retry.",
        "headingCharacters": "A section heading is one short line.",
        "instructionCharacters": "A section's scope note in the plan is a short description, not content.",
        "titleCharacters": "A derived title is one short line.",
        "condenseShrinkPercent": "Each condensing pass must bring the material under this share of its size, or the work pauses instead of looping.",
        "materialShareDivisor": "The brief and inputs may use half of the prompt room, leaving the rest for the plan, the section being written and its draft.",
        "condenseInputMultiple": "One part sent for condensing is at most four times the notes it may return, so the notes can keep everything that matters.",
        "legacyMaximumSources": "Research started before this policy keeps the source count it started with.",
        "searchResultsPerQuestion": "How many search results are read for each sub-question. This sets how widely research looks, not how much it can write.",
        "pageCharacters": "How much of one fetched page is kept as a source, so a single long page doesn't crowd out the rest.",
        "reviewCharacters": "The short look over gathered pages before the write-up only reads the start of each source.",
        "urlBytes": "A source address longer than this is not a usable link.",
        "noteLineCharacters": "A troubleshooting note about one step is one short line.",
        "keptNoteLines": "Only the latest troubleshooting notes are kept with the work.",
        "wireEncodingMultiple": "A prompt's text can take up to twice its size once encoded for sending, from escaped quotes and line breaks.",
        "jobBytes": "One model request travels inside the app as a job of at most this many bytes, so prompts stay under it even for models with very large context windows.",
        "jobFrameBytes": "Room in that job for everything around the prompt: ids, digests and the request settings.",
        "roundingStep": "Sizes told to the person are rounded to a figure read at a glance.",
        "batchJoinBytes": "Room for the blank line that joins one source fragment to the next in a batch of notes.",
        "minimumPartBytes": "A part is never smaller than this, so one character and its source label always fit.",
        "contextLookupSeconds": "Starting work waits at most this long for the model list before using the setting or the default, well inside the time a start may take.",
        "progressSources": "A progress update names only the first few new sources, so it stays inside one update's size.",
        "noteQuestionCharacters": "A troubleshooting note quotes only the start of the search it is about.",
        "searchQueryWords": "A web search is a few plain words. A whole planning sentence finds nothing or only pages that match its names.",
        "searchQueryCharacters": "A search query longer than this is cut back to its first words before it is sent.",
        "maximumRequestedBullets": "A brief asking for an exact number of bullets is followed exactly up to this many. A larger list is written as a normal document.",
        "legacyPromptBytes": "Documents started before this policy keep the prompt size they started with.",
        "legacyResearchReportCharacters": "Research started before this policy keeps the report size it started with.",
        "legacySourceCharacters": "Research started before this policy keeps the source size it started with.",
        "companionReportScalars": "Where a finished report used to be cut. A report is now saved whole up to the local store's result size, and checks are written against this size.",
        "companionNoteScalars": "A companion's note about one action is one short line.",
        "companionStepScalars": "The longest description of the step companion work stopped on.",
        "companionCheckpointReserveBytes": "Room kept free in companion work's saved progress for the next step's bookkeeping.",
        "companionUnknownMessageBytes": "The size assumed for a message whose encoded size can't be measured, so space is never underestimated.",
        "companionSeparatorBytes": "The separator between messages in the saved transcript.",
        "companionMarkerBytes": "Room for the short marker added where a long result is cut, and for each message's framing.",
        "companionEffects": "Only the latest action notes are kept with companion work.",
        "companionDecisionScalars": "A question put to the person, or the description of a step, is kept short enough to read on a card.",
        "companionLabelScalars": "An answer button's label is one short line.",
        "companionArgumentCharacters": "A detail quoted from a tool call in a question is one short value.",
        "companionCallOverheadBytes": "The framing each tool call adds to the transcript beyond its arguments.",
        "companionToolReserveBytes": "Room kept free in the transcript for the reply that follows a tool result.",
        "companionShortestResultBytes": "A tool result always gets at least this much room, so the model sees enough of it to act.",
        "companionShortestReportScalars": "When a finished report has to be shortened to save, it is never cut below this.",
        "companionClosingReserveBytes": "Room kept free before the final write-up, so it can always be written.",
        "companionReplyReserveBytes": "Room kept free in saved progress for the model's next reply.",
        "companionAnswerBytes": "The most of one tool answer kept when the person's approval is replayed.",
        "summaryCharacters": "Finished work's one-line summary on its card and in the profile.",
        "savedResultBytes": "The app's local store holds one research result of at most this many bytes. A larger report fails with both numbers.",
        "requestBytes": "One saved request, with its brief and everything to include, must fit the app's local store with room left for the rest of the request.",
        "savedSnapshotBytes": "The app's local store holds one snapshot of at most this many bytes.",
    ]

    let contextTokens: Int?
    let outputTokens: Int?
    let reasoning: Bool

    init(contextTokens: Int?, outputTokens: Int?, reasoning: Bool) {
        self.contextTokens = contextTokens.flatMap { $0 > 0 ? $0 : nil }
        self.outputTokens = outputTokens.flatMap { $0 > 0 ? $0 : nil }
        self.reasoning = reasoning
    }

    init(_ binding: NativeTaskAdmissionBinding?) {
        self.init(contextTokens: binding?.contextTokens, outputTokens: binding?.outputTokens, reasoning: binding?.reasoning == true)
    }

    var legacy: Bool { contextTokens == nil }

    var context: Int { contextTokens ?? Self.defaultContextTokens }

    var replyTokens: Int {
        if let outputTokens { return min(outputTokens, context / 2) }
        return context / Self.replyShareDivisor
    }

    var promptBytes: Int {
        if legacy { return Self.legacyPromptBytes }
        let fits = max(1, (context - replyTokens) * Self.charactersPerToken)
        return min(fits, Self.jobBytes / Self.wireEncodingMultiple - Self.jobFrameBytes)
    }

    var wireBytes: Int { promptBytes * Self.wireEncodingMultiple }

    var replyCharacters: Int {
        let room = max(0, replyTokens - Self.wrapperReserveTokens) / (reasoning ? Self.reasoningShareDivisor : 1)
        return max(Self.shortestSectionCharacters, room * Self.charactersPerToken)
    }

    var researchReportCharacters: Int { legacy ? Self.legacyResearchReportCharacters : Self.savedResultBytes }

    var sourceCharacters: Int? { legacy ? Self.legacySourceCharacters : nil }

    static func wireCost(_ scalar: Unicode.Scalar) -> Int {
        switch scalar.value {
        case 0x22, 0x5C: return 4
        case 0x2F: return 2
        case 0x08, 0x09, 0x0A, 0x0C, 0x0D: return 3
        case 0..<0x20: return 7
        default: return String(scalar).utf8.count
        }
    }

    static func wireCost<S: StringProtocol>(_ text: S) -> Int {
        text.unicodeScalars.reduce(0) { $0 + wireCost($1) }
    }

    static func encodedSize(_ messages: [NativeTaskGenerationMessage]) -> Int {
        (try? NativeTaskGenerationJob.wireBytes(messages, tools: nil)) ?? Int.max
    }

    func fits(_ messages: [NativeTaskGenerationMessage]) -> Bool {
        legacy ? Self.promptSize(messages) <= promptBytes : Self.encodedSize(messages) <= wireBytes
    }

    var materialBytes: Int {
        let snapshotRoom = Self.savedSnapshotBytes - Self.requestBytes - 4 * Self.jobFrameBytes
        return max(1, min(wireBytes / Self.materialShareDivisor, snapshotRoom))
    }

    static func parts(_ items: [String], budget: Int, prefix: (Int) -> String = { _ in "" }) -> [String] {
        let room = max(budget, minimumPartBytes)
        var pieces: [String] = []
        for (index, item) in items.enumerated() {
            var lead = String.UnicodeScalarView()
            var leadCost = 0
            for scalar in prefix(index).unicodeScalars {
                let cost = wireCost(scalar)
                if leadCost + cost > room / 2 { break }
                lead.append(scalar)
                leadCost += cost
            }
            let space = room - leadCost
            let scalars = Array(item.unicodeScalars)
            var start = 0
            while start < scalars.count {
                var end = start
                var used = 0
                var lastBreak: Int?
                while end < scalars.count, used + wireCost(scalars[end]) <= space {
                    used += wireCost(scalars[end])
                    if scalars[end] == " " || scalars[end] == "\n" { lastBreak = end + 1 }
                    end += 1
                }
                if end == start { end = start + 1 }
                if end < scalars.count, let lastBreak, lastBreak > start { end = lastBreak }
                var piece = lead
                piece.append(contentsOf: scalars[start..<end])
                pieces.append(String(piece))
                start = end
            }
        }
        let separator = wireCost("\n\n")
        var grouped: [String] = []
        var current = ""
        var used = 0
        for piece in pieces {
            let cost = wireCost(piece)
            if !current.isEmpty, used + separator + cost <= room {
                current += "\n\n" + piece
                used += separator + cost
            } else {
                if !current.isEmpty { grouped.append(current) }
                current = piece
                used = cost
            }
        }
        if !current.isEmpty { grouped.append(current) }
        return grouped
    }

    static func promptSize(_ messages: [NativeTaskGenerationMessage]) -> Int {
        messages.reduce(0) { total, message in
            var content = Substring(message.content)
            if let block = message.content.range(of: "\n\n" + NativePreferencePrompt.header) { content = message.content[..<block.lowerBound] }
            return total + message.role.utf8.count + content.utf8.count + messageOverheadBytes
        }
    }

    static func roundedUp(_ value: Int) -> Int { (value + roundingStep - 1) / roundingStep * roundingStep }

    static func planTooLarge(needed: Int, room: Int) -> String {
        "This document would need about \(NativeTaskInputSize.grouped(roundedUp(needed))) characters, and Tandem can save up to about \(NativeTaskInputSize.grouped(room)) in one document. Ask for it as two documents."
    }

    static func tooLarge(_ characters: Int, limit: Int, document: Bool) -> String {
        let size = NativeTaskInputSize.grouped(characters)
        let room = NativeTaskInputSize.grouped(limit / roundingStep * roundingStep)
        return document
            ? "The finished document is \(size) characters, and Tandem can save up to about \(room) in one document. Ask for it as two documents."
            : "The finished report is \(size) characters, and Tandem can save up to about \(room) in one report. Ask for a narrower report."
    }
}

struct NativeWindowReading: Equatable, Sendable {
    static let assumed = 128_000
    var evidence = NativeWindowEvidence()
    var previous: Int?
    var inferred: Int?
    var checked = false
    var configured: Int?
    var ceiling: Int?

    var awaitingLoad: Bool { evidence.needsLoadedSize && evidence.tokens == nil && configured == nil }

    func needsSize(for bytes: Int) -> Bool {
        awaitingLoad && bytes > NativeResourcePolicy.legacyPromptBytes
    }

    var offered: NativeModelWindow? {
        if let configured {
            return NativeModelWindow(tokens: configured, source: .configured, reportedTokens: evidence.tokens)
        }
        if let tokens = evidence.tokens { return .reported(tokens) }
        if let inferred, !evidence.needsLoadedSize { return NativeModelWindow(tokens: inferred, source: .inferred) }
        if evidence.needsLoadedSize || evidence.conflicting { return nil }
        return checked ? NativeModelWindow(tokens: Self.assumed, source: .assumed) : nil
    }

    var effective: NativeModelWindow? {
        guard let ceiling, ceiling > 0, ceiling < (offered?.tokens ?? Int.max) else { return offered }
        return NativeModelWindow(tokens: ceiling, source: .ceiling, reportedTokens: evidence.tokens)
    }

    mutating func accept(_ next: NativeWindowEvidence) {
        if evidence.instance != next.instance || next.tokens != nil { inferred = nil }
        previous = next.tokens == nil ? evidence.tokens ?? previous : nil
        let knownSilent = evidence.needsLoadedSize
        evidence = next
        if knownSilent && next.tokens == nil { evidence.needsLoadedSize = true }
        checked = true
    }
}

@MainActor
final class NativeModelContext: ObservableObject {
    static let shared = NativeModelContext()
    private var known: [String: Int] = [:]
    @Published private var observations: [String: NativeWindowReading] = [:]
    private var lookups: [String: Task<Void, Never>] = [:]
    private var generations: [String: UUID] = [:]
    private var pendingConfigs: [String: NativeChatConfig] = [:]

    nonisolated static func key(_ base: URL, _ model: String, profile: String? = nil) -> String {
        let address = ((try? NativeTaskEngineIdentity(base))?.base ?? base).absoluteString
        return (profile.map { "\($0.utf8.count):" + $0 + "\n" } ?? "") + address + "\n" + model
    }

    nonisolated static func key(_ config: NativeChatConfig) -> String {
        key(config.baseURL, config.model, profile: config.contextProfileID)
    }

    static func reported(_ profile: NativeTaskProfileBinding?) async -> NativeTaskProfileBinding? {
        guard var profile else { return nil }
        let id = key(profile.provider.base, profile.executionModel, profile: profile.profileID)
        await shared.settle(id: id)
        if let reading = shared.observations[id] {
            profile.contextTokens = reading.effective?.tokens
        } else if profile.contextTokens == nil {
            profile.contextTokens = shared.tokens(base: profile.provider.base, model: profile.executionModel)
        }
        return profile
    }

    static func window(base: URL, model: String, ceiling: Int?, profile: String? = nil, configured: Int? = nil) -> NativeModelWindow? {
        shared.reading(base: base, model: model, profile: profile, configured: configured, ceiling: ceiling).effective
    }

    static func room(base: URL, model: String, ceiling: Int?, profile: String? = nil, configured: Int? = nil) -> Int? {
        window(base: base, model: model, ceiling: ceiling, profile: profile, configured: configured)?.tokens
    }

    func reading(base: URL, model: String, profile: String?, configured: Int?, ceiling: Int?) -> NativeWindowReading {
        let id = Self.key(base, model, profile: profile)
        var value = observations[id] ?? NativeWindowReading(evidence: NativeWindowEvidence(tokens: known[Self.key(base, model)]))
        value.configured = configured
        value.ceiling = ceiling
        return value
    }

    func reading(_ config: NativeChatConfig) -> NativeWindowReading {
        reading(base: config.baseURL, model: config.model, profile: config.contextProfileID, configured: config.configuredWindow,
                ceiling: config.options.contextCeiling)
    }

    func tokens(base: URL, model: String) -> Int? {
        let key = Self.key(base, model)
        return observations[key]?.evidence.tokens ?? known[key]
    }

    func record(base: URL, contexts: [String: Int]) {
        for (model, tokens) in contexts where tokens > 0 { known[Self.key(base, model)] = tokens }
    }

    func checkTask(_ config: NativeChatConfig, binding: NativeTaskProfileBinding, messages: [NativeTaskGenerationMessage],
                   tools: [NativeToolSchema]?, phase: String) throws {
        let current = reading(config)
        let input = messages.map {
            NativeChatMessage(role: $0.role, content: $0.content, toolCallID: $0.toolCallID, toolCalls: $0.toolCalls ?? [])
        }
        if current.needsSize(for: NativeChatBudget.cost(input) + NativeChatBudget.cost(tools ?? [])) {
            throw NativeTaskGenerationFailure(code: NativeTaskWorkerFailures.contextCode)
        }
        let limit: Int?
        switch current.offered?.source {
        case .reported, .configured, .inferred:
            limit = current.effective?.tokens
        default:
            limit = [current.effective?.tokens, binding.contextTokens].compactMap { $0 }.min()
        }
        guard let limit else { return }
        let output = NativeTaskConfiguration.outputLimit(config.options)
        if NativeTaskTransportTiming.Phase(jobPhase: phase) == .work {
            let reserve = output ?? NativeTheseusWorker.defaultOutputTokens(contextTokens: limit)
            guard NativeTheseusWorker.requestTokens(messages, tools: tools) <= limit - reserve else {
                throw NativeTaskGenerationFailure(code: "input_limit")
            }
        } else {
            guard !NativeChatBudget.measure(input, schemas: tools ?? [], window: .ceiling(limit), outputTokens: output).over else {
                throw NativeTaskGenerationFailure(code: "input_limit")
            }
        }
    }

    func checkRequest(_ config: NativeChatConfig, model: String, messages: [NativeChatMessage], tools: [NativeToolSchema]) throws {
        let resolution = reading(base: config.baseURL, model: model, profile: config.contextProfileID,
                                 configured: config.model == model ? config.configuredWindow : nil,
                                 ceiling: config.options.contextCeiling)
        let measured = NativeChatBudget.measure(messages, schemas: tools, window: resolution.effective,
                                                 outputTokens: NativeTaskConfiguration.outputLimit(config.options))
        if resolution.needsSize(for: measured.used) {
            throw NativeChatClient.ClientError.server(NativeTaskWorkerFailures.contextMessage)
        }
        if measured.over {
            throw NativeChatClient.ClientError.server("This message and its tools won’t fit. Check the context size in Settings or shorten the message.")
        }
    }

    func afterReply(_ client: NativeChatClient, model: String) async {
        let config = client.config
        guard config.model == model, reading(config).awaitingLoad, !Task.isCancelled else { return }
        await refresh(config) { await client.contextEvidence() }
    }

    func rejected(_ error: Error, config: NativeChatConfig) {
        guard let bound = NativeWindowEvidence.rejection(error) else { return }
        let id = Self.key(config)
        var value = reading(config)
        value.inferred = bound
        value.previous = value.evidence.tokens
        value.evidence.tokens = nil
        value.checked = true
        invalidate(id)
        observations[id] = value
    }

    private func invalidate(_ id: String) {
        generations[id] = nil
        pendingConfigs[id] = nil
        lookups.removeValue(forKey: id)?.cancel()
    }

    func settle(base: URL, within limit: Duration = .seconds(NativeResourcePolicy.contextLookupSeconds)) async {
        await settle(id: Self.key(base, ""), within: limit)
    }

    private func settle(id: String, within limit: Duration = .seconds(NativeResourcePolicy.contextLookupSeconds)) async {
        guard let lookup = lookups[id] else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = NativeModelContextResume(continuation)
            Task { await lookup.value; once.resume() }
            Task { try? await Task.sleep(for: limit); once.resume() }
        }
    }

    func watch(base: URL, lookup: Task<Void, Never>) {
        lookups[Self.key(base, "")] = lookup
    }

    func prepare(_ config: NativeChatConfig?, transport: (any NativeChatTransport)?) async {
        guard let config, let client = transport?.contextClient,
              client.config == config, known[Self.key(config)] == nil else { return }
        await refresh(config) { await client.contextEvidence() }
    }

    func refresh(_ config: NativeChatConfig, lookup read: @escaping @Sendable () async -> NativeWindowEvidence) async {
        let id = Self.key(config)
        if let running = lookups[id] {
            if pendingConfigs[id] == config {
                await running.value
                await waitForReplacement(id)
                return
            }
            invalidate(id)
        }
        let generation = UUID()
        pendingConfigs[id] = config
        generations[id] = generation
        let lookup = Task { @MainActor in
            let found = await read()
            guard self.generations[id] == generation else { return }
            var value = self.reading(config)
            value.accept(found)
            self.observations[id] = value
            self.lookups[id] = nil
            self.generations[id] = nil
            self.pendingConfigs[id] = nil
        }
        lookups[id] = lookup
        await lookup.value
        await waitForReplacement(id)
    }

    private func waitForReplacement(_ id: String) async {
        while generations[id] != nil, let pending = lookups[id], !Task.isCancelled {
            await pending.value
        }
    }
}

final class NativeModelContextResume: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

    func resume() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }
}
