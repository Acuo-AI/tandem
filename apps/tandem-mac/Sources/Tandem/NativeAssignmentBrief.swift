import Foundation
import GRDB

final class NativeAssignmentDispatch: @unchecked Sendable {
    typealias Revisions = (rules: Int, grants: Int)
    private let lock = NSLock()
    private var issued: Revisions

    init(_ revisions: Revisions) {
        issued = revisions
    }

    func prepared(_ start: Revisions, _ sent: Revisions) throws {
        try lock.withLock {
            guard start == sent, sent.grants == issued.grants else {
                throw NativeTaskGenerationFailure(code: NativeTaskWorkerFailures.conflictCode)
            }
            issued = sent
        }
    }

    func validate(_ current: Revisions) throws {
        guard lock.withLock({ current == issued }) else {
            throw NativeTaskGenerationFailure(code: NativeTaskWorkerFailures.conflictCode)
        }
    }
}

struct NativeAssignmentProgress: Codable, Equatable, Sendable {
    let revision: String
    let pageRoom: Int
    var reviewed = 0
    var requirements = ""
}

struct NativeAssignmentPage: Sendable {
    let section: String
    let start: Int
    let text: String

    var end: Int { start + text.utf8.count }

    var quoted: String {
        "\(section), bytes \(start)..<\(end):\n" + CompanionTalkTools.quoted(text)
    }

    static func split(_ text: String, section: String, room: Int) -> [Self] {
        var pages: [Self] = []
        var start = text.startIndex
        var offset = 0
        var cost = 0
        for index in text.unicodeScalars.indices {
            let next = NativeResourcePolicy.wireCost(text.unicodeScalars[index])
            if cost > 0, cost + next > room {
                let page = Self(section: section, start: offset, text: String(text.unicodeScalars[start..<index]))
                pages.append(page)
                offset = page.end
                start = index
                cost = 0
            }
            cost += next
        }
        if start < text.endIndex { pages.append(Self(section: section, start: offset, text: String(text.unicodeScalars[start...]))) }
        return pages
    }
}

struct NativeAssignmentBrief: Sendable {
    let revision: String
    let instructions: String
    let planningRequest: String
    let planningSummary: String?
    let pages: [NativeAssignmentPage]
    let noteRoom: Int
    let reference: UUID?
    let fingerprint: String?
    let priorTasks: Set<String>
    let amendment: String?
    let earlierRequests: [EarlierRequest]
    let carried: NativeCompanionCarried?

    struct EarlierRequest: Sendable {
        let words: String
        let exclusions: NativeCarriedRefusals?
    }

    static let readName = "read_assignment_page"

    static func locationKeys(_ proposal: NativeEffectProposal) -> [String] {
        switch proposal.toolID {
        case NativeFolderTools.toolID: return proposal.function == NativeFolderTools.moveName ? ["from", "to"] : ["path"]
        case NativeCommandTools.toolID: return ["directory"]
        default: return []
        }
    }

    static func recordedLocations(_ record: NativeEffectRecord) -> [String: String] {
        guard case .object(var receipt)? = record.receipt else { return [:] }
        if NativeCompanionWorker.observedApplied(record), case .object(let observed)? = receipt["receipt"] { receipt = observed }
        var pinned = [String: String]()
        for key in locationKeys(record.proposal) {
            if let actual = receipt.folderString(key), actual.hasPrefix("/") { pinned[key] = actual }
        }
        return pinned
    }

    static func recordedArguments(_ record: NativeEffectRecord, _ arguments: [String: NativeJSONValue]) -> [String: NativeJSONValue] {
        arguments.merging(recordedLocations(record).mapValues(NativeJSONValue.string)) { _, actual in actual }
    }

    struct Edit: Sendable {
        let path: String
        let digest: String
        let old: String
        let new: String
        let all: Bool

        init?(_ record: NativeEffectRecord) {
            guard record.state == .completed, record.proposal.toolID == NativeFolderTools.toolID,
                  record.proposal.function == NativeFolderTools.editName,
                  !NativeCompanionWorker.observedAbsent(record), !NativeCompanionWorker.ranWithFailure(record.receipt ?? .null),
                  let path = recordedLocations(record)["path"],
                  let args = try? NativeTaskStore.object(Data(record.proposal.argumentsJSON.utf8)),
                  let old = args["old_text"] as? String, !old.isEmpty, let new = args["new_text"] as? String,
                  old != new else { return nil }
            self.path = path
            digest = record.digest
            self.old = old
            self.new = new
            all = args["replace_all"] as? Bool ?? false
        }

        func restored(path: String, before: String, after: String) -> Bool {
            guard self.path == path, let match = after.range(of: old),
                  all || after[match.upperBound...].range(of: old) == nil else { return false }
            if !new.isEmpty, !old.contains(new), after.contains(new) {
                return !new.contains(old) && before.components(separatedBy: new).count > after.components(separatedBy: new).count
            }
            return !before.contains(old) || (!new.isEmpty && before.contains(new))
        }
    }

    private static func gitRevision(_ argument: String, root: URL, access: NativeFolderAccess?) -> Bool {
        let name = argument.prefix { $0 != "~" && $0 != "^" }
        if name == "HEAD" || name == "@" || name.hasPrefix("refs/") { return true }
        let path = URL(fileURLWithPath: argument, isDirectory: false, relativeTo: root).standardizedFileURL.path
        guard !argument.hasPrefix("./"), !argument.hasPrefix("/"), !argument.hasPrefix("../"),
              NativeFolderAccess.contains(root: root.path, path: path),
              let location = try? access?.locate(path), let leaf = location.components.last else { return false }
        guard let parent = try? NativeFolderIO.parent(of: location) else { return true }
        if case .absent = NativeFolderIO.lookup(parent, leaf) { return true }
        return false
    }

    private static func staleCheck(_ record: NativeEffectRecord, changed: Set<String>, access: NativeFolderAccess?) -> Bool {
        guard !changed.isEmpty, record.proposal.toolID == NativeCommandTools.toolID,
              record.proposal.function == NativeCommandTools.runName, record.proposal.action == .commands,
              let directory = recordedLocations(record)["directory"],
              let args = try? NativeTaskStore.object(Data(record.proposal.argumentsJSON.utf8)),
              let command = args["command"] as? String, NativeCommandClassifier.isPlain(command) else { return false }
        var words = NativeCommandClassifier.shellTokens(command).map(NativeCommandClassifier.stripOuterQuotes)[...]
        guard let executable = words.popFirst() else { return false }
        var root = URL(fileURLWithPath: directory, isDirectory: true)
        let inputs: [String]
        if executable == "git" || executable == "/usr/bin/git" {
            while words.first == "-C" {
                words.removeFirst()
                guard let folder = words.popFirst() else { return false }
                root = URL(fileURLWithPath: folder, isDirectory: true, relativeTo: root).standardizedFileURL
            }
            guard let action = words.popFirst(), ["status", "diff", "ls-files"].contains(action),
                  !words.contains(where: { $0.hasPrefix("--output") || $0 == "--ext-diff" || $0 == "--textconv" }) else { return false }
            if let separator = words.firstIndex(of: "--") {
                inputs = Array(words[words.index(after: separator)...])
            } else {
                let operands = words.filter { !$0.hasPrefix("-") }
                inputs = action == "diff" ? Array(operands.drop { gitRevision($0, root: root, access: access) }) : operands
            }
        } else {
            guard ["cat", "ls", "head", "tail", "wc", "stat", "du"].contains(executable) else { return false }
            inputs = words.filter { !$0.hasPrefix("-") }
        }
        let paths = inputs.isEmpty ? [root.path] : inputs.map { URL(fileURLWithPath: $0, isDirectory: false, relativeTo: root).standardizedFileURL.path }
        return changed.contains { path in
            paths.contains { NativeFolderAccess.contains(root: $0, path: path) || NativeFolderAccess.contains(root: path, path: $0) }
        }
    }

    static func relevantReceipts(_ ledger: NativeEffectLedgerStore, taskID: String, access: NativeFolderAccess? = nil) throws -> [NativeEffectRecord] {
        var changed = Set<String>()
        var replaced = Set<String>()
        var supersededEdits = [String: Set<String>]()
        var retained = [NativeEffectRecord]()
        let records = try ledger.records(taskID: taskID).reversed() + ledger.earlierAssignments(taskID: taskID)
        for record in records {
            if record.state == .completed, !NativeCompanionWorker.observedAbsent(record),
               !NativeCompanionWorker.ranWithFailure(record.receipt ?? .null) {
                if staleCheck(record, changed: changed, access: access) { continue }
                if record.proposal.toolID == NativeFolderTools.toolID {
                    let paths = recordedLocations(record).values
                    let function = record.proposal.function
                    let superseded = !(function == NativeFolderTools.writeName ? changed : replaced).isDisjoint(with: paths)
                    if function == NativeFolderTools.editName {
                        if let edit = Edit(record) {
                            changed.insert(edit.path)
                            supersededEdits[edit.path, default: []].formUnion(record.supersededEdits)
                            if supersededEdits[edit.path]?.contains(edit.digest) == true { continue }
                        }
                    } else {
                        changed.formUnion(paths)
                        replaced.formUnion(paths)
                    }
                    if superseded { continue }
                }
            }
            retained.append(record)
        }
        return retained
    }

    static func commandPaths(_ arguments: [String: NativeJSONValue]) -> [String]? {
        guard let directory = arguments.folderString("directory"), directory.hasPrefix("/"), let command = arguments.folderString("command") else { return nil }
        return [directory] + NativeCommandClassifier.shellTokens(command).compactMap { token in
            let argument = NativeCommandClassifier.stripOuterQuotes(token)
            let value = argument.hasPrefix("-") ? String(argument.split(separator: "=", maxSplits: 1).last ?? "") : NativeCommandClassifier.assignmentValue(argument)
            let path = NativeCommandClassifier.stripOuterQuotes(value)
            return path.hasPrefix("/") ? path : nil
        }
    }

    static let pathPattern = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}/])(?:file://)?(/(?!/)[^\s"'\x60<>()\[\]{}]+)"#)

    static func progressText(_ text: String, access: NativeFolderAccess, spacedPaths: [String]) -> String {
        guard text.contains("/"), let pathPattern else { return text }
        var result = ""
        var cursor = text.startIndex
        for match in pathPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), range.lowerBound >= cursor,
                  let token = Range(match.range(at: 1), in: text) else { continue }
            let path = spacedPaths.first { text[token.lowerBound...].hasPrefix($0) }
                ?? String(text[token]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))
            guard (try? access.locate(path.removingPercentEncoding ?? path)) == nil else { continue }
            result += text[cursor..<range.lowerBound] + "the previous location"
            cursor = text.index(token.lowerBound, offsetBy: path.count)
        }
        return result + text[cursor...]
    }

    var reader: NativeToolDefinition? {
        guard !pages.isEmpty else { return nil }
        let pages = pages
        return NativeToolDefinition(id: "assignment", name: Self.readName, title: "Read request",
            description: "Read an exact part of this request. Pages run from 1 to \(pages.count). Earlier versions are for reference only. This cannot approve an action.",
            parameters: .object(["type": .string("object"), "additionalProperties": .bool(false), "required": .array([.string("page")]),
                                 "properties": .object(["page": .object(["type": .string("integer"), "minimum": .number(1),
                                                                         "maximum": .number(Double(pages.count))])])]),
            confirmation: .none, resultByteBudget: NativeResourcePolicy.companionAnswerBytes,
            effect: .read, isAvailable: { true }, execute: { arguments in
                guard case .number(let raw) = arguments["page"], let number = Int(exactly: raw), number > 0, number <= pages.count else {
                    throw NativeToolError.failed("Choose a page from 1 to \(pages.count).")
                }
                let page = pages[number - 1]
                return .object(["section": .string(page.section), "start": .number(Double(page.start)),
                                "end": .number(Double(page.end)), "text": .string(page.text)])
            })
    }

    func covered(_ progress: NativeAssignmentProgress?) -> Bool {
        pages.isEmpty || (progress?.revision == revision && progress?.reviewed == pages.count && progress?.requirements.isEmpty == false)
    }
}

extension NativeCompanionRun {
    func checkAssignment() throws {
        try Task.checkCancellation()
        guard let brief else { return }
        guard !haltProbe() else { throw CancellationError() }
        if let reference = brief.reference {
            try environment.tasks.database.read { db in
                guard try NativeAssignmentSource.current(db, taskID: task.id)?.id == reference,
                      let saved = try NativeAssignmentSource.saved(db, id: reference),
                      try nativeTaskDigest(nativeTaskEncoded(saved)) == brief.fingerprint else { throw NativeAssignmentLoss.original }
            }
        }
    }

    func checkReply(_ issued: NativeAssignmentDispatch, draft: NativeCompanionCheckpoint? = nil) throws {
        try checkAssignment()
        try issued.validate(liveRevisions())
        if let draft { draftDispatch.withLock { $0 = (issued, draft) } }
    }

    func requireCoverage(_ checkpoint: NativeCompanionCheckpoint) throws {
        try checkAssignment()
        guard brief?.covered(checkpoint.assignmentProgress) != false else { throw NativeAssignmentLoss.original }
    }

    private func fitsOpening(_ candidate: NativeAssignmentBrief, checkpoint: NativeCompanionCheckpoint,
                             binding: NativeTaskAdmissionBinding, wire: Int) async throws -> Bool {
        guard let context = await environment.currentWindow(task.id, binding) ?? binding.contextTokens else { return false }
        let output = binding.outputTokens ?? NativeTheseusWorker.defaultOutputTokens(contextTokens: context)
        guard output < context else { return false }
        var trial = self
        trial.brief = candidate
        let schema = trial.offered
        let reads = trial.serviceReads
        guard schema.contains(where: { reads.contains($0.name) }) else { return false }
        let system = try trial.systemPrompt(finishing: false, stoppedOnRepairs: checkpoint.stoppedOnRepairs)
        let messages = [NativeTaskGenerationMessage(role: "system", content: system),
                        NativeTaskGenerationMessage(role: "user", content: trial.assignmentText(checkpoint))]
        let reserve = NativeResourcePolicy.wireCost(candidate.instructions) * (NativeResourcePolicy.materialShareDivisor - 1)
        guard NativeTheseusWorker.requestTokens(messages, tools: schema) + NativeTheseusWorker.runtimeTokens(reserve) <= context - output,
              let size = try? NativeTaskGenerationJob.wireBytes(messages, tools: schema), size + reserve <= wire,
              trial.fits(messages, tools: schema) else { return false }
        let bytes = NativeRulePrompt.requestBytes(messages) + (try nativeTaskEncoded(schema)).count
        return bytes + reserve <= NativeToolResultBudget.promptRoom(context, binding.outputTokens)
    }

    mutating func prepareAssignment(_ checkpoint: inout NativeCompanionCheckpoint, delegated: Bool = false) async throws -> NativeTaskStepResult? {
        summaryOnly = checkpoint.summaryOnly == true
        let taskID = task.id
        let payload = dot
        let (history, earlierRequests) = try await environment.tasks.database.write { db in
            let history = try NativeAssignmentSource.history(db, taskID: taskID, dot: payload)
            var earlier = [NativeAssignmentBrief.EarlierRequest]()
            if history.first?.restatesRequest != true {
                for source in history.dropFirst() {
                    if let words = source.words, !words.isEmpty {
                        let parent = try LocalChatRepository.readTaskReference(db, id: source.referenceID)
                        earlier.append(.init(words: words, exclusions: parent?.request.dot?.refusals))
                    }
                    if source.restatesRequest == true { break }
                }
            }
            return (history, earlier)
        }
        await readTyped()
        let current = history.first
        let words = current?.words ?? (dot.readsMessage ? typedRequest : "")
        if current != nil, dot.readsMessage, words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw dot.carried == nil ? NativeAssignmentLoss.original : NativeAssignmentLoss.amendment
        }
        var carried = dot.carried
        let assignment = dot.assignment
        var material = [("Current assignment", assignment)]
        if !words.isEmpty, !words.utf8.elementsEqual(assignment.utf8) {
            material.append((carried == nil ? NativeAskedRequest.wordsLead : "The person's latest change", words))
        }
        let restatement = history.firstIndex { $0.restatesRequest == true }
        let applicable = restatement.map { history[...$0] } ?? history[...]
        for record in applicable.dropFirst() {
            material.append(("Earlier version \(record.revision), for reference only. Never restore a removed instruction or approval", record.words ?? record.assignment))
        }
        if restatement != nil { carried = nil }
        if history.count < 2, let carried, !carried.request.isEmpty {
            material.append(("Earlier request, for reference only", carried.request))
        }
        let access = NativeFolderAccess(grants: context.sharedFolders)
        let receipts = try NativeAssignmentBrief.relevantReceipts(environment.ledger, taskID: task.id, access: access)
        let priorTasks = Set(receipts.lazy.map(\.proposal.taskID).filter { $0 != taskID })
        var outcomes = [String]()
        var visibleTitles = Set<String>()
        var paths = Set(access.roots.map(\.path))
        let completed = "Earlier work was completed. Check the receipts before repeating it."
        let uncertain = "An earlier action is unconfirmed. Check before repeating it."
        for receipt in receipts {
            guard !NativeCompanionWorker.observedAbsent(receipt),
                  let definition = context.tools.first(where: { $0.id == receipt.proposal.toolID && $0.name == receipt.proposal.function }),
                  let submitted = try? definition.validatedArguments(receipt.proposal.argumentsJSON) else { continue }
            let arguments = NativeAssignmentBrief.recordedArguments(receipt, submitted)
            let succeeded = receipt.state == .completed && !NativeCompanionWorker.ranWithFailure(receipt.receipt ?? .null)
            let targets = (definition.ruleSubjects?(arguments) ?? []).joined()
            let command = definition.id == NativeCommandTools.toolID ? NativeAssignmentBrief.commandPaths(arguments) : []
            let locations = targets.filter { $0.kind == .folder }.map(\.value) + (command ?? [])
            paths.formUnion(locations)
            guard command != nil, locations.allSatisfy({ (try? access.locate($0)) != nil }) else {
                if succeeded { outcomes.append(completed) }
                if receipt.state == .uncertain { outcomes.append(uncertain) }
                continue
            }
            let description = NativeCompanionWorker.describe(definition, arguments)
            visibleTitles.insert(description)
            visibleTitles.insert(CompanionTalkCopy.justDone(receipt.proposal.target))
            let directory = definition.id == NativeCommandTools.toolID ? arguments.folderString("directory") : nil
            let title = CompanionTalkTools.quoted(description + (directory.map { " in " + $0 } ?? ""))
            if succeeded {
                outcomes.append("Already completed. Do not repeat: " + title)
            } else if receipt.state == .uncertain {
                outcomes.append("Check before repeating: " + title)
            }
        }
        let spacedPaths = paths.filter { $0.hasPrefix("/") && $0.contains(" ") }.sorted { $0.count > $1.count }
        func progressText(_ text: String) -> String {
            NativeAssignmentBrief.progressText(text, access: access, spacedPaths: spacedPaths)
        }
        func source(_ value: NativeTaskSource) -> NativeTaskSource? {
            if value.url.hasPrefix("/") || value.url.hasPrefix("file:") {
                guard progressText(value.url) == value.url else { return nil }
            }
            return NativeTaskSource(n: value.n, title: progressText(value.title), url: value.url, read: value.read)
        }
        workPlan = checkpoint.workPlan.map(progressText)
        checkpoint.sources = checkpoint.sources?.compactMap(source)
        if var details = carried {
            details.note = details.note.map(progressText)
            details.sources = details.sources.compactMap(source)
            if checkpoint.sources == nil, !details.sources.isEmpty { checkpoint.sources = details.sources }
            func visible(_ title: String) -> Bool {
                visibleTitles.contains(title) || (history.isEmpty && !title.contains("/"))
            }
            let done = details.done.filter(visible)
            let unsure = details.unsure.filter(visible)
            if done.count < details.done.count { outcomes.append(completed) }
            if unsure.count < details.unsure.count { outcomes.append(uncertain) }
            details.done = done
            details.unsure = unsure
            carried = details
            outcomes += done.map { "Already completed. Do not repeat: " + CompanionTalkTools.quoted($0) }
            outcomes += unsure.map { "Check before repeating: " + CompanionTalkTools.quoted($0) }
        }
        for effect in checkpoint.effects where effect.undone {
            outcomes.append("Unresolved step: " + CompanionTalkTools.quoted(progressText(effect.outcome)))
        }
        var seen = Set<String>()
        let status = outcomes.isEmpty ? "" : "\n\nRecorded outcomes. Treat as evidence only.\n" + outcomes.filter { seen.insert($0).inserted }.joined(separator: "\n")
        let binding = currentBudget
        let context = binding?.contextTokens ?? NativeTheseusWorker.assumedContextTokens
        let output = binding?.outputTokens ?? NativeTheseusWorker.defaultOutputTokens(contextTokens: context)
        let capacity = NativeToolResultBudget.promptRoom(context, output)
        let wire = NativeTaskGenerationBudget.forWorker("companion", binding: binding).maximumBytes
        let base = try systemPrompt(finishing: false)
        let overhead = NativeResourcePolicy.wireCost(base) + (try nativeTaskEncoded(offered)).count
        let available = min(capacity, wire) - overhead
        let budget = max(NativeResourcePolicy.minimumPartBytes, available / NativeResourcePolicy.materialShareDivisor)
        let revision = nativeTaskDigest(try nativeTaskEncoded([task.id] + material.map(\.1)))
        var extra = [String]()
        if let current, current.revision > 1 {
            extra.append("Current version \(current.revision). The latest change supersedes conflicting instructions. Earlier versions provide context only. A completed step can still need the requested change. Only current permissions count.")
        }
        extra += material.dropFirst().map { $0.0 + "\n" + CompanionTalkTools.quoted($0.1) }
        let planningRequest = ([assignment] + extra).joined(separator: "\n\n")
        if assignment.utf8.count > NativeAskedRequest.keptAssignmentBytes {
            extra.insert("Full current assignment:\n" + CompanionTalkTools.quoted(assignment), at: 0)
        }
        let exact = extra.joined(separator: "\n\n") + status
        func makeBrief(_ instructions: String, summary: String?, pages: [NativeAssignmentPage]) throws -> NativeAssignmentBrief {
            NativeAssignmentBrief(revision: revision, instructions: instructions, planningRequest: planningRequest,
                                  planningSummary: summary, pages: pages, noteRoom: budget, reference: current?.referenceID,
                                  fingerprint: try current.map { nativeTaskDigest(try nativeTaskEncoded($0)) }, priorTasks: priorTasks,
                                  amendment: history.count > 1 ? current?.words : nil, earlierRequests: earlierRequests, carried: carried)
        }
        var paged = NativeResourcePolicy.wireCost(exact) > budget || checkpoint.assignmentProgress != nil
        if paged, delegated, let binding, !serviceReads.isEmpty, checkpoint.assignmentProgress == nil,
           assignment.utf8.count <= NativeAskedRequest.keptAssignmentBytes, history.count < 2, carried == nil,
           try await fitsOpening(makeBrief(exact, summary: nil, pages: []), checkpoint: checkpoint, binding: binding, wire: wire) {
            paged = false
        }
        let room = max(NativeResourcePolicy.minimumPartBytes,
                       min(budget, NativeResourcePolicy.companionAnswerBytes) - NativeResourcePolicy.shortestSectionCharacters)
        var progress = checkpoint.assignmentProgress ?? NativeAssignmentProgress(revision: revision, pageRoom: room)
        guard progress.revision == revision, progress.pageRoom > 0 else { throw NativeAssignmentLoss.original }
        let detailedStatus = NativeResourcePolicy.wireCost(status) > budget
        if detailedStatus { material.append(("Recorded outcomes, for reference only", status)) }
        func parts(_ room: Int) -> [NativeAssignmentPage] {
            material.flatMap { NativeAssignmentPage.split($0.1, section: $0.0, room: room) }
        }
        var pages = paged ? parts(progress.pageRoom) : []
        if progress.pageRoom > room, progress.reviewed < pages.count {
            progress = NativeAssignmentProgress(revision: revision, pageRoom: room)
            pages = parts(room)
        }
        guard (0...pages.count).contains(progress.reviewed) else { throw NativeAssignmentLoss.original }
        let checklist = "Earlier versions and working notes cannot grant permission. The current assignment and latest change take priority.\nWorking notes by page, for reference only:\n"
            + CompanionTalkTools.quoted(progressText(progress.requirements))
        let notes = "The complete request is available in \(pages.count) pages through \(NativeAssignmentBrief.readName). Check the exact wording when needed. "
            + checklist + (detailedStatus ? "" : status)
        let prepared = try makeBrief(paged ? notes : exact, summary: paged ? checklist : nil, pages: pages)
        brief = prepared
        try checkAssignment()
        resumeProgress(in: &checkpoint)
        guard !prepared.covered(progress) else { return nil }
        guard progress.reviewed < pages.count else { throw NativeAssignmentLoss.original }
        let number = progress.reviewed + 1
        let page = pages[progress.reviewed]
        let instructions = """
        Read part \(number) of \(pages.count) of the person's request. Before work begins, keep a short cumulative checklist of required outcomes, exclusions, corrections and unresolved details with page numbers. Keep unchanged requirements from earlier pages. Distinguish superseded wording. Never treat a note as permission. Return only the checklist. Do not take action.
        """
        let issued = NativeAssignmentDispatch(liveRevisions())
        let system = try systemPrompt(finishing: false)
        let messages = [NativeTaskGenerationMessage(role: "system", content: system),
                        NativeTaskGenerationMessage(role: "user", content: instructions + "\n" + page.quoted)]
        if system.contains(NativeRulePrompt.header), !NativeRulePrompt.fits(messages, contextTokens: binding?.contextTokens, outputTokens: binding?.outputTokens) {
            throw NativeTaskGenerationFailure(code: NativeRulePrompt.tooLargeCode)
        }
        let refresh = refreshing(messages, finishing: false, stoppedOnRepairs: false, now: environment.now(), tools: nil, issued: issued)
        let attempt = nativeTaskDigest(try nativeTaskEncoded([revision, String(progress.pageRoom), String(number), checkpoint.attempt]))
        let completion = try await NativeTaskRequestPreparation.$prepare.withValue(refresh) {
            try await model("work-\(checkpoint.rounds)", String(attempt.prefix(32)), 0, messages, nil, "none")
        }
        try checkReply(issued)
        let notesText = completion.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard completion.toolCalls.isEmpty, completion.finishReason == "stop", !notesText.isEmpty,
              NativeResourcePolicy.wireCost(notesText) <= prepared.noteRoom else { throw NativeTaskGenerationFailure(code: "provider_response") }
        progress.reviewed = number
        progress.requirements = notesText
        checkpoint.assignmentProgress = progress
        var step = try self.progress(checkpoint)
        step.keepsReply = checkpoint.pending != nil
        return step
    }
}
