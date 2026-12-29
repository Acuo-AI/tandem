import Foundation
import GRDB

extension NativeTaskDeliverySelftest {
    enum RecoveryCase: CaseIterable {
        case restored, alreadyDelivered, short, polite, partial, mixed, joined, mixedCount, mixedAction, mixedPolite
        case draft, failed, unconfirmed, other, sibling, stopped, unfinished, realFailure
        case separateDevice, missingService, politeComma, quick, thanks, mixedComma, mixedTarget, alternatives, mentionedOnly
        case combinedQuery, partialQuery, wrongSource, leadingService, trailingService, vague, unknown
        case noReadings, yesOnly, spelled, historical, location, oneCount, repeated, shared, reversed, totals, negative
        case binaryNoReading, truncated, unverified, countQuestion, partialCount, currentAndPast
        case qualifiedMissing, qualifiedComplete, deniedCount, deniedWritten, ordered, orderedReverse, pairedTotal, extraNotice
        case denialAfter, denialSeparate, sameLine, combinedNotice
        case historyInstruction, earlierInstruction, unchanged, adjusted, deniedAfterChange
    }

    static func recoveredLookup() async throws {
        for test in RecoveryCase.allCases {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = folder.appendingPathComponent("chat.sqlite")
            func open() throws -> LocalChatRepository {
                try LocalChatRepository(url: url, artifactDirectory: folder, projectsDirectory: folder)
            }
            let first = try open()
            let short = "Are the kitchen lights on?"
            let question = short + " Check Home Assistant now. Give just the count of individual lights that are on and off. One sentence, no device IDs. Read only."
            let words = switch test {
            case .short, .negative, .binaryNoReading: short
            case .historical: "Are the kitchen lights on now and were they on yesterday?"
            case .qualifiedMissing, .qualifiedComplete: question.replacingOccurrences(of: "on and off.", with: "on and off now.")
            case .historyInstruction: short + " Check Home Assistant now. Give just the count of individual lights that were on yesterday. Read only."
            case .earlierInstruction: short + " Give just the count of lights that were on before."
            case .currentAndPast: "How many kitchen lights were on yesterday and today?"
            case .location: "Are the lights in the kitchen on?"
            case .countQuestion, .partialCount: "How many kitchen lights are on and off?"
            case .polite: "Can you check if the kitchen lights are on?"
            case .leadingService: "In Home Assistant, are the kitchen lights on?"
            case .trailingService: "Are the kitchen lights on in Home Assistant?"
            case .mixedTarget, .mentionedOnly, .combinedQuery, .partialQuery: "Can you check whether the kitchen lights are on as well as whether the garage door is open?"
            case .alternatives: "Are the kitchen lights on or off?"
            case .politeComma: "Can you check, are the kitchen lights on?"
            case .mixedComma: "Can you check, are the kitchen lights on and is the door open?"
            case .quick: "Quick check. " + short
            case .thanks: "Can you check if the kitchen lights are on? Thanks."
            case .separateDevice: short + " Check Garage Door now."
            case .mixedPolite: "Can you check if the kitchen lights are on and tell me a joke?"
            case .mixed: question + " What is seven plus five?"
            case .joined: question + " Also draft a note."
            case .mixedCount: short + " Give just the count and tell me a joke."
            case .mixedAction: short + " Give just the count and turn them off."
            default: question
            }
            let assignment = (test == .partial ? short : words) + "\n\nReport the count without changing any lights."
            let user = Message(role: .user, text: words)
            let conversation = Conversation(id: UUID().uuidString, title: "Lights", messages: [], updatedAt: start)
            let call = CompanionAskedWorkTransport.general(assignment, place: NativeTaskTools.inReply)
            var activity = NativeToolActivity(id: call.id, toolID: NativeTaskTools.toolID, name: call.name, title: NativeTaskTools.title,
                round: 1, request: call.arguments, result: try NativeToolLoop.serializedResult(.object([
                    "started": .bool(test != .failed), "message": .string(NativeTaskTools.startTheRest)
                ])), state: .succeeded, confirmationRequired: true)
            if test == .unconfirmed { activity.unconfirmed = true }
            let reply = Message(role: .assistant, text: test == .draft ? "The first part of the answer" : "", state: .streaming,
                                toolActivities: [activity])
            var turn = NativeConversationTurn(id: UUID(), conversationID: conversation.id, userMessageID: user.id, assistantMessageID: reply.id,
                mode: .chat, profile: "fixture", enabledToolIDs: [], persona: "", userScope: "", instructions: "", grounding: [],
                memorySettings: .fresh, createdAt: start, history: [NativeTurnHistoryMessage(user)])
            turn.state = .running
            turn.attempt = UUID()
            try first.acceptTurn(turn, conversation: conversation, user: user, reply: reply)
            let engine = try NativeTaskEngineIdentity(URL(string: "https://service.test/api")!)
            let origin = NativeTaskOrigin(conversationID: conversation.id, userMessageID: user.id, assistantMessageID: reply.id)
            let request = try NativeResearchTaskRequest(dot: NativeCompanionTaskPayload(
                assignment: test == .other ? words + "\n\nRead the hallway." : assignment, mode: "manual", said: words, readsMessage: true).answeringInReply())
            let reference = try first.prepareTaskReference(origin: origin, engine: engine, request: request, profile: nil)
            if test == .sibling {
                var another = origin
                another.index = 1
                _ = try first.prepareTaskReference(origin: another, engine: engine, request: request, profile: nil)
            }
            let work = Work(reference: reference, remote: UUID().uuidString)
            _ = try save(first, work, snapshot(reference, remote: work.remote, state: "running"))
            let repository = try open()
            guard let interrupted = try replyMessage(repository, work), let savedTurn = try repository.conversationTurns().first else {
                throw NativeTaskFixture.Failure.assertion("Missing interrupted question")
            }
            try require(interrupted.state == .interrupted && interrupted.failure != nil, "A pending read has no answer yet")
            if test == .realFailure {
                var failed = interrupted
                failed.failure = "The connection failed."
                try repository.saveMessage(failed, conversationID: conversation.id, ordinal: 1)
            }
            let chat = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository, artifactPersistenceEnabled: false)
            chat.conversations = try repository.listConversations()
            chat.conversations[0].messages = try repository.messages(conversationID: conversation.id)
            chat.reloadConversationTurns()
            let report = switch test {
            case .mentionedOnly, .combinedQuery: "The kitchen lights are off. I couldn’t verify the garage door."
            case .noReadings, .binaryNoReading: "No readings were returned."
            case .yesOnly: "Yes."
            case .negative: "No."
            case .spelled: "Three are on and six are off."
            case .deniedCount: "3 are on. I didn't verify whether the other 6 are off."
            case .deniedWritten: "Three are on, but I did not check whether six are off."
            case .ordered: "The counts for on and off are 3 and 6, respectively."
            case .orderedReverse: "Six and three are off and on, respectively."
            case .pairedTotal: "3 of 9 are on and off."
            case .unchanged: "Three are on and six are off. I didn’t make any changes."
            case .adjusted: "Three are on and six are off, and I have not made any adjustments."
            case .deniedAfterChange: "Three are on and six are off. I didn’t make changes or confirm the readings."
            case .denialAfter: "3 are on and 6 are off, but I couldn’t verify either count."
            case .denialSeparate: "3 are on and 6 are off. I have not confirmed those counts."
            case .sameLine: "Three are on and six are off, and I didn’t change anything."
            case .combinedNotice: "3 are on and 6 are off. I didn't change anything and couldn't verify the readings."
            case .extraNotice: "Three are on and six are off. I didn’t change anything."
            case .oneCount, .partialCount, .qualifiedMissing: "3 kitchen lights are on."
            case .repeated: "3 are on and 6 more are on."
            case .shared: "Three lights are on and off."
            case .reversed: "Off: six. On: three."
            case .totals: "Yes, 3 of the 9 individual kitchen lights are on and 6 are off."
            case .vague: "I looked into that."
            case .unknown: "I couldn’t verify the kitchen lights."
            default: "3 individual lights are on and 6 are off."
            }
            var done = try companionResult(work, report: report, keep: false,
                stop: test == .unfinished ? ["reason": NativeTaskStop.left, "step": "Check the remaining lights"] : nil)
            if test != .missingService {
                done.checkpoint.steps = [NativeRunStep(tool: "lighting", line: "Checked lights", service: "Home Assistant", subject: "kitchen light", lookup: true)]
            }
            if test == .wrongSource {
                done.checkpoint.steps[0].service = "Other Service"
                done.checkpoint.steps.append(NativeRunStep(tool: "doors", line: "Checked door", service: "Home Assistant", subject: "garage door", lookup: true))
            } else if test == .combinedQuery || test == .partialQuery {
                done.checkpoint.steps[0].subject = "kitchen lights and garage door open"
            }
            if test == .unverified {
                done.result?.verification = [NativeTaskVerification(label: "count", status: .uncertain, receipt: nil, lookup: true)]
            }
            let final = test == .stopped ? try snapshot(reference, remote: work.remote, state: "canceled", canceled: true) : done
            guard let update = try save(repository, work, final) else { throw NativeTaskFixture.Failure.assertion("Missing update") }
            chat.applyNativeTaskUpdates([update])
            let answered = [.restored, .alreadyDelivered, .short, .polite, .politeComma, .quick, .thanks, .alternatives,
                            .leadingService, .trailingService, .spelled, .location, .reversed, .totals, .negative, .countQuestion,
                            .qualifiedComplete, .ordered, .orderedReverse, .extraNotice, .sameLine, .unchanged, .adjusted].contains(test)
            func verify(_ messages: [Message], _ turns: [NativeConversationTurn]) throws {
                guard let answer = messages.first(where: { $0.id == reply.id }), let current = turns.first(where: { $0.id == turn.id }) else {
                    throw NativeTaskFixture.Failure.assertion("Missing reply after delivery")
                }
                try require(answer.state == (answered ? .complete : .interrupted) && (answer.failure == nil) == answered &&
                            current.state == (answered ? .complete : .interrupted) && answer.text == reply.text &&
                            answer.toolActivities == reply.toolActivities, "Keep the correct recovery state and receipt for \(test)")
                if answered {
                    let shown = messages.filter { NativeTaskTranscript.showsCompanionMessage($0, awaitingDecision: false) }
                    try require(shown.count == 2 && shown.last?.text.contains(report) == true && shown.last?.delivery?.finished == true,
                                "Show one answer without a stale Retry for \(test)")
                } else if test == .stopped {
                    try require(messages.count == 2, "Canceled work adds no answer")
                }
            }
            if test == .alreadyDelivered || test == .truncated {
                try repository.saveMessage(interrupted, conversationID: conversation.id, ordinal: 1)
                try await repository.database.write { db in
                    try LocalChatRepository.writeTurn(savedTurn, db: db)
                    if test == .truncated {
                        try db.execute(sql: "UPDATE messages SET content='Yes.' WHERE content_type=?",
                                       arguments: [MessageContentType.deliveredResult.rawValue])
                    }
                }
            } else {
                try verify(chat.conversations[0].messages, chat.conversationTurns)
                try verify(repository.messages(conversationID: conversation.id), repository.conversationTurns())
            }
            for _ in 0..<2 {
                let reopened = try open()
                try verify(reopened.messages(conversationID: conversation.id), reopened.conversationTurns())
                try require(try reopened.deliverTaskMessages(id: reference.id).isEmpty, "No second post on reopen")
            }
        }
    }
}
