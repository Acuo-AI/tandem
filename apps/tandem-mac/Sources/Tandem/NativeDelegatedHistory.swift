import Foundation

struct NativeDelegatedHistory: Sendable {
    let assignment: String
    let waiting: [NativeTaskGenerationMessage]
    var knownWindow = true

    func restoring(_ messages: [NativeTaskGenerationMessage]) throws -> [NativeTaskGenerationMessage] {
        var result = messages
        if !messages.contains(where: { $0.role == "user" && $0.content == assignment }) {
            let start = result.firstIndex { $0.role != "system" } ?? result.endIndex
            result.insert(NativeTaskGenerationMessage(role: "user", content: assignment), at: start)
        }
        let pending = Set(waiting.flatMap { $0.toolCalls ?? [] }.map(\.id))
        if !pending.isEmpty {
            let original = result.filter { item in
                if let id = item.toolCallID { return pending.contains(id) }
                return item.toolCalls?.contains { pending.contains($0.id) } == true
            }
            let sent = original.flatMap { $0.toolCalls ?? [] }
            let replies = original.filter { $0.role == "tool" }
            if sent != waiting.flatMap({ $0.toolCalls ?? [] }) || replies != waiting.filter({ $0.role == "tool" }) ||
                original.first?.role != "assistant" {
                guard sent.allSatisfy({ pending.contains($0.id) }) else { throw NativeTheseusFailure(code: "result_mismatch") }
                result.removeAll { original.contains($0) }
                result.append(contentsOf: waiting)
            }
        }
        var outstanding: Set<String> = []
        for item in result {
            if item.role == "tool" {
                guard let id = item.toolCallID, outstanding.remove(id) != nil else {
                    throw NativeTheseusFailure(code: "result_mismatch")
                }
            } else {
                guard outstanding.isEmpty else { throw NativeTheseusFailure(code: "result_mismatch") }
                outstanding = Set(item.toolCalls?.map(\.id) ?? [])
            }
        }
        guard outstanding.isEmpty else { throw NativeTheseusFailure(code: "result_mismatch") }
        return result
    }
}
