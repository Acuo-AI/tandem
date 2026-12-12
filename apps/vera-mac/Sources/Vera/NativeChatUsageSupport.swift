import Foundation

struct NativeChatUsageRefused: Error {}

final class NativeChatUsageSupport: @unchecked Sendable {
    static let shared = NativeChatUsageSupport()
    static let fieldNames = ["stream_options", "include_usage"]

    private let lock = NSLock()
    private var refused: Set<String> = []

    static func key(_ base: URL) -> String { base.absoluteString }

    static func refusal(_ body: Data) -> Bool {
        let text = String(decoding: body, as: UTF8.self).lowercased()
        return fieldNames.contains { text.contains($0) }
    }

    func refuses(_ base: URL) -> Bool { lock.withLock { refused.contains(Self.key(base)) } }

    func refuse(_ base: URL) { _ = lock.withLock { refused.insert(Self.key(base)) } }
}
