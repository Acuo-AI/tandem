import Foundation

enum ScheduledRunLines {
    static func runReference(_ message: Message) -> String? {
        guard message.role == .assistant, message.contentType == .deliveredLine,
              let delivery = message.delivery, delivery.kind == NativeDeliveredMessage.line else { return nil }
        return delivery.referenceID.lowercased()
    }

    static func folded(_ message: Message, runs: Set<String>) -> Bool {
        guard !runs.isEmpty, let reference = runReference(message) else { return false }
        return runs.contains(reference)
    }

    static func lines(_ messages: [Message], reference: String) -> [String] {
        let wanted = reference.lowercased()
        return messages.compactMap { message in
            guard runReference(message) == wanted else { return nil }
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }
}
