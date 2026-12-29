import Foundation

enum NativeTaskTranscript {
    static func visibleActivities(in message: Message, companionThread: Bool = false) -> [NativeToolActivity] {
        guard !companionThread else { return [] }
        let runs = message.displayBlocks.compactMap { block -> String? in
            if case .commandRun(let run) = block { return run.id }
            return nil
        }
        return message.toolActivities.filter { activity in
            !(activity.toolID == NativeTaskTools.toolID && activity.state == .succeeded) && activity.toolID != CompanionTalkTools.toolID
                && !shownAsCommandRun(activity, runs: runs)
        }
    }

    static func visibleBlocks(in message: Message, companionThread: Bool) -> [NativeDisplayBlock] {
        guard companionThread else { return message.displayBlocks }
        return message.displayBlocks.filter { block in
            switch block {
            case .commandRun: return false
            case .ruleOffer(let offer): return offer.subject?.service == nil
            default: return true
            }
        }
    }

    static let unfinishedRequest = "This request didn't finish."
    static let stoppedRequest = "That request was stopped."
    static let stopRequested = "You asked to stop that request. The stop isn’t confirmed yet."
    static let workingRequest = "Working on your request."
    static let startedRequest = "That request started."

    static func requestOutcome(_ activities: [NativeToolActivity], retry: Bool = false) -> String? {
        guard let call = activities.first, let outcome = NativeTaskTools.outcome(call),
              activities.allSatisfy({ $0.name == NativeTaskTools.toolName && NativeTaskTools.outcome($0) == outcome }) else { return nil }
        switch outcome {
        case .stopped: return stoppedRequest
        case .stopping: return stopRequested
        case .declined: return "You declined that request."
        case .started where retry: return startedRequest
        case .inProgress where retry: return NativeTaskTools.inProgress
        case .paused where retry: return NativeTaskTools.paused
        case .completed where retry: return NativeTaskTools.completed
        case .answered where retry: return NativeTaskTools.answered
        case .saved where retry: return "That request was saved."
        default: return nil
        }
    }

    static func handoff(_ activity: NativeToolActivity) -> String? {
        guard activity.name == NativeTaskTools.toolName, let outcome = NativeTaskTools.outcome(activity) else { return nil }
        switch outcome {
        case .started: return NativeCompanionHandoff.startedWork
        case .notStarted: return NativeCompanionHandoff.failed
        case .pending, .unconfirmed: return "The start of that request hasn’t been confirmed."
        default: return requestOutcome([activity], retry: true)
        }
    }

    static func companionStatus(in message: Message, awaitingDecision: Bool) -> String? {
        guard ToolCallParser.parse(message.text).clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !awaitingDecision, message.state != .interrupted, visibleBlocks(in: message, companionThread: true).isEmpty,
              message.artifacts.isEmpty, message.attachments.isEmpty, message.ask == nil else { return nil }
        if message.toolActivities.contains(where: { $0.state == .pending }) { return workingRequest }
        if let outcome = requestOutcome(message.toolActivities) { return outcome }
        if message.toolActivities.contains(where: { $0.state == .failed }) { return unfinishedRequest }
        for block in message.displayBlocks {
            if case .commandRun(let run) = block {
                if run.outcome == .canceled { return stoppedRequest }
                if run.outcome != .ran || run.exitCode != 0 { return unfinishedRequest }
            }
        }
        if message.toolActivities.contains(where: { $0.state == .canceled }) { return stoppedRequest }
        return nil
    }

    static func showsCompanionMessage(_ message: Message, awaitingDecision: Bool) -> Bool {
        message.role != .assistant || awaitingDecision || message.state != .complete
            || !ToolCallParser.parse(message.text).clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || message.ask != nil || !message.artifacts.isEmpty || !message.attachments.isEmpty || !message.sources.isEmpty
            || !visibleBlocks(in: message, companionThread: true).isEmpty
            || companionStatus(in: message, awaitingDecision: awaitingDecision) != nil
    }

    static func shownAsCommandRun(_ activity: NativeToolActivity, runs: [String]) -> Bool {
        guard activity.toolID == NativeCommandTools.toolID, activity.state != .pending else { return false }
        return runs.contains { callID(ofRun: $0) == activity.id }
    }

    static func callID(ofRun id: String) -> String {
        let scope = id.prefix(36)
        guard id.count > 37, UUID(uuidString: String(scope)) != nil, id.dropFirst(36).first == ":" else { return id }
        return String(id.dropFirst(37))
    }
}
