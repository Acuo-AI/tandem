import Foundation
import GRDB

struct NativeEffectOutput: Codable, Equatable, Sendable {
    var content: String?
    var before: String?
    var editOffset: Int?
    var directory: NativeFolderIdentity?
    var grantID: String?
    var connection: String?
}

struct NativeRequestedResult: Codable, Hashable, Sendable {
    enum Kind: String, Codable { case file, action, count }
    let kind: Kind
    let target: String
    var value: String?
    var previous: String?
    var reminderAction: String?
    var reminderList: String?
    var reminderDue: String?
    var delivery: Bool?
    var countItems: [String]?

    func sameTarget(_ other: Self) -> Bool {
        guard kind == other.kind, target == other.target else { return false }
        if let order, let next = other.order { return order == next }
        return true
    }

    func grounded(in request: String) -> Bool {
        !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        request.range(of: target, options: .literal) != nil &&
        (value.map { request.range(of: $0, options: .literal) != nil } ?? true) &&
        (previous.map { !$0.isEmpty && request.range(of: $0, options: .literal) != nil } ?? true)
    }

    static func reconciled(_ proposed: [Self], assignment: String, at start: Date = Date()) -> [Self] {
        var files = NativeRequestedFiles.read(assignment, proposed: proposed)
        var requests = reminderRequests(in: assignment, at: start) + deliveries(in: assignment)
        for candidate in proposed where candidate.grounded(in: assignment) && !files.canceled.contains(candidate.target) {
            if candidate.kind == .file {
                files.include(candidate, explicit: false)
            } else if let index = requests.firstIndex(where: { ($0.reminderAction != nil || $0.delivery == true) && $0.target == candidate.target }) {
                if requests[index].delivery == true, requests[index].value == nil { requests[index].value = candidate.value }
            } else if !requests.contains(candidate) {
                requests.append(candidate)
            }
        }
        return files.files + requests
    }

    static func normalized(_ item: String) -> String {
        item.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" }).joined(separator: " ")
    }

    static func countLabels(_ name: String) -> [String] {
        guard name.count > 1, name.hasSuffix("s"), !name.hasSuffix("ss") else { return [name] }
        return [name, String(name.dropLast())]
    }

    static func deliveryValue(before: Substring, after: Substring) -> String? {
        let text = before.trimmingCharacters(in: .whitespaces)
        if text.suffix(2).lowercased() == "to", text.dropLast(2).last?.isWhitespace == true,
           let order = text.firstMatch(of: #/(?i)\border\s+(?:for|of)\s+([0-9]+)\s+/#) {
            return text[order.1.startIndex...].dropLast(2).trimmingCharacters(in: .whitespaces)
        }
        if let order = after.prefixMatch(of: #/(?i)\s+(?:an?\s+)?order\s+(?:for|of)\s+([0-9]+)\s+/#) {
            let line = after[order.1.startIndex...].prefix { !",;.!?\n".contains($0) }
            let next = line.firstMatch(of: #/(?i)\b(?:then|and (?:after|check|look|report|send|save|tell|write))\b/#)
            return line[..<(next?.range.lowerBound ?? line.endIndex)].trimmingCharacters(in: .whitespaces)
        }
        return text.firstMatch(of: #/["“]([^"”]+)["”]/#).map { String($0.1) }
    }

    var order: (count: Int, item: String)? {
        guard delivery == true, let value, let match = value.wholeMatch(of: #/([0-9]+)\s+(.+)/#),
              let count = Int(match.1) else { return nil }
        return (count, Self.normalized(String(match.2)))
    }

    func matchesDelivery(_ args: [String: NativeJSONValue], _ fields: [String: NativeJSONValue]) -> Bool {
        guard let value else { return true }
        if let order, args["item"] != nil || args["quantity"] != nil {
            guard case .string(let item)? = args["item"], Self.normalized(item) == order.item,
                  args["quantity"] == .number(Double(order.count)), fields["quantity"] == args["quantity"],
                  case .string(let observed)? = fields["item"] else { return false }
            return Self.normalized(observed) == order.item
        }
        return args.contains { key, sent in
            guard case .string(let content) = sent, content == value else { return false }
            return fields[key] == sent
        }
    }

    static func deliveries(in assignment: String) -> [Self] {
        guard assignment.contains("@") else { return [] }
        var results = [Self]()
        for recipient in assignment.matches(of: #/(?:^|[^\w.+%-])([\w.+%-]+@[\w-]+(?:\.[\w-]+)+)/#) {
            let prefix = assignment[..<recipient.1.startIndex]
            let clause = prefix.split(separator: #/[.!?]\s+|[\n;]/#).last ?? prefix
            guard let send = clause.matches(of: #/(?i)\b(?:send|email|forward|mail)\b/#).last else { continue }
            let lead = clause[..<send.range.lowerBound]
            guard !lead.contains(#/(?i)\b(?:don['’]t|do not|never|avoid|without|how (?:can|do|would) I|did you|draft|instead of)\b/#) else { continue }
            let content = deliveryValue(before: clause[send.range.upperBound...], after: assignment[recipient.1.endIndex...])
            let request = Self(kind: .action, target: String(recipient.1), value: content, delivery: true)
            if !results.contains(where: { existing in
                guard existing.target == request.target else { return false }
                if let first = existing.order, let second = request.order { return first == second }
                return existing.value == request.value
            }) { results.append(request) }
        }
        return results
    }

    private static func requestedDue(in clause: inout String, at start: Date) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let hit = detector.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
              let range = Range(hit.range, in: clause), var date = hit.date else { return nil }
        let words = String(clause[range]).lowercased()
        let calendar = Calendar.current
        if words.contains("tomorrow") || words.contains("today") || words.contains("tonight") {
            guard let day = calendar.date(byAdding: .day, value: words.contains("tomorrow") ? 1 : 0, to: start),
                  let anchored = calendar.date(bySettingHour: calendar.component(.hour, from: date),
                                               minute: calendar.component(.minute, from: date), second: 0, of: day) else { return nil }
            date = anchored
        }
        let timed = words.contains(#/\d:\d|\d\s*[ap]\.?m|(?:at|by)\s+\d|noon|midnight/#)
        let fields: Set<Calendar.Component> = timed ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
        var before = String(clause[..<range.lowerBound])
        if let preposition = before.firstMatch(of: #/(?i)\s+(?:for|by|on|at|due)\s*$/#) {
            before.removeSubrange(preposition.range)
        }
        clause = before + clause[range.upperBound...]
        return RemindersBridge.iso(calendar.dateComponents(fields, from: date))
    }

    static func reminderRequests(in assignment: String, at start: Date = Date()) -> [Self] {
        let pattern = #/(?i)\b(?:(remind me to|(?:set|add|create|make|schedule)\s+(?:me\s+)?(?:a\s+)?reminder(?:\s+(?:called|named|to|for))?)|((?:check off|complete|mark)\s+(?:the\s+)?(?:reminder\s+)?))\s*:?\s*(?:"([^"\n]+)"|“([^”\n]+)”|([^\n,.;!?]+))/#
        var results = [Self]()
        for match in assignment.matches(of: pattern) {
            let lead = assignment[..<match.range.lowerBound]
            if lead.firstMatch(of: #/(?i)\b(?:don't|don’t|do not|never|skip|how do I|how can I)\s*$/#) != nil { continue }
            let completing = match.2 != nil
            guard let value = match.3 ?? match.4 ?? match.5 else { continue }
            var target = String(value).trimmingCharacters(in: .whitespaces)
            if match.5 != nil {
                if let end = target.firstMatch(of: #/(?i)\s+(?:as (?:done|complete)|and (?:save|create|remind|write|report|add|send|check|complete))\b/#) {
                    target.removeSubrange(end.range.lowerBound...)
                }
            }
            var list: String?
            var suffix = match.5 == nil ? String(assignment[match.range.upperBound...]) : target
            if let end = suffix.firstMatch(of: #/(?i)[\n;!?]|\.(?=\s|$)|\s+and (?:save|create|remind|write|report|add|send|check|complete)\b/#) {
                suffix.removeSubrange(end.range.lowerBound...)
            }
            let due = completing ? nil : requestedDue(in: &suffix, at: start)
            if match.5 != nil { target = suffix.trimmingCharacters(in: .whitespaces) }
            if let named = suffix.firstMatch(of: #/(?i)\s+(?:in|on|from)\s+(?:the\s+)?(?:list\s+)?(?:"([^"\n]+)"|“([^”\n]+)”|([^\n,.;!?]+?))(?=\s+(?:as (?:done|complete)|and (?:save|create|remind|write|report|add|send|check|complete))\b|[\n,.;!?]|$)/#),
               (match.5 != nil || named.range.lowerBound == suffix.startIndex),
               let words = named.1 ?? named.2 ?? named.3 {
                var name = String(words).trimmingCharacters(in: .whitespaces)
                let ending = name.firstMatch(of: #/(?i)\s+list$/#)
                if let ending { name.removeSubrange(ending.range) }
                if !name.isEmpty, match.5 == nil || completing || ending != nil || named.3 == nil || named.0.lowercased().contains("list ") {
                    list = name
                    if match.5 != nil { target = String(suffix[..<named.range.lowerBound]) }
                }
            }
            if completing && !assignment.lowercased().contains("reminder") && list == nil { continue }
            guard !target.isEmpty else { continue }
            let action = completing ? "apple_reminders_complete" : "apple_reminders_create"
            let request = Self(kind: .action, target: target, reminderAction: action, reminderList: list, reminderDue: due)
            if !results.contains(request) { results.append(request) }
        }
        return results
    }

    var label: String {
        let plain: String
        if let order {
            plain = "the order for \(order.count) \(order.item) to \(target)"
        } else if delivery == true {
            plain = "the message to \(target)"
        } else if kind == .file, let previous, let value {
            plain = "\(URL(fileURLWithPath: target).lastPathComponent) (“\(previous)” to “\(value)”)"
        } else {
            plain = kind == .file ? URL(fileURLWithPath: target).lastPathComponent : target
        }
        return NativeCompanionWorker.cut(CompanionSavedText.sanitized(plain), scalars: NativeResourcePolicy.companionLabelScalars)
    }
}

struct NativeTaskVerification: Codable, Hashable, Sendable {
    enum Status: String, Codable { case verified, unavailable, changed, uncertain }
    let label: String
    let status: Status
    let receipt: String?
    var revision: String?
    var rules: String?
    var sending: Bool?
    var missingCounts: [String]?
    var lookup: Bool?

    static func ruleBinding(_ resolver: NativeRuleResolver) throws -> String {
        let relevant = resolver.records.filter { $0.scope.applies(in: resolver.context) && $0.isLive(at: resolver.now) }
            .sorted { $0.id < $1.id }
        let records = try nativeTaskEncoded(relevant)
        let context = try nativeTaskEncoded(resolver.context)
        let global = try nativeTaskEncoded(resolver.global)
        let local = try nativeTaskEncoded(resolver.conversation)
        return nativeTaskDigest(try nativeTaskEncoded([global, local, context, records]))
    }

    static func observedFields(_ fields: [String: NativeJSONValue]) -> [String: NativeJSONValue]? {
        guard fields["isError"] != .bool(true), fields["success"] != .bool(false) else { return nil }
        guard case .object(let content)? = fields["content"] else { return fields }
        guard content["isError"] != .bool(true), content["success"] != .bool(false),
              case .object(let observed)? = content["structuredContent"],
              observed["isError"] != .bool(true), observed["success"] != .bool(false) else { return nil }
        return observed
    }

    static func confirmedCount(_ raw: NativeJSONValue, arguments: [String: NativeJSONValue], assignment: String) -> (item: String, count: Int)? {
        guard case .object(let fields) = raw, let result = observedFields(fields),
              case .string(let item)? = arguments["item"], result["item"] == arguments["item"],
              case .number(let count)? = result["count"], let amount = Int(exactly: count), amount >= 0,
              assignment.contains(#/(?i)\b(?:how many|stock|counts?|inventory|on hand)\b/#) else { return nil }
        let name = NativeRequestedResult.normalized(item)
        let words = assignment.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        let phrase = " \(words) "
        guard !name.isEmpty, NativeRequestedResult.countLabels(name).contains(where: { phrase.contains(" \($0) ") }) else { return nil }
        return (name, amount)
    }

    static func count(_ item: String, report: String, observations: [String: Int]?) -> Self {
        let name = NativeCompanionWorker.cut(CompanionSavedText.sanitized(item), scalars: NativeResourcePolicy.companionLabelScalars)
        let label = "the \(name) count"
        guard let counts = NativeCountEvidence([item], observations: observations), counts.missing == nil else {
            return Self(label: label, status: .uncertain, receipt: nil, lookup: true)
        }
        let clauses = report.split(separator: #/(?i)[.!?]\s+|[\n;,]|\s+(?:and|but|while|then|before|after)\s+/#)
        let stock = clauses.filter {
            $0.contains(where: \.isNumber) && !$0.contains(#/(?i)\b(?:order(?:ed|ing|s)?|purchased|sent|shipped)\b/#)
        }
        let matches = NativeRequestedFiles.matches(counts.confirmed, in: stock.joined(separator: "\n"))
        return Self(label: label, status: matches ? .verified : .changed, receipt: nil, lookup: true)
    }

    static func summary(_ checks: [Self]) -> String? {
        guard checks.contains(where: { $0.status != .verified }) else { return nil }
        return checks.filter { $0.lookup != true || $0.status != .verified }.map(\.notice).joined(separator: "\n")
    }

    private var notice: String {
        if lookup == true {
            return status == .changed ? "The reply didn’t match \(label)." : "Couldn’t confirm \(label). Ask me to check it."
        }
        if let missingCounts {
            let names = missingCounts.map { "the \(CompanionSavedText.sanitized($0)) count" }.formatted(.list(type: .and))
            if status == .unavailable { return "Couldn’t confirm \(names) or the save for \(label). Check the folder." }
            return "Couldn’t confirm \(names). Check \(label)."
        }
        switch status {
        case .verified: return revision == nil ? "Confirmed \(label)." : "Saved \(label)."
        case .changed: return "Review \(label). Its contents don’t match the requested change."
        case .unavailable: return "Couldn’t confirm the save for \(label). Check the folder."
        case .uncertain:
            if sending == true { return "Check whether \(label) was sent before sending again." }
            return "Check whether \(label) changed before trying again."
        }
    }
}

extension NativeEffectRecord {
    var checkedArguments: [String: NativeJSONValue]? {
        guard digest == proposal.digest,
              let body = try? JSONDecoder().decode(NativeTaskPlainJSON.self, from: Data(proposal.argumentsJSON.utf8)),
              case .object(let arguments) = body.value else { return nil }
        return arguments
    }

    var savedFile: String? {
        guard proposal.toolID == NativeFolderTools.toolID,
              [NativeFolderTools.writeName, NativeFolderTools.editName].contains(proposal.function),
              case .object(let result)? = receipt, case .string(let path)? = result["path"] else { return nil }
        return path
    }

    func checks(_ request: NativeRequestedResult, definition: NativeToolDefinition) -> Bool {
        guard state == .completed, let receipt, receipt != .null, !NativeCompanionWorker.ranWithFailure(receipt),
              proposal.toolID == definition.id, proposal.function == definition.name, definition.effect == .write,
              definition.id != NativeCommandTools.toolID, definition.id != NativeFolderTools.toolID,
              definition.isAvailable(), definition.connectionPermission?() != false,
              definition.service == nil || definition.receiptScope != nil,
              definition.receiptScope == outputCheck?.connection, let args = checkedArguments else { return false }
        let target = NativeJSONValue.string(request.target)
        if let action = request.reminderAction, definition.id != NativeRemindersTools.toolID || definition.name != action { return false }
        guard case .object(let envelope) = receipt else { return false }
        var result = envelope
        if envelope["observed"] == .string("applied"), case .object(let details)? = envelope["receipt"] {
            result = details
        }
        guard var returned = NativeTaskVerification.observedFields(result) else { return false }
        if definition.id == NativeRemindersTools.toolID {
            guard case .object(let item)? = returned["reminder"] else { return false }
            if definition.name == "apple_reminders_complete", item["completed"] != .bool(true) { return false }
            returned = item
        }
        guard returned["isError"] != .bool(true), returned["success"] != .bool(false) else { return false }
        if request.delivery == true {
            let serviceSend = definition.action == .serviceChanges && definition.receiptScope != nil && returned["sent"] == .bool(true)
            guard definition.action == .networkSends || serviceSend, returned["sent"] != .bool(false),
                  request.matchesDelivery(args, returned) else { return false }
            let destinations = ["to", "recipient", "address", "email"]
            guard destinations.contains(where: { args[$0] == target && returned[$0] == target }) else { return false }
        }
        let reminder = definition.id == NativeRemindersTools.toolID
        let completedByID = reminder && definition.name == "apple_reminders_complete"
        if reminder {
            guard case .string(let id)? = returned["id"], !id.isEmpty,
                  case .string(let title)? = returned["title"],
                  RemindersBridge.sentenceCased(title) == RemindersBridge.sentenceCased(request.target) else { return false }
            if completedByID {
                guard args["id"] == .string(id), returned["completed"] == .bool(true) else { return false }
            } else {
                guard case .string(let sent)? = args["title"],
                      RemindersBridge.sentenceCased(sent) == title else { return false }
            }
            if request.reminderDue != nil || args["due"] != nil {
                guard case .string(let sent)? = args["due"], case .string(let saved)? = returned["due"],
                      RemindersBridge.iso(RemindersBridge.components(sent)) == saved else { return false }
                if let expected = request.reminderDue, expected != saved && !(expected.count == 10 && saved.hasPrefix(expected + "T")) {
                    return false
                }
            }
            for expected in [request.reminderList.map(NativeJSONValue.string), args["list"]].compactMap({ $0 }) {
                guard case .string(let name) = expected, case .string(let list)? = returned["list"],
                      list.trimmingCharacters(in: .whitespaces).lowercased() == name.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
            }
        } else if !args.contains(where: { $0.value == target && returned[$0.key] == target }) { return false }
        for (key, sent) in args where !reminder || (key != "title" && key != "list" && key != "due") {
            if let actual = returned[key], actual != sent { return false }
        }
        guard request.delivery != true, let value = request.value else { return true }
        if completedByID, ["done", "completed", "complete"].contains(value.lowercased()) { return true }
        return args.contains(where: { $0.value == .string(value) && returned[$0.key] == $0.value })
    }
}

extension NativeCompanionRun {
    var verificationRequest: String {
        let original = typedRequest.trimmingCharacters(in: .whitespacesAndNewlines)
        if original.isEmpty || original == dot.assignment { return dot.assignment }
        return dot.assignment + "\n" + original
    }

    func verificationHistory() throws -> (request: String, prior: [NativeAssignmentSource]) {
        guard dot.carried != nil else { return (verificationRequest, []) }
        let history = try environment.tasks.database.read { db in
            try NativeAssignmentSource.history(db, taskID: task.id, dot: dot)
        }
        let start = history.firstIndex { $0.restatesRequest == true }
        let sources = start.map { history[...$0] } ?? history[...]
        let prior = Array(sources.dropFirst().reversed())
        return ((prior.map { $0.words ?? $0.assignment } + [verificationRequest]).joined(separator: "\n"), prior)
    }

    func otherAssignments(prior: [NativeAssignmentSource]) throws -> [String] {
        guard dot.mode == "manual", !prior.isEmpty || !typedRequest.isEmpty && typedRequest != dot.assignment else { return [] }
        return try environment.tasks.database.read { db in
            guard let current = try NativeAssignmentSource.current(db, taskID: task.id) else { return [] }
            let earlier = try prior.compactMap { try LocalChatRepository.readTaskReference(db, id: $0.referenceID) }
            return try (earlier + [current]).flatMap { reference -> [String] in
                let origin = reference.origin
                let references = try Data.fetchAll(db, sql: """
                    SELECT reference_json FROM native_task_outbox
                    WHERE conversation_id = ? AND id != ? AND orphaned = 0
                    AND json_extract(CAST(reference_json AS TEXT), '$.origin.userMessageID') = ?
                    """, arguments: [origin.conversationID, reference.id.uuidString, origin.userMessageID.uuidString])
                return references.compactMap { data in
                    guard let other = try? JSONDecoder().decode(NativeTaskReference.self, from: data),
                          other.engine == reference.engine, other.origin.assistantMessageID == origin.assistantMessageID,
                          (other.origin.index ?? 0) != (origin.index ?? 0), other.deliveryState != .rejected else { return nil }
                    return other.request.dot?.assignment
                }
            }
        }
    }

    func scopedResults(_ requests: [NativeRequestedResult], assignment: String, prior: [NativeAssignmentSource]) throws -> [NativeRequestedResult] {
        guard !requests.isEmpty else { return [] }
        let siblings = try otherAssignments(prior: prior)
        let start = Date(timeIntervalSince1970: task.createdAt)
        let assigned = (prior.map(\.assignment) + [dot.assignment]).joined(separator: "\n")
        let mine = siblings.isEmpty ? [] : NativeRequestedResult.reconciled([], assignment: assigned, at: start)
        let others = siblings.flatMap { NativeRequestedResult.reconciled([], assignment: $0, at: start) }
        var scoped = requests.filter { request in
            mine.contains(where: request.sameTarget) || !others.contains(where: request.sameTarget)
        }
        let literals = Set(requests.filter { $0.kind == .file }.flatMap { [$0.value, $0.previous].compactMap { $0 } })
        func lookups(_ text: String) -> [String] {
            let quoted = #/"[^"\n]*"|“[^”\n]*”|‘[^’\n]*’|'[^'\n]*'|\x60[^\x60\n]*\x60/#
            let instruction = text.replacing(quoted) { match in
                literals.contains(String(match.0.dropFirst().dropLast())) ? " " : String(match.0)
            }
            return NativeCountEvidence.items(in: instruction[...], requiringLookup: true)
        }
        let forMe = lookups(assigned)
        let forOthers = siblings.flatMap(lookups)
        let saved = requests.flatMap { $0.countItems ?? [] }
        for item in lookups(assignment) {
            let matches = { (name: String) in NativeCountEvidence.sameItem(item, name) }
            if saved.contains(where: matches) || scoped.contains(where: { $0.kind == .count && matches($0.target) }) { continue }
            if !forMe.contains(where: matches) && forOthers.contains(where: matches) { continue }
            scoped.append(NativeRequestedResult(kind: .count, target: item))
        }
        return scoped
    }

    func verificationRecords() throws -> [NativeEffectRecord] {
        var records = try environment.ledger.records(taskID: task.id)
        if dot.carried != nil {
            let prior = try NativeAssignmentBrief.relevantReceipts(environment.ledger, taskID: task.id)
            records.insert(contentsOf: prior.reversed().filter { $0.proposal.taskID != task.id }, at: 0)
        }
        return records.filter {
            $0.proposal.conversationID == context.threadID && $0.proposal.turnID == nil
        }
    }

    func verifyFile(_ request: NativeRequestedResult, assignment: String, record: NativeEffectRecord?, records: [NativeEffectRecord], requests: [NativeRequestedResult],
                    checkpoint: inout NativeCompanionCheckpoint) async throws -> NativeTaskVerification {
        let counts = NativeCountEvidence(request.countItems, observations: checkpoint.confirmedCounts)
        let missing = NativeTaskVerification(label: request.label, status: .unavailable, receipt: nil, missingCounts: counts?.missing)
        guard let record, let path = record.savedFile, let args = record.checkedArguments,
              case .string(let requested)? = args["path"], let expected = record.outputCheck,
              let content = expected.content, let directory = expected.directory,
              record.state == .completed, let receipt = record.receipt, !NativeCompanionWorker.ranWithFailure(receipt),
              let read = definition(named: NativeFolderTools.readName), read.id == NativeFolderTools.toolID, read.isAvailable(),
              readOnlyRefusal(read) == nil else { return missing }
        let key = "readback-" + record.digest
        guard try await restriction(read, ["path": .string(path)], key: key, &checkpoint) == .allowed else { return missing }
        try Task.checkCancellation()
        let current = authority()
        guard !heldProbe(), !stopProbe(),
              !current.resolver.failed, current.resolver.revision >= 0, read.isAvailable() else { return missing }
        var output = Self.currentFile(request, record: record, path: path, requested: requested, content: content,
                                      directory: directory, folders: context.currentFolders?() ?? context.sharedFolders,
                                      assignment: assignment, records: records, requests: requests, counts: counts)
        output.rules = try NativeTaskVerification.ruleBinding(current.resolver)
        let revisions = liveRevisions()
        guard revisions.grants == current.grantsRevision, revisions.rules == current.resolver.revision, read.isAvailable(),
              !heldProbe(), !stopProbe() else { return missing }
        return output
    }

    static func currentFile(_ request: NativeRequestedResult, record: NativeEffectRecord, path: String, requested: String,
                            content: String, directory: NativeFolderIdentity, folders: [FolderGrant], assignment: String,
                            records: [NativeEffectRecord] = [], requests: [NativeRequestedResult] = [],
                            counts: NativeCountEvidence? = nil) -> NativeTaskVerification {
        let missing = NativeTaskVerification(label: request.label, status: .unavailable, receipt: record.digest, missingCounts: counts?.missing)
        let access = NativeFolderAccess(grants: folders)
        let named = folders.filter { folder in
            let name = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return !name.isEmpty && assignment.localizedCaseInsensitiveContains(name)
        }
        let destination = !request.target.hasPrefix("/") && named.count == 1 ? NativeFolderAccess(grants: named) : access
        guard let file = try? access.locate(path), !file.components.isEmpty,
              let grantID = record.outputCheck?.grantID, file.root.id == grantID,
              (try? access.locate(requested)) == file, (try? destination.locate(request.target)) == file,
              let parent = try? NativeFolderIO.parent(of: file),
              NativeFolderIdentity.of(descriptor: parent.raw) == directory,
              let text = try? NativeFolderIO.readText(parent, file.name, display: file.path, limit: NativeFolderTools.maximumWriteBytes) else {
            return missing
        }
        let digest = nativeTaskDigest(Data(text.utf8))
        let matches: Bool
        if digest != content {
            matches = false
        } else if request.previous != nil {
            matches = NativeVerifiedEdit.matches(request, among: requests, text: text, final: record, records: records)
        } else if let counts {
            matches = counts.confirmed.isEmpty || NativeRequestedFiles.matches(counts.confirmed, in: text)
        } else if let value = request.value {
            matches = text.utf8.elementsEqual(value.utf8)
        } else {
            matches = true
        }
        let status: NativeTaskVerification.Status = !matches ? .changed : counts?.missing != nil ? .uncertain : .verified
        return NativeTaskVerification(label: request.label, status: status, receipt: record.digest, revision: digest, missingCounts: counts?.missing)
    }

    func restoredChecks(_ checks: [NativeTaskVerification], requests: [NativeRequestedResult]) throws -> [NativeTaskVerification] {
        guard checks.count == requests.count else { return checks }
        let records = try verificationRecords()
        let assignment = try verificationHistory().request
        let observed = requests.contains { $0.countItems != nil } ? try NativeTheseusWorker.restored(task.checkpoint).confirmedCounts : nil
        return try zip(checks, requests).map { check, request in
            guard let digest = check.receipt else { return check }
            let inaccessible = NativeTaskVerification(label: check.label, status: request.kind == .file ? .unavailable : .uncertain,
                                                       receipt: digest, rules: check.rules, sending: check.sending, missingCounts: check.missingCounts)
            guard let record = records.first(where: { $0.digest == digest }), record.state == .completed,
                  request.grounded(in: assignment), record.digest == record.proposal.digest else { return inaccessible }
            switch request.kind {
            case .count:
                return check
            case .action:
                guard let current = definition(named: record.proposal.function), record.checks(request, definition: current) else {
                    return inaccessible
                }
                return NativeTaskVerification(label: check.label, status: .verified, receipt: digest, sending: check.sending)
            case .file:
                let current = authority()
                guard let path = record.savedFile, let content = record.outputCheck?.content, let directory = record.outputCheck?.directory,
                      case .string(let name)? = record.checkedArguments?["path"],
                      let read = definition(named: NativeFolderTools.readName), read.id == NativeFolderTools.toolID, read.isAvailable(),
                      readOnlyRefusal(read) == nil, !current.resolver.failed, current.resolver.revision >= 0,
                      let rules = check.rules, try NativeTaskVerification.ruleBinding(current.resolver) == rules else { return inaccessible }
                var output = Self.currentFile(request, record: record, path: path, requested: name, content: content,
                                              directory: directory, folders: context.currentFolders?() ?? context.sharedFolders,
                                              assignment: assignment, records: records, requests: requests,
                                              counts: NativeCountEvidence(request.countItems, observations: observed))
                output.rules = rules
                let revisions = liveRevisions()
                guard revisions.grants == current.grantsRevision, revisions.rules == current.resolver.revision, read.isAvailable() else { return inaccessible }
                return output
            }
        }
    }

    func verified(_ result: NativeTaskStepResult, _ checkpoint: inout NativeCompanionCheckpoint) async throws -> NativeTaskStepResult {
        guard result.state == .completed, let saved = result.result else { return result }
        let records = try verificationRecords()
        let (assignment, prior) = try verificationHistory()
        var requested = NativeRequestedResult.reconciled(checkpoint.requestedResults ?? [], assignment: assignment,
                                                         at: Date(timeIntervalSince1970: task.createdAt))
        let fileRequests = NativeRequestedFiles.read(assignment)
        for record in records {
            guard let path = record.savedFile, case .string(let name)? = record.checkedArguments?["path"],
                  !requested.contains(where: { $0.kind == .file && ($0.target == path || $0.target == name || path.hasSuffix("/" + $0.target)) }) else { continue }
            if assignment.contains(name), !fileRequests.canceled.contains(name), !fileRequests.canceled.contains(path) {
                requested.append(.init(kind: .file, target: name))
            }
        }
        requested = try scopedResults(requested, assignment: assignment, prior: prior)
        if origin.unattended {
            requested.removeAll { request in
                if request.kind == .action, records.isEmpty, request.delivery != true, request.reminderAction == nil,
                   fileRequests.appendTargets.contains(request.target) || fileRequests.files.contains(where: { $0.target == request.target }) {
                    return true
                }
                guard request.kind == .file else { return false }
                return !records.contains { record in
                    guard record.proposal.toolID == NativeFolderTools.toolID,
                          [NativeFolderTools.writeName, NativeFolderTools.editName].contains(record.proposal.function) else { return false }
                    guard case .string(let path)? = record.checkedArguments?["path"] else { return true }
                    return path == request.target || path.hasSuffix("/" + request.target) || record.savedFile == request.target
                }
            }
        }
        guard !requested.isEmpty else { return result }
        var body = try NativeTaskStore.object(saved)
        var checks = [NativeTaskVerification]()
        var used = Set<String>()
        for request in requested {
            try Task.checkCancellation()
            switch request.kind {
            case .count:
                checks.append(.count(request.target, report: body["report"] as? String ?? "", observations: checkpoint.confirmedCounts))
            case .file:
                let record = records.last { item in
                    guard let path = item.savedFile else { return false }
                    return path == request.target || item.checkedArguments?["path"] == .string(request.target) ||
                        (!request.target.hasPrefix("/") && path.hasSuffix("/" + request.target))
                }
                checks.append(try await verifyFile(request, assignment: assignment, record: record, records: records, requests: requested, checkpoint: &checkpoint))
            case .action:
                if NativeWeatherAnswer.isLookup(request, assignment: assignment) {
                    let read = NativeWeatherAnswer(checkpoint)
                    let matched = read?.matches(assignment) == true && body["weatherResult"] as? String == checkpoint.weatherResult
                    checks.append(.init(label: NativeWeatherAnswer.label, status: matched ? .verified : .uncertain, receipt: nil, lookup: true))
                    continue
                }
                let record = records.last { item in
                    guard !used.contains(item.digest), let definition = definition(named: item.proposal.function) else { return false }
                    return item.checks(request, definition: definition)
                }
                if let record { used.insert(record.digest) }
                var check = NativeTaskVerification(label: request.label, status: record == nil ? .uncertain : .verified, receipt: record?.digest)
                if request.delivery == true { check.sending = true }
                checks.append(check)
            }
        }
        guard !heldProbe(), !stopProbe() else { throw CancellationError() }
        body["verification"] = try JSONSerialization.jsonObject(with: nativeTaskEncoded(checks))
        body["confirmedCounts"] = checkpoint.confirmedCounts
        if checks.contains(where: { $0.status != .verified }), let reading = serviceStatus(checkpoint)?.text {
            let reads = Set(context.tools.filter { $0.readingSource != nil && $0.effect == .read }.map(Self.recoveryTitle))
            let missed = checkpoint.reportNotes.filter { $0.undone && $0.outcome == NativeToolRepair.neverRanOutcome && reads.contains($0.title) }
            body["confirmedReading"] = missed.isEmpty ? reading : NativeReplyMatch.added(NativeReplyMatch.line(missed.map(\.title)), to: reading)
        }
        var checked = result
        checkpoint.requestedResults = requested
        checked.checkpoint = try checkpoint.encoded()
        checked.result = try NativeTaskStore.canonical(body, limit: NativeTaskStore.maximumResultBytes)
        return checked
    }
}
