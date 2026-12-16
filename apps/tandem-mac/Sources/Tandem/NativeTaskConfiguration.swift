import Foundation

@MainActor
final class NativeTaskConfiguration {
    let settings: () -> NativeChatSettings
    let needsKey: (String) -> Bool
    let savedTemplate: () -> String?
    let savedBridge: (() -> VisionBridgeConfig?)?
    let credential: @Sendable (String) -> String?
    let generationOptions: NativeChatRequestOptions?
    let credentialSeconds: Double
    let reads = NativeCredentialReads()

    init(settings: @escaping () -> NativeChatSettings,
         needsKey: @escaping (String) -> Bool = { _ in false },
         savedTemplate: @escaping () -> String? = { nil },
         savedBridge: (() -> VisionBridgeConfig?)? = nil,
         generationOptions: NativeChatRequestOptions? = nil,
         credentialSeconds: Double = NativeTaskTransportLimits.configured.connectAndSend,
         credential: @escaping @Sendable (String) -> String? = {
             AppLocations.credentialStore(allowsInteraction: false).value(for: $0)
         }) {
        self.generationOptions = generationOptions
        self.credentialSeconds = credentialSeconds
        self.settings = settings
        self.needsKey = needsKey
        self.savedTemplate = savedTemplate
        self.savedBridge = savedBridge
        self.credential = credential
    }

    func enroll(config: NativeChatConfig, limits: NativeTaskGenerationLimits? = nil,
                fixtureExecutionModel: String? = nil) throws -> NativeTaskProfileBinding {
        let saved = settings()
        guard let profile = saved.activeProfile,
              let url = URL(string: profile.baseURL),
              let provider = try? NativeTaskEngineIdentity(url),
              provider == (try? NativeTaskEngineIdentity(config.baseURL)),
              profile.selectedModel == config.model, !profile.selectedModel.isEmpty else {
            throw NativeTaskError.invalidRequest("Choose a saved model profile before starting background research.")
        }
        let routes = saved.modelRoles.work
        guard let chat = NativeModelChoice(profile, model: profile.selectedModel),
              routes?.execution?.available(in: saved.profiles) != false, routes?.planner?.available(in: saved.profiles) != false else {
            throw NativeTaskError.invalidRequest("Choose an available model in Settings.")
        }
        let executor = routes?.execution ?? chat
        let model = fixtureExecutionModel ?? executor.model
        let execution = options(profileID: executor.profileID, model: model)
        func needsCredential(_ choice: NativeModelChoice) -> Bool {
            needsKey(choice.profileID) || (choice.profileID == profile.id && config.apiKey?.isEmpty == false)
        }
        func window(_ choice: NativeModelChoice, _ selected: String, _ options: NativeChatRequestOptions) -> Int? {
            let record = saved.profiles.first { $0.id == choice.profileID }
            return NativeModelContext.window(base: choice.provider.base, model: selected, ceiling: options.contextCeiling,
                                             profile: choice.profileID, configured: record?.window(for: choice.provider.base, model: selected))?.tokens
        }
        var binding = NativeTaskProfileBinding(id: UUID().uuidString, profileID: executor.profileID,
            provider: executor.provider, savedModel: executor.model, executionModel: model,
            limits: try limits ?? NativeTaskGenerationLimits(), requiresCredential: needsCredential(executor),
            reasoning: Self.reasoningOn(execution), outputLimit: Self.outputLimit(execution),
            contextTokens: window(executor, model, execution))
        binding.roles = routes
        if let choice = routes?.planner, choice != executor {
            let planning = options(profileID: choice.profileID, model: choice.model)
            binding.planner = NativePlannerBinding(base: choice.provider.base, contextTokens: window(choice, choice.model, planning),
                                                  outputTokens: Self.outputLimit(planning), requiresCredential: needsCredential(choice))
        }
        return binding
    }

    nonisolated static func outputLimit(_ options: NativeChatRequestOptions) -> Int? {
        guard let entry = options.topLevel.first(where: { $0.key == "max_tokens" }) else { return nil }
        let number: Double
        switch entry.value {
        case .number(let value): number = value
        default: return nil
        }
        guard number.isFinite, number >= 1, number <= 1_000_000, let whole = Int(exactly: number) else { return nil }
        return whole
    }

    static func reasoningOn(_ options: NativeChatRequestOptions) -> Bool {
        guard let entry = options.topLevel.first(where: { $0.key == "reasoning" }),
              case .object(let values) = entry.value else { return false }
        if case .bool(let enabled) = values["enabled"] { return enabled }
        if case .string(let effort) = values["effort"] { return ["minimal", "low", "medium", "high"].contains(effort) }
        return false
    }

    func options(profileID: String, model: String) -> NativeChatRequestOptions {
        let current = settings()
        let capability = current.resolveCapabilities(model: model).profile
        return generationOptions ?? NativeChatRequestOptions.resolve(
            overrides: current.parameterOverrides(profileID: profileID, model: model),
            profile: capability, savedTemplateKwargs: savedTemplate(), environmentTemplateKwargs: nil)
    }

    func currentWindow(_ binding: NativeTaskProfileBinding) -> Int? {
        guard matches(binding) else { return nil }
        let current = options(profileID: binding.profileID, model: binding.executionModel)
        let configured = settings().profiles.first { $0.id == binding.profileID }?.window(for: binding.provider.base, model: binding.executionModel)
        return NativeModelContext.room(base: binding.provider.base, model: binding.executionModel, ceiling: current.contextCeiling,
                                       profile: binding.profileID, configured: configured)
    }

    func matches(_ binding: NativeTaskProfileBinding) -> Bool {
        let saved = settings()
        return NativeSavedProfiles(profiles: saved.profiles, roles: saved.modelRoles).holds(binding)
    }

    private func key(_ profileID: String) async -> NativeCredentialRead? {
        await reads.value(profileID, seconds: credentialSeconds, read: NativeCredentialCall(call: credential))
    }

    func unavailableCode(_ binding: NativeTaskProfileBinding) -> String {
        matches(binding) ? "credential_unavailable" : "profile_changed"
    }

    func state(_ binding: NativeTaskProfileBinding) async -> NativeTaskProfileState {
        guard matches(binding) else { return .unavailable }
        var ids: Set<String> = binding.requiresCredential ? [binding.profileID] : []
        if binding.planner?.requiresCredential == true, let planner = binding.roles?.planner { ids.insert(planner.profileID) }
        for id in ids {
            guard let read = await key(id) else { return .unresolved }
            guard read.value?.isEmpty == false else { return binding.roles == nil ? .unavailable : .unresolved }
        }
        return matches(binding) ? .available : .unavailable
    }

    func isAvailable(_ binding: NativeTaskProfileBinding) async -> Bool {
        await state(binding) == .available
    }

    func refreshWindow(_ profile: NativeTaskProfileBinding) async {
        for phase in profile.planner == nil ? ["work"] : ["plan", "work"] {
            guard !Task.isCancelled else { return }
            if let config = try? await load(profile, phase: phase) { await refreshWindow(config) }
        }
    }

    private func refreshWindow(_ config: NativeChatConfig) async {
        guard !Task.isCancelled else { return }
        let session = OutboundGuard.session(configuration: .ephemeral, delegate: nil, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let client = NativeChatClient(config: config, session: session)
        await NativeModelContext.shared.refresh(config) { await client.contextEvidence() }
    }

    func load(_ original: NativeTaskProfileBinding, phase: String = "") async throws -> NativeChatConfig {
        guard matches(original) else { throw NativeTaskGenerationFailure(code: "profile_changed") }
        let binding = original.routed(phase: phase)
        let read = await key(binding.profileID)
        guard matches(original) else { throw NativeTaskGenerationFailure(code: "profile_changed") }
        guard let read else { throw NativeTaskGenerationFailure(code: "credential_unavailable") }
        let key = read.value
        guard !binding.requiresCredential || key?.isEmpty == false else {
            throw NativeTaskGenerationFailure(code: "credential_unavailable")
        }
        let resolved = options(profileID: binding.profileID, model: binding.executionModel)
        let streaming = settings().resolveCapabilities(model: binding.executionModel).profile.supportsStreaming && (resolved.streamingOverride ?? true)
        return NativeChatConfig(baseURL: binding.provider.base, apiKey: key,
            model: binding.executionModel, chatTemplateKwargs: savedTemplate(), streaming: streaming, options: resolved,
            contextProfileID: binding.profileID,
            configuredWindow: settings().profiles.first { $0.id == binding.profileID }?
                .window(for: binding.provider.base, model: binding.executionModel))
    }
}

enum NativeTaskProfileState: Sendable {
    case available, unavailable, unresolved
}

struct NativeCredentialRead: Sendable {
    let value: String?
}

struct NativeCredentialCall: Sendable {
    let call: @Sendable (String) -> String?
}

final class NativeCredentialWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var resume: CheckedContinuation<NativeCredentialRead?, Never>?
    private var timer: Task<Void, Never>?
    private var finished = false

    var isFinished: Bool { lock.withLock { finished } }

    func install(_ continuation: CheckedContinuation<NativeCredentialRead?, Never>) -> Bool {
        lock.withLock {
            guard !finished else { return false }
            resume = continuation
            return true
        }
    }

    func keep(_ task: Task<Void, Never>) {
        let late: Bool = lock.withLock {
            guard !finished else { return true }
            timer = task
            return false
        }
        if late { task.cancel() }
    }

    func finish(_ value: NativeCredentialRead?) {
        let (continuation, task): (CheckedContinuation<NativeCredentialRead?, Never>?, Task<Void, Never>?) = lock.withLock {
            guard !finished else { return (nil, nil) }
            finished = true
            defer { resume = nil; timer = nil }
            return (resume, timer)
        }
        task?.cancel()
        continuation?.resume(returning: value)
    }
}

final class NativeCredentialReads: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [String: [ObjectIdentifier: NativeCredentialWaiter]] = [:]
    private var reading: Set<String> = []

    var outstanding: Int { lock.withLock { reading.count } }
    var waiters: Int { lock.withLock { waiting.values.reduce(0) { $0 + $1.count } } }

    func value(_ id: String, seconds: Double, read: NativeCredentialCall) async -> NativeCredentialRead? {
        let waiter = NativeCredentialWaiter()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (resume: CheckedContinuation<NativeCredentialRead?, Never>) in
                guard waiter.install(resume) else {
                    resume.resume(returning: nil)
                    return
                }
                let starts: Bool? = lock.withLock {
                    guard !waiter.isFinished else { return nil }
                    waiting[id, default: [:]][ObjectIdentifier(waiter)] = waiter
                    return reading.insert(id).inserted
                }
                guard let starts else { return }
                if starts {
                    DispatchQueue.global(qos: .utility).async { [self] in
                        deliver(id, NativeCredentialRead(value: read.call(id)))
                    }
                }
                waiter.keep(Task.detached { [weak self] in
                    try? await Task.sleep(for: .seconds(max(0, seconds)))
                    self?.drop(id, waiter)
                    waiter.finish(nil)
                })
            }
        } onCancel: {
            waiter.finish(nil)
            drop(id, waiter)
        }
    }

    private func deliver(_ id: String, _ value: NativeCredentialRead) {
        let done: [NativeCredentialWaiter] = lock.withLock {
            reading.remove(id)
            return waiting.removeValue(forKey: id).map { Array($0.values) } ?? []
        }
        for waiter in done { waiter.finish(value) }
    }

    private func drop(_ id: String, _ waiter: NativeCredentialWaiter) {
        lock.withLock {
            waiting[id]?.removeValue(forKey: ObjectIdentifier(waiter))
            if waiting[id]?.isEmpty == true { waiting[id] = nil }
        }
    }
}

final class NativeTaskEngineSelection: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URL?

    init(_ value: URL?) { self.value = value }

    var base: URL? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ value: URL?) {
        lock.lock()
        defer { lock.unlock() }
        self.value = value
    }
}
