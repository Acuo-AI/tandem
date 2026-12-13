import Foundation

enum NativeOnItsOwn {
    static let argument = "on_its_own"
    static let description = "Optional, and the app doesn't rely on it: whether the work runs on its own is decided from the person's own message."
    static let wordsKey = "words"
    static let prompt = "You decide one thing for an app. You get a message a person typed to an assistant. You also get the work being started. Answer yes only if the person explicitly asks for that work to keep going by itself, without them, while they keep talking or do something else, and copy the words in the message that ask for that, exactly as written. Asking for research, a document or anything else is not enough. Asking for more than one thing, or saying what to do once the work has started, is not on its own a request for the work to keep going by itself. Look for words that ask for that. Words about other work in the same message don't count. Reply with JSON only: {\"on_its_own\": true, \"words\": \"the person's exact words\"} or {\"on_its_own\": false}."
    static let messageLabel = "Message:"
    static let workLabel = "Work being started:"
    static let seconds = 8.0

    static func messages(_ said: String, work: String) -> [NativeChatMessage] {
        [NativeChatMessage(role: "system", content: prompt),
         NativeChatMessage(role: "user", content: messageLabel + "\n" + said + "\n\n" + workLabel + "\n" + work)]
    }

    static func asks(_ messages: [NativeChatMessage]) -> Bool {
        messages.first?.content == prompt
    }

    static func read(_ reply: String, said: String) -> Bool {
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close,
              let object = try? JSONSerialization.jsonObject(with: Data(reply[open...close].utf8)) as? [String: Any],
              object[argument] as? Bool == true, let words = object[wordsKey] as? String else { return false }
        let quoted = tokens(words)
        let typed = tokens(said)
        guard quoted.count >= quoteWords, quoted.count <= typed.count else { return false }
        return (0...(typed.count - quoted.count)).contains { Array(typed[$0..<($0 + quoted.count)]) == quoted }
    }

    static let quoteWords = 2

    static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init).filter { !$0.isEmpty }
    }

    static func plain(_ text: String) -> String {
        tokens(text).joined(separator: " ")
    }

    static func once(_ check: (@Sendable () async -> Bool)?) -> (@Sendable () async -> Bool)? {
        guard let check else { return nil }
        let decision = NativeOnItsOwnDecision(check)
        return { await decision.value() }
    }

    static func check(said typed: String, work: String, ask: NativeRequestAuthorizer.Transport?) -> (@Sendable () async -> Bool)? {
        let said = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty, let ask else { return nil }
        return {
            do {
                let reply = try await NativeInferenceDeadline.run(seconds: seconds) { try await ask(messages(said, work: work)) }
                return read(reply, said: said)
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

struct NativeOnItsOwnKey: Hashable, Sendable {
    let turn: UUID
    let work: String
}
