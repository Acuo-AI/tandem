import Foundation

enum NativeTaskRestartCheck {
    static func stoppedKinds(_ references: [NativeTaskReference], conversationID: String, current: UUID) -> Set<String> {
        Set(references.filter { $0.origin.conversationID == conversationID && $0.origin.userMessageID != current && stopped($0) }
            .map(\.request.workerType))
    }

    static func stopped(_ work: NativeTaskReference) -> Bool {
        guard work.replacedBy == nil else { return false }
        switch work.snapshot?.state {
        case .canceled?, .failed?: return true
        case .completed?: return false
        default: return work.cancelRequested
        }
    }

    static func saved(_ kind: String) -> String {
        kind == "general" ? "companion" : kind
    }

    static func checked(_ definition: NativeToolDefinition, stopped: Set<String>) -> NativeToolDefinition {
        guard !stopped.isEmpty, definition.instructionFor == nil else { return definition }
        let original = definition
        var checked = definition
        checked.instructionFor = { arguments in
            guard case .string(let kind)? = arguments["worker_type"], stopped.contains(saved(kind)),
                  !NativeTaskTools.writtenInReply(arguments) else { return nil }
            let call = NativeProposedCall(original, arguments: arguments)
            return NativeInstructionPending(action: NativeProposedAction(call, action: kind == "document" ? .documents : .otherChanges,
                                                                         signature: "restart:" + kind),
                                            refuse: {})
        }
        return checked
    }
}
