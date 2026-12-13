import Foundation

enum NativeOnItsOwn {
    static let argument = "on_its_own"
    static let description = "Optional, and the app doesn't rely on it: whether the work runs on its own is decided from the person's own message."
    static let prompt = "You decide one thing for an app. You get a message a person typed to an assistant. Answer yes only if, in this message, the person asks for the work to run on its own, by itself, behind the conversation, or to carry on while they keep talking or do something else. Asking for a document, research or anything else without saying that is no. Reply with JSON only: {\"on_its_own\": true} or {\"on_its_own\": false}."
    static let messageLabel = "Message:"
    static let seconds = 4.0

    static func messages(_ said: String) -> [NativeChatMessage] {
        [NativeChatMessage(role: "system", content: prompt), NativeChatMessage(role: "user", content: messageLabel + "\n" + said)]
    }

    static func asks(_ messages: [NativeChatMessage]) -> Bool {
        messages.first?.content == prompt
    }

    static func read(_ reply: String) -> Bool {
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close,
              let object = try? JSONSerialization.jsonObject(with: Data(reply[open...close].utf8)) as? [String: Any] else { return false }
        return object[argument] as? Bool == true
    }

    static func once(_ check: (@Sendable () async -> Bool)?) -> (@Sendable () async -> Bool)? {
        guard let check else { return nil }
        let decision = NativeOnItsOwnDecision(check)
        return { await decision.value() }
    }

    static func check(said typed: String, ask: NativeRequestAuthorizer.Transport?) -> (@Sendable () async -> Bool)? {
        let said = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty, let ask else { return nil }
        return {
            do {
                let reply = try await NativeInferenceDeadline.run(seconds: seconds) { try await ask(messages(said)) }
                return read(reply)
            } catch {
                return false
            }
        }
    }
}

actor NativeOnItsOwnDecision {
    private let check: @Sendable () async -> Bool
    private var decided: Task<Bool, Never>?

    init(_ check: @escaping @Sendable () async -> Bool) { self.check = check }

    func value() async -> Bool {
        if let decided { return await decided.value }
        let task = Task { await check() }
        decided = task
        return await task.value
    }
}
