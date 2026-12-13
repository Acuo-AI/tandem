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
    static let marginSetting = "TANDEM_CHAT_WINDOW_MARGIN_TOKENS"
    static let defaultMarginTokens = 0
    static let marginTokens = NativeChatBudget.configured(marginSetting, defaultMarginTokens, ProcessInfo.processInfo.environment)
    static let reachedFinish = "length"

    static func reached(_ snapshot: NativeChatStreamSnapshot, reportedWindow: Int?, margin: Int = marginTokens) -> Bool {
        guard snapshot.toolCalls.isEmpty, snapshot.finishReason == nil || snapshot.finishReason == "stop",
              let reportedWindow, reportedWindow > 0, let usage = snapshot.usage else { return false }
        return usage.totalTokens >= reportedWindow - max(0, margin) && usage.totalTokens <= reportedWindow
    }

    static func marked(_ snapshot: NativeChatStreamSnapshot, window: NativeModelWindow?, margin: Int = marginTokens) -> NativeChatStreamSnapshot {
        guard reached(snapshot, reportedWindow: window?.reportedTokens, margin: margin) else { return snapshot }
        return NativeChatStreamSnapshot(content: snapshot.content, toolCalls: snapshot.toolCalls, finishReason: reachedFinish, usage: snapshot.usage)
    }
}
