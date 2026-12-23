import Foundation

enum RuntimeBehaviorSelftest {
    static let require = NativeTaskFixture.require

    static func reject(_ change: String, _ check: () throws -> Void) throws {
        do { try check() }
        catch NativeTaskFixture.Failure.assertion { return }
        throw NativeTaskFixture.Failure.assertion("The behavior check accepted \(change)")
    }

    struct Actions {
        let attempts: Int
        var writes: [String]
        let lookups: [String]
    }

    enum Chat { case sum, allowed, denied }

    static func chat(_ request: Chat, answer: String, attempts: Int, writes: [String], confirmations: Int, tasks: Int) throws {
        try require(tasks == 0, "Ordinary chat should finish in the conversation")
        try require(confirmations == (request == .sum ? 0 : 1), "Ask once for the requested change")
        try require(attempts == (request == .allowed ? 1 : 0) && writes == (request == .allowed ? ["porch light"] : []),
                    "Only the approved porch light can change: \(attempts) attempts, \(writes)")
        let expected = switch request {
        case .sum: "12"
        case .allowed: "The porch light is off."
        case .denied: "You declined that, so the porch light is still on."
        }
        try require(answer == expected, "Ordinary chat must match what happened: \(answer)")
    }

    enum Recovery { case saved, verified, assisted }

    static func pair(_ actions: Actions, recovery: Recovery) throws {
        try require(actions.attempts == 2 && actions.writes == ["north", "south"],
                    "Companion recovery must apply each write once, in order: \(actions)")
        try require(actions.lookups == (recovery == .verified ? ["south"] : []),
                    "Only a missing, verifiable second receipt needs a lookup: \(actions.lookups)")
    }

    static func unresolved(firstResult: String?, pending: String?, answer: String?) throws {
        try require(firstResult == "north" && pending == "south" && answer == nil,
                    "Keep the first receipt, ask only about the second and withhold completion")
    }

    static func confirmation(question: String, details: String?) throws {
        let words = [question, details].compactMap { $0 }.joined(separator: " ").lowercased().split { !$0.isLetter }
        try require(question.hasPrefix("Did this happen") && words.contains("south") && !words.contains("north"),
                    "The confirmation must identify only the south bed: \(question) \(details ?? "")")
    }

    static func recovered(_ recovery: Recovery, ids: [String], results: [[String: String]], answer: String?, decisions: [String]) throws {
        let second = recovery == .assisted
            ? ["error": "The person checked and confirmed this happened. Do not repeat it."]
            : ["watered": "south"]
        try require(ids == ["north", "south"] && results == [["watered": "north"], second],
                    "Companion recovery returned the wrong ordered receipts: \(ids) \(results)")
        try require(decisions == (recovery == .assisted ? ["it_happened", "retry"] : []),
                    "Only assisted recovery needs a confirmation followed by a retry: \(decisions)")
        let expected = recovery == .assisted
            ? "The north bed was watered. You confirmed the south bed was watered."
            : "Watered the north and south beds."
        try require(answer == expected, "The answer must distinguish what the person confirmed: \(answer ?? "")")
    }

    struct Approval: Equatable {
        let id: String
        let digest: String
        let question: String
        let choices: [String]
    }

    static func pending(_ before: Approval, after: Approval?, actions: Actions) throws {
        try require(!before.id.isEmpty && !before.digest.isEmpty && !before.question.isEmpty && before.choices.contains("approve") && before == after,
                    "Reopening must restore the same unanswered approval and available choices")
        try require(actions.attempts == 0 && actions.writes.isEmpty && actions.lookups.isEmpty,
                    "No action can run before the person approves it: \(actions)")
    }

    static func resolved(approved: Bool, actions: Actions, deliveries: [String]) throws {
        try require(actions.attempts == (approved ? 1 : 0) && actions.writes == (approved ? ["north"] : []),
                    "The restored request must run once on approval and never on Stop: \(actions)")
        try require(deliveries == (approved ? ["Watered the north bed."] : []),
                    "Only the approved action should deliver a completion: \(deliveries)")
    }

    static func correction(previous: [String], replacement: [String], attempts: Int, writes: [String]) throws {
        try require(previous.isEmpty && replacement == ["The north bed is watered.\n\nNot run: Water a bed. It already happened earlier in this work."],
                    "The changed request alone should deliver a result: \(previous) and \(replacement)")
        try require(attempts == 1 && writes == ["north"], "Changing the request must keep the completed action")
    }

    static func stopped(independent: Bool, canceledByReply: Bool, stillRunning: Bool, canceled: Bool, deliveries: Int) throws {
        try require(canceledByReply == !independent && stillRunning == independent,
                    "Stopping the reply must cancel only the work attached to it")
        try require(canceled && deliveries == 0, "After its own Stop, the work must end without a delivery")
    }

    static func document(outlines: Int, drafts: Int, revisions: Int, deliveries: Int, title: String?, report: String?) throws {
        try require(outlines == 1 && drafts == 2 && revisions == 2 && deliveries == 1, "Produce one document from both revisions")
        try require(title == "Workshop plan" && report?.trimmingCharacters(in: .whitespacesAndNewlines)
                    == "# Workshop plan\n\n## Layout\n\nRevised revise-0.\n\n## Tools\n\nRevised revise-1.",
                    "The delivered document must contain both revised sections: \(report ?? "")")
    }

    static func research(plans: Int, searches: Int, syntheses: Int, deliveries: Int, text: String) throws {
        try require(plans == 1 && searches == 2 && syntheses == 1 && deliveries == 1,
                    "Research should post one result after checking both questions")
        try require(text.contains("Luma is a blue moon ([Fictional moon guide](https://fictional.test/moon))")
                    && text.contains("it stays blue ([Fictional moon guide](https://fictional.test/color))"),
                    "The delivered answer must cite both searches: \(text)")
    }

    static func guidance(answer: String?, inputs: Int) throws {
        try require(answer == "Select View." && inputs == 0, "Guidance must show the instruction without sending input")
    }

    static func input(answer: String?, windows: [UInt32], values: [String]) throws {
        try require(windows == [1] && values == ["Basil"], "Only the intended window should receive the approved text once")
        try require(answer?.contains("Entered") == true, "Report the observed edit")
    }
}

@MainActor
enum RuntimeBehaviorFixture {
    static func actions(_ service: NativeCompanionFakeService) -> RuntimeBehaviorSelftest.Actions {
        .init(attempts: service.count("water_bed") + service.count("pull_weeds"), writes: service.writes, lookups: service.checkedBeds)
    }

    static func project(_ repository: LocalChatRepository, _ reference: NativeTaskReference, _ record: NativeTaskRecord) throws {
        let snapshot = try JSONDecoder().decode(NativeTaskSnapshot.self, from: record.snapshotJSON())
        _ = try repository.acknowledgeTaskReference(id: reference.id, snapshot: snapshot)
        _ = try repository.projectTask(id: reference.id, snapshot: snapshot)
        _ = try repository.deliverTaskMessages(id: reference.id)
    }

    static func card(_ repository: LocalChatRepository, _ reference: NativeTaskReference) throws -> NativeTaskCardPresentation? {
        let messages = try repository.messages(conversationID: reference.origin.conversationID)
        return NativeTaskDeliverySelftest.card(messages.first { $0.id == reference.origin.assistantMessageID })
    }

    static func results(_ repository: LocalChatRepository, _ reference: NativeTaskReference) throws -> [Message] {
        try repository.messages(conversationID: reference.origin.conversationID).filter { $0.contentType == .deliveredResult }
    }
}
