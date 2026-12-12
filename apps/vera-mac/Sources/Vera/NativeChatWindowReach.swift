import Foundation

struct NativeChatUsage: Equatable, Sendable {
    let promptTokens: Int
    let completionTokens: Int

    init(promptTokens: Int, completionTokens: Int) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }

    init?(_ object: Any?) {
        guard let usage = object as? [String: Any],
              let prompt = usage["prompt_tokens"] as? Int, let completion = usage["completion_tokens"] as? Int,
              prompt >= 0, completion >= 0 else { return nil }
        self.init(promptTokens: prompt, completionTokens: completion)
    }

    var totalTokens: Int { promptTokens + completionTokens }
}

enum NativeChatWindowReach {
    static let marginSetting = "VERA_CHAT_WINDOW_MARGIN_TOKENS"
    static let defaultMarginTokens = 256
    static let marginTokens = NativeChatBudget.configured(marginSetting, defaultMarginTokens, ProcessInfo.processInfo.environment)
    static let reachedFinish = "length"

    static func spentTokens(_ snapshot: NativeChatStreamSnapshot, requestBytes: Int) -> Int {
        if let usage = snapshot.usage { return usage.totalTokens }
        return (max(0, requestBytes) + snapshot.content.utf8.count) / NativeResourcePolicy.charactersPerToken
    }

    static func reached(_ snapshot: NativeChatStreamSnapshot, requestBytes: Int, windowTokens: Int?,
                        margin: Int = marginTokens) -> Bool {
        guard snapshot.toolCalls.isEmpty, snapshot.finishReason == nil || snapshot.finishReason == "stop",
              let windowTokens, windowTokens > 0 else { return false }
        return spentTokens(snapshot, requestBytes: requestBytes) >= windowTokens - max(0, margin)
    }

    static func marked(_ snapshot: NativeChatStreamSnapshot, requestBytes: Int, windowTokens: Int?,
                       margin: Int = marginTokens) -> NativeChatStreamSnapshot {
        guard reached(snapshot, requestBytes: requestBytes, windowTokens: windowTokens, margin: margin) else { return snapshot }
        return NativeChatStreamSnapshot(content: snapshot.content, toolCalls: snapshot.toolCalls, finishReason: reachedFinish, usage: snapshot.usage)
    }
}
