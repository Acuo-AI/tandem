import Foundation

struct NativeToolAllowance: Sendable {
    let rounds: Int
    let calls: Int

    init(round: Int, limit: Int, used: Int) {
        rounds = max(0, limit - round + 1)
        calls = max(0, NativeToolLoop.maximumCalls - used)
    }

    var instruction: String {
        guard rounds > 0, calls > 0 else { return "Answer only. No more tools are available." }
        let steps = rounds == 1 ? "1 tool round" : "\(rounds) tool rounds"
        let total = calls == 1 ? "1 call" : "\(calls) calls"
        return "Including this reply, you have \(steps) and \(total) left in total."
    }
}
