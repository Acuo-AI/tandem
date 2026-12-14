import Foundation

@MainActor
enum NativeAskFirstCardSelftest {
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Rule = NativeDocumentRuleSelftest
    typealias Questions = NativeDocumentQuestionsSelftest

    static let hello = "Hello there."
    static let freeText = "Ask me before you spend more than fifty dollars."

    static func run() async throws {
        try section()
        try await assembled()
        try await unchanged()
        print("  ask first card OK")
    }

    static func record(_ statement: String, action: NativeActionClass?, toolID: String? = nil, effect: NativeRuleEffect, offset: TimeInterval) -> NativeRuleRecord {
        NativeRuleRecord(id: "r\(Int(offset))", action: action, toolID: toolID, effect: effect, statement: statement,
                         createdAt: Date(timeIntervalSince1970: 1_000_000 + offset))
    }

    static func section() throws {
        let require = NativeTaskFixture.require
        let context = NativeRuleContext(conversationID: "c1")
        let now = Date(timeIntervalSince1970: 2_000_000)
        let documents = record("Always ask before creating documents", action: .documents, effect: .ask, offset: 1)
        let tool = record("Always ask before using the garden tool", action: nil, toolID: "garden", effect: .ask, offset: 2)
        let spend = record(freeText, action: nil, effect: .ask, offset: 3)
        let allow = record("Allow commands that start with make.", action: .commands, effect: .allow, offset: 4)
        let forbid = record("Never send email.", action: .networkSends, effect: .forbid, offset: 5)

        let lines = NativeRulePrompt.statements([documents, tool, spend, allow, forbid], context: context, now: now)
        try require(lines == [documents.statement + NativeRulePrompt.cardMark, tool.statement, freeText, allow.statement, forbid.statement],
                    "Only an ask rule about a kind of action is marked as Tandem's to ask: \(lines)")
        let source = NativeRuleSource()
        source.setRecords([documents, tool, spend, allow, forbid])
        let shown = try NativeRulePrompt.section(source, conversationID: "c1") ?? ""
        try require(shown == ([NativeRulePrompt.header] + lines.map { "- " + $0 } + [NativeRulePrompt.cardLine]).joined(separator: "\n"),
                    "The section closes its list with one line saying to call the tool and let the card ask")
        try require(shown.components(separatedBy: NativeRulePrompt.cardLine).count == 2, "The closing line is said once")

        let plain = NativeRulePrompt.statements([spend, allow, forbid], context: context, now: now)
        try require(NativeRulePrompt.section(plain) == ([NativeRulePrompt.header] + [freeText, allow.statement, forbid.statement].map { "- " + $0 }).joined(separator: "\n"),
                    "Without an ask rule the card enforces, the section is exactly what it was")
        try require(NativeRulePrompt.section([]) == nil, "No rules still means no section")

        let mimic = record("Ask before booking travel." + NativeRulePrompt.cardMark, action: nil, effect: .ask, offset: 6)
        source.setRecords([mimic, allow])
        let copied = try NativeRulePrompt.section(source, conversationID: "c1") ?? ""
        try require(!copied.contains(NativeRulePrompt.cardLine), "A rule's own words can't bring in the card line")
        source.setRecords([documents])
        source.fail()
        let unread = try NativeRulePrompt.section(source, conversationID: "c1") ?? ""
        try require(unread.hasSuffix(NativeRulePrompt.cardLine + "\n" + NativeRulePrompt.unreadLine),
                    "When some rules can't be read, the card line still follows the list and comes before the unread line")
        for line in [NativeRulePrompt.cardMark, NativeRulePrompt.cardLine] {
            try require(!line.contains("\u{2014}") && !line.contains("Vera"), "The wording has no em dash and no old name")
        }
    }

    static func harness() throws -> Harness {
        let harness = try CompanionAskedWorkFixture.harness { _, _, _ in CompanionAskedWorkTransport.say("Hi.") }
        harness.store.prepareRuleRecords()
        return harness
    }

    static func system(_ harness: Harness) -> String {
        Questions.systems(harness, said: hello).last ?? ""
    }

    static func documentTool(_ harness: Harness) -> String {
        let tools = harness.transport.records.last { $0.user.hasPrefix(hello) }?.tools ?? []
        return tools.first { $0.name == NativeTaskTools.toolName }?.description ?? ""
    }

    static func assembled() async throws {
        let require = NativeTaskFixture.require
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        let saved = try Rule.plant(harness)
        try require(NativeRulePrompt.asksWithCard(saved), "The rule said in conversation is one the card enforces")
        let marked = "- " + NativeRulePrompt.line(saved.statement) + NativeRulePrompt.cardMark

        _ = try await CompanionAskedWorkFixture.send(harness, hello, typed: true)
        let companion = system(harness)
        try require(companion.contains(marked) && companion.contains(NativeRulePrompt.cardLine),
                    "In the companion conversation, the request says the card asks and to call the tool")

        let focused = try Questions.focusedChat(harness)
        _ = try await CompanionAskedWorkFixture.send(harness, hello, conversationID: focused, typed: true)
        let ordinary = system(harness)
        try require(ordinary != companion, "The ordinary chat's request is its own")
        try require(ordinary.contains(marked) && ordinary.contains(NativeRulePrompt.cardLine),
                    "In an ordinary chat, the request says the card asks and to call the tool")
        let described = documentTool(harness)
        try require(described.contains(NativeTaskTools.asksWithCard) && !described.contains(NativeTaskTools.doesNotAsk),
                    "In an ordinary chat, the document tool says the app shows a card, not that it doesn't ask")
    }

    static func unchanged() async throws {
        let require = NativeTaskFixture.require
        let harness = try harness()
        defer { harness.store.conversationTurnLoop?.cancel() }
        guard let store = harness.store.nativeRuleRecordStore else { throw Questions.fail("The rules can be saved") }
        _ = try store.add(NativeRuleRecord(action: nil, effect: .ask, statement: freeText))
        harness.store.reloadRuleRecords()

        _ = try await CompanionAskedWorkFixture.send(harness, hello, typed: true)
        let companion = system(harness)
        let focused = try Questions.focusedChat(harness)
        _ = try await CompanionAskedWorkFixture.send(harness, hello, conversationID: focused, typed: true)
        let ordinary = system(harness)
        for (place, shown) in [("companion conversation", companion), ("ordinary chat", ordinary)] {
            try require(shown.contains("- " + freeText + "\n") || shown.hasSuffix("- " + freeText), "The \(place) still lists the saved rule as written")
            try require(!shown.contains(NativeRulePrompt.cardMark) && !shown.contains(NativeRulePrompt.cardLine),
                        "With no ask rule the card enforces, the \(place) gets no card wording")
        }
        let plainTool = documentTool(harness)
        try require(plainTool.contains(NativeTaskTools.doesNotAsk) && !plainTool.contains(NativeTaskTools.asksWithCard),
                    "With no ask rule, the ordinary chat's document tool is described exactly as before")
    }
}
