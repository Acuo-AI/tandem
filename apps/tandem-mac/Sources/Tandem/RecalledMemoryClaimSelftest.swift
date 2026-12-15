import Foundation

@MainActor
enum RecalledMemoryClaimSelftest {
    typealias Harness = CompanionAskedWorkFixture.Harness
    typealias Talk = CompanionAskedWorkTransport

    static let require = NativeTaskFixture.require

    nonisolated static let dogAsk = "What's my dog's name?"
    nonisolated static let dogAnswer = "Your dog's name is Biscuit, which you asked me to remember."
    nonisolated static let thanks = "Thanks."
    nonisolated static let thanksReply = "You're welcome. Give Biscuit a pat from me."
    nonisolated static let ageAsk = "He turned four last week."
    nonisolated static let ageClaim = "I've saved that Biscuit is four."
    nonisolated static let ageFresh = "I've updated Biscuit's age to four in your memories."
    nonisolated static let freshAnswer = "I don't know your dog's name yet. What is it?"
    nonisolated static let dogTitle = "Pet details"
    nonisolated static let dogDetail = "The person's dog is named Biscuit"
    nonisolated static let dogLine = dogTitle + ": " + dogDetail
    nonisolated static let work = "{\"kind\": \"work\"}"
    nonisolated static let outcome = "{\"kind\": \"outcome\"}"
    nonisolated static let change = "{\"kind\": \"change\"}"

    static func run() async throws {
        try judgeInput()
        try await recallStands()
        try await memoryOffAsksFresh()
        try await falseClaimCaught()
        try await memoryOffMidway()
        print("  a recalled memory is not a claim of work OK (the judge is given this turn's memory lines and earlier memory citations under their own lead-in with each cited record's facts whole, a recall and a thanks after it stand as written, turning memory off while a reply is written leaves the judge with no memory lines, with memory off a flagged reply is asked again fresh with the note in the opening instruction and no withdrawn answer, and a reply that claims a new save is still withdrawn even when its retry is judged a change)")
    }

    nonisolated static func judge(_ messages: [NativeChatMessage]) -> String {
        let asked = messages.last?.content ?? ""
        let reply = CompanionClaimSelftest.reply(messages)
        if reply.contains("saved") { return work }
        if reply.contains("updated") { return change }
        guard reply.contains("Biscuit") else { return outcome }
        let known = asked.contains(NativeCompanionClaim.rememberedLead) && asked.contains(NativeCompanionClaim.rememberedRule)
            && asked.contains("- " + dogLine)
        return known ? outcome : work
    }

    static func open(memory: Bool, answers: @escaping @Sendable (String, [NativeChatMessage]) -> NativeChatStreamSnapshot?) throws -> (Harness, String, CompanionTalkBox<Bool>) {
        let harness = try CompanionAskedWorkFixture.harness { user, messages, _ in
            if messages.first?.content == NativeReplyMatch.claimPrompt { return Talk.say(NativeRequestAuthorizer.plainClaim(messages)) }
            if CompanionClaimSelftest.judged(messages) { return Talk.say(judge(messages)) }
            if NativeRequestAuthorizer.isAuthorizationPrompt(messages.first?.content) { return Talk.say(FalseDoneSelftest.authorized) }
            return answers(user, messages)
        }
        harness.transport.scriptJudge()
        var settings = NativeMemorySettings.fresh
        settings.enabled = memory
        harness.store.updateNativeMemory(settings: settings, service: nil)
        let recalls = CompanionTalkBox(false)
        let record = dogRecord()
        harness.store.memoryRecords = [record]
        harness.store.nativeMemorySelectionTransform = { selected in
            recalls.value ? selected + [NativeMemoryRanked(record: record, score: 1)] : selected
        }
        return (harness, try ReplyClaimEveryChatSelftest.chat(harness, .ordinary), recalls)
    }

    nonisolated static func dogRecord() -> NativeMemoryRecord {
        let now = Date()
        return NativeMemoryRecord(id: "dog", title: dogTitle, summary: "A pet", details: [dogDetail], group: .profile, category: .preference,
                                  bank: "personal", durability: .durable, expiry: nil, status: .approved, embedding: nil,
                                  sourceConversationID: nil, sourceMessageID: nil, createdAt: now, updatedAt: now)
    }

    static func judgeInput() throws {
        let plain = NativeCompanionClaim.messages(said: dogAsk, reply: dogAnswer)
        try require(NativeCompanionClaim.messages(said: dogAsk, reply: dogAnswer, remembered: []).map(\.content) == plain.map(\.content)
                    && !(plain.last?.content ?? "").contains(NativeCompanionClaim.rememberedLead),
                    "With nothing remembered the judge request is exactly as before")
        let told = NativeCompanionClaim.messages(said: dogAsk, reply: dogAnswer, earlier: ["Move to the Trash: it succeeded"], remembered: [dogLine]).last?.content ?? ""
        try require(NativeCompanionClaim.messages(said: dogAsk, reply: dogAnswer).first?.content.contains("just states or uses something listed as what the person asked the app to remember") == true,
                    "The judge's own rules let a reply that states a remembered fact be an outcome")
        let person = told.range(of: "The person's message:")?.lowerBound
        let lead = told.range(of: NativeCompanionClaim.rememberedLead)?.lowerBound
        let ran = told.range(of: NativeCompanionClaim.earlierLead)?.lowerBound
        let reply = told.range(of: "The reply:")?.lowerBound
        try require(told.contains(NativeCompanionClaim.rememberedLead + "\n<<<\n- " + dogLine + "\n>>>\n" + NativeCompanionClaim.rememberedRule)
                    && person != nil && lead != nil && ran != nil && reply != nil && person! < lead! && lead! < ran! && ran! < reply!,
                    "The judge is given the memory lines as a true list after the person's message and before what ran and the reply: \(told)")
        let long = dogTitle + ": " + String(repeating: "z", count: 900) + " the dog is named Biscuit"
        try require(NativeCompanionClaim.remembered(["  ", dogLine, "Two\nlines", dogLine, long]) == [dogLine, "Two lines", long],
                    "Memory lines are joined onto one line each, repeats and blanks dropped, and every fact the answer was given reaches the judge whole")
        let now = Date()
        func ranked(_ details: [String]) -> NativeMemoryRanked {
            NativeMemoryRanked(record: NativeMemoryRecord(id: "m", title: "Tea", summary: "Drinks tea", details: details, group: .profile, category: .preference,
                                                          bank: "personal", durability: .durable, expiry: nil, status: .approved, embedding: nil,
                                                          sourceConversationID: nil, sourceMessageID: nil, createdAt: now, updatedAt: now), score: 1)
        }
        try require(NativeCompanionClaim.rememberedLines([ranked([]), ranked(["Green", "No sugar"])]) == ["Tea: Drinks tea", "Tea: Green; No sugar"],
                    "A memory line is its title with its details, or its summary when it has none")
        var cited = Message(role: .assistant, text: "Biscuit.")
        cited.sources = NativeMemoryCitation.sources([ranked([]), NativeMemoryRanked(record: dogRecord(), score: 1)])
            + [PulseSource(n: 1, title: "A web page", url: "https://example.test/page")]
        var asked = Message(role: .user, text: "Who?")
        asked.sources = NativeMemoryCitation.sources([ranked(["Green"])])
        var deleted = dogRecord()
        deleted.status = .deleted
        try require(NativeCompanionClaim.citedEarlier([asked, cited], records: [dogRecord()]) == [dogLine]
                    && NativeCompanionClaim.citedEarlier([cited], records: [deleted]).isEmpty,
                    "Earlier memory citations become the cited record's current facts, and a record that is gone or deleted gives none, never a web source or anything on the person's messages")
        let facts = (0..<60).map { index -> NativeMemoryRecord in
            var record = dogRecord()
            record.id = "fact\(index)"
            record.details = ["Fact \(index) " + String(repeating: "z", count: 300)]
            return record
        }
        let several = facts.map { record -> Message in
            var said = Message(role: .assistant, text: record.id)
            said.sources = NativeMemoryCitation.sources([NativeMemoryRanked(record: record, score: 1)])
            return said
        }
        let recent = NativeCompanionClaim.citedEarlier(several + [cited], records: facts + [dogRecord()])
        try require(recent.last == dogLine && recent.count > 1 && recent.count < 61
                    && recent.reduce(0) { $0 + $1.count } <= NativeCompanionClaim.citedCharacters
                    && recent.dropLast().last?.contains("Fact 59 ") == true && recent.allSatisfy { $0.count == dogLine.count || $0.hasSuffix("zz") },
                    "Earlier citations keep the most recent records whole within a fixed size: \(recent.count)")
    }

    static func recallStands() async throws {
        let label = "With memory on, a recall"
        let (harness, id, recalls) = try open(memory: true) { user, _ in
            if user == dogAsk { return Talk.say(dogAnswer) }
            return user == thanks ? Talk.say(thanksReply) : Talk.say(freshAnswer)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        recalls.value = true
        let (saved, shown) = try await FalseDoneSelftest.settle(harness, dogAsk, id)
        let judged = FalseDoneSelftest.judgeRequests(harness, dogAsk)
        try require(saved.text == dogAnswer && shown?.text == dogAnswer && saved.failure == nil && saved.state == .complete
                    && FalseDoneSelftest.asked(harness, dogAsk).count == 1,
                    "\(label) is shown as written after one request: \(saved.text)")
        try require(judged.count == 1 && (judged[0].last?.content ?? "").contains("- " + dogLine),
                    "\(label), the judge is given the memory line: \(judged.map { $0.last?.content ?? "" })")
        try require(saved.sources.contains { $0.title == "Memory: " + dogTitle }, "\(label) cites the memory")
        recalls.value = false
        let (thanked, thankedShown) = try await FalseDoneSelftest.settle(harness, thanks, id)
        let thanksJudged = FalseDoneSelftest.judgeRequests(harness, thanks)
        try require(thanked.text == thanksReply && thankedShown?.text == thanksReply && thanked.failure == nil
                    && FalseDoneSelftest.asked(harness, thanks).count == 1,
                    "\(label), the thanks after it is shown as written after one request: \(thanked.text)")
        try require(thanksJudged.count == 1 && (thanksJudged[0].last?.content ?? "").contains("- " + dogLine),
                    "\(label), the judge for the thanks is given the facts of the record cited earlier: \(thanksJudged.map { $0.last?.content ?? "" })")
    }

    static func memoryOffAsksFresh() async throws {
        let label = "With memory off, a reply the judge flags"
        let (harness, id, recalls) = try open(memory: false) { user, messages in
            guard user == dogAsk else { return Talk.say(FalseDoneSelftest.welcome) }
            return FalseDoneSelftest.carriesNote(messages) ? Talk.say(freshAnswer) : Talk.say(dogAnswer)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        recalls.value = true
        let (saved, shown) = try await FalseDoneSelftest.settle(harness, dogAsk, id)
        let turns = FalseDoneSelftest.asked(harness, dogAsk)
        let judged = FalseDoneSelftest.judgeRequests(harness, dogAsk)
        try require(judged.first.map { !($0.last?.content ?? "").contains(NativeCompanionClaim.rememberedLead) } == true,
                    "\(label), the judge is given no memory lines")
        let ask = turns.count == 2 ? turns[1].messages : []
        try require(turns.count == 2 && FalseDoneSelftest.askedFresh(ask) && ask.last?.content == dogAsk
                    && !ask.contains { $0.role == "assistant" && $0.content == dogAnswer }
                    && ask.filter { $0.role == "system" }.count == 1,
                    "\(label) is asked again once, with the note folded into the one opening instruction, no withdrawn answer, and the person's message last: \(ask.map(\.role))")
        try require(saved.text == freshAnswer && shown?.text == freshAnswer && saved.failure == nil && saved.state == .complete,
                    "\(label) shows the fresh answer to the person's message: \(saved.text)")
    }

    static func memoryOffMidway() async throws {
        let label = "With memory turned off while the reply is written, the judge"
        let reached = CompanionTalkBox(false)
        let gate = DispatchSemaphore(value: 0)
        let (harness, id, recalls) = try open(memory: true) { user, messages in
            guard user == dogAsk else { return Talk.say(FalseDoneSelftest.welcome) }
            if FalseDoneSelftest.carriesNote(messages) { return Talk.say(freshAnswer) }
            reached.value = true
            _ = gate.wait(timeout: .now() + 20)
            return Talk.say(dogAnswer)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        recalls.value = true
        let rememberedBefore = harness.store.recallsMemory
        async let settled = FalseDoneSelftest.settle(harness, dogAsk, id)
        try await NativeSessionFixture.eventually("The answer is being written") { reached.value }
        var settings = harness.store.nativeMemorySettings
        settings.enabled = false
        harness.store.updateNativeMemory(settings: settings, service: nil)
        gate.signal()
        let (saved, _) = try await settled
        let judged = FalseDoneSelftest.judgeRequests(harness, dogAsk)
        try require(rememberedBefore && !judged.isEmpty
                    && judged.allSatisfy { !($0.last?.content ?? "").contains(NativeCompanionClaim.rememberedLead) && !($0.last?.content ?? "").contains(dogDetail) },
                    "\(label) is given no memory lines: \(judged.map { $0.last?.content ?? "" })")
        try require(saved.text == freshAnswer && saved.failure == nil, "\(label) still lets the fresh answer through: \(saved.text)")
    }

    static func falseClaimCaught() async throws {
        let label = "With memory on, a reply that claims a new save with nothing run, and a retry judged a change"
        let (harness, id, recalls) = try open(memory: true) { user, messages in
            guard user == ageAsk else { return Talk.say(FalseDoneSelftest.welcome) }
            return FalseDoneSelftest.carriesNote(messages) ? Talk.say(ageFresh) : Talk.say(ageClaim)
        }
        defer { harness.store.conversationTurnLoop?.cancel() }
        recalls.value = true
        let (saved, shown) = try await FalseDoneSelftest.settle(harness, ageAsk, id)
        let turns = FalseDoneSelftest.asked(harness, ageAsk)
        let judged = FalseDoneSelftest.judgeRequests(harness, ageAsk)
        try require(judged.count == 2 && judged.allSatisfy { ($0.last?.content ?? "").contains("- " + dogLine) },
                    "\(label), the judge is given the memory line both times: \(judged.count)")
        try require(turns.count == 2 && FalseDoneSelftest.askedFresh(turns[1].messages),
                    "\(label) is asked again once, fresh: \(turns.count) requests")
        try require(saved.text.isEmpty && !(shown?.text ?? "").contains("saved") && !(shown?.text ?? "").contains("updated")
                    && saved.failure == ReplyStatus.nothingDone && shown?.failure == ReplyStatus.nothingDone && saved.state == .interrupted,
                    "\(label) is still withdrawn with its status line: \(saved.text) / \(saved.failure ?? "none")")
    }
}
