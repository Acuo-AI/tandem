import Foundation

struct NativeModelChoice: Codable, Hashable, Sendable {
    let profileID: String
    let model: String
    let provider: NativeTaskEngineIdentity

    init?(_ profile: NativeEndpointProfile, model: String) {
        guard !profile.id.isEmpty, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: profile.baseURL), let identity = try? NativeTaskEngineIdentity(url) else { return nil }
        profileID = profile.id
        self.model = model
        provider = identity
    }

    var destination: String {
        model + " · " + provider.base.absoluteString
    }

    func available(in profiles: [NativeEndpointProfile]) -> Bool {
        guard let profile = profiles.first(where: { $0.id == profileID }),
              Self(profile, model: model) == self else { return false }
        return profile.selectedModel == model || profile.discoveredModels.contains(model)
    }
}

struct NativeModelRoles: Codable, Equatable, Hashable, Sendable {
    var planner: NativeModelChoice?
    var execution: NativeModelChoice?
    var images: NativeModelChoice?

    var work: NativeModelRoles? {
        guard planner != nil || execution != nil else { return nil }
        return NativeModelRoles(planner: planner, execution: execution)
    }

    var fingerprint: String {
        (try? nativeTaskEncoded(self)).map(nativeTaskDigest) ?? ""
    }

    static func plans(_ phase: String) -> Bool { phase == "plan" || phase == "outline" }
}

extension NativeChatSettings {
    var modelChoices: [NativeModelChoice] {
        profiles.flatMap { profile in
            Set(profile.discoveredModels + [profile.selectedModel]).sorted().compactMap {
                NativeModelChoice(profile, model: $0)
            }
        }
    }
}

struct NativePlannerBinding: Codable, Equatable, Hashable, Sendable {
    let base: URL
    let contextTokens: Int?
    let outputTokens: Int?
    let requiresCredential: Bool
}

extension NativeTaskProfileBinding {
    func routed(phase: String) -> NativeTaskProfileBinding {
        guard NativeModelRoles.plans(phase), let selection = roles?.planner, let planner else { return self }
        return NativeTaskProfileBinding(id: id, profileID: selection.profileID, provider: selection.provider,
            savedModel: selection.model, executionModel: selection.model, limits: limits, requiresCredential: planner.requiresCredential,
            outputLimit: planner.outputTokens, contextTokens: planner.contextTokens)
    }
}

extension NativeTaskConfiguration {
    private func checkAccess(_ binding: NativeTaskProfileBinding, job: NativeTaskGenerationJob) throws {
        guard matches(binding) else { throw NativeTaskGenerationFailure(code: "profile_changed") }
        guard binding.roles != nil else { return }
        let target = binding.routed(phase: job.phase)
        if binding.planner != nil && NativeModelRoles.plans(job.phase) {
            guard job.tools == nil, job.toolChoice == nil,
                  job.messages.allSatisfy({ ["user", "system"].contains($0.role) && $0.toolCalls == nil && $0.toolCallID == nil }) else {
                throw NativeTaskGenerationFailure(code: "provider_response")
            }
        }
        if let tools = job.tools, !tools.isEmpty {
            guard !NativeModelRoles.plans(job.phase) else { throw NativeTaskGenerationFailure(code: "provider_response") }
            guard settings().resolveCapabilities(model: target.executionModel).profile.supportsTools else {
                throw NativeTaskGenerationFailure(code: NativeTaskWorkerFailures.toolsDisabled)
            }
        }
    }

    func check(_ binding: NativeTaskProfileBinding, job: NativeTaskGenerationJob) throws {
        try checkAccess(binding, job: job)
        guard binding.roles != nil else { return }
        let target = binding.routed(phase: job.phase)
        let current = options(profileID: target.profileID, model: target.executionModel)
        let configured = settings().profiles.first { $0.id == target.profileID }?.window(for: target.provider.base, model: target.executionModel)
        let limit = NativeModelContext.window(base: target.provider.base, model: target.executionModel, ceiling: current.contextCeiling,
                                               profile: target.profileID, configured: configured)?.tokens
        if let limit, try NativeTaskGenerationJob.wireBytes(job.messages, tools: job.tools) > NativeToolResultBudget.promptRoom(limit, Self.outputLimit(current)) {
            throw NativeTaskGenerationFailure(code: "input_limit")
        }
    }

    func complete(_ binding: NativeTaskProfileBinding, job: NativeTaskGenerationJob,
                  protocolClasses: [AnyClass] = []) async throws -> NativeTaskGenerationCompletion {
        try checkAccess(binding, job: job)
        let destination = binding.routed(phase: job.phase)
        let config = try await load(binding, phase: job.phase)
        let previous = NativeTaskSendGate.admit
        let gate: @Sendable () async throws -> Void = {
            try await previous?()
            try Task.checkCancellation()
            try await self.check(binding, job: job)
        }
        try await previous?()
        try Task.checkCancellation()
        try checkAccess(binding, job: job)
        let start = ContinuousClock.now
        let settings = URLSessionConfiguration.ephemeral
        if !protocolClasses.isEmpty { settings.protocolClasses = protocolClasses + (settings.protocolClasses ?? []) }
        let session = OutboundGuard.session(configuration: settings, delegate: nil, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let client = NativeChatClient(config: config, session: session, admission: nil)
        await NativeModelContext.shared.prepare(config, transport: client)
        try await gate()
        try await NativeModelContext.shared.checkTask(config, binding: destination, messages: job.messages, tools: job.tools, phase: job.phase)
        let remaining = try job.reducingDeadline(by: nativeTaskSeconds(start.duration(to: .now)))
        let result = try await NativeTaskSendGate.$admit.withValue(gate) {
            try await NativeTaskProvider.completion(config: config, binding: destination, job: remaining, protocolClasses: protocolClasses)
        }
        await NativeModelContext.shared.afterReply(client, model: config.model)
        return result
    }
}

extension ChatStore {
    static let imageModelUnavailable = "Choose an available image model in Settings."
    static let workModelUnavailable = "Choose an available model for planning or doing the work in Settings."
}

extension NativeCompanionRun {
    private func planningMessages(_ planner: NativePlannerBinding) throws -> [NativeTaskGenerationMessage] {
        let rules = try ruleInstructions()
        let constraints = NativeAskedRequest.kept(assignment: dot.assignment, refusals: dot.refusals)
        let preferences = NativePreferencePrompt.section(environment.preferences())
        let instructions = "Propose a short plan for the current assignment. Include dependencies and how to check the result. Respect the user's limits. Do not take actions, ask for tools or claim anything has been done."
        let system = [rules.summary, rules.saved, constraints, preferences, instructions].compactMap { $0 }.joined(separator: "\n\n")
        var messages = [NativeTaskGenerationMessage(role: "system", content: system),
                        NativeTaskGenerationMessage(role: "user", content: brief?.planningRequest ?? dot.assignment)]
        if let summary = brief?.planningSummary, !NativeRulePrompt.fits(messages, contextTokens: planner.contextTokens, outputTokens: planner.outputTokens) {
            messages[1] = NativeTaskGenerationMessage(role: "user", content: summary)
        }
        guard rules.saved == nil || NativeRulePrompt.fits(messages, contextTokens: planner.contextTokens, outputTokens: planner.outputTokens) else {
            throw NativeTaskGenerationFailure(code: NativeRulePrompt.tooLargeCode)
        }
        return messages
    }

    func plan(_ checkpoint: inout NativeCompanionCheckpoint) async throws -> NativeTaskStepResult? {
        guard checkpoint.rounds == 0, checkpoint.workPlan == nil, checkpoint.finishing != true, checkpoint.pending == nil,
              checkpoint.transcript.isEmpty, let planner = currentBudget?.planner else { return nil }
        try requireCoverage(checkpoint)
        let issued = NativeAssignmentDispatch(liveRevisions())
        let messages = try planningMessages(planner)
        let refresh: @Sendable ([NativeTaskGenerationMessage]) throws -> [NativeTaskGenerationMessage] = { _ in
            try checkAssignment()
            let before = liveRevisions()
            let fresh = try planningMessages(planner)
            try issued.prepared(before, liveRevisions())
            return fresh
        }
        let result = try await NativeTaskRequestPreparation.$prepare.withValue(refresh) {
            try await model("plan", checkpoint.attempt, 0, messages, nil, "none")
        }
        try checkReply(issued)
        let text = result.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.finishReason == "stop", result.toolCalls.isEmpty, !text.isEmpty, !NativeTheseusWorker.containsUnexecutedCall(text) else {
            throw NativeTaskGenerationFailure(code: "provider_response")
        }
        checkpoint.workPlan = text
        return try progress(checkpoint)
    }
}

extension NativeTaskAdmissionBinding {
    func forPhase(_ phase: String) -> NativeTaskAdmissionBinding {
        guard NativeModelRoles.plans(phase), let planner else { return self }
        var copy = self
        copy.contextTokens = planner.contextTokens
        copy.outputTokens = planner.outputTokens
        return copy
    }
}
