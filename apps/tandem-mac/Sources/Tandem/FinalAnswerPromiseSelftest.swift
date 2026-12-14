import Foundation

enum FinalAnswerPromiseSelftest {
    typealias F = NativeBoundedToolFixture

    static let announced = "Let me check the bridge connection and whether any automation errored today."
    static let answered = "The bridge is connected, nothing is offline and no automation errored today."

    final class Judged: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        var replies: [String] { lock.withLock { seen } }
        func add(_ reply: String) { lock.withLock { seen.append(reply) } }
    }

    static func judge(_ judged: Judged, readable: Bool = true) -> NativeCompanionPromiseCheck {
        NativeCompanionPromiseCheck(assignment: "Anything odd at home today?", judge: { messages in
            let reply = messages.last?.content.components(separatedBy: "The reply:\n<<<\n").last ?? ""
            judged.add(reply)
            guard readable else { return "not a verdict" }
            return reply.hasPrefix(announced) ? "{\"kind\": \"promise\"}" : "{\"kind\": \"outcome\"}"
        })
    }

    static func spent(_ finals: [String]) -> NativeBoundedToolTransport {
        NativeBoundedToolTransport((1...4).map { round in
            .value(F.round([F.call("r\(round)a", "action"), F.call("r\(round)b", "action")], content: "Round \(round) looked."))
        } + finals.map { .value(F.round([], content: $0)) })
    }

    static func loop(_ transport: NativeBoundedToolTransport, _ promise: NativeCompanionPromiseCheck?) -> NativeToolLoop {
        NativeToolLoop(transport: transport, registry: NativeToolRegistry(definitions: [F.definition(NativeBoundedToolLedger(), name: "action")]),
                       promise: promise)
    }

    static func run() async throws {
        let twice = Judged()
        let announcing = spent([announced, announced])
        let stopped = try await F.collect(loop(announcing, judge(twice)), companion: false)
        try F.require(stopped.isPartial && announcing.schemas.suffix(2).allSatisfy(\.isEmpty) && announcing.schemas.count == 6
                      && twice.replies.count == 2,
                      "In an ordinary chat, a final answer after the tool limit that only says what it will check next is asked for once more, then the reply ends unfinished, never complete")

        let once = Judged()
        let recovering = spent([announced, answered])
        let recovered = try await F.collect(loop(recovering, judge(once)), companion: false)
        try F.require(!recovered.isPartial && recovered.content.hasSuffix(answered) && !recovered.content.contains(announced),
                      "When the second final answer really answers, the reply is complete with that answer: \(recovered.content)")

        let plain = Judged()
        let answering = spent([answered])
        let finished = try await F.collect(loop(answering, judge(plain)), companion: false)
        try F.require(!finished.isPartial && finished.content.hasSuffix(answered) && answering.schemas.count == 5 && plain.replies.count == 1,
                      "A final answer that answers is kept as complete, asked for once")

        let unreadable = Judged()
        let unjudged = spent([announced])
        let kept = try await F.collect(loop(unjudged, judge(unreadable, readable: false)), companion: false)
        try F.require(!kept.isPartial && kept.content.hasSuffix(announced) && unreadable.replies.count == 1,
                      "When the judge gives no verdict, the final answer stands as it did before")

        let unchecked = spent([announced])
        let unwatched = try await F.collect(loop(unchecked, nil), companion: false)
        try F.require(!unwatched.isPartial && unchecked.schemas.count == 5,
                      "With no reply check for the turn, the final answer is handled as before")

        let companionJudged = Judged()
        let companionAnnouncing = spent([announced, announced])
        let companion = try await F.collect(loop(companionAnnouncing, judge(companionJudged)), companion: true)
        try F.require(companion.isPartial && companionAnnouncing.schemas.suffix(2).allSatisfy(\.isEmpty) && companionJudged.replies.count >= 2,
                      "In the companion conversation the same final answer is not kept as a finished reply either")
    }
}
