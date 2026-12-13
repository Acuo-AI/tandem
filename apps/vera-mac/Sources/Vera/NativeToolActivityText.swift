import SwiftUI

enum NativeToolActivityText {
    static let declineMarkers = ["The user did not approve this call", "The user already declined"]

    static func isDeclined(_ activity: NativeToolActivity) -> Bool {
        guard activity.state == .failed, let result = activity.result else { return false }
        return declineMarkers.contains { result.contains($0) }
    }

    private var declined: Bool { Self.isDeclined(activity) }

    static let shownKeys = ["worker_type": "kind"]
    static let incomplete = "The request was incomplete, so nothing ran."
    static let unavailable = "This isn't available in this chat."
    static let cutShort = "The rest of this message was cut off."
    static let unconfirmedStatus = "Not confirmed"
    static let unconfirmedLine = "This may or may not have happened. Check it before trying again."
    static let errorExtras: Set<String> = NativeToolRepair.hidden.union(["truncated", "truncation_reason"])

    static func fields(_ json: String) -> [String: NativeJSONValue]? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        return try? object.mapValues { try NativeJSONValue(any: $0) }
    }

    static func shownLabel(_ key: String) -> String {
        let label = (shownKeys[key.lowercased()] ?? key).replacingOccurrences(of: "_", with: " ")
        return label.prefix(1).uppercased() + label.dropFirst()
    }

    static func shownRequest(_ activity: NativeToolActivity) -> String {
        var shown = activity
        if activity.toolID == NativeScheduleTools.toolID, var values = fields(activity.request), values.removeValue(forKey: "worker_type") != nil,
           let trimmed = try? NativeToolLoop.serializedResult(.object(values)) {
            shown.request = trimmed
        }
        let asked = NativeToolConfirmationRequest(activity: shown)
        if let specific = NativeToolConfirmationBar.specificLiteral(for: asked, now: .distantPast) { return specific }
        guard let values = fields(activity.request) else { return activity.request }
        var plain: [String: NativeJSONValue] = [:]
        for (key, value) in values {
            if activity.toolID == NativeScheduleTools.toolID, key.lowercased() == "worker_type" { continue }
            let label = shownKeys[key.lowercased()] ?? key
            if case .array(let items) = value {
                let texts = items.compactMap { item -> String? in if case .string(let text) = item { text } else { nil } }
                if texts.count == items.count { plain[label] = .string(texts.joined(separator: ", ")); continue }
            }
            plain[label] = value
        }
        return NativeCompanionWorker.shownDetails(activity.title, argumentsJSON: NativeEffectProposal.canonicalArguments(.object(plain)))
    }

    static func shownError(_ error: String, cut: Bool) -> String {
        if error == NativeToolError.unavailable.errorDescription { return unavailable }
        if error.hasPrefix(NativeMCPAuthority.serviceFailureLead) { return NativeMCPAuthority.serviceFailureLead }
        if error.hasPrefix(SavedWording.argumentsLead) { return incomplete }
        return cut ? error + "\n" + cutShort : error
    }

    static func shownResult(_ result: String, toolID: String = "") -> String {
        guard let values = fields(result) else { return result }
        if toolID == NativeCommandTools.toolID {
            var parts = ["stdout", "stderr"].compactMap { key -> String? in
                guard case .string(let text)? = values[key] else { return nil }
                let trimmed = text.trimmingCharacters(in: .newlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if case .string(let error)? = values["error"], !error.isEmpty {
                parts.insert(shownError(error, cut: values["truncated"] == .bool(true)), at: 0)
            } else if case .number(let code)? = values["exit_code"], code != 0 {
                parts.insert("The command failed with exit status \(Int(code)).", at: 0)
            } else if case .number(let signal)? = values["signal"] {
                parts.insert("The command was ended by signal \(Int(signal)).", at: 0)
            }
            return parts.joined(separator: "\n\n")
        }
        if case .string(let error)? = values["error"], Set(values.keys).subtracting(["error"]).isSubset(of: errorExtras) {
            return shownError(error, cut: values["truncated"] == .bool(true))
        }
        var lines: [String] = []
        for key in NativeCompanionWorker.shownOrder(Array(values.keys)) {
            switch values[key] {
            case .string(let text)?:
                if !text.isEmpty { lines.append(shownLabel(key) + ": " + text.trimmingCharacters(in: .newlines)) }
            case .bool(let flag)?: lines.append(shownLabel(key) + ": " + (flag ? "Yes" : "No"))
            case .number(let number)?: lines.append(shownLabel(key) + ": " + NativeEffectProposal.canonicalArguments(.number(number)))
            case .null?: continue
            default: return result
            }
        }
        return lines.joined(separator: "\n")
    }

    static func showsSpinner(_ activity: NativeToolActivity, awaitingDecision: Bool) -> Bool {
        activity.state == .pending && !awaitingDecision
    }

    static func icon(for activity: NativeToolActivity, awaitingDecision: Bool) -> InterfaceIcon {
        if activity.why != nil || activity.unconfirmed == true { return .needsYou }
        if isDeclined(activity) { return .declined }
        switch activity.state {
        case .pending: return awaitingDecision ? .needsYou : .scheduled
        case .succeeded: return .done
        case .failed: return .failed
        case .canceled: return .stopped
        }
    }

    private var icon: InterfaceIcon { Self.icon(for: activity, awaitingDecision: awaitingDecision) }

    private var status: String {
        if let why = activity.why { return RefusalCopy.label(why) }
        if activity.unconfirmed == true { return Self.unconfirmedStatus }
        if declined { return "Declined" }
        switch activity.state {
        case .pending: return awaitingDecision ? "Waiting for you" : (activity.progress?.label ?? "Working")
        case .succeeded: return "Done"
        case .failed: return "Failed"
        case .canceled: return "Canceled"
        }
    }

    private var iconColor: Color {
        if declined || activity.why != nil { return Theme.warmTextSecondary }
        switch activity.state {
        case .failed: return Color.orange
        case .pending: return Theme.sage
        default: return Theme.warmTextSecondary
        }
    }

    private var ranBecause: NativeRuleReason? {
        guard activity.ranBecause == .instruction, activity.state == .succeeded, activity.why == nil,
              activity.toolID != NativeCommandTools.toolID else { return nil }
        return .instruction
    }

    private var showsConfirmationTag: Bool {
        activity.confirmationRequired && activity.state == .pending && awaitingDecision
    }

    static func failureSummary(_ activity: NativeToolActivity) -> String? {
        if activity.unconfirmed == true, activity.why == nil { return unconfirmedLine }
        guard activity.state == .failed, activity.why == nil, !isDeclined(activity),
              let result = activity.result, let values = fields(result), case .string(let error)? = values["error"] else { return nil }
        return shownError(error, cut: values["truncated"] == .bool(true))
    }

    static func activityLabel(_ activity: NativeToolActivity) -> String {
        guard activity.toolID.hasPrefix("mcp_"), let split = activity.title.range(of: ": ") else { return activity.title }
        return String(activity.title[..<split.lowerBound])
    }
}
