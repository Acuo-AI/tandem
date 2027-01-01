import Combine
import OSLog
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ChatStore: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var selectedID: String? {
        didSet {
            if selectedID != oldValue {
                endWindowSharing()
                switchAttachmentDraft(from: oldValue)
            }
            if pendingSourceNotice?.conversationID != selectedID { pendingSourceNotice = nil }
            if selectedID != oldValue, let id = selectedScheduleID,
               schedules.first(where: { $0.id == id })?.conversationID != selectedID { selectedScheduleID = nil }
        }
    }
    @Published var pendingSourceNotice: NativeMemorySourceNotice?
    @Published var memorySettingsNotice: String?
    @Published var classicChatRequest = 0
    @Published var showFirstQuestion = false
    @Published var draft: String = "" {
        didSet {
            if draft != oldValue {
                showFirstQuestion = false
                cancelWindowDictation()
                if windowSpeechError != nil { windowSpeechError = nil }
            }
        }
    }
    let privateSites = PrivateSites()
    @Published private(set) var companionThreadID: String? {
        didSet { if companionThreadID != oldValue { privateSites.endAll() } }
    }
    var lastFocusedConversationID: String?
    var drafts: [String: String] = [:]
    nonisolated static let companionThreadOriginType = "assistant"
    nonisolated static let companionThreadOriginID = "tandem"

    nonisolated static func isCompanionOrigin(type: String?, id: String?) -> Bool {
        type == companionThreadOriginType && id == companionThreadOriginID
    }
    @Published var section: AppSection = .chat {
        didSet {
            if section != oldValue {
                endWindowSharing()
                screenshotRevision = UUID()
            }
            if oldValue == .companion, section != .companion { markCompanionSeen() }
            if section != .tasks { selectedTaskID = nil }
        }
    }
    @Published var selectedTaskID: UUID?
    var taskRowsCache = TasksRowsCache()
    @Published var settingsTab: SettingsTab = .connection  // selected Settings tab; deep links set it before opening Settings
    @Published var memoryRecords: [NativeMemoryRecord] = []
    @Published var projectError: String?
    @Published var memoryLibraryRevision = 0
    var nativeMemoryNow: () -> Date = { Date() }
    var nativePromptNow: () -> Date = { Date() }
    var nativeMemorySelectionTransform: (([NativeMemoryRanked]) -> [NativeMemoryRanked])?
    var nativeTurnToolTransform: ((NativeToolDefinition) -> NativeToolDefinition)?
    private var reloadingNativeMemory = false
    @Published var memoryProposals: [NativeMemoryProposal] = []
    @Published var inspectedPassage: PassageInspection?
    private var turnPassages: [UUID: KnowledgeGrounding.Assembly] = [:]
    @Published var inspectedMemoryRevision: Int?
    @Published var inspectedMemory: NativeMemoryRecord?
    @Published var memoryServiceState: NativeMemoryServiceState = .off
    @Published var memoryEndpointStatus: NativeMemoryEndpointStatus = .notConfigured
    @Published var memoryIndexingProgress: NativeMemoryIndexingProgress?
    @Published var memoryVectorStatus: NativeMemoryVectorStatus?
    var memoryBackfillPending = false
    @Published var memoryRetrievalTraces: [String: NativeMemoryRetrievalTrace] = [:]
    @Published var inspectedMemoryTrace: NativeMemoryRetrievalTrace?
    @Published private(set) var queuedMemoryTurns: [NativeMemoryQueuedTurn] = []
    var memoryAddressFailures: [NativeMemoryOperation: Bool] = [:]
    var memoryServiceKey = ""
    private var drainingMemoryQueue = false
    private(set) var memoryChangeTask: Task<Void, Never>?
    private(set) var memoryProbeGeneration = 0
    static let queuedMemoryTurnLimit = 20
    @Published var pendingHighlightMessageID: UUID? {
        didSet {
            if pendingDocumentMessageID != pendingHighlightMessageID { pendingDocumentMessageID = nil }
            revealPane = nil
        }
    }
    private(set) var pendingDocumentMessageID: UUID?
    private(set) var revealPane: UUID?
    @Published private(set) var revealRequest = 0

    func revealBelongs(to pane: UUID?) -> Bool { revealPane == nil || revealPane == pane }

    func ownReveal(_ pane: UUID?) {
        revealPane = pane
        revealRequest &+= 1
    }

    func releaseReveal(from pane: UUID) {
        guard revealPane == pane else { return }
        ownReveal(nil)
    }
    @Published var memoryGroomOutcome: NativeMemoryGroomOutcome?
    @Published var generating = false        // true for the whole turn (drives the living flame mark)
    @Published var messageRatings: [UUID: String] = [:]   // chat messageID → "up"/"down"
    @Published var companionMarks = CompanionMessageMarks()
    @Published var focusTick: Int = 0         // bump to move the cursor into the composer
    @Published var attachments: [Attachment] = []   // pending composer attachments (images/docs)
    @Published var attachmentError: String?
    private var draftAttachments: [String: [Attachment]] = [:]
    @Published var windowDictation: WindowDictation?
    @Published var windowSpeechError: WindowSpeechProblem?
    @Published var sharedWindow: SharedWindow?
    @Published var windowControl: WindowControlSession?
    private var screenshotRevision = UUID()
    @Published var companionDraft = ""
    @Published var companionAttachments: [Attachment] = []
    @Published var companionError: String? {
        didSet {
            if let error = companionPanelError, error.plain(name: companionName) != companionError { companionPanelError = nil }
        }
    }
    @Published private(set) var companionPanelError: CompanionConfigurationError?
    var companionArtifactKeeper: ((String) throws -> Void)?
    @Published var companionFocusTick = 0
    static let companionSeenKey = "companion_last_seen_reply"
    var companionDefaults: UserDefaults = AppLocations.preferences
    private var companionSeenStorage: String??
    private static let companionStreamingKey = "companion_unfinished_at_last_read"
    private var companionStreamingStorage: Set<UUID>?
    @Published var pendingSendDecision: PendingSendDecision?
    @Published var activeArtifact: Artifact?  // the artifact shown in the Canvas panel
    @Published var showCanvas: Bool = false
    @Published var artifactLibrary: [Artifact] = []   // persisted across sessions
    @Published var nativeTaskStopFailures: Set<String> = []
    @Published var chatConfigurationError: String? {
        didSet {
            if let error = companionConfigurationError, error.plain(name: companionName) != chatConfigurationError {
                companionConfigurationError = nil
            }
        }
    }
    @Published private(set) var companionConfigurationError: CompanionConfigurationError?

    @Published private(set) var companionResetNotice: CompanionConfigurationError?

    var companionThreadNotice: CompanionConfigurationError? {
        companionResetNotice ?? companionConfigurationError
    }

    var chatConfigurationErrorLine: CompanionLine? {
        if let companionResetNotice { return companionResetNotice.line }
        guard let chatConfigurationError else { return nil }
        return companionConfigurationError?.line ?? .literal(chatConfigurationError)
    }

    var focusedChatConfigurationError: String? {
        companionConfigurationError == nil ? chatConfigurationError : nil
    }

    var companionErrorLine: CompanionLine? {
        if let companionResetNotice { return companionResetNotice.line }
        guard let companionError else { return nil }
        return companionPanelError?.line ?? .literal(companionError)
    }

    func showResetWait(_ lead: String) {
        let notice = CompanionConfigurationError(lead: lead)
        companionResetNotice = notice
        companionConfigurationError = notice
        chatConfigurationError = notice.plain(name: companionName)
        companionPanelError = notice
        companionError = notice.plain(name: companionName)
    }

    func resolveCompanionConfigurationError(_ lead: String) {
        if companionConfigurationError?.lead == lead { chatConfigurationError = nil }
        if companionPanelError?.lead == lead { companionError = nil }
    }

    private func reportCompanionPanelError(fallback: String) {
        guard chatConfigurationError != nil, let error = companionConfigurationError else {
            companionError = chatConfigurationError ?? fallback
            return
        }
        companionPanelError = error
        companionError = error.plain(name: companionName)
    }

    func reportCompanionConfigurationError(_ lead: String, cause: any Error) {
        Self.companionLog.error("\(lead, privacy: .public) \(String(describing: cause), privacy: .public)")
        let error = CompanionConfigurationError(lead: lead)
        companionConfigurationError = error
        chatConfigurationError = error.plain(name: companionName)
    }

    private func renameCompanionConfigurationError(from old: String?) {
        guard old != companionName else { return }
        if let error = companionConfigurationError, chatConfigurationError == error.plain(name: old) {
            chatConfigurationError = error.plain(name: companionName)
        }
        if let error = companionPanelError, companionError == error.plain(name: old) {
            companionError = error.plain(name: companionName)
        }
    }
    @Published var lastRequestTrace: NativeRequestTrace?
    @Published var parameterRejection: NativeParameterRejectionPrompt?
    @Published var pendingToolConfirmation: NativeToolConfirmationRequest?
    @Published var artifactRecords: [ArtifactRecord] = []
    @Published var pendingConversationDeletion: PendingConversationDeletion?
    var taskPieceIDs: [String: String] = [:]
    @Published var projects: [ProjectRecord] = [] {
        didSet { nativeGrantSource.setProjectFolders(allProjectFolders) }
    }
    @Published var requestedArtifactID: String?
    @Published var pendingLibraryConversationID: String?

    private var client: TandemAPIClient?
    @Published private(set) var chatCheck: SetupReadiness.Chat = .unchecked
    private var chatRevision = UUID()
    private var nativeConfig: NativeChatConfig? {
        didSet {
            if nativeConfig != oldValue {
                endWindowSharing()
                resetChatCheck()
            }
        }
    }

    func resetChatCheck() {
        chatRevision = UUID()
        chatCheck = .unchecked
    }

    func chatGuidance(for config: NativeChatConfig) -> String {
        guard config == nativeConfig else { return "Save this connection to use it in chat." }
        return chatCheck.guidance
    }

    func windowLookup(for active: NativeChatConfig) -> NativeChatConfig? {
        nativeConfig == active ? active : nil
    }

    func refreshSavedWindow(_ active: NativeChatConfig) async {
        guard nativeConfig == active else { return }
        await prepareModelContext()
    }

    func prepareModelContext() async {
        await NativeModelContext.shared.prepare(nativeConfig, transport: nativeTransport)
    }

    func askedWorkProfile() -> (profile: NativeTaskProfileBinding?, usable: Bool) {
        let profile = nativeTaskEnrollment ?? nativeConfig.flatMap { config in try? nativeTaskConfiguration?.enroll(config: config) }
        return (profile, nativeTaskConfiguration == nil || profile != nil)
    }
    private var nativeTransport: (any NativeChatTransport)?
    func compactionModel() -> (transport: any NativeChatTransport, name: String)? {
        guard let nativeTransport, let name = nativeConfig?.model, !name.isEmpty else { return nil }
        return (nativeTransport, name)
    }
    private var titleGenerationInFlight: Set<String> = []
    private var titleGenerationAttempted: Set<String> = []
    var titleGenerationTimeout: Duration = .seconds(20)
    var generatesConversationTitles = false
    var capturesPreferences = false
    @Published var preferencesRevision = 0
    @Published var preferenceMarkers: [String: [UUID: TranscriptMarker]] = [:]
    var preferenceClassifier: (@Sendable (String) async -> String?)?
    var preferenceClassifierTimeout: Duration = .seconds(30)
    var instructionCheckTimeout: Duration = NativeRequestAuthorizer.standardDeadline
    var requestAuthorization: NativeRequestAuthorizer.Transport?
    var requestAuthorizationRoom: NativeRequestAuthorizer.Room?
    var onItsOwnDecisions: [NativeOnItsOwnKey: @Sendable () async -> Bool] = [:]
    var companionChangeSettled: (@MainActor (NativeConversationTurn, String?) -> Void)?
    let requestRestrictionCache = NativeRequestRestrictionCache()
    @Published var permissionCheckFailures = 0
    nonisolated let permissionCheckSink = NativePermissionCheckSink()
    @Published var answersWithUnreadMessage: Set<UUID> = []
    private let nativeTransportFactory: (NativeChatConfig) -> (any NativeChatTransport)?
    private var nativeSystemPrompt: String
    private var nativePersonaID: String?
    private var nativeOwnerName: String?
    @Published private(set) var companionName: String? {
        didSet { renameCompanionConfigurationError(from: oldValue) }
    }
    var companion: CompanionSubject { CompanionSubject(companionName) }
    private var nativeEnabledToolIDs: Set<String>
    private var nativeCapabilityOverrides: [String: ModelCapabilityProfile]
    private var visionBridgeConfig: VisionBridgeConfig?
    private let visionBridgeTransportFactory: ((VisionBridgeConfig) -> any NativeChatTransport)?
    private var turnMemorySelections: [UUID: [NativeMemoryRanked]] = [:]
    private var turnNotes: [UUID: [ProjectNote]] = [:]
    private(set) var nativeMemorySettings: NativeMemorySettings
    private(set) var nativeRules: NativeRules
    let compactPoint = NativeCompactPoint()
    @Published var compactAt: Int? {
        didSet {
            compactPoint.value = compactAt
            guard compactAt != oldValue else { return }
            chatBudgets = chatBudgets.mapValues { $0.choosing(compactAt) }
            lastChatBudgets = lastChatBudgets.mapValues { $0.choosing(compactAt) }
        }
    }
    @Published var chatBudgets: [String: NativeChatBudget] = [:]
    var chatBudgetTimes: [String: Date] = [:]

    var contextPanelID: String? {
        guard section == .chat, let id = selectedID, !isCompanionThread(id) else { return nil }
        return id
    }

    var contextReading: ChatContextReading? {
        guard let id = contextPanelID, let budget = chatBudgets[id] else { return nil }
        if let summarized = chatCheckpoints[id]?.createdAt, let measured = chatBudgetTimes[id], summarized > measured { return nil }
        return ChatContextReading(budget.choosing(compactAt), chosen: compactAt)
    }
    @Published var rulesNotice: String?
    @Published var folderStates: [String: FolderAvailability] = [:]
    var folderRefreshGeneration = 0
    let turnCommandReasonSource = NativeCommandReasonSource()
    var turnInstructionUseSources: [UUID: NativeInstructionUses] = [:]
    var chatStaleAnswers = NativeChatEffects.staleAnswers
    var hostWorker: NativeHostWorker?
    var chatComparison = NativeChatComparison()
    var chatTiming: NativeChatTiming?
    var chatEffectClock: @Sendable () -> Date = { Date() }
    let nativeRuleSource = NativeRuleSource()
    let companionWorkerRelay: NativeCompanionWorkerRelay
    let turnDeclineSource = NativeDeclineSource()
    private(set) var nativeMemoryService: (any NativeMemoryServing)?
    let nativeMCP: NativeMCPManager?
    let serviceRuleRecovery = NativeServiceRuleRecovery()
    var serviceRuleTags: AnyCancellable?
    var resultConnections: AnyCancellable?
    var resultRecheck: Task<Void, Never>?
    var serviceListKnown: (() -> Bool)?
    private var nativeToolRegistry: NativeToolRegistry
    private var askedSystemAccess: Set<String> = []
    var asksForSystemAccess = false
    var nativeSharedToolDefinitions: [NativeToolDefinition] { nativeToolRegistry.definitions }
    private let usesInjectedToolRegistry: Bool
    private(set) var capabilityDeclarations: [NativeToolDeclaration]
    private var toolConfirmationContinuation: CheckedContinuation<Bool, Never>?
    let repository: (any ChatRepository)?
    private let repositoryInitializationError: String?
    let nativeTaskRepository: (any NativeTaskRepository)?
    let nativeTaskService: NativeTaskHandoffService?
    let nativeTaskBroker: NativeTaskGenerationBroker?
    var nativeTaskStopPresses: NativeTaskStopPresses
    let nativeTaskEngine: NativeTaskEngineSelection
    let nativeTaskLocalEngine: NativeTaskLocalEngine?
    let nativeWorkerIdentity: NativeWorkerIdentitySource
    let nativeSearchAvailable: @Sendable () -> Bool
    let nativeTaskConfiguration: NativeTaskConfiguration?
    let nativeTaskEnrollment: NativeTaskProfileBinding?
    var nativeTaskRecoveryLoop: Task<Void, Never>?
    var nativeTaskGenerationLoop: Task<Void, Never>?
    var nativeTaskTrackingLoop: Task<Void, Never>?
    var nativeTaskTracker: NativeTaskTracker?
    let nativeTaskTrackingClient: NativeTaskClient
    @Published var nativeTaskReferences: [NativeTaskReference] = []
    nonisolated static let researchReplyRule = "Start requested research before searching, even for a short report in chat. Answer quick lookups directly. When you start it, reply with one short first-person sentence that says what you'll do in the person's terms, without identifiers, implementation details, or saying where or how the result will arrive; it arrives in this conversation by itself. Report real blockers when relevant. Never wait for its report or claim it is complete."
    var nativeTaskResultDeliveries: [UUID: UUID?] = [:]
    var nativeTaskLibrarySaves: Set<UUID> = []
    @Published var highlightedTaskID: String?
    @Published var pendingTaskReveal: String? {
        didSet { revealPane = nil }
    }
    @Published private(set) var composerSend = ComposerSend()
    var taskRevealGeneration = 0
    var revealedCompanionWorkDecisionIDs: Set<String> = []
    var composerSentTurns: [UUID: CompanionTalkCapture] = [:]
    var changesStarting: Set<UUID> = []
    @Published var grantError: String?
    @Published var grantConsentTick = 0
    @Published var openWorkDocument: OpenWorkDocument?
    var workDocumentCache: WorkDocumentCache?
    let companionReactions = CompanionReactionEvents()
    var knownTaskReferences: Set<UUID>?
    var closedWindows: Set<UUID> = []
    var activeWindow: UUID? {
        didSet {
            if let activeWindow, let owner = sharedWindow?.origin.window, activeWindow != owner {
                endWindowSharing()
            }
        }
    }
    let nativeGrantSource = NativeFolderGrantSource()
    var rulesRevision: Int { nativeRuleSource.revision }
    var grantsRevision: Int { nativeGrantSource.revision }
    @Published var schedules: [NativeSchedule] = [] {
        didSet {
            refreshRunningScheduleRuns()
            if oldValue.isEmpty && !schedules.isEmpty { loadMenuCompanion() }
        }
    }
    @Published var selectedScheduleID: String?
    @Published var pendingScrollMessageID: UUID?
    @Published var scheduleNotice: String?
    @Published var scheduleRuns: [String: [NativeScheduleRun]] = [:] {
        didSet { refreshRunningScheduleRuns() }
    }
    var runningScheduleRuns: [NativeScheduleRun] = []
    @Published var scheduleRunStarts: [String: Date] = [:]
    @Published var scheduleRunEnds: [String: Date] = [:]
    @Published var scheduleError: String?
    @Published var schedulesMadeHere: [String] = []
    @Published var scheduledTableChoices = ScheduledTableChoices()
    var scheduleNoticeGeneration = 0
    @Published var menuBarPreference: Bool? {
        didSet { if oldValue != menuBarPreference { loadMenuCompanion() } }
    }
    var nativeScheduleStore: NativeScheduleStore?
    @Published var dotProfile = NativeDotProfile()
    @Published var dotProfileLoaded = false
    @Published var dotProfileReady = true
    var dotResetGeneration = 0
    @Published var dotResetWait: Task<Void, Never>?
    var dotResetSignals: CompanionResetSignals?
    var dotResetWaitLimit: Duration = .seconds(10)
    var companionNameWriter: ((String) throws -> Void)?
    var serviceSettingWriter: ((NativeServiceSetting) -> Bool)?
    var movingServiceRules = false
    var companionNameResolver: (() -> String?)?
    @Published var companionNameAsk: CompanionNameAsk?
    var asksForCompanionName = false
    var companionHasSavedName: Bool { companionName != nil }
    var companionDisplayName: String? { companionName }
    var discardedConversationIDs: Set<String> = []
    var nativeDotProfileStore: NativeDotProfileStore?
    var nativeScheduler: NativeScheduler?
    var nativeSchedulerLoop: Task<Void, Never>?
    let attachmentStore: NativeAttachmentStore
    private let artifactPersistenceEnabled: Bool
    var isLive: Bool { nativeTransport != nil && repository != nil }
    var canSubmitChat: Bool { repository != nil }
    @Published var workflowSelections: [String: ReviewedWorkflow] = [:]
    @Published var workflowContinuation: WorkflowContinuation?
    @Published var conversationTurns: [NativeConversationTurn] = []
    @Published var turnStatuses: [UUID: String] = [:]
    @Published var historyLosses: [String: NativeHistoryLoss] = [:]
    @Published var chatCheckpoints: [String: NativeChatCheckpoint] = [:] {
        didSet { lookBackOpen.set(Set(chatCheckpoints.keys).union(chatClearedResults.keys)) }
    }
    let lookBackOpen = NativeChatLookBackGate()
    @Published var compactingChats: Set<String> = []
    @Published var compactionFailures: Set<String> = []
    var chatClearedResults: [String: String] = [:] {
        didSet { lookBackOpen.set(Set(chatCheckpoints.keys).union(chatClearedResults.keys)) }
    }
    var compactionPolicy = NativeChatCompactionPolicy.standard
    var compactionContexts: [UUID: NativeChatCompactionContext] = [:]
    var lastChatBudgets: [String: NativeChatBudget] = [:]
    var idleCompactions: [String: NativeIdleCompaction] = [:]
    var chatIdleLoop: Task<Void, Never>?
    @Published var turnConfirmations: [UUID: NativeToolConfirmationRequest] = [:]
    @Published var restoredDocumentQuestions: [UUID: NativeToolConfirmationRequest] = [:]
    var turnConfirmationTokens: [UUID: UUID] = [:]
    var turnExecutions: [UUID: NativeTurnExecution] = [:]
    var pendingDocumentAnswers: [UUID: Task<NativeDocumentQuestionAnswer?, Never>] = [:]
    var documentAnswerWaits = 0
    var showingCardAnswers: [UUID: Task<NativeShowingCard?, Never>] = [:]
    let ruleOfferSession = RuleOfferSession()
    static let turnProcessIdentity = UUID().uuidString
    var suspendsTurnScheduling = false
    var isSchedulingTurns = false
    var turnSchedulingRerun = false
    var conversationTurnLoop: Task<Void, Never>?
    var conversationTurnToken: [Int64]?
    var dirtyTurnConversations: Set<String> = []
    var conversationTurnHeaders: [UUID: NativeConversationTurnHeader] = [:]
    var mediaBase: String? { client?.base.absoluteString }
    var currentNativeConfig: NativeChatConfig? { nativeConfig }
    var hasChatTransport: Bool { nativeTransport != nil }

    init(tandemAPI: TandemAPIClient? = nil,
         nativeConfig: NativeChatConfig?, nativeTransport: (any NativeChatTransport)?,
         repository: (any ChatRepository)?, repositoryError: String? = nil,
         nativeTransportFactory: @escaping (NativeChatConfig) -> (any NativeChatTransport)? = { NativeChatClient.foreground(config: $0) },
         nativeSystemPrompt: String = NativeChatSettings.defaultSystemPrompt,
         nativePersonaID: String? = nil,
         nativeOwnerName: String? = nil,
         nativeAssistantName: String? = nil,
         nativeEnabledToolIDs: Set<String> = [],
         nativeCapabilityOverrides: [String: ModelCapabilityProfile] = [:],
         visionBridgeConfig: VisionBridgeConfig? = nil,
         visionBridgeTransportFactory: ((VisionBridgeConfig) -> any NativeChatTransport)? = nil,
         nativeMemorySettings: NativeMemorySettings = .fresh,
         nativeMemoryService: (any NativeMemoryServing)? = nil,
         nativeRules: NativeRules = .defaults,
         nativeToolRegistry: NativeToolRegistry? = nil,
         nativeMCP: NativeMCPManager? = nil,
         capabilityDeclarations: [NativeToolDeclaration] = [],
         attachmentStore: NativeAttachmentStore = NativeAttachmentStore(),
         startupCleanup: StartupCleanup? = nil,
         nativeTaskConfiguration: NativeTaskConfiguration? = nil,
         nativeTaskClient: NativeTaskClient? = nil,
         nativeResearchOptions: NativeTaskResearchOptions = .standard,
         nativeTaskEnrollment: NativeTaskProfileBinding? = nil,
         nativeSearchAvailable: @escaping @Sendable () -> Bool = { NativeWebSearch.resolvedBase() != nil },
         nativeResearchSearch: NativeResearchSearch? = nil,
         artifactPersistenceEnabled: Bool = true) {
        self.nativeSearchAvailable = nativeSearchAvailable
        self.artifactPersistenceEnabled = artifactPersistenceEnabled
        let localEngine: NativeTaskLocalEngine?
        let companionRelay = NativeCompanionWorkerRelay()
        companionWorkerRelay = companionRelay
        let identity = NativeWorkerIdentitySource()
        identity.update(assistantName: CompanionSubject(nativeAssistantName).name, ownerName: nativeOwnerName)
        nativeWorkerIdentity = identity
        if nativeTaskClient == nil, let local = repository as? LocalChatRepository {
            localEngine = NativeTaskLocalEngine.workers(database: local.database,
                search: nativeResearchSearch ?? .live(base: { NativeWebSearch.resolvedBase() }),
                identity: NativeWorkerOrigin.resolver(identity, database: local.database),
                companion: companionRelay)
        } else {
            localEngine = nil
        }
        nativeTaskLocalEngine = localEngine
        let nativeTaskClient = nativeTaskClient ?? localEngine?.client ?? .live
        let taskEngine = NativeTaskEngineSelection(localEngine != nil ? NativeTaskLocalEngine.identity.base : tandemAPI?.base)
        self.nativeTaskEngine = taskEngine
        self.nativeTaskTrackingClient = nativeTaskClient
        self.nativeTaskConfiguration = nativeTaskConfiguration
        self.nativeTaskEnrollment = nativeTaskEnrollment
        self.nativeTaskRepository = repository as? any NativeTaskRepository
        if let taskRepository = repository as? any NativeTaskRepository {
            nativeTaskService = NativeTaskHandoffService(repository: taskRepository, client: nativeTaskClient,
                                                       researchOptions: nativeResearchOptions, configuredBase: { taskEngine.base })
        } else {
            nativeTaskService = nil
        }
        let presses = NativeTaskStopPresses()
        nativeTaskStopPresses = presses
        if let taskRepository = repository as? any NativeTaskGenerationRepository, let nativeTaskConfiguration {
            nativeTaskBroker = NativeTaskGenerationBroker(repository: taskRepository, client: nativeTaskClient,
                configuredBase: { taskEngine.base },
                isProfileAvailable: { await nativeTaskConfiguration.isAvailable($0) },
                unavailableCode: { await nativeTaskConfiguration.unavailableCode($0) },
                profileState: { await nativeTaskConfiguration.state($0) },
                stopPressed: { presses.contains($0) },
                complete: { profile, job in
                    try await nativeTaskConfiguration.complete(profile, job: job)
                })
        } else {
            nativeTaskBroker = nil
        }
        self.client = tandemAPI
        self.nativeConfig = nativeConfig
        self.nativeTransport = nativeTransport
        self.nativeTransportFactory = nativeTransportFactory
        self.nativeSystemPrompt = nativeSystemPrompt
        self.nativePersonaID = nativePersonaID
        self.nativeOwnerName = nativeOwnerName
        self.companionName = CompanionSubject(nativeAssistantName).name
        self.nativeEnabledToolIDs = nativeEnabledToolIDs
        self.nativeCapabilityOverrides = nativeCapabilityOverrides
        self.visionBridgeConfig = visionBridgeConfig
        self.visionBridgeTransportFactory = visionBridgeTransportFactory
        self.nativeMemorySettings = nativeMemorySettings
        self.nativeMemoryService = nativeMemoryService
        self.memoryServiceKey = Self.memoryServiceKey(nativeMemoryService)
        self.nativeRules = nativeRules
        nativeRuleSource.setGlobal(nativeRules)
        nativeWorkerIdentity.attach(rules: nativeRuleSource)
        self.capabilityDeclarations = capabilityDeclarations
        self.nativeMCP = nativeMCP
        self.nativeToolRegistry = nativeToolRegistry
            ?? ChatStore.buildToolRegistry(capabilityDeclarations, attachments: attachmentStore)
        usesInjectedToolRegistry = nativeToolRegistry != nil
        self.repository = repository
        self.repositoryInitializationError = repositoryError
        self.attachmentStore = attachmentStore
        chatConfigurationError = repositoryError
        selectedID = conversations.first?.id
        prepareRuleRecords()
        loadChatCheckpoints()
        startChatIdleLoop()
        recoverDepartedServices()
        loadArtifacts()
        if artifactPersistenceEnabled, let artifactRepository, let local = repository as? LocalChatRepository,
           local.database.path == LocalChatRepository.defaultURL.path,
           Self.legacyImportAllowed(databaseCreatedThisLaunch: local.createdThisLaunch, headless: AppLocations.isHeadless,
                                    locations: AppLocations.current, index: Self.artifactsURL) {
            do { try Self.importLegacyCanvasLibrary(from: Self.artifactsURL, into: artifactRepository) }
            catch {
                chatConfigurationError = Self.libraryMoveLead + error.localizedDescription
            }
        }
        reloadArtifacts()
        reloadProjects()
        sweepRuleRecords()
        followServiceRuleTags()

        if let startupCleanup, let local = repository as? LocalChatRepository,
           startupCleanup.allows(database: URL(fileURLWithPath: local.database.path)),
           let referenced = try? local.strictReferencedAttachmentFileNames() {
            let store = attachmentStore
            let candidates = store.orphanCandidates(keeping: referenced)
            let mentionsNothing = referenced.isEmpty
            if !candidates.isEmpty && !mentionsNothing {
                Task.detached(priority: .utility) { store.removeOrphans(candidates, permit: startupCleanup) }
            }
        }
    }

    // MARK: - Canvas / artifacts

    static var artifactsURL: URL {
        let index = AppLocations.current.artifactsIndex
        AppLocations.refuseRealData(index)
        try? FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        return index
    }

    func loadArtifacts() {
        guard artifactPersistenceEnabled else { return }
        AppLocations.refuseRealFile(Self.artifactsURL)
        if let d = try? Data(contentsOf: Self.artifactsURL),
           let arr = try? JSONDecoder().decode([Artifact].self, from: d) {
            artifactLibrary = arr
        }
    }

    func openArtifact(_ a: Artifact) {
        openWorkDocument = nil
        activeArtifact = a
        showCanvas = true
    }

    func closeCanvas() { showCanvas = false }

    deinit {
        memoryChangeTask?.cancel()
        conversationTurnLoop?.cancel()
        nativeSchedulerLoop?.cancel()
        resultRecheck?.cancel()
        nativeTaskRecoveryLoop?.cancel()
        nativeTaskGenerationLoop?.cancel()
        nativeTaskTrackingLoop?.cancel()
        if let nativeTaskTracker { Task { await nativeTaskTracker.stop() } }
        if let engine = nativeTaskLocalEngine { Task { await engine.stop() } }
    }

    /// Standalone constructor (screenshots / `Shot`): loads config and builds its own deps.
    convenience init() {
        let configStore = ConfigStore()
        let native = AppLocations.isHeadless ? nil : configStore.nativeResolved
        self.init(
            tandemAPI: TandemAPIClient.resolved(model: native?.model ?? ""),
            nativeConfig: native,
            nativeTransport: native.map { NativeChatClient.foreground(config: $0) },
            repository: try? LocalChatRepository(inMemory: true),
            nativeOwnerName: configStore.ownerName,
            nativeAssistantName: configStore.suppliedAssistantName,
            nativeMemorySettings: .fresh)
    }

    static let libraryMoveLead = "Earlier canvas pieces couldn't move into your Library: "

    static func buildToolRegistry(
        _ declarations: [NativeToolDeclaration],
        attachments: NativeAttachmentStore = NativeAttachmentStore()
    ) -> NativeToolRegistry {
        let base: @Sendable () -> URL? = { TandemAPIClient.resolvedBase() }
        let imageBase: @Sendable () -> URL? = { NativeImageTools.resolvedBase() }
        return NativeToolRegistry(
            definitions: NativeRemindersTools.definitions(service: RemindersBridge.shared)
                + NativeWebTools.definitions(searchBase: { NativeWebSearch.resolvedBase() })
                + NativeWeatherTools.definitions()
                + NativeImageTools.definitions(base: imageBase, attachments: attachments)
                + NativeCapabilityTools.definitions(declarations, base: base))
    }

    static var builtInToolNames: Set<String> {
        Set(buildToolRegistry([]).definitions.map(\.name)).union([NativeTaskTools.toolName]).union(NativeFolderTools.toolNames).union(NativeCommandTools.toolNames)
            .union([NativeScheduleTools.toolName, NativeCompanionProfileTools.name]).union(CompanionTalkTools.names)
    }

    func reloadCapabilityTools(_ declarations: [NativeToolDeclaration]) {
        capabilityDeclarations = declarations
        guard !usesInjectedToolRegistry else { return }
        nativeToolRegistry = ChatStore.buildToolRegistry(declarations, attachments: attachmentStore)
    }

    func awaitToolConfirmation(_ activity: NativeToolActivity) async -> Bool {
        resolveToolConfirmation(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                toolConfirmationContinuation = continuation
                pendingToolConfirmation = NativeToolConfirmationRequest(activity: activity)
            }
        } onCancel: {
            Task { @MainActor in self.resolveToolConfirmation(false) }
        }
    }

    func resolveToolConfirmation(_ approved: Bool) {
        if let pending = pendingToolConfirmation,
           let messageID = turnConfirmations.first(where: { $0.value == pending })?.key {
            resolveTurnConfirmation(messageID, approved: approved, requestID: pending.id)
            return
        }
        guard let continuation = toolConfirmationContinuation else { return }
        toolConfirmationContinuation = nil
        pendingToolConfirmation = nil
        continuation.resume(returning: approved)
    }

    func disconnectNativeChat() {
        nativeConfig = nil
        nativeTransport = nil
        client = nil
        if nativeTaskLocalEngine == nil { nativeTaskEngine.set(nil) }
    }

    func adoptNative(
        _ cfg: NativeChatConfig,
        systemPrompt: String = NativeChatSettings.defaultSystemPrompt,
        activePersonaID: String? = nil,
        ownerName: String? = nil,
        companion: CompanionSubject? = nil,
        enabledToolIDs: Set<String>? = nil,
        capabilityOverrides: [String: ModelCapabilityProfile]? = nil,
        visionBridge: VisionBridgeConfig? = nil,
        memorySettings: NativeMemorySettings? = nil,
        memoryService: (any NativeMemoryServing)? = nil,
        rules: NativeRules? = nil,
        capabilityDeclarations: [NativeToolDeclaration]? = nil
    ) {
        nativeConfig = cfg
        nativeTransport = nativeTransportFactory(cfg)
        nativeSystemPrompt = systemPrompt
        nativePersonaID = activePersonaID
        nativeOwnerName = ownerName
        if let companion { adoptAssistantName(companion.name) }
        if let enabledToolIDs { updateNativeToolConsent(enabledToolIDs) }
        if let capabilityOverrides { nativeCapabilityOverrides = capabilityOverrides }
        visionBridgeConfig = visionBridge
        setMemoryConfiguration(memorySettings ?? nativeMemorySettings, service: memoryService)
        if let rules { updateNativeRules(rules) }
        if let capabilityDeclarations { reloadCapabilityTools(capabilityDeclarations) }
        client = TandemAPIClient.resolved(model: cfg.model)
        if nativeTaskLocalEngine == nil { nativeTaskEngine.set(client?.base) }
        chatConfigurationError = nil
        Task { await connect() }
    }

    func connect() async {
        stashDraft()
        let previousSelected = selectedID
        let previousSection = section
        let unsaved = conversations.filter { !$0.isPersisted && $0.messages.isEmpty }
        if let repository {
            do {
                conversations = try repository.listConversations()
                chatConfigurationError = nil
                loadChatCheckpoints()
            } catch {
                conversations = []
                chatConfigurationError = "Local history couldn't open: \(error.localizedDescription)"
            }
        } else {
            conversations = []
            chatConfigurationError = repositoryInitializationError ?? "Local history couldn't open"
        }
        for convo in unsaved.reversed() where !conversations.contains(where: { $0.id == convo.id }) {
            conversations.insert(convo, at: 0)
        }
        ensureCompanionThread()
        loadMenuCompanion()
        loadDotProfile()
        syncGrantSource()
        syncRuleSource()
        if let previousSelected, conversations.contains(where: { $0.id == previousSelected }) {
            select(previousSelected)
            section = previousSection
        } else {
            newConversation()
        }
        resumeConversationTurns()
        startNativeTaskRecovery()
        startNativeScheduler()
        reloadNativeMemory()
        runMemoryGroom()
        runNativeMemoryMaintenance()
        indexApprovedMemoryIfNeeded()
        startMemoryGroomLoop()
    }

    /// Thumbs-up/down a chat response → preference data for later post-training (RLHF/DPO).
    func rateMessage(_ message: Message, in convo: Conversation, _ sentiment: String) {
        if messageRatings[message.id] == sentiment { messageRatings[message.id] = nil; return }
        messageRatings[message.id] = sentiment
    }

    func isCompanionThread(_ id: String?) -> Bool { id != nil && id == companionThreadID }

    func followSavedCompanionName(of config: ConfigStore) {
        config.onSaved = { [weak self, weak config] in
            guard let self, let config else { return }
            self.refreshCompanionName(from: config)
        }
        refreshCompanionName(from: config)
    }

    func refreshCompanionName(from config: ConfigStore) {
        adoptAssistantName(config.suppliedAssistantName)
    }

    func adoptAssistantName(_ name: String?) {
        let next = CompanionSubject(name).name
        if companionName != next { companionName = next }
        nativeWorkerIdentity.update(assistantName: next, ownerName: nativeOwnerName)
        retitleCompanionThread()
    }

    private func retitleCompanionThread() {
        guard let companionThreadID, let index = conversations.firstIndex(where: { $0.id == companionThreadID }),
              conversations[index].title != companion.threadTitle else { return }
        conversations[index].title = companion.threadTitle
        try? repository?.saveConversation(conversations[index])
    }

    func ensureCompanionThread() {
        if let existing = conversations.first(where: { Self.isCompanionOrigin(type: $0.originType, id: $0.originID) }) {
            companionThreadID = existing.id
            retitleCompanionThread()
            return
        }
        guard let repository else { companionThreadID = nil; return }
        var thread = Conversation(id: UUID().uuidString, title: companion.threadTitle, messages: [], updatedAt: Date(),
                                  originType: Self.companionThreadOriginType, originID: Self.companionThreadOriginID)
        do {
            try repository.saveConversation(thread)
            thread.isPersisted = true
            conversations.append(thread)
            companionThreadID = thread.id
            resolveCompanionConfigurationError(CompanionErrorCopy.threadLead)
        } catch {
            companionThreadID = nil
            reportCompanionConfigurationError(CompanionErrorCopy.threadLead, cause: error)
        }
    }

    func openCompanionThread() {
        markCompanionSeen()
        guard let companionThreadID else { section = .companion; return }
        stashDraft()
        section = .companion
        selectedID = companionThreadID
        draft = drafts[companionThreadID] ?? ""
        loadMessagesIfNeeded(companionThreadID)
        prepareCompanionOpening()
        focusTick &+= 1
        revealWaitingCompanionWorkOnce()
    }

    private func stashDraft() {
        guard let selectedID else { return }
        if draft.isEmpty { drafts.removeValue(forKey: selectedID) } else { drafts[selectedID] = draft }
    }

    func loadMessagesIfNeeded(_ id: String) {
        loadReplyMarks(id)
        guard let repository,
              let idx = conversations.firstIndex(where: { $0.id == id }),
              conversations[idx].messages.isEmpty else { return }
        do {
            let msgs = try repository.messages(conversationID: id)
            conversations[idx].messages = msgs
            refreshPreferenceMarkers(conversationID: id)
        } catch {
            chatConfigurationError = "Messages couldn't load: \(error.localizedDescription)"
        }
    }

    func select(_ id: String) {
        selectedScheduleID = nil
        pendingScrollMessageID = nil
        if let current = selectedID, isCompanionThread(current), !isCompanionThread(id), section == .companion { markCompanionSeen() }
        if isCompanionThread(id) { markCompanionSeen() }
        stashDraft()
        if selectedID != id { pendingDocumentMessageID = nil }
        section = isCompanionThread(id) ? .companion : .chat
        selectedID = id
        if !isCompanionThread(id) { lastFocusedConversationID = id }
        draft = drafts[id] ?? ""
        loadMessagesIfNeeded(id)
        if isCompanionThread(id) { revealWaitingCompanionWorkOnce() }
    }

    func openSchedule(_ id: String) {
        clearScheduleNotice()
        selectedScheduleID = id
        guard let schedule = schedules.first(where: { $0.id == id }), schedule.owner != .dot, let conversationID = schedule.conversationID else { return }
        if !conversations.contains(where: { $0.id == conversationID }), let repository,
           let stored = try? repository.listConversations().first(where: { $0.id == conversationID }) {
            conversations.insert(stored, at: 0)
        }
        guard conversations.contains(where: { $0.id == conversationID }) else {
            scheduleNotice = "The chat that held this run is gone."
            return
        }
        stashDraft()
        if selectedID != conversationID { pendingDocumentMessageID = nil }
        selectedID = conversationID
        draft = drafts[conversationID] ?? ""
        loadMessagesIfNeeded(conversationID)
    }

    func openCompanionSchedule(_ id: String) {
        clearScheduleNotice()
        ensureCompanionThread()
        guard let thread = companionThreadID else { return }
        select(thread)
        pendingScrollMessageID = latestScheduleMessage(id, in: thread)
    }

    func latestScheduleMessage(_ scheduleID: String, in conversationID: String) -> UUID? {
        let runs = scheduleRuns[scheduleID] ?? []
        let references = Set(runs.compactMap { $0.taskReferenceID?.lowercased() })
        let replies = Set(runs.compactMap { $0.messageID?.lowercased() })
        guard let conversation = conversations.first(where: { $0.id == conversationID }) else { return nil }
        return withoutRunLines(conversation).last { message in
            let triggered = message.delivery.map { references.contains($0.referenceID.lowercased()) } ?? false
            return (triggered || replies.contains(message.id.uuidString.lowercased())) && TranscriptVisibility.shows(message, in: conversation)
        }?.id
    }

    func openChats() {
        if let id = lastFocusedConversationID, conversations.contains(where: { $0.id == id }) {
            select(id)
        } else {
            newConversation()
        }
    }

    var selected: Conversation? {
        guard let id = selectedID else { return nil }
        return conversations.first { $0.id == id }
    }

    // MARK: - Memory actions

    func inspectMemoryCitation(_ url: String) {
        guard let id = NativeMemoryCitation.recordID(url), let local = repository as? LocalChatRepository else { return }
        do {
            guard let record = try local.allMemories().first(where: { $0.id == id && $0.status != .deleted }) else {
                throw NativeMemoryEvidenceError.removed
            }
            let revision = NativeMemoryCitation.revision(url)
            if let revision, !(try local.memoryEvidence(id)).contains(where: { $0.revision == revision }) {
                throw NativeMemoryEvidenceError.unavailable
            }
            inspectedMemoryRevision = revision
            inspectedMemoryTrace = selectedID.flatMap { memoryRetrievalTraces[$0] }
            inspectedMemory = record
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_open_failed"))
            section = .memory
        }
    }

    func memoryEvidence(_ id: String) throws -> [NativeMemoryEvidence] {
        guard let local = repository as? LocalChatRepository else { throw NativeMemoryEvidenceError.unavailable }
        return try local.memoryEvidence(id)
    }

    func loadMemoryLibrary(now: Date? = nil) {
        reloadNativeMemory(now: now)
    }

    func reloadNativeMemory(now: Date? = nil) {
        guard !reloadingNativeMemory, let memoryRepository = repository as? any NativeMemoryRepository else { return }
        reloadingNativeMemory = true
        defer { reloadingNativeMemory = false }
        var refreshError: Error?
        if nativeMemorySettings.enabled, let local = repository as? LocalChatRepository {
            do { try local.refreshDomainProjections(now: now ?? nativeMemoryNow()) } catch { refreshError = error }
        }
        defer { if let refreshError { memoryServiceState = .retrievalUnavailable(memoryProblem(refreshError, "memory_refresh_failed")) } }
        memoryLibraryRevision += 1
        do {
            memoryRecords = try memoryRepository.allMemories().filter { $0.status != .deleted }
            memoryProposals = try memoryRepository.pendingProposals()
            memoryServiceState = settledMemoryState()
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_library_failed", lead: MemoryScreenCopy.libraryCouldntOpen))
        }
    }

    func settledMemoryState() -> NativeMemoryServiceState {
        guard nativeMemorySettings.enabled else { return .off }
        if !memoryAddressFailures.isEmpty, nativeMemoryService != nil { return .unreachable(queuedMemoryTurns.count) }
        if let service = nativeMemoryService, !service.suggestionsConfigured { return .setupRequired }
        if !memoryProposals.isEmpty { return .pendingReview(memoryProposals.count) }
        return .ready
    }

    func memoryAnswered(_ operation: NativeMemoryOperation) {
        memoryAddressFailures[operation] = nil
    }

    func memoryAddressFailed(_ error: NativeMemoryServiceError?, _ operation: NativeMemoryOperation) {
        guard let error, error.isUnreachable else { return }
        memoryAddressFailures[operation] = error.isServerError || memoryAddressFailures[operation] == true
    }

    nonisolated static func memoryServiceKey(_ service: (any NativeMemoryServing)?) -> String {
        guard let service else { return "" }
        if let real = service as? NativeMemoryService {
            let configuration = real.configuration
            return [configuration.baseURL.absoluteString, configuration.embeddingsModel, configuration.extractionModel,
                    configuration.rerankModel].joined(separator: "|")
        }
        return String(describing: ObjectIdentifier(service as AnyObject))
    }

    func updateNativeRules(_ rules: NativeRules) {
        nativeRules = rules
        nativeRuleSource.setGlobal(rules)
    }

    private func setMemoryConfiguration(_ settings: NativeMemorySettings, service: (any NativeMemoryServing)?) {
        let key = Self.memoryServiceKey(service)
        let changedKey = (nativeMemoryService as? NativeMemoryService)?.configuration.apiKey != (service as? NativeMemoryService)?.configuration.apiKey
        let invalidate = !settings.enabled || settings.sensitiveHandling != nativeMemorySettings.sensitiveHandling
            || key != memoryServiceKey || changedKey
        nativeMemorySettings = settings
        nativeMemoryService = service
        if key != memoryServiceKey {
            memoryServiceKey = key
            memoryAddressFailures = [:]
        }
        if invalidate { cancelMemoryChange() }
    }

    func updateNativeMemory(
        settings: NativeMemorySettings, service: (any NativeMemoryServing)?
    ) {
        memoryProbeGeneration += 1
        setMemoryConfiguration(settings, service: service)
        reloadNativeMemory()
        runMemoryGroom()
        runNativeMemoryMaintenance()
        if service == nil { memoryEndpointStatus = .notConfigured }
        else if case .checking = memoryEndpointStatus { Task { await probeMemoryEndpoint() } }
        indexApprovedMemoryIfNeeded()
    }

    @discardableResult
    func probeMemoryEndpoint() async -> NativeMemoryEndpointStatus {
        memoryProbeGeneration += 1
        let generation = memoryProbeGeneration
        guard let service = nativeMemoryService else {
            memoryEndpointStatus = .notConfigured
            return memoryEndpointStatus
        }
        memoryEndpointStatus = .checking
        do {
            let models = try await service.probe()
            guard generation == memoryProbeGeneration else { return memoryEndpointStatus }
            memoryEndpointStatus = .connected(models: models.count)
            memoryAddressFailures = memoryAddressFailures.filter { $0.value && $0.key != .probe }
            indexApprovedMemoryIfNeeded()
            await drainQueuedMemoryTurns()
            if case .unreachable = memoryServiceState, queuedMemoryTurns.isEmpty { reloadNativeMemory() }
        } catch {
            Self.logMemoryProblem(error, "memory_probe_failed")
            guard generation == memoryProbeGeneration else { return memoryEndpointStatus }
            memoryEndpointStatus = .unreachable(NativeMemoryServiceError.settingsDetail(error))
            let failure = error as? NativeMemoryServiceError
            memoryAddressFailed(failure, .probe)
            if failure?.isUnreachable == true, memoryServiceState.isSettled {
                memoryServiceState = .unreachable(queuedMemoryTurns.count)
            }
        }
        return memoryEndpointStatus
    }

    nonisolated static func logMemoryProblem(_ error: Error, _ event: String) {
        if case .unreachable(let detail)? = error as? NativeMemoryServiceError {
            memoryLog.error("memory_unreachable \(event, privacy: .public) \(detail, privacy: .public)")
        } else if case .serverError(let status)? = error as? NativeMemoryServiceError {
            memoryLog.error("memory_server_error \(event, privacy: .public) HTTP \(status, privacy: .public)")
        } else {
            memoryLog.error("\(event, privacy: .public) \(error.localizedDescription, privacy: .public)")
        }
    }

    func memoryProblem(_ error: Error, _ event: String, lead: String? = nil) -> String {
        Self.logMemoryProblem(error, event)
        return MemoryScreenCopy.problem(error, lead: lead)
    }

    func memoryFailureState(_ error: Error, _ operation: NativeMemoryOperation) -> NativeMemoryServiceState {
        Self.logMemoryProblem(error, "memory_failed")
        let failure = error as? NativeMemoryServiceError
        if failure == .notConfigured { return settledMemoryState() }
        memoryAddressFailed(failure, operation)
        if failure?.isUnreachable == true { return .unreachable(queuedMemoryTurns.count) }
        return .retrievalUnavailable(MemoryScreenCopy.problem(error))
    }

    var memoryRecallDescription: String {
        guard nativeMemorySettings.enabled else { return "" }
        guard let service = nativeMemoryService else { return "Recall uses local search only until a memory endpoint is set." }
        if !semanticRecallAvailable(service, settings: nativeMemorySettings) { return "Recall uses local search only until an embeddings model is chosen." }
        switch memoryEndpointStatus {
        case .unreachable: return "The memory endpoint is unreachable, so recall uses local search for now."
        default:
            if let status = memoryVectorStatus, !status.complete { return "Recall uses local search until memory vectors finish preparing." }
            return "Recall combines local search with semantic search through the memory endpoint."
        }
    }

    private func semanticRecallAvailable(_ service: any NativeMemoryServing, settings: NativeMemorySettings) -> Bool {
        !settings.embeddingsModel.trimmingCharacters(in: .whitespaces).isEmpty || service.supportsSemanticRecall
    }

    private func enqueueMemoryTurn(_ turn: NativeMemoryQueuedTurn) {
        queuedMemoryTurns.removeAll { $0.turnKey == turn.turnKey }
        queuedMemoryTurns.append(turn)
        if queuedMemoryTurns.count > Self.queuedMemoryTurnLimit {
            queuedMemoryTurns.removeFirst(queuedMemoryTurns.count - Self.queuedMemoryTurnLimit)
        }
        memoryServiceState = .unreachable(queuedMemoryTurns.count)
    }

    func drainQueuedMemoryTurns() async {
        guard !queuedMemoryTurns.isEmpty, nativeMemoryService != nil, !drainingMemoryQueue else { return }
        drainingMemoryQueue = true
        defer { drainingMemoryQueue = false }
        let pending = queuedMemoryTurns
        queuedMemoryTurns = []
        for (offset, turn) in pending.enumerated() {
            guard nativeMemorySettings.enabled, nativeMemorySettings.generateFromChats, nativeMemoryService != nil else {
                for rest in pending[offset...] { enqueueMemoryTurn(rest) }
                return
            }
            guard queuedTurnStillAllowed(turn) else { continue }
            await learnFromCompletedTurn(
                user: turn.user, assistant: turn.assistant, source: turn.source,
                turnKey: turn.turnKey, conversationExcluded: turn.conversationExcluded,
                projectID: turn.projectID, resolveProject: false)
            if queuedMemoryTurns.contains(where: { $0.turnKey == turn.turnKey }) {
                for rest in pending[(offset + 1)...] { enqueueMemoryTurn(rest) }
                return
            }
        }
        if queuedMemoryTurns.isEmpty, case .unreachable(let waiting) = memoryServiceState, waiting > 0 {
            reloadNativeMemory()
        }
    }

    private func queuedTurnStillAllowed(_ turn: NativeMemoryQueuedTurn) -> Bool {
        guard let source = turn.source else { return !turn.conversationExcluded }
        guard let conversation = conversations.first(where: { $0.id == source.conversationID }) else { return false }
        return !conversation.memoryExcluded
    }

    nonisolated static func settledQuietly(_ state: NativeMemoryServiceState) -> Bool {
        switch state {
        case .ready, .pendingReview, .notice: return true
        case .off, .setupRequired, .indexing, .maintenanceNeeded, .unreachable, .retrievalUnavailable, .failed: return false
        }
    }

    func cancelMemoryChange() {
        guard let task = memoryChangeTask else { return }
        task.cancel()
        memoryChangeTask = nil
        if memoryServiceState == .indexing { memoryServiceState = settledMemoryState() }
    }

    func requestMemoryChange(_ request: String) {
        cancelMemoryChange()
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let sensitiveHandling = nativeMemorySettings.sensitiveHandling
        guard sensitiveHandling.allows(trimmed) else {
            memoryServiceState = .failed(MemoryScreenCopy.skippedSecret)
            return
        }
        guard nativeMemorySettings.enabled, !trimmed.isEmpty,
              let service = nativeMemoryService,
              let memoryRepository = repository as? any NativeMemoryRepository else {
            memoryServiceState = nativeMemorySettings.enabled ? .setupRequired : .off
            return
        }
        memoryServiceState = .indexing
        memoryChangeTask = Task { [weak self] in
            defer {
                if !Task.isCancelled { self?.memoryChangeTask = nil }
            }
            do {
                try Task.checkCancellation()
                let proposals = try await service.proposal(
                    request: trimmed, sensitiveHandling: sensitiveHandling,
                    existing: { try memoryRepository.extractionMemories() }, now: Date())
                guard let self, !Task.isCancelled else { return }
                let saved = try await saveMemoryProposals(
                    proposals, service: service, repository: memoryRepository,
                    flagged: NativeMemorySensitiveHandling.needsReview(trimmed), manual: true,
                    allowed: { !Task.isCancelled })
                guard !Task.isCancelled else { return }
                memoryAnswered(.suggest)
                reloadNativeMemory()
                if saved == 0, nativeMemorySettings.enabled, Self.settledQuietly(memoryServiceState) {
                    memoryServiceState = .notice(MemoryScreenCopy.noChangeSuggested)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                memoryServiceState = memoryFailureState(error, .suggest)
            }
        }
    }

    func scanPastChatsIfAllowed() {
        guard nativeMemorySettings.enabled else {
            memoryServiceState = .off
            return
        }
        guard nativeMemorySettings.searchPastChats else {
            memoryServiceState = .notice(MemoryScreenCopy.scanIsOff)
            return
        }
        searchPastChatsForMemory()
    }

    private var pastChatScanAllowed: Bool {
        nativeMemorySettings.enabled && nativeMemorySettings.searchPastChats
    }

    nonisolated static func memoryScanMessages(_ messages: [Message]) -> [Message] {
        messages.filter { $0.contentType != .runOrigin && $0.delivery == nil }
    }

    func searchPastChatsForMemory() {
        guard nativeMemorySettings.enabled, nativeMemorySettings.searchPastChats,
              let service = nativeMemoryService,
              let memoryRepository = repository as? any NativeMemoryRepository else {
            memoryServiceState = nativeMemorySettings.enabled ? .setupRequired : .off
            return
        }
        let candidates = Array(conversations.lazy.filter { !$0.memoryExcluded }.prefix(12))
        memoryServiceState = .indexing
        Task {
            do {
                var reviewedTurns = 0
                var reviewedBytes = 0
                search: for conversation in candidates where reviewedTurns < 12 {
                    let messages = Self.memoryScanMessages(conversation.messages.isEmpty
                        ? try repository?.recentMessages(conversationID: conversation.id, limit: 48) ?? []
                        : Array(conversation.messages.suffix(48)))
                    for index in messages.indices where reviewedTurns < 12 {
                        guard pastChatScanAllowed else { break search }
                        let sensitiveHandling = nativeMemorySettings.sensitiveHandling
                        guard messages[index].role == .user,
                              messages.indices.contains(index + 1),
                              messages[index + 1].role == .assistant,
                              NativeMemoryExtractionPolicy.disposition(
                                user: messages[index].text, assistant: messages[index + 1],
                                conversationExcluded: conversation.memoryExcluded,
                                sensitiveHandling: sensitiveHandling) == .eligible else { continue }
                        let turnBytes = NativeMemorySafety.boundedUTF8(
                            messages[index].text, maximumBytes: 4_000).utf8.count
                            + NativeMemorySafety.boundedUTF8(
                                messages[index + 1].text, maximumBytes: 4_000).utf8.count
                        guard reviewedBytes + turnBytes <= 48_000 else { break search }
                        let extraction = try await service.extraction(
                            user: messages[index].text, assistant: messages[index + 1].text,
                            sourceConversationID: conversation.id,
                            sourceMessageID: messages[index].id.uuidString,
                            projectID: conversation.projectID.flatMap { project($0)?.id },
                            sensitiveHandling: sensitiveHandling,
                            existing: { try memoryRepository.extractionMemories() }, now: Date())
                        guard pastChatScanAllowed else { break search }
                        let flagged = NativeMemorySensitiveHandling.needsReview(
                            messages[index].text, messages[index + 1].text)
                        try await saveMemoryProposals(
                            extraction.proposals, service: service, repository: memoryRepository,
                            flagged: flagged,
                            sourceText: messages[index].text,
                            allowed: { self.pastChatScanAllowed })
                        stageDomainCandidates(
                            extraction,
                            source: NativeMemoryTurnSource(conversationID: conversation.id,
                                messageID: messages[index].id.uuidString, date: messages[index].createdAt),
                            sourceText: messages[index].text,
                            turnKey: conversation.id + "|" + messages[index].id.uuidString,
                            flagged: flagged, projectID: conversation.projectID.flatMap { project($0)?.id },
                            allowed: { self.pastChatScanAllowed })
                        reviewedTurns += 1
                        reviewedBytes += turnBytes
                    }
                }
                if reviewedTurns > 0 { memoryAnswered(.suggest) }
                reloadNativeMemory()
            } catch {
                memoryServiceState = memoryFailureState(error, .suggest)
            }
        }
    }

    func openMemorySource(conversationID: String?) {
        openMemorySource(conversationID: conversationID, messageID: nil)
    }

    func openMemorySource(conversationID: String?, messageID: String?, expectedText: String? = nil) {
        openMemorySource(conversationID: conversationID, messageID: messageID,
                         snapshot: expectedText.map(NativeMemorySourceSnapshot.text) ?? .untracked)
    }

    func openMemorySource(conversationID: String?, messageID: String?, snapshot: NativeMemorySourceSnapshot) {
        guard let conversationID,
              let conversation = conversations.first(where: { $0.id == conversationID }) else {
            memoryServiceState = .failed("The source conversation is no longer available on this Mac.")
            return
        }
        pendingHighlightMessageID = nil
        pendingSourceNotice = nil
        NativePiNativeContext.presentation.isSelected = false
        classicChatRequest += 1
        select(conversationID)
        let loaded = conversations.first(where: { $0.id == conversationID })?.messages ?? []
        let message = messageID.flatMap(UUID.init(uuidString:)).flatMap { id in
            loaded.first(where: { $0.id == id && $0.failure == nil })
        }
        if let message { pendingHighlightMessageID = message.id }
        let state: NativeMemorySourceState
        if conversation.memoryExcluded {
            state = .excluded
        } else if messageID != nil, message == nil {
            state = .deleted
        } else if message != nil, snapshot == .missing {
            state = .edited
        } else if let message, case .text(let text) = snapshot, text != message.text {
            state = .edited
        } else {
            state = .ok
        }
        guard state != .ok else { return }
        pendingSourceNotice = NativeMemorySourceNotice(
            conversationID: conversationID, state: state, message: state.message)
    }

    func dismissSourceNotice() {
        pendingSourceNotice = nil
    }

    func memorySource(_ record: NativeMemoryRecord) -> (conversationID: String?, messageID: String?, snapshot: NativeMemorySourceSnapshot) {
        if let latest = try? memoryEvidence(record.id).max(by: { $0.revision < $1.revision }) {
            return (latest.record.sourceConversationID ?? record.sourceConversationID,
                    latest.record.sourceMessageID ?? record.sourceMessageID,
                    latest.sourceText.map(NativeMemorySourceSnapshot.text) ?? .missing)
        }
        return (record.sourceConversationID, record.sourceMessageID, .missing)
    }

    func openMemorySource(_ record: NativeMemoryRecord) {
        let source = memorySource(record)
        openMemorySource(conversationID: source.conversationID, messageID: source.messageID, snapshot: source.snapshot)
    }

    var currentMemorySettings: NativeMemorySettings { nativeMemorySettings }

    func clearPendingHighlight(_ id: UUID) {
        if pendingHighlightMessageID == id { pendingHighlightMessageID = nil }
    }

    func openDocumentWhenShown(_ messageID: UUID) {
        pendingDocumentMessageID = pendingHighlightMessageID == messageID ? messageID : nil
    }

    func takePendingDocument(_ messageID: UUID, in messages: [Message]) -> NativeResearchArtifact? {
        guard pendingDocumentMessageID == messageID, pendingHighlightMessageID == messageID,
              let message = messages.first(where: { $0.id == messageID }) else { return nil }
        pendingDocumentMessageID = nil
        return message.displayBlocks.lazy.compactMap { block -> NativeResearchArtifact? in
            if case .artifact(let artifact) = block { return artifact }
            return nil
        }.first
    }

    func proposeDomainRecord(_ entry: NativeDomainEntry, label: String) throws {
        guard nativeMemorySettings.enabled, let local = repository as? LocalChatRepository else { throw NativeDomainError.changed }
        _ = try local.stageDomainProposal(entry, label: label)
        reloadNativeMemory()
    }

    private func boundConsent(_ record: NativeMemoryRecord, grant: Bool) throws -> NativeMemoryRecord {
        var result = record
        var current: String?
        if let conversation = record.sourceConversationID, let message = record.sourceMessageID {
            guard let local = repository as? LocalChatRepository else { throw NativeMemoryEvidenceError.unavailable }
            current = try local.memorySourceVersion(conversationID: conversation, messageID: message)
            if grant, current == nil { throw NativeMemorySourceConsentError.sourceChanged }
        }
        if grant {
            result.sensitiveConsent = true
            result.sensitiveConsentVersion = current
        } else if result.sensitiveConsent == true, result.sourceMessageID != nil,
                  current == nil || current != result.sensitiveConsentVersion {
            result.sensitiveConsent = nil
            result.sensitiveConsentVersion = nil
        }
        return result
    }

    @discardableResult
    func acceptMemoryProposal(_ proposal: NativeMemoryProposal, editedDetails: [String]? = nil) -> Bool {
        guard let memoryRepository = repository as? any NativeMemoryRepository else { return false }
        do {
            if proposal.domain != nil {
                guard editedDetails == nil, let local = repository as? LocalChatRepository else { throw NativeDomainError.invalid }
                try local.approveDomainProposal(proposal)
                memoryLibraryRevision += 1
                reloadNativeMemory()
                indexApprovedMemoryIfNeeded()
                return true
            }
            let sensitive = proposal.sensitiveReview == true
            if sensitive, nativeMemorySettings.sensitiveHandling != .reviewOnly {
                memoryServiceState = .failed("This suggestion contains sensitive text. Set Sensitive information to Suggest for review only in Settings to accept it.")
                return false
            }
            if let conversation = proposal.sourceConversationID, let message = proposal.sourceMessageID,
               sensitive || proposal.sourceVersion != nil {
                if conversations.first(where: { $0.id == conversation })?.memoryExcluded == true {
                    memoryServiceState = .failed("This conversation is excluded from memory suggestions.")
                    return false
                }
                let current = (repository as? LocalChatRepository).flatMap {
                    try? $0.memorySourceVersion(conversationID: conversation, messageID: message)
                }
                guard let expected = proposal.sourceVersion, current == expected else {
                    memoryServiceState = .failed("The source message changed since this was suggested. Review it again.")
                    return false
                }
            }
            switch proposal.kind {
            case .create:
                var memory = NativeMemoryRecord(
                    id: UUID().uuidString, title: proposal.title,
                    summary: NativeMemorySensitiveHandling.unflagged(proposal.summary),
                    details: editedDetails ?? proposal.details, group: proposal.group,
                    category: proposal.category, bank: proposal.bank,
                    durability: proposal.durability, expiry: proposal.expiry, status: .approved,
                    embedding: nil, sourceConversationID: proposal.sourceConversationID,
                    sourceMessageID: proposal.sourceMessageID, createdAt: Date(), updatedAt: Date())
                memory.projectID = proposal.projectID
                memory = try boundConsent(memory, grant: sensitive)
                try memoryRepository.saveMemory(
                    memory, decision: editedDetails == nil ? .accepted : .edited,
                    note: "Approved memory proposal")
            case .update, .merge, .consolidate:
                guard var target = memoryRecords.first(where: { proposal.targetIDs.contains($0.id) }) else { return false }
                let expected = target
                target.title = proposal.title
                target.summary = NativeMemorySensitiveHandling.unflagged(proposal.summary)
                target.details = editedDetails ?? proposal.details
                target.group = proposal.group
                target.category = proposal.category
                target.bank = proposal.bank
                target.durability = proposal.durability
                target.expiry = proposal.expiry
                target.embedding = nil
                if let source = proposal.sourceConversationID, let message = proposal.sourceMessageID {
                    target.sourceConversationID = source
                    target.sourceMessageID = message
                }
                if let projectID = proposal.projectID { target.projectID = projectID }
                target = try boundConsent(target, grant: sensitive)
                target.updatedAt = Date()
                try memoryRepository.saveMemory(
                    target, decision: proposal.kind == .update ? .edited : .merged,
                    note: "Approved memory proposal", expected: expected)
                if proposal.kind == .merge || proposal.kind == .consolidate {
                    for id in proposal.targetIDs where id != target.id { try memoryRepository.deleteMemory(id) }
                }
            case .suppress:
                guard var target = memoryRecords.first(where: { proposal.targetIDs.contains($0.id) }) else { return false }
                let expected = target
                target.status = .suppressed
                target.embedding = nil
                target.updatedAt = Date()
                try memoryRepository.saveMemory(target, decision: .suppressed, note: "Approved suppression", expected: expected)
            case .expire, .delete, .cleanup:
                for id in proposal.targetIDs { try memoryRepository.deleteMemory(id) }
            }
            try memoryRepository.decideProposal(proposal.id, status: .accepted)
            reloadNativeMemory()
            indexApprovedMemoryIfNeeded()
            return true
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_approve_failed", lead: MemoryScreenCopy.couldntApprove))
            return false
        }
    }

    func dismissMemoryProposal(_ proposal: NativeMemoryProposal) {
        guard let memoryRepository = repository as? any NativeMemoryRepository else { return }
        do {
            try memoryRepository.decideProposal(proposal.id, status: .dismissed)
            reloadNativeMemory()
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_dismiss_failed", lead: MemoryScreenCopy.couldntDismiss))
        }
    }

    func deleteNativeMemory(_ memory: NativeMemoryRecord) {
        guard let memoryRepository = repository as? any NativeMemoryRepository else { return }
        do {
            try memoryRepository.deleteMemory(memory.id)
            reloadNativeMemory()
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_delete_failed", lead: MemoryScreenCopy.couldntDelete))
        }
    }

    @discardableResult
    func editNativeMemory(
        _ memory: NativeMemoryRecord, title: String, summary: String, details: [String]
    ) -> Bool {
        guard let memoryRepository = repository as? any NativeMemoryRepository else { return false }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDetails = details.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanTitle.isEmpty, cleanTitle.count <= 80,
              !cleanSummary.isEmpty, cleanSummary.count <= 180,
              !cleanDetails.isEmpty, cleanDetails.count <= 8,
              cleanDetails.allSatisfy({ $0.count <= 600 }) else {
            memoryServiceState = .failed("Keep the name, summary, and details concise before saving.")
            return false
        }
        do {
            var updated = memory
            updated.title = cleanTitle
            updated.summary = cleanSummary
            updated.details = cleanDetails
            updated.embedding = nil
            updated.updatedAt = Date()
            updated = try boundConsent(updated, grant: false)
            try memoryRepository.saveMemory(updated, decision: .edited, note: "Edited by the user", expected: memory)
            reloadNativeMemory()
            indexApprovedMemoryIfNeeded()
            return true
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_save_failed", lead: MemoryScreenCopy.couldntSave))
            return false
        }
    }

    func clearNativeMemory() {
        guard let memoryRepository = repository as? any NativeMemoryRepository else { return }
        do {
            for memory in try memoryRepository.approvedMemories() {
                try memoryRepository.deleteMemory(memory.id)
            }
            if let local = repository as? LocalChatRepository { try local.revokeUnprojectedDomainStreams() }
            memoryLibraryRevision += 1
            reloadNativeMemory()
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_clear_failed", lead: MemoryScreenCopy.couldntClear))
        }
    }

    var memoryGroomOutcomeDisplaySeconds: Double = 900
    @discardableResult
    func runMemoryGroom(
        dryRun: Bool = false, now: Date = Date(), calendar: Calendar = .current
    ) -> NativeMemoryGroomOutcome? {
        guard nativeMemorySettings.enabled,
              let memoryRepository = repository as? any NativeMemoryRepository else { return nil }
        do {
            let records = try memoryRepository.allMemories()
            let expired = NativeMemoryGroom.expired(records: records, now: now, calendar: calendar)
            if dryRun {
                let outcome = NativeMemoryGroomOutcome(
                    removedIDs: expired.map(\.id), invalidatedProposalCount: 0,
                    dryRun: true, error: nil, finishedAt: now)
                memoryGroomOutcome = outcome
                scheduleMemoryGroomOutcomeClear(outcome)
                return outcome
            }
            let liveIDs = Set(records.filter { $0.status != .deleted }.map(\.id))
                .subtracting(expired.map(\.id))
            let dangling = NativeMemoryGroom.danglingProposals(
                pending: try memoryRepository.pendingProposals(), liveRecordIDs: liveIDs)
            guard !expired.isEmpty || !dangling.isEmpty else {
                memoryGroomOutcome = nil
                return nil
            }
            var removedIDs: [String] = []
            for record in expired {
                try memoryRepository.deleteMemory(record.id, note: "Removed by the expiry groom")
                removedIDs.append(record.id)
            }
            for proposal in dangling {
                try memoryRepository.decideProposal(
                    proposal.id, status: .dismissed,
                    note: "Invalidated by the expiry groom: the target memory is gone",
                    memoryID: NativeMemoryGroom.missingTarget(of: proposal, liveRecordIDs: liveIDs))
            }
            let outcome = NativeMemoryGroomOutcome(
                removedIDs: removedIDs, invalidatedProposalCount: dangling.count,
                dryRun: false, error: nil, finishedAt: now)
            memoryGroomOutcome = outcome
            scheduleMemoryGroomOutcomeClear(outcome)
            reloadNativeMemory()
            return outcome
        } catch {
            Self.logMemoryProblem(error, "memory_groom_failed")
            let outcome = NativeMemoryGroomOutcome(
                removedIDs: [], invalidatedProposalCount: 0, dryRun: dryRun,
                error: error.localizedDescription, finishedAt: now)
            memoryGroomOutcome = outcome
            return outcome
        }
    }

    private func scheduleMemoryGroomOutcomeClear(_ outcome: NativeMemoryGroomOutcome) {
        let delay = UInt64(max(0, memoryGroomOutcomeDisplaySeconds) * 1_000_000_000)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, self.memoryGroomOutcome == outcome else { return }
            self.memoryGroomOutcome = nil
        }
    }

    private var memoryGroomLoopStarted = false
    private func startMemoryGroomLoop() {
        guard !memoryGroomLoopStarted else { return }
        memoryGroomLoopStarted = true
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 24 * 60 * 60 * 1_000_000_000)
                guard let self else { return }
                self.runMemoryGroom()
                self.runNativeMemoryMaintenance()
            }
        }
    }

    private func runNativeMemoryMaintenance() {
        guard nativeMemorySettings.enabled,
              let memoryRepository = repository as? any NativeMemoryRepository else { return }
        do {
            let records = try memoryRepository.allMemories()
            let pending = try memoryRepository.pendingProposals()
            for proposal in NativeMemoryMaintenance.proposals(records: records, existing: pending) {
                try memoryRepository.saveProposal(proposal)
            }
            reloadNativeMemory()
        } catch {
            memoryServiceState = .failed(memoryProblem(error, "memory_maintenance_failed", lead: MemoryScreenCopy.maintenanceFailed))
        }
    }

    func indexApprovedMemoryIfNeeded() {
        guard nativeMemorySettings.enabled, let service = nativeMemoryService, semanticRecallAvailable(service, settings: nativeMemorySettings) else {
            refreshMemoryVectorStatus()
            return
        }
        backfillMemoryVectorsIfNeeded()
    }

    func learnFromCompletedTurn(
        user: String, assistant: Message, source: NativeMemoryTurnSource?, turnKey: String, conversationExcluded: Bool,
        projectID: String? = nil, resolveProject: Bool = true
    ) async {
        let live = nativeMemorySettings
        guard live.enabled, live.generateFromChats,
              let memoryService = nativeMemoryService,
              let memoryRepository = repository as? any NativeMemoryRepository,
              NativeMemoryExtractionPolicy.disposition(
                user: user, assistant: assistant, conversationExcluded: conversationExcluded,
                sensitiveHandling: live.sensitiveHandling) == .eligible else { return }
        let generation = dotResetGeneration
        let wasCompanionThread = source.map { isCompanionThread($0.conversationID) } ?? false
        let allowed = {
            self.nativeMemorySettings.enabled && self.nativeMemorySettings.generateFromChats
                && self.memorySourceIsLive(source, generation: generation, wasCompanionThread: wasCompanionThread)
        }
        let projectID = resolveProject ? projectID ?? source.flatMap { projectForConversation($0.conversationID)?.id } : projectID
        do {
            let extraction = try await memoryService.extraction(
                user: user, assistant: assistant.text,
                sourceConversationID: source?.conversationID, sourceMessageID: source?.messageID,
                projectID: projectID, sensitiveHandling: live.sensitiveHandling,
                existing: { try memoryRepository.extractionMemories() }, now: Date())
            let flagged = NativeMemorySensitiveHandling.needsReview(user, assistant.text)
            try await saveMemoryProposals(
                extraction.proposals, service: memoryService, repository: memoryRepository,
                flagged: flagged, sourceText: source == nil ? nil : user, allowed: allowed)
            stageDomainCandidates(extraction, source: source, sourceText: user, turnKey: turnKey,
                                  flagged: flagged, projectID: projectID, allowed: allowed)
            memoryAnswered(.suggest)
            reloadNativeMemory()
        } catch let error as NativeMemoryServiceError where error.isEndpointOutage {
            Self.logMemoryProblem(error, "memory_extraction_failed")
            memoryAddressFailed(error, .suggest)
            memoryEndpointStatus = .unreachable(NativeMemoryServiceError.settingsDetail(error))
            enqueueMemoryTurn(NativeMemoryQueuedTurn(
                user: user, assistant: assistant, source: source, turnKey: turnKey,
                conversationExcluded: conversationExcluded, projectID: projectID))
        } catch {
            memoryServiceState = memoryFailureState(error, .suggest)
        }
    }

    private func stageDomainCandidates(
        _ extraction: NativeMemoryExtraction, source: NativeMemoryTurnSource?, sourceText: String,
        turnKey: String, flagged: Bool, projectID: String? = nil, allowed: () -> Bool
    ) {
        guard let local = repository as? LocalChatRepository, !flagged else { return }
        func skip(_ reason: String, _ index: Int) {
            try? local.recordDomainExtractionSkip(reason, key: turnKey + "|" + String(index))
        }
        for (index, reason) in extraction.skippedDomainEntries.enumerated() {
            guard nativeMemorySettings.enabled, allowed() else { return }
            skip(reason, -1 - index)
        }
        for (index, candidate) in extraction.domainEntries.prefix(NativeDomainCandidateParser.limit).enumerated() {
            guard nativeMemorySettings.enabled, allowed() else { return }
            guard let source else {
                skip("source is not saved on this Mac", index)
                continue
            }
            do {
                _ = try local.stageExtractedDomainEntry(
                    candidate, conversationID: source.conversationID, messageID: source.messageID,
                    sourceText: sourceText, fallbackDate: source.date, projectID: projectID)
            } catch let error as NativeDomainExtractionSkip {
                skip(error.reason, index)
            } catch {
                skip("the entry could not be staged", index)
            }
        }
    }

    @discardableResult
    private func saveMemoryProposals(
        _ proposals: [NativeMemoryProposal], service: any NativeMemoryServing,
        repository: any NativeMemoryRepository, flagged: Bool = false, sourceText: String? = nil,
        manual: Bool = false, allowed: () -> Bool
    ) async throws -> Int {
        var staged: [NativeMemoryProposal] = []
        var saved = 0
        guard nativeMemorySettings.enabled, allowed() else { return saved }
        let existing = try repository.approvedMemories()
        let pending = try repository.pendingProposals().filter { $0.domain == nil && $0.sourceMessageID != nil }
        for proposal in proposals where NativeMemorySafety.proposalIsSafe(proposal) {
            guard nativeMemorySettings.enabled, allowed() else { return saved }
            var reconciled = proposal
            if proposal.kind == .create, existing.contains(where: { $0.embedding != nil }) {
                var embedding: [Double]?
                do {
                    embedding = try await service.embed(proposal.details.joined(separator: "\n"))
                    guard allowed() else { return saved }
                    memoryAnswered(.embed)
                } catch {
                    guard allowed() else { return saved }
                    memoryAddressFailed(error as? NativeMemoryServiceError, .embed)
                }
                if let embedding {
                    guard nativeMemorySettings.enabled, allowed() else { return saved }
                    reconciled = NativeMemoryReconciliation.reconcile(
                        proposal, candidateEmbedding: embedding, existing: existing)
                }
            }
            if flagged { reconciled = NativeMemorySensitiveHandling.flagged(reconciled) }
            if manual {
                staged.append(reconciled)
                continue
            }
            if reconciled.sourceMessageID != nil, let sourceText {
                reconciled.sourceVersion = LocalChatRepository.memorySourceVersion(sourceText)
            }
            guard nativeMemorySettings.enabled, allowed() else { return saved }
            if reconciled.sourceMessageID != nil, let match = pending.first(where: {
                $0.kind == reconciled.kind && $0.title == reconciled.title && $0.summary == reconciled.summary
                    && $0.details == reconciled.details && $0.group == reconciled.group && $0.category == reconciled.category
                    && $0.bank == reconciled.bank && $0.durability == reconciled.durability && $0.expiry == reconciled.expiry
                    && $0.targetIDs == reconciled.targetIDs && $0.sensitiveReview == reconciled.sensitiveReview
                    && $0.sourceConversationID == reconciled.sourceConversationID && $0.sourceMessageID == reconciled.sourceMessageID
                    && $0.projectID == reconciled.projectID
            }) {
                saved += 1
                if match.sourceVersion == reconciled.sourceVersion { continue }
                reconciled.id = match.id
                reconciled.createdAt = match.createdAt
                guard let local = repository as? LocalChatRepository else { continue }
                _ = try local.refreshPendingProposal(reconciled, replacing: match.sourceVersion)
                continue
            }
            try repository.saveProposal(reconciled)
            saved += 1
        }
        if manual {
            guard nativeMemorySettings.enabled, allowed() else { return 0 }
            for proposal in staged { try repository.saveProposal(proposal) }
            return staged.count
        }
        return saved
    }

    func newConversation() {
        let initialDraft = selectedID == nil ? draft : ""
        stashDraft()
        section = .chat
        if let existing = conversations.first(where: {
            $0.title == "New chat" && $0.messages.isEmpty && $0.projectID == nil && !isCompanionThread($0.id)
        }) {
            selectedID = existing.id
            draft = drafts[existing.id] ?? initialDraft
        } else {
            let convo = Conversation(id: UUID().uuidString, title: "New chat", messages: [], updatedAt: Date())
            conversations.insert(convo, at: 0)
            selectedID = convo.id
            draft = initialDraft
        }
        lastFocusedConversationID = selectedID
        focusTick &+= 1
    }

    func togglePin(_ id: String) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[i].pinned.toggle()
        conversations[i].updatedAt = Date()
        do { try repository?.saveConversation(conversations[i]) }
        catch { chatConfigurationError = "Pin state couldn't save: \(error.localizedDescription)" }
    }

    func renameConversation(_ id: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[i].title = trimmed
        conversations[i].titleSource = .user
        do { try repository?.saveConversation(conversations[i]) }
        catch { chatConfigurationError = "The new name couldn't save: \(error.localizedDescription)" }
        syncArtifactOrigin(conversationID: id, title: trimmed)
    }

    func generateTitleIfNeeded(conversationID: String) {
        guard generatesConversationTitles, !titleGenerationInFlight.contains(conversationID),
              !titleGenerationAttempted.contains(conversationID),
              let conversation = conversations.first(where: { $0.id == conversationID }),
              ConversationTitleGenerator.shouldGenerate(for: conversation, isAssistantThread: isCompanionThread(conversationID)),
              let transport = nativeTransport, let model = nativeConfig?.model, !model.isEmpty,
              let user = conversation.messages.first(where: { $0.role == .user && $0.contentType != .runOrigin }),
              let reply = conversation.messages.first(where: { $0.role == .assistant && $0.delivery == nil && $0.contentType != .runOrigin }) else { return }
        titleGenerationInFlight.insert(conversationID)
        titleGenerationAttempted.insert(conversationID)
        let userID = user.id
        let timeout = titleGenerationTimeout
        Task {
            let title = await ConversationTitleGenerator.generate(
                transport: transport, model: model, user: user.text, assistant: reply.text, timeout: timeout)
            self.titleGenerationInFlight.remove(conversationID)
            guard let title,
                  let i = self.conversations.firstIndex(where: { $0.id == conversationID }),
                  self.conversations[i].titleSource == .fallback,
                  self.conversations[i].messages.first(where: { $0.role == .user && $0.contentType != .runOrigin })?.id == userID else { return }
            self.conversations[i].title = title
            self.conversations[i].titleSource = .generated
            try? self.repository?.saveConversation(self.conversations[i])
            self.syncArtifactOrigin(conversationID: conversationID, title: title)
        }
    }

    func nameSchedule(_ id: String) {
        guard generatesConversationTitles, let transport = nativeTransport, let model = nativeConfig?.model, !model.isEmpty,
              let store = nativeScheduleStore, let schedule = try? store.get(id) else { return }
        let first = schedule.title
        guard first == ScheduleEditor.name(from: schedule.instruction) else { return }
        let timeout = titleGenerationTimeout
        Task {
            guard let title = await ConversationTitleGenerator.generate(transport: transport, model: model, user: schedule.instruction, assistant: "", timeout: timeout),
                  var current = try? store.get(id), current.title == first else { return }
            current.title = title
            guard (try? store.save(current)) != nil else { return }
            self.reloadSchedules()
        }
    }

    func toggleMemoryExclusion(_ id: String) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].memoryExcluded.toggle()
        conversations[index].updatedAt = Date()
        do { try repository?.saveConversation(conversations[index]) }
        catch { chatConfigurationError = "The conversation memory setting could not save: \(error.localizedDescription)" }
        reloadNativeMemory()
    }

    var promptLibrary: (any NativePromptLibraryRepository)? {
        repository as? any NativePromptLibraryRepository
    }

    var activePersonaID: String? { nativePersonaID }

    var promptOwnerName: String? { nativeOwnerName }

    struct ResolvedPromptScopes: Equatable {
        var persona: String
        var userScope: String
        var instructions: String
        var projectName: String?
    }

    func resolvePromptScopes(conversationID: String?) -> ResolvedPromptScopes {
        var persona = nativeSystemPrompt
        var userScope = ""
        if let library = promptLibrary, let profiles = try? library.promptProfiles() {
            if let id = nativePersonaID,
               let active = profiles.first(where: { $0.id == id && $0.scope == .persona }) {
                persona = active.content
            } else if let first = profiles.first(where: { $0.scope == .persona }) {
                persona = first.content
            }
            userScope = profiles.filter { $0.scope == .user }
                .map(\.content).joined(separator: "\n\n")
        }
        let own = conversationID
            .flatMap { id in conversations.first(where: { $0.id == id })?.instructions } ?? ""
        let project = conversationID.flatMap(projectForConversation)
        let shared = project?.instructions
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let instructions = [shared, own].filter { !$0.isEmpty }.joined(separator: "\n\n")
        return ResolvedPromptScopes(persona: persona, userScope: userScope, instructions: instructions, projectName: project?.name)
    }

    func setConversationInstructions(_ id: String, _ text: String) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try NativePromptValidation.validateInstructions(trimmed)
        } catch {
            chatConfigurationError = error.localizedDescription
            return
        }
        conversations[index].instructions = trimmed.isEmpty ? nil : trimmed
        conversations[index].updatedAt = Date()
        do { try repository?.saveConversation(conversations[index]) }
        catch { chatConfigurationError = "The conversation instructions could not save: \(error.localizedDescription)" }
    }

    func adoptPersona(_ id: String?) {
        nativePersonaID = id
    }

    // id must be STABLE across renders (title is) — a fresh UUID each compute breaks SwiftUI's
    // LazyVStack identity and leaks the selected-row background onto a recycled slot.
    struct SidebarGroup: Identifiable { var id: String { title }; let title: String; let convos: [Conversation] }

    /// Conversations grouped for the sidebar: Pinned, then Recents bucketed by recency.
    func sidebarGroups(search: String) -> [SidebarGroup] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seenIDs = Set<String>()
        let visible = conversations.filter {
            guard seenIDs.insert($0.id).inserted else { return false }
            guard $0.id != companionThreadID else { return false }
            return (!$0.messages.isEmpty || $0.isPersisted) && (q.isEmpty || $0.title.lowercased().contains(q))
        }
        let pinned = visible.filter { $0.pinned }.sorted { $0.updatedAt > $1.updatedAt }
        let rest = visible.filter { !$0.pinned }.sorted { $0.updatedAt > $1.updatedAt }
        var groups: [SidebarGroup] = []
        if !pinned.isEmpty { groups.append(.init(title: "Pinned", convos: pinned)) }
        let cal = Calendar.current, now = Date()
        func bucket(_ d: Date) -> String {
            if cal.isDateInToday(d) { return "Today" }
            if cal.isDateInYesterday(d) { return "Yesterday" }
            let days = cal.dateComponents([.day], from: d, to: now).day ?? 0
            return days < 7 ? "Previous 7 days" : (days < 30 ? "Previous 30 days" : "Older")
        }
        var byBucket: [String: [Conversation]] = [:]
        for c in rest { byBucket[bucket(c.updatedAt), default: []].append(c) }
        for b in ["Today", "Yesterday", "Previous 7 days", "Previous 30 days", "Older"] {
            if let cs = byBucket[b], !cs.isEmpty { groups.append(.init(title: b, convos: cs)) }
        }
        return groups
    }

    func deleteConversation(_ id: String, confirmed: Bool = false) {
        guard !isCompanionThread(id) else { return }
        if !confirmed, !((try? artifactRepository?.artifactIDs(conversationID: id)) ?? []).isEmpty {
            requestDeleteConversation(id)
            return
        }
        suspendsTurnScheduling = true
        defer { suspendsTurnScheduling = false; scheduleConversationTurns() }
        for turn in conversationTurns where turn.conversationID == id {
            stopAnswer(turn.assistantMessageID)
        }
        do {
            try purgeConversation(id)
        } catch {
            discardedConversationIDs.remove(id)
            chatConfigurationError = "The conversation couldn't be deleted: \(error.localizedDescription)"
            return
        }
        pruneDocumentQuestions()
        let idx = conversations.firstIndex { $0.id == id }
        conversations.removeAll { $0.id == id }
        drafts.removeValue(forKey: id)
        if lastFocusedConversationID == id { lastFocusedConversationID = nil }
        if selectedID == id {
            let candidates = conversations.filter { !isCompanionThread($0.id) }
            let next = idx.flatMap { candidates.indices.contains($0) ? candidates[$0] : candidates.last }
            selectedID = nil
            draft = ""
            if let next { select(next.id) }
        }
        reloadNativeMemory()
        reloadSuggestions()
        if selectedID == nil { newConversation() }
    }

    func purgeConversation(_ id: String) throws {
        discardedConversationIDs.insert(id)
        let stored = (try? repository?.messages(conversationID: id)) ?? []
        let mirrored = (try? (repository as? LocalChatRepository)?.mirroredCardMessageIDs(originConversationID: id)) ?? []
        try repository?.deleteConversation(id)
        for att in draftAttachments.removeValue(forKey: id) ?? [] {
            if let record = att.nativeRecord { attachmentStore.remove(record) }
        }
        if selectedID == id {
            for att in attachments { removeAttachment(att.id) }
        }
        if !mirrored.isEmpty {
            for index in conversations.indices { conversations[index].messages.removeAll { mirrored.contains($0.id) } }
        }
        removeRules(for: .conversation(id))
        for message in stored {
            for attachment in message.attachments { attachmentStore.remove(attachment) }
        }
    }

    func resetDraft(_ thread: String) -> (text: String, images: [Attachment]) {
        if selectedID == thread { return (draft, attachments) }
        return (drafts[thread] ?? "", draftAttachments[thread] ?? [])
    }

    func finishWaitingReset(_ thread: String?, signals: CompanionResetSignals) {
        let pending = thread.map(resetDraft)
        let keep = pending.map { signals.mainSend != nil || CompanionResetDraft($0.text, $0.images) != signals.initialDraft } ?? false
        if keep, let thread {
            if selectedID == thread { attachments = [] }
            draftAttachments[thread] = nil
        }
        resolveCompanionConfigurationError(CompanionResetWork.stopping)
        resolveCompanionConfigurationError(CompanionResetWork.waiting)
        dotResetSignals = nil
        companionResetNotice = nil
        guard finishReset(thread), let next = companionThreadID else { return }
        if keep, let pending {
            if selectedID == next {
                draft = pending.text
                attachments += pending.images
                if signals.mainSend == CompanionResetDraft(draft, attachments) {
                    if signals.withheld {
                        if sendText(draft.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attachments,
                                    routeNote: MessageRouteNote(route: .withheld), fromComposer: true) {
                            draft = ""
                            attachments = []
                        }
                    } else {
                        send()
                    }
                }
            } else {
                drafts[next] = pending.text
                if !pending.images.isEmpty { draftAttachments[next] = pending.images }
            }
        }
        if signals.panelSend == CompanionResetDraft(companionDraft, companionAttachments) { _ = sendCompanion() }
    }

    func discardCompanionThread() {
        guard let id = companionThreadID else { return }
        do {
            try purgeConversation(id)
        } catch {
            reportCompanionConfigurationError(CompanionErrorCopy.resetLead, cause: error)
        }
        conversations.removeAll { $0.id == id }
        drafts.removeValue(forKey: id)
        discardCompanionMarks(conversationID: id)
        memoryRetrievalTraces[id] = nil
        if selectedID == id {
            selectedID = nil
            draft = ""
        }
        companionThreadID = nil
        if keepsRunningInMenuBar { setCompanionSeenReply("") }
    }

    // MARK: - Attachments (composer)

    func addFiles(_ urls: [URL]) {
        attachmentError = nil
        let result = importAttachments(urls) { grantFolder($0) }
        attachments += result.attachments
        if let error = result.error { attachmentError = error }
    }

    func addPastedImages(_ images: [Data]) {
        attachmentError = nil
        let result = importPastedImages(images)
        attachments += result.attachments
        if let error = result.error { attachmentError = error }
    }

    private func switchAttachmentDraft(from previous: String?) {
        screenshotRevision = UUID()
        pendingSendDecision = nil
        attachmentError = nil
        if let previous {
            if conversations.contains(where: { $0.id == previous }) {
                draftAttachments[previous] = attachments.isEmpty ? nil : attachments
            } else {
                for att in attachments {
                    if let record = att.nativeRecord { attachmentStore.remove(record) }
                }
            }
            attachments = []
        }
        if let selectedID, let saved = draftAttachments.removeValue(forKey: selectedID) {
            attachments = saved
        }
    }

    var windowGuideRoute: SharedWindowRoute? {
        guard let nativeConfig, nativeConfig.baseURL.host()?.isEmpty == false, isLive, pendingProfileAvailable else { return nil }
        switch attachmentRoute(imageCount: 1) {
        case .direct: return SharedWindowRoute(chat: nativeConfig, vision: nil)
        case .bridged:
            guard let bridge = effectiveBridgeConfig, bridge.baseURL.host()?.isEmpty == false else { return nil }
            return SharedWindowRoute(chat: nativeConfig, vision: bridge)
        default: return nil
        }
    }

    private func draftImageRoute(count: Int, sharing: Bool) -> AttachmentRoute? {
        guard count > 0 else { return nil }
        return attachmentRoute(imageCount: sharing ? count + 1 : count)
    }

    func windowDestination(_ route: SharedWindowRoute) -> String {
        let count = attachments.filter { $0.nativeRecord?.isImage == true }.count
        let bridged = draftImageRoute(count: count, sharing: true) == .bridged
        return route.destination(attachments: bridged ? effectiveBridgeConfig : nil)
    }

    func startWindowSharing(_ selection: WindowGuideConsent) {
        guard screenshotTarget(in: selection.origin.window) == selection.origin,
              windowGuideRoute == selection.route, sharedWindow == nil else {
            attachmentError = "Select the window again to share it here."
            return
        }
        let choice = selection.choice
        guard !VaultPrivacy.contains(choice.windowID) else {
            attachmentError = "Close Vault before sharing this window."
            return
        }
        let session = SharedWindow(origin: selection.origin, route: selection.route, title: choice.title,
                                   windowID: choice.windowID, processID: choice.processID, bundleID: choice.bundleID)
        guard session.canCapture else {
            attachmentError = ScreenshotError.sharedTab.errorDescription
            return
        }
        session.captureChanged = { [weak self, weak session] in
            guard let self, let session, sharedWindow === session else { return }
            if !session.canCapture { cancelWindowWork(session) }
            objectWillChange.send()
        }
        session.ended = { [weak self, weak session] in
            guard let self, let session, sharedWindow === session else { return }
            endWindowSharing()
            attachmentError = "Window sharing ended. Choose a window to share again."
        }
        sharedWindow = session
        session.begin(choice)
    }

    private var windowForMessage: SharedWindowReference? {
        guard let session = sharedWindow else { return nil }
        guard session.canCapture else {
            session.refreshCapture()
            return nil
        }
        return session.reference
    }

    func sharingIsCurrent(_ id: UUID, in conversation: String?) -> Bool {
        guard let session = sharedWindow, session.id == id, session.active, session.canCapture,
              session.origin.conversation == conversation,
              screenshotTarget(in: session.origin.window)?.revision == session.origin.revision else { return false }
        return session.route == windowGuideRoute
    }

    func endWindowSharing() {
        windowSpeechError = nil
        guard let session = sharedWindow else { cancelWindowDictation(); return }
        session.stop()
        sharedWindow = nil
        cancelWindowWork(session)
    }

    private func cancelWindowWork(_ session: SharedWindow) {
        cancelWindowDictation()
        windowControl?.stop()
        windowControl = nil
        for turn in conversationTurns where turn.sharedWindowID == session.id && (turn.state == .pending || turn.state == .running) {
            stopAnswer(turn.assistantMessageID, reason: WindowGuidance.stopped)
        }
    }

    private func guideWindow(_ id: UUID, turn: NativeConversationTurn, question: String, history: [NativeChatMessage],
                             chat: any NativeChatTransport, required: Set<UUID>, openingRules: String?,
                             readRules: @escaping @Sendable () throws -> String?) async throws -> String {
        guard let session = sharedWindow, sharingIsCurrent(id, in: turn.conversationID) else {
            throw NativeChatClient.ClientError.server(WindowGuidance.stopped)
        }
        session.clear()
        while session.current == nil, sharingIsCurrent(id, in: turn.conversationID) {
            try await Task.sleep(for: .milliseconds(30))
        }
        guard let pixels = session.current else { throw WindowGuidance.failure }
        let observation = pixels.id
        let validate: @MainActor @Sendable () async throws -> Void = { [weak self] in
            try Task.checkCancellation()
            guard let self, await self.turnMemoryIsCurrent(turn) else { throw CancellationError() }
            guard self.sharingIsCurrent(id, in: turn.conversationID) else { throw NativeChatClient.ClientError.server(WindowGuidance.stopped) }
            guard self.sharedWindow?.current?.id == observation else { throw WindowGuidance.changed }
            guard try readRules() == openingRules else { throw NativeChatClient.ClientError.server(NativeRulePrompt.unavailableMessage) }
        }
        let route = session.route
        let imageLimit = activeCapabilityResolution?.profile.maxImagesPerRequest ?? 1
        let vision = route.vision.map { VisionBridge(config: $0, transport: visionBridgeTransportFactory?($0)) }
        if turn.sharedWindow?.control != nil {
            return try await runWindowControl(session, turn: turn, question: question, history: history, chat: chat, vision: vision,
                                              imageLimit: imageLimit, required: required, openingRules: openingRules, readRules: readRules)
        }
        let answer: @MainActor @Sendable ([NativeChatMessage]) async throws -> String = { [weak self] messages in
            let window = NativeModelContext.shared.reading(route.chat).effective
            let rules = openingRules?.utf8.count ?? 0
            let output = NativeTaskConfiguration.outputLimit(route.chat.options)
            let fit = try NativeHistoryFit.prepare(messages, required: required.union([turn.userMessageID]), rules: rules) {
                NativeChatBudget.measure($0, ruleBytes: rules, window: window, outputTokens: output)
            }
            let words = try await WindowGuidance.ask(chat, route.chat.model, fit.history, validate)
            self?.noteChatBudget(fit.budget, conversationID: turn.conversationID)
            self?.reportHistoryFit(fit.missing, turn: turn)
            return words
        }
        let result = try await WindowGuidance.resolve(observation, validate: validate) {
            try await WindowGuidance.direction(frame: pixels.imageURL(), observation: observation, question: question,
                                               history: history, chat: answer, vision: vision,
                                               imageLimit: imageLimit, validate: validate)
        }
        try await validate()
        try session.show(result)
        return result.text
    }

    func screenshotTarget(in window: UUID?) -> ScreenshotTarget? {
        guard let selectedID, conversations.contains(where: { $0.id == selectedID }) else { return nil }
        switch section {
        case .chat, .companion: break
        case .scheduled where shownScheduleChat?.id == selectedID: break
        case .tasks where shownTaskChat?.conversationID == selectedID: break
        default: return nil
        }
        if let window, closedWindows.contains(window) || (activeWindow != nil && activeWindow != window) { return nil }
        return ScreenshotTarget(conversation: selectedID, revision: screenshotRevision, window: window, sent: composerSend.count)
    }

    func addScreenshot(_ screenshot: ScreenshotImage, to target: ScreenshotTarget) {
        guard screenshotTarget(in: target.window) == target else { return }
        do {
            let record = try attachmentStore.save(data: screenshot.data, preferredName: "Screenshot")
            let attachment = pendingAttachment(for: record, sourceURL: nil)
            attachment.isScreenshot = true
            attachments.append(attachment)
            attachmentError = nil
        } catch {
            attachmentError = error.localizedDescription
        }
    }

    func screenshotIssue(adding: Bool) -> String? {
        guard let nativeConfig, nativeConfig.baseURL.host()?.isEmpty == false else {
            return "Connect a model in Settings to send this screenshot."
        }
        let count = attachments.filter { $0.nativeRecord?.isImage == true }.count + (adding ? 1 : 0)
        switch draftImageRoute(count: count, sharing: sharedWindow?.canCapture == true) {
        case .direct:
            return nil
        case .bridged:
            guard effectiveBridgeConfig?.baseURL.host()?.isEmpty == false else {
                return "Check your image settings before sending."
            }
            return nil
        case nil:
            return "Choose a model in Settings to send this screenshot."
        case .needsDecision:
            if imageSelection != nil && attachmentRoute(imageCount: 1) == .needsDecision { return Self.imageModelUnavailable }
            return "This model can’t take the current images. Remove an image, switch models or set up a vision bridge in Settings."
        }
    }

    func addCompanionFiles(_ urls: [URL]) {
        companionError = nil
        var skippedFolder = false
        let result = importAttachments(urls) { _ in skippedFolder = true }
        companionAttachments += result.attachments
        if let error = result.error {
            companionError = error
        } else if skippedFolder {
            companionError = "Folders can be added from the main window."
        }
    }

    func addCompanionPastedImages(_ images: [Data]) {
        companionError = nil
        let result = importPastedImages(images)
        companionAttachments += result.attachments
        if let error = result.error { companionError = error }
    }

    func removeCompanionAttachment(_ id: UUID) {
        companionError = nil
        for att in companionAttachments where att.id == id {
            if let record = att.nativeRecord { attachmentStore.remove(record) }
        }
        companionAttachments.removeAll { $0.id == id }
    }

    private func importAttachments(_ urls: [URL], folder: (URL) -> Void) -> (attachments: [Attachment], error: String?) {
        var imported: [Attachment] = []
        var failure: String?
        for url in urls {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue {
                folder(url)
                continue
            }
            do {
                let record = try attachmentStore.save(url: url)
                imported.append(pendingAttachment(for: record, sourceURL: url))
            } catch {
                failure = error.localizedDescription
            }
        }
        return (imported, failure)
    }

    private func importPastedImages(_ images: [Data]) -> (attachments: [Attachment], error: String?) {
        var imported: [Attachment] = []
        var failure: String?
        for data in images {
            do {
                let record = try attachmentStore.save(data: data, preferredName: "Pasted image")
                imported.append(pendingAttachment(for: record, sourceURL: nil))
            } catch {
                failure = error.localizedDescription
            }
        }
        return (imported, failure)
    }

    func loadMenuCompanion() {
        guard keepsRunningInMenuBar, let id = companionThreadID else { return }
        loadMessagesIfNeeded(id)
        if companionSeenReplyID == nil { markCompanionSeen() }
    }

    var companionReplies: [Message] {
        guard let companionThreadID, let thread = conversations.first(where: { $0.id == companionThreadID }) else { return [] }
        return thread.messages.filter { message in
            guard message.role == .assistant, message.state == .complete, message.contentType != .runOrigin else { return false }
            return message.delivery != nil ? TranscriptVisibility.shows(message) : !message.text.isEmpty || message.checkIn != nil
        }
    }

    var companionSeenReplyID: String? {
        if let cached = companionSeenStorage { return cached }
        let stored = companionDefaults.string(forKey: Self.companionSeenKey)
        companionSeenStorage = .some(stored)
        return stored
    }

    private var unfinishedAtLastRead: Set<UUID> {
        if let cached = companionStreamingStorage { return cached }
        let ids = companionDefaults.stringArray(forKey: Self.companionStreamingKey) ?? []
        let stored = Set(ids.compactMap(UUID.init(uuidString:)))
        companionStreamingStorage = stored
        return stored
    }

    func markCompanionSeen() {
        let messages = conversations.first(where: { $0.id == companionThreadID })?.messages ?? []
        let unfinished = Set(messages.lazy.filter { $0.role == .assistant && $0.state == .streaming }.map(\.id))
        setCompanionSeenReply(companionReplies.last?.id.uuidString ?? "", unfinished: unfinished)
    }

    func setCompanionSeenReplyForTesting(_ id: String?) {
        setCompanionSeenReply(id)
    }

    private func setCompanionSeenReply(_ id: String?, unfinished: Set<UUID> = []) {
        guard companionSeenReplyID != id || unfinishedAtLastRead != unfinished else { return }
        objectWillChange.send()
        companionSeenStorage = .some(id)
        companionStreamingStorage = unfinished
        if unfinished.isEmpty {
            companionDefaults.removeObject(forKey: Self.companionStreamingKey)
        } else {
            companionDefaults.set(unfinished.map(\.uuidString), forKey: Self.companionStreamingKey)
        }
        if let id {
            companionDefaults.set(id, forKey: Self.companionSeenKey)
        } else {
            companionDefaults.removeObject(forKey: Self.companionSeenKey)
        }
    }

    var mainWindowShowsCompanionThread: Bool {
        guard let companionThreadID, selectedID == companionThreadID, section == .companion else { return false }
        return NSApp.windows.contains { $0.isVisible && $0.isKeyWindow && !($0 is NSPanel) && $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    var unreadCompanionReplies: [Message] {
        guard let marker = companionSeenReplyID, !mainWindowShowsCompanionThread else { return [] }
        let replies = companionReplies
        if marker.isEmpty { return replies }
        let unfinished = unfinishedAtLastRead
        let firstNew = replies.firstIndex { $0.id.uuidString == marker }.map { $0 + 1 } ?? replies.endIndex
        return replies[..<firstNew].filter { unfinished.contains($0.id) } + replies[firstNew...]
    }

    var companionUnreadCount: Int { unreadCompanionReplies.count }

    var companionAwaitingApproval: Bool {
        guard let companionThreadID else { return false }
        return conversationTurns.contains { $0.conversationID == companionThreadID && turnConfirmations[$0.assistantMessageID] != nil }
    }

    func prepareCompanionThread(askForName: Bool = true) {
        ensureCompanionThread()
        if let companionThreadID { loadMessagesIfNeeded(companionThreadID) }
        prepareCompanionOpening(askForName: askForName)
    }

    @discardableResult
    func sendCompanion() -> Bool {
        if let signals = dotResetSignals {
            signals.panelSend = CompanionResetDraft(companionDraft, companionAttachments)
            return false
        }
        prepareCompanionThread(askForName: false)
        guard let companionThreadID else {
            reportCompanionPanelError(fallback: repositoryInitializationError ?? "Local history couldn't open")
            return false
        }
        let text = companionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let atts = companionAttachments
        guard !text.isEmpty || !atts.isEmpty else { return false }
        let imageCount = atts.filter { $0.nativeRecord?.isImage == true }.count
        let route = attachmentRoute(imageCount: imageCount)
        if route == .needsDecision {
            if attachmentRoute(imageCount: 1) == .direct, let profile = activeCapabilityResolution?.profile {
                let limit = max(profile.maxImagesPerRequest, 1)
                companionError = "Send up to \(limit) image\(limit == 1 ? "" : "s") at a time."
            } else {
                companionError = imageSelection == nil ? "This model can't take images from here. Open in Tandem to send them." : Self.imageModelUnavailable
            }
            return false
        }
        let note: MessageRouteNote?
        switch route {
        case .direct: note = MessageRouteNote(route: .direct)
        case .bridged: note = MessageRouteNote(route: .bridged, bridgeModel: effectiveBridgeConfig?.model)
        default: note = nil
        }
        markCompanionSeen()
        guard sendText(text, attachments: atts, routeNote: note, conversationID: companionThreadID, fromComposer: true, fromPanel: true) else {
            reportCompanionPanelError(fallback: "The message couldn't send.")
            return false
        }
        companionDraft = ""
        companionAttachments = []
        companionError = nil
        return true
    }

    private func restoreContextDraft(_ turn: NativeConversationTurn, user: Message, error: Error) {
        guard case NativeChatClient.ClientError.server(let reason) = error,
              reason == NativeHistoryFit.tooLarge || reason == NativeRulePrompt.tooLargeMessage,
              turn.preferenceEligible == true || turn.sharedWindowID != nil, turn.claims == 1,
              let location = turnLocation(turn),
              conversations[location.conversation].messages.last?.id == turn.assistantMessageID,
              conversations[location.conversation].messages[location.reply].toolActivities.isEmpty else { return }
        let panel = turn.sentFromPanel == true
        let companion = isCompanionThread(turn.conversationID)
        if companion {
            guard !isResettingCompanion, panel || companionMarks.pending[turn.conversationID] == nil else { return }
        }
        if panel {
            guard companionDraft.isEmpty && companionAttachments.isEmpty else { return }
        } else if selectedID == turn.conversationID {
            guard draft.isEmpty && attachments.isEmpty else { return }
        } else {
            guard drafts[turn.conversationID] == nil, draftAttachments[turn.conversationID] == nil else { return }
        }
        var copies: [Attachment] = []
        for item in user.attachments where user.routeNote?.route != .withheld {
            guard let file = item.fileName, let data = attachmentStore.data(for: file),
                  let saved = try? attachmentStore.save(data: data, preferredName: item.name) else {
                for copy in copies { if let record = copy.nativeRecord { attachmentStore.remove(record) } }
                return
            }
            let copy = pendingAttachment(for: saved, sourceURL: nil)
            copy.isScreenshot = item.name == "Screenshot"
            copies.append(copy)
        }
        if companion && !panel {
            if companionMarks.replies[user.id] == nil { loadCompanionMarks() }
            if let reply = companionMarks.replies[user.id] {
                companionMarks.pending[turn.conversationID] = PendingReply(messageID: reply.answeredID, quote: reply.quote)
            }
        }
        if panel {
            companionDraft = user.text
            companionAttachments = copies
        } else if selectedID == turn.conversationID {
            draft = user.text
            attachments = copies
        } else {
            drafts[turn.conversationID] = user.text
            if !copies.isEmpty { draftAttachments[turn.conversationID] = copies }
        }
    }

    private func pendingAttachment(for record: MessageAttachment, sourceURL: URL?) -> Attachment {
        let fileURL = record.fileName.flatMap { attachmentStore.url(for: $0) }
        let att = Attachment(url: sourceURL ?? fileURL ?? URL(fileURLWithPath: record.name))
        att.nativeRecord = record
        if let fileURL { AppLocations.refuseRealFile(fileURL) }
        if let fileURL, let image = NSImage(contentsOf: fileURL) {
            att.thumbnail = ImageEncoder.downscale(image, maxDim: 96)
        }
        att.status = .ready
        return att
    }

    func removeAttachment(_ id: UUID) {
        attachmentError = nil
        for att in attachments where att.id == id {
            if let record = att.nativeRecord { attachmentStore.remove(record) }
        }
        attachments.removeAll { $0.id == id }
    }

    struct PendingSendDecision: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let modelID: String
        let imageCount: Int
        let imageLimit: Int?
        var unavailable = false
    }

    struct BridgeTurnFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct NativeParameterRejectionPrompt: Identifiable, Equatable {
        let rejection: ModelParameterRejection
        let model: String
        let detail: String
        let conversationID: String
        var id: String { conversationID + "|" + rejection.key }
    }

    var activeCapabilityResolution: ModelCapabilityCatalog.Resolution? {
        guard let nativeConfig else { return nil }
        return ModelCapabilityCatalog.resolve(
            model: nativeConfig.model, overrides: nativeCapabilityOverrides)
    }

    var imageSelection: NativeModelChoice? { nativeTaskConfiguration?.settings().modelRoles.images }

    var effectiveBridgeConfig: VisionBridgeConfig? {
        let selected: VisionBridgeConfig?
        if let saved = nativeTaskConfiguration?.savedBridge { selected = saved() }
        else { selected = visionBridgeConfig }
        guard let bridge = selected else { return nil }
        if let image = imageSelection {
            guard let saved = nativeTaskConfiguration?.settings(), image.available(in: saved.profiles),
                  saved.resolveCapabilities(model: image.model).profile.acceptsImages,
                  (try? NativeTaskEngineIdentity(bridge.baseURL)) == image.provider, bridge.model == image.model else { return nil }
            if saved.activeProfileID != image.profileID { return bridge }
        }
        if let nativeConfig, bridge.isSameEndpoint(as: nativeConfig) {
            return nil
        }
        return bridge
    }

    func attachmentRoute(imageCount: Int) -> AttachmentRoute? {
        guard imageCount > 0 else { return nil }
        guard let resolution = activeCapabilityResolution else { return nil }
        if let image = imageSelection {
            if effectiveBridgeConfig != nil { return .bridged }
            guard let config = nativeConfig, let saved = nativeTaskConfiguration?.settings(),
                  saved.activeProfileID == image.profileID, image.available(in: saved.profiles),
                  config.model == image.model, (try? NativeTaskEngineIdentity(config.baseURL)) == image.provider else { return .needsDecision }
        }
        return AttachmentPreflight.route(
            profile: resolution.profile, imageCount: imageCount,
            bridgeConfigured: effectiveBridgeConfig != nil)
    }

    func send() {
        cancelWindowDictation()
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let atts = attachments
        guard !text.isEmpty || !atts.isEmpty else { return }
        guard repository != nil else {
            chatConfigurationError = repositoryInitializationError ?? "Local history couldn't open"
            return
        }
        if let signals = dotResetSignals, isCompanionThread(selectedID) {
            signals.mainSend = CompanionResetDraft(draft, attachments)
            signals.withheld = false
            return
        }
        if compactFromComposer(text) {
            draft = ""
            return
        }
        if let selectedID { compactionFailures.remove(selectedID) }
        let imageCount = atts.filter { $0.nativeRecord?.isImage == true }.count
        let sharing = windowForMessage
        if let sharing, !sharingIsCurrent(sharing.id, in: selectedID) {
            endWindowSharing()
            attachmentError = WindowGuidance.stopped
            return
        }
        let route = draftImageRoute(count: imageCount, sharing: sharing != nil)
        if route == .needsDecision, let model = nativeConfig?.model {
            let profile = activeCapabilityResolution?.profile
            pendingSendDecision = PendingSendDecision(
                text: text, modelID: model, imageCount: imageCount,
                imageLimit: profile?.acceptsImages == true
                    ? max(profile?.maxImagesPerRequest ?? 1, 1) : nil,
                unavailable: imageSelection != nil && attachmentRoute(imageCount: 1) == .needsDecision)
            return
        }
        let note: MessageRouteNote?
        switch route {
        case .direct: note = MessageRouteNote(route: .direct)
        case .bridged: note = MessageRouteNote(route: .bridged, bridgeModel: effectiveBridgeConfig?.model)
        default: note = nil
        }
        if sendText(text, attachments: atts, routeNote: note, fromComposer: true, reply: pendingReplyToSend, sharing: sharing,
                    workflow: selectedID.flatMap { workflowSelections[$0]?.link }) {
            draft = ""
            attachments = []
        }
    }

    func confirmSendWithoutAttachments() {
        guard pendingSendDecision != nil else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let atts = attachments
        pendingSendDecision = nil
        guard !text.isEmpty else {
            attachmentError = "There is no message text to send without the attachment. Add text or remove the attachment."
            return
        }
        if sendText(text, attachments: atts, routeNote: MessageRouteNote(route: .withheld), fromComposer: true, reply: pendingReplyToSend, sharing: windowForMessage,
                    workflow: selectedID.flatMap { workflowSelections[$0]?.link }) {
            draft = ""
            attachments = []
        }
    }

    func cancelPendingSend() {
        pendingSendDecision = nil
    }

    func submitAsk(messageID: UUID, selections: [String], other: String) {
        guard repository != nil else {
            chatConfigurationError = repositoryInitializationError ?? "Local history couldn't open"
            return
        }
        guard let id = selectedID,
              let ci = conversations.firstIndex(where: { $0.id == id }),
              let mi = conversations[ci].messages.firstIndex(where: { $0.id == messageID }) else { return }
        var parts = selections
        let o = other.trimmingCharacters(in: .whitespacesAndNewlines)
        if !o.isEmpty { parts.append(o) }
        let answer = parts.joined(separator: ", ")
        guard !answer.isEmpty else { return }
        if sendText(answer) {
            conversations[ci].messages[mi].answered = true
            conversations[ci].messages[mi].answerText = answer
        }
    }

    @discardableResult
    func sendText(
        _ text: String, attachments atts: [Attachment] = [], routeNote: MessageRouteNote? = nil,
        conversationID: String? = nil, fromComposer: Bool = false, fromPanel: Bool = false, reply pendingReply: PendingReply? = nil, sharing: SharedWindowReference? = nil, workflow: WorkflowLink? = nil
    ) -> Bool {
        guard let turnRepository, let repository else {
            chatConfigurationError = repositoryInitializationError ?? "Local history couldn't open"
            return false
        }
        if atts.contains(where: \.isScreenshot), !isLive || !pendingProfileAvailable {
            chatConfigurationError = "Connect a model in Settings, then send your draft again."
            return false
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !atts.isEmpty,
              let id = conversationID ?? selectedID, let index = conversations.firstIndex(where: { $0.id == id }) else { return false }
        if let signals = dotResetSignals, isCompanionThread(id) {
            if fromComposer {
                signals.mainSend = CompanionResetDraft(draft, atts)
                signals.withheld = routeNote?.route == .withheld
            }
            return false
        }
        for active in conversationTurns.filter({ $0.conversationID == id && $0.companionEvent?.kind == .refinement && ($0.state == .pending || $0.state == .running) }) {
            stopAnswer(active.assistantMessageID, reason: "Stopped to answer your message.")
        }
        let user = Message(role: .user, text: text, attachments: atts.compactMap(\.nativeRecord), routeNote: routeNote)
        let reply = Message(role: .assistant, text: "", state: .streaming, modelID: nativeConfig?.model)
        var conversation = conversations[index]
        if conversation.title == "New chat" && conversation.titleSource == .fallback {
            conversation.title = text.isEmpty ? (user.attachments.first?.name ?? "New chat") : String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        }
        conversation.updatedAt = Date()
        conversation.isPersisted = true
        let scopes = resolvePromptScopes(conversationID: id)
        let mentions = mentionedToolIDs(in: text)
        let baseToolIDs = turnConsentedToolIDs(conversationID: id, mentions: mentions)
        var turn = NativeConversationTurn(id: UUID(), conversationID: id,
            userMessageID: user.id, assistantMessageID: reply.id, mode: .chat,
            profile: turnProfile(for: user.routeNote), enabledToolIDs: baseToolIDs,
            persona: scopes.persona, userScope: scopes.userScope, instructions: scopes.instructions, projectName: scopes.projectName,
            grounding: conversation.grounding, memorySettings: nativeMemorySettings, createdAt: Date(),
            history: NativeTurnHistoryMessage.snapshot(conversation.messages, current: user, mode: .chat))
        turn.sharedWindow = sharing
        if let sharing, let session = sharedWindow, sharing.id == session.id {
            session.rememberRequest(text, id: user.id)
            turn.sharedWindow = session.reference
        }
        turn.noteProjectID = conversation.projectID
        if fromComposer, let control = windowControl, control.active, control.share == sharing?.id {
            turn.sharedWindow?.control = control.id
        }
        turn.dotContext = dotContext(for: id, requestText: fromComposer ? text : "")
        if fromComposer {
            turn.workflow = workflow
            if let link = turn.workflow, (try? (repository as? LocalChatRepository)?.workflow(link)) == nil {
                chatConfigurationError = WorkflowProblem.changed.localizedDescription
                return false
            }
        }
        if fromComposer && sharing == nil {
            turn.preferenceEligible = true
            if fromPanel { turn.sentFromPanel = true }
            if isCompanionThread(id) { composerSentTurns[turn.id] = companionTalkCapture() }
        }
        if isCompanionThread(id) { turn.keptExchange = .calls }
        do {
            let answered = answering(pendingReply, conversationID: id)
            if let answered, let local = turnRepository as? LocalChatRepository {
                try local.acceptTurn(turn, conversation: conversation, user: user, reply: reply, answering: answered)
            } else {
                try turnRepository.acceptTurn(turn, conversation: conversation, user: user, reply: reply)
            }
            if let pendingReply { recordReply(pendingReply, messageID: user.id, conversationID: id, saved: answered != nil && turnRepository is LocalChatRepository) }
            let stored = (try? repository.messages(conversationID: id)) ?? (conversation.messages + [user, reply])
            let live = Dictionary(uniqueKeysWithValues: conversation.messages.map { ($0.id, $0) })
            conversation.messages = LocalChatRepository.markingAnsweredAsks(stored.map { live[$0.id] ?? $0 })
            conversations[index] = conversation
            if !conversationTurns.contains(where: { $0.id == turn.id }) {
                conversationTurns.append(turn)
                conversationTurns.sort { $0.createdAt < $1.createdAt }
            }
            if fromComposer {
                if let workflow, workflowSelections[id]?.link == workflow { workflowSelections.removeValue(forKey: id) }
                composerSend = ComposerSend(conversationID: id, count: composerSend.count + 1, messageID: user.id, at: Date())
            }
            generating = true
            chatConfigurationError = nil
        } catch {
            chatConfigurationError = "The message couldn't save: \(error.localizedDescription)"
            return false
        }
        if fromComposer, sharing == nil, user.attachments.isEmpty, let nativeConfig, let nativeTransport {
            answerShowingCard(turn, said: text, replyingTo: pendingReply?.messageID, authorizer: turnAuthorizer(transport: nativeTransport, model: nativeConfig.model))
        }
        scheduleConversationTurns()
        return true
    }

    func enrollLegacyAnswer(_ messageID: UUID) -> Bool {
        guard let ci = conversations.firstIndex(where: { $0.messages.contains(where: { $0.id == messageID }) }),
              let ri = conversations[ci].messages.firstIndex(where: { $0.id == messageID }), ri > 0,
              conversations[ci].messages[ri - 1].role == .user,
              conversations[ci].messages[ri].state == .interrupted else { return false }
        let conversation = conversations[ci]
        let user = conversation.messages[ri - 1]
        let reply = conversation.messages[ri]
        guard reply.toolActivities.allSatisfy({ NativeTurnSafety.canReplay($0) }) else {
            chatConfigurationError = "Check whether the earlier action completed, then send a new message."
            return false
        }
        let scopes = resolvePromptScopes(conversationID: conversation.id)
        let replayable = nativeEnabledToolIDs.intersection(NativeTurnSafety.replayableIDs)
        var turn = NativeConversationTurn(id: UUID(), conversationID: conversation.id,
            userMessageID: user.id, assistantMessageID: reply.id, mode: conversation.mode,
            profile: turnProfile(for: user.routeNote), enabledToolIDs: isCompanionThread(conversation.id) ? dotToolIDs(base: replayable) : replayable,
            persona: scopes.persona, userScope: scopes.userScope, instructions: scopes.instructions, projectName: scopes.projectName,
            grounding: conversation.grounding, memorySettings: nativeMemorySettings, createdAt: Date(),
            history: NativeTurnHistoryMessage.snapshot(Array(conversation.messages.prefix(ri - 1)), current: user))
        turn.noteProjectID = conversation.projectID
        turn.dotContext = dotContext(for: conversation.id, requestText: "")
        do {
            try turnRepository?.enrollLegacyTurn(turn)
            conversations[ci].messages[ri].state = .streaming
            conversations[ci].messages[ri].failure = nil
            markAnsweredAsk(conversation: ci, reply: ri)
            scheduleConversationTurns()
            return true
        } catch {
            chatConfigurationError = "The saved answer couldn't retry: \(error.localizedDescription)"
            return false
        }
    }

    func applySavedModel(_ config: NativeChatConfig?, overrides: [String: ModelCapabilityProfile]) {
        if nativeCapabilityOverrides != overrides {
            objectWillChange.send()
            nativeCapabilityOverrides = overrides
        }
        guard config != nativeConfig else { return }
        guard let config else {
            disconnectNativeChat()
            return
        }
        applyNativeOptions(config)
        client?.model = config.model
    }

    func applyNativeOptions(_ cfg: NativeChatConfig) {
        nativeConfig = cfg
        nativeTransport = nativeTransportFactory(cfg)
    }

    func retryLastTurn(conversationID: String? = nil) {
        guard let conversation = conversations.first(where: { $0.id == (conversationID ?? selectedID) }),
              let reply = conversation.messages.last, reply.role == .assistant, reply.state == .interrupted else { return }
        retryAnswer(reply.id)
    }

    func updateNativeToolConsent(_ enabled: Set<String>) {
        nativeEnabledToolIDs = enabled
    }

    var mentionCatalog: ComposerMentionCatalog {
        let webAvailable = TandemAPIClient.resolvedBase() != nil
        var items = [ComposerMentionCatalog.filesItem, ComposerMentionCatalog.folderItem]
            + ComposerMentionCatalog.builtIns(webAvailable: nativeSearchAvailable(), imageAvailable: NativeImageTools.resolvedBase() != nil)
            + capabilityDeclarations.map { ComposerMentionCatalog.capability($0, webAvailable: webAvailable) }
        for server in nativeMCP?.servers ?? [] {
            let allowed = server.tools.filter { nativeMCP?.authority.access.allowed($0, scope: "focused") == true }
            items.append(ComposerMentionCatalog.plugin(name: server.configuration.name, serverID: server.id,
                connected: server.connected, toolIDs: server.tools.map(\.id), allowedIDs: allowed.map(\.id)))
        }
        return ComposerMentionCatalog(items: items)
    }

    func mentionedToolIDs(in text: String) -> Set<String> {
        ComposerMentions.resolve(text, catalog: mentionCatalog)
    }

    func turnToolIDs(for text: String) -> Set<String> {
        enabledNativeToolIDs.union(mentionedToolIDs(in: text))
    }

    func turnToolAuthority(for turn: NativeConversationTurn) -> (NativeTurnToolAuthority, Set<String>) {
        let text = turn.history.first(where: { $0.id == turn.userMessageID })?.text ?? ""
        let mentions = mentionedToolIDs(in: text)
        return (NativeTurnToolAuthority(mentions: mentions, companion: isCompanionThread(turn.conversationID)), turnConsentedToolIDs(conversationID: turn.conversationID, mentions: mentions))
    }

    var enabledNativeToolIDs: Set<String> { nativeEnabledToolIDs.union(nativeMCP?.startedToolIDs ?? []) }

    func toolAccess(_ id: String) -> NativeToolAccess? {
        nativeToolRegistry.definitions.first { $0.id == id && $0.access != nil }?.access
    }

    @discardableResult
    func requestSystemAccess(enabledIDs: Set<String>? = nil) -> [Task<Bool, Never>] {
        guard asksForSystemAccess else { return [] }
        return nativeToolRegistry.access(enabledIDs: enabledIDs ?? nativeEnabledToolIDs).compactMap { entry in
            guard entry.access.state() == .notAsked, askedSystemAccess.insert(entry.id).inserted else { return nil }
            return Task { await entry.access.request() }
        }
    }

    func requestSystemAccess(for id: String, _ access: NativeToolAccess) async {
        guard asksForSystemAccess, access.state() == .notAsked, askedSystemAccess.insert(id).inserted else { return }
        _ = await access.request()
    }

    func systemAccessNotes(_ registry: NativeToolRegistry, enabledIDs: Set<String>) -> [String] {
        registry.access(enabledIDs: enabledIDs).compactMap { entry in
            let state = entry.access.state()
            if state == .notAsked && asksForSystemAccess && !askedSystemAccess.contains(entry.id) { return nil }
            return entry.access.note(state)
        }
    }

    func turnAllowsDispatch(_ turn: NativeConversationTurn, activity: NativeToolActivity) -> Bool {
        turnDispatchDenial(turn, activity: activity) == nil
    }

    func turnDispatchDenial(_ turn: NativeConversationTurn, activity: NativeToolActivity) -> NativeDispatchDenial? {
        guard turnOwned(turn) else { return .other }
        guard turn.profile == turnProfile(for: turn.history.last?.routeNote) else { return .turnedOff }
        if isCompanionThread(turn.conversationID), !NativeCompanionRouting.foregroundIDs.contains(activity.toolID) { return .other }
        let (authority, consented) = turnToolAuthority(for: turn)
        var allowed = NativeScheduleTools.turnEnabledIDs(snapshot: turn.enabledToolIDs, consented: consented, authority: authority,
            hasEngine: nativeTaskEngine.base != nil, hasRepository: nativeTaskRepository != nil, hasStore: nativeScheduleStore != nil)
        allowed.remove(NativeWebTools.researchToolID)
        if turn.mode == .continuous { allowed.remove(NativeWebTools.searchToolID) }
        let supportsTools = activeCapabilityResolution?.profile.supportsTools ?? false
        if !(supportsTools && turn.mode != .continuous) {
            allowed.remove(NativeFolderTools.toolID)
            allowed.remove(NativeCommandTools.toolID)
        }
        let profileTool = companionProfileTool(for: turn)
        if profileTool != nil && supportsTools { allowed.insert(NativeCompanionProfileTools.toolID) }
        if companionTalkOffered(turn) && supportsTools { allowed.insert(CompanionTalkTools.toolID) }
        if turn.companionEvent != nil { allowed = [] }
        if activity.toolID == NativeChatLookBack.toolID {
            return supportsTools && turn.companionEvent == nil && activity.name == NativeChatLookBack.toolName
                && lookBackOpen.has(turn.conversationID) ? nil : .other
        }
        guard allowed.contains(activity.toolID) else { return NativeMCPServerConfiguration.isServiceTool(activity.toolID) ? .other : .turnedOff }
        if activity.toolID == NativeTaskTools.toolID { return activity.name == NativeTaskTools.toolName ? nil : .other }
        if activity.toolID == CompanionTalkTools.toolID { return CompanionTalkTools.names.contains(activity.name) ? nil : .other }
        var definitions: [NativeToolDefinition] = nativeToolRegistry.definitions
        if turn.mode != .continuous {
            let serviceDefinitions: [NativeToolDefinition] = nativeMCP?.authority.definitions(scope: "focused") ?? []
            definitions.append(contentsOf: serviceDefinitions)
        }
        definitions.append(contentsOf: folderToolDefinitions(for: turn.conversationID, ledger: NativeFileChangeLedger(), alwaysAvailable: true))
        definitions.append(contentsOf: commandToolDefinitions(for: turn, decision: .ask, record: { _ in }, alwaysAvailable: true))
        if let scheduleTool = scheduleToolDefinition(companionThread: isCompanionThread(turn.conversationID),
                                                     projectID: projectForConversation(turn.conversationID)?.id) { definitions.append(scheduleTool) }
        if let profileTool { definitions.append(profileTool) }
        let registry = NativeToolRegistry(definitions: definitions)
        return registry.active(enabledIDs: allowed).contains { $0.id == activity.toolID && $0.name == activity.name } ? nil : .other
    }

    func selectApprovedMemory(_ text: String, settings: NativeMemorySettings? = nil,
                              service: (any NativeMemoryServing)? = nil) async -> [NativeMemoryRanked] {
        let result = await retrieveApprovedMemory(text, settings: settings, service: service)
        if let trace = result.trace, let id = selectedID { memoryRetrievalTraces[id] = trace }
        return result.selected
    }

    func memorySelectionIsCurrent(_ selected: [NativeMemoryRanked]) -> Bool {
        guard !selected.isEmpty else { return true }
        guard nativeMemorySettings.enabled, let local = repository as? LocalChatRepository else { return false }
        do {
            try local.refreshDomainProjections()
            return try local.eligibleMemory(selected, bankScope: nativeMemorySettings.bankScope, sensitive: nativeMemorySettings.sensitiveHandling).count == selected.count
        }
        catch { return false }
    }

    private func currentPassageBlock(_ text: String, turn: NativeConversationTurn, memoryEnabled: Bool) async throws -> String {
        let key = turn.attempt ?? turn.id
        guard let assembly = turnPassages[key] else { return "" }
        guard !assembly.sources.isEmpty, let local = repository as? LocalChatRepository else { return assembly.block }
        let catalog = PassageCatalog(repository: local)
        if await catalog.current(assembly.sources, in: turn.conversationID, through: turn.passageBoundary) { return assembly.block }
        try await ensureTurnCurrent(turn)
        let fresh = await filePassages(text, turn: turn, memoryEnabled: memoryEnabled)
        try await ensureTurnCurrent(turn)
        guard let location = turnLocation(turn) else { throw CancellationError() }
        turnPassages[key] = fresh
        let other = conversations[location.conversation].messages[location.reply].sources.filter { !$0.url.hasPrefix(PassageCatalog.prefix) }
        conversations[location.conversation].messages[location.reply].sources = (fresh?.sources ?? []) + other
        return fresh?.block ?? ""
    }

    func turnMemoryIsCurrent(_ turn: NativeConversationTurn, streaming: Bool = false) async -> Bool {
        let currency = await turnCurrency(turn)
        guard currency == .current || (streaming && currency == .unconfirmed) else { return false }
        if let passages = turnPassages[turn.attempt ?? turn.id]?.sources, !passages.isEmpty {
            guard let local = repository as? LocalChatRepository,
                  await PassageCatalog(repository: local).authorized(passages, in: turn.conversationID, through: turn.passageBoundary),
                  await turnCurrency(turn) == .current else { return false }
        }
        if let notes = turnNotes[turn.attempt ?? turn.id] {
            guard let local = repository as? LocalChatRepository,
                  let current = try? local.noteContext(turn.conversationID), notes == current else { return false }
        }
        if let link = turn.workflow, (try? (repository as? LocalChatRepository)?.workflow(link)) == nil { return false }
        guard let selected = turnMemorySelections[turn.attempt ?? turn.id], !selected.isEmpty else { return true }
        return memorySelectionIsCurrent(selected)
    }

    func draftToReplace(_ turn: NativeConversationTurn, said: String, work: String) async -> UUID? {
        guard turn.mode == .chat, turn.companionEvent == nil, !isCompanionThread(turn.conversationID),
              !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let hold = owedDocumentHold(turn.assistantMessageID) { return hold.start?.replacingDraft }
        guard let references = try? nativeTaskRepository?.taskReferences(conversationID: turn.conversationID),
              let transport = nativeTransport, let model = nativeConfig?.model else { return nil }
        let authorizer = turnAuthorizer(transport: transport, model: model)
        var selected: UUID?
        for draft in references where draft.origin.conversationID == turn.conversationID &&
            draft.origin.userMessageID != turn.userMessageID && draft.isActiveDraft {
            let previous = CompanionTalkTools.quoted(draft.request.title ?? draft.request.objective)
            let replacement = CompanionTalkTools.quoted(work)
            let action = "Replace the unfinished document \(previous) with this revised draft: \(replacement). The person must ask to change that specific document in progress. A separate document, another version to keep alongside it, or a progress question does not authorize replacement."
            guard await CompanionTalkTools.checkable(said, action: action, earlier: nil, authorizer: authorizer),
                  (try? await authorizer.confirms(said: said, action: action, earlier: nil)) == true else { continue }
            guard selected == nil else { return nil }
            selected = draft.id
        }
        return selected
    }

    func onItsOwnDecision(_ turn: NativeConversationTurn, said: String, work: String) -> (@Sendable () async -> Bool)? {
        let key = NativeOnItsOwnKey(turn: turn.id, work: NativeOnItsOwn.plain(work))
        if let decided = onItsOwnDecisions[key] { return decided }
        let ask = requestAuthorization ?? nativeTransport.flatMap { transport in
            nativeConfig.map { NativeRequestAuthorizer.quiet(transport: transport, model: $0.model) }
        } ?? compactionModel().map { model in NativeRequestAuthorizer.quiet(transport: model.transport, model: model.name) }
        guard let decision = NativeOnItsOwn.once(NativeOnItsOwn.check(said: said, work: work, ask: ask)) else { return nil }
        let live = Set(conversationTurns.filter { $0.state == .pending || $0.state == .running }.map(\.id))
        onItsOwnDecisions = onItsOwnDecisions.filter { live.contains($0.key.turn) }
        onItsOwnDecisions[key] = decision
        return decision
    }

    func decideOnItsOwn(_ turn: NativeConversationTurn, said: String, work: String) async -> Bool {
        guard let decide = onItsOwnDecision(turn, said: said, work: work) else { return false }
        return await decide()
    }

    func onItsOwnChecks(_ turn: NativeConversationTurn, said: String) -> @Sendable (String) async -> Bool {
        { [weak self] work in await self?.decideOnItsOwn(turn, said: said, work: work) ?? false }
    }

    func deliveredLookup(_ turn: NativeConversationTurn, previous: [NativeTaskReference]) -> UUID? {
        guard previous.count == 1, let work = previous.first, work.replacedBy == nil, work.snapshot?.state == .completed,
              work.origin.conversationID == turn.conversationID, work.origin.userMessageID == turn.userMessageID,
              work.origin.assistantMessageID == turn.assistantMessageID, work.request.dot?.inReply == true,
              let messages = try? repository?.messages(conversationID: turn.conversationID),
              let user = messages.first(where: { $0.id == turn.userMessageID && $0.role == .user }),
              work.request.dot?.said == user.text, messages.contains(where: {
                  guard let delivery = $0.delivery else { return false }
                  return delivery.referenceID == work.id.uuidString && delivery.isResult && delivery.finished && !$0.text.isEmpty
              }) else { return nil }
        return work.id
    }

    func turnToolRegistry(for turn: NativeConversationTurn, typed: NativeTypedWords, grantsAvailable: Bool,
                          includeTasks: Bool, prepareTasks: Bool, restrictions: NativeRestrictionCheck? = nil,
                          profileGate: NativeCompanionProfileGate? = nil) -> (registry: NativeToolRegistry, profileTool: NativeToolDefinition?) {
        let id = turn.conversationID
        let companion = isCompanionThread(id)
        let sharedDefinitions = companion ? [] : nativeToolRegistry.definitions + (turn.mode == .continuous ? [] : (nativeMCP?.authority.definitions(scope: "focused") ?? []))
        var turnRegistry = NativeToolRegistry(definitions: sharedDefinitions)
        if let service = nativeTaskService, nativeTaskEngine.base != nil, includeTasks {
            let origin = NativeTaskOrigin(conversationID: id,
                userMessageID: turn.userMessageID, assistantMessageID: turn.assistantMessageID)
            let profile = nativeTaskEnrollment ?? nativeConfig.flatMap { config in try? nativeTaskConfiguration?.enroll(config: config) }
            if prepareTasks {
                if profile == nil, nativeTaskConfiguration?.settings().modelRoles.work != nil {
                    chatConfigurationError = Self.workModelUnavailable
                } else if chatConfigurationError == Self.workModelUnavailable {
                    chatConfigurationError = nil
                }
            }
            if nativeTaskConfiguration == nil || profile != nil {
                if prepareTasks, nativeTaskConfiguration != nil, let nativeConfig, let nativeTransport { Task { await NativeModelContext.shared.prepare(nativeConfig, transport: nativeTransport) } }
                let workerTypes = turnToolAuthority(for: turn).0.allowedWorkerTypes
                let documentRules = nativeRuleSource
                let documentSaid = typed.said
                let stoppedKinds = NativeTaskRestartCheck.stoppedKinds(nativeTaskReferences, conversationID: id, current: turn.userMessageID)
                let previous = nativeTaskReferences.filter { $0.origin.userMessageID == turn.userMessageID && $0.origin.conversationID == id }
                let priorCalls = turnLocation(turn).map { conversations[$0.conversation].messages[$0.reply].toolActivities } ?? []
                turnRegistry = NativeToolRegistry(definitions: sharedDefinitions + [
                    NativeTaskRestartCheck.checked(NativeTaskTools.definition(service: service, origin: origin, profile: profile,
                        searchAvailable: nativeSearchAvailable, allowedWorkerTypes: { workerTypes },
                        general: isCompanionThread(id) ? companionHandOff(said: typed.said, restrictions: restrictions, profile: profile) : nil,
                        mayHandOff: { [weak self, generation = dotResetGeneration] in
                            guard companion else { return true }
                            return await MainActor.run { [weak self] in
                                guard let self else { return false }
                                return generation == self.dotResetGeneration && self.dotResetSignals == nil && !self.dotProfile.isPaused
                            }
                        },
                        refusals: handOffRefusals(said: typed.said, restrictions: restrictions),
                        onItsOwn: onItsOwnChecks(turn, said: typed.said),
                        documents: {
                            let resolver = documentRules.resolver(for: id, requestText: documentSaid, typed: typed)
                            let query = NativeRuleQuery(action: .documents, toolID: NativeTaskTools.toolID)
                            let outcome = resolver.decideUnderSpokenAsk(query, honoringLimitedUse: false)
                            return (outcome, resolver.why(query, decision: outcome.decision, resolution: outcome.resolution, honoringLimitedUse: false))
                        },
                        correcting: { [weak self] work in
                            await self?.draftToReplace(turn, said: typed.said, work: work)
                        },
                        said: typed.current,
                        previous: previous, priorCalls: priorCalls, delivered: deliveredLookup(turn, previous: previous),
                        didSave: { [weak self] reference in
                            await self?.reloadNativeTaskReferences()
                            await self?.linkDocumentHold(reference)
                        }), stopped: stoppedKinds),
                ])
            }
        }
        if let scheduleTool = scheduleToolDefinition(companionThread: isCompanionThread(id), projectID: projectForConversation(id)?.id) {
            turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + [scheduleTool])
        }
        let folderConsented = nativeEnabledToolIDs.contains(NativeFolderTools.toolID)
        let commandsConsented = nativeEnabledToolIDs.contains(NativeCommandTools.toolID)
        let said = typed.said
        let uses = turnInstructionUses(for: turn)
        let resolver = ruleResolver(for: id, requestText: said, typed: typed)
        if !companion && grantsAvailable && folderConsented {
            let rules = nativeRuleSource
            let records = nativeRuleRecordStore
            turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + folderToolDefinitions(
                for: id, ledger: fileChangeLedger(for: turn), existingAccessOnly: NativeFolderTools.existingAccessOnly(said),
                edits: resolver.decision(for: .fileEdits), trash: resolver.decision(for: .trash),
                live: { rules.resolver(for: id, requestText: said, typed: typed).decision(for: $0) },
                liveTargets: { ChatStore.folderDecision(rules, store: records, conversationID: id, requestText: said, typed: typed, uses: uses, action: $0, subjects: $1) },
                instruction: {
                    ChatStore.folderInstruction(rules, store: records, conversationID: id, requestText: said, typed: typed, uses: uses,
                                                action: $0, subjects: $1, call: $2)
                },
                alwaysAvailable: true))
        }
        if !companion && grantsAvailable && commandsConsented {
            turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + commandToolDefinitions(
                for: turn, decision: resolver.decision(for: .commands),
                record: { [weak self] run in
                    Task { @MainActor [weak self] in
                        var scoped = run
                        scoped.id = Self.scopedBlockID(run.id, turn: turn)
                        self?.attachDisplayBlock(.commandRun(scoped), turn: turn)
                    }
                },
                alwaysAvailable: true))
        }
        let profileTool = companionProfileTool(for: turn, gate: profileGate)
        if let profileTool { turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + [profileTool]) }
        let turnRules = nativeRuleSource
        let turnRecords = nativeRuleRecordStore
        let transform = nativeTurnToolTransform
        turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions.map {
            ChatStore.ruled(transform?($0) ?? $0, rules: turnRules, store: turnRecords, conversationID: id, requestText: said, typed: typed, uses: uses)
        })
        return (turnRegistry, profileTool)
    }

    func turnAuthorizer(transport: any NativeChatTransport, model: String, answer: UUID? = nil, timing: NativeChatTiming? = nil) -> NativeRequestAuthorizer {
        let observe: NativeRequestAuthorizer.Observer = { [weak self] source in
            await self?.notePermissionCheck(source)
            if source == .failed(.tooLong), let answer { await self?.noteMessageNotRead(answer) }
        }
        let sink = permissionCheckSink
        let record: NativeRequestAuthorizer.Recorder = { entry in sink.note(entry) }
        var room: NativeRequestAuthorizer.Room?
        if let config = nativeConfig {
            let base = config.baseURL
            let ceiling = config.options.contextCeiling
            room = {
                NativeRequestAuthorizer.chatRoom(contextTokens: await NativeModelContext.room(base: base, model: model, ceiling: ceiling,
                                                                                         profile: config.contextProfileID, configured: config.configuredWindow))
            }
        }
        let quiet = NativeChatTiming.recording(timing, .permission, requestAuthorization ?? NativeRequestAuthorizer.quiet(transport: transport, model: model))
        let thinking = NativeChatTiming.recording(timing, .permission, requestAuthorization ?? NativeRequestAuthorizer.chat(transport: transport, model: model))
        return NativeRequestAuthorizer(transport: quiet, listTransport: quiet, thinkingTransport: thinking,
                                       deadline: instructionCheckTimeout, observe: observe, record: record, room: requestAuthorizationRoom ?? room)
    }

    var recallsMemory: Bool { nativeMemorySettings.enabled }

    func replyClaimCheck(_ turn: NativeConversationTurn, said: String, transport: any NativeChatTransport,
                         model: String, spoken: NativeSpokenAskHeld? = nil, document: NativeDocumentAnswerHeld? = nil,
                         remembered: NativeRememberedHeld? = nil, progress: [String] = [],
                         timing: NativeChatTiming? = nil, portable: Bool = false) -> NativeCompanionPromiseCheck? {
        guard turn.companionEvent == nil else { return nil }
        let previous = (try? nativeTaskRepository?.taskReferences(conversationID: turn.conversationID))??
            .filter { $0.origin.userMessageID == turn.userMessageID } ?? []
        let retry = NativeReplyMatch.RetryWork(previous, delivered: deliveredLookup(turn, previous: previous))
        guard previous.isEmpty || retry != nil else { return nil }
        let judge = NativeRequestAuthorizer.chat(transport: transport, model: model)
        var check = NativeCompanionPromiseCheck(assignment: said, judge: NativeChatTiming.recording(timing, .grounding, judge))
        check.readingJudge = NativeChatTiming.recording(timing, .grounding, NativeRequestAuthorizer.quiet(transport: transport, model: model))
        check.requiresVerifiedOutcome = portable
        check.retryWork = retry
        check.startsWork = previous.isEmpty && isCompanionThread(turn.conversationID)
        let references = nativeTaskReferences
        if let location = turnLocation(turn) {
            let before = Array(conversations[location.conversation].messages.prefix(location.user ?? location.reply))
            let settled = NativeInterruptedHistory.settled(before, history: turn.history) { reply, interrupted in
                NativeInterruptedHistory.started(by: reply, in: references, interrupted: interrupted)
            }
            check.earlier = NativeCompanionClaim.earlier(settled)
            if check.startsWork {
                check.deliveries = NativeTaskDelivery.earlierResults(settled, history: turn.history, current: turn.userMessageID)
            }
            let observations = NativeWeatherHistory.settled(settled, snapshot: turn.history, current: turn.userMessageID)
            check.weather = NativeWeatherHistory(observations, references: references, now: nativePromptNow())
        }
        check.earlier += progress
        check.saidEarlier = NativeCompanionClaim.typedBefore(history: turn.history, current: turn.userMessageID,
                                                             marked: (try? turnRepository?.typedMessageIDs(conversationID: turn.conversationID)) ?? [])
        let resolver = ruleResolver(for: turn.conversationID, requestText: said)
        check.choices = Dictionary(uniqueKeysWithValues: NativeActionClass.configurable.map { ($0, resolver.choice(for: $0)) })
        check.settle = { [weak self] line in
            await self?.settleCompanionChange(line, turn: turn)
        }
        check.kept = { [weak self] in await self?.keptPreference(turn) }
        check.askFirstSaved = { spoken?.saved ?? [] }
        check.approved = { document?.ran ?? [] }
        check.remembered = { [weak self] in
            guard await self?.recallsMemory == true else { return [] }
            return remembered?.lines ?? []
        }
        check.supply = { @MainActor [weak self] history in
            guard let self, let location = self.turnLocation(turn), let user = location.user else { return .init() }
            let note = self.conversations[location.conversation].messages[user].routeNote
            let passages = self.turnPassages[turn.attempt ?? turn.id]?.block
            if passages != nil {
                guard await self.turnMemoryIsCurrent(turn) else { throw CancellationError() }
            }
            return .from(history, current: turn.userMessageID, description: note?.route == .bridged ? note?.disclosure : nil, passages: passages)
        }
        check.answered = { document?.answered ?? false }
        if let local = repository as? LocalChatRepository {
            check.revision = { drafts in
                await NativeDocumentRevision.verifiedDraft(drafts, in: local, turn: turn)
            }
        }
        return check
    }

    func settleCompanionChange(_ line: String?, turn: NativeConversationTurn) {
        guard turnOwned(turn), let execution = turnExecutions[turn.id], line != nil || execution.settlesTo != nil,
              let location = turnLocation(turn) else { return }
        execution.settlesTo = line
        if line != nil { conversations[location.conversation].messages[location.reply].text = "" }
        var saved = conversations[location.conversation].messages[location.reply]
        if let line { saved.text = line }
        scheduleTurnCheckpoint(turn, message: saved, ordinal: location.reply)
        companionChangeSettled?(turn, line)
    }

    var previewAuthorizer: NativeRequestAuthorizer? {
        guard let nativeTransport, let nativeConfig else { return nil }
        return turnAuthorizer(transport: nativeTransport, model: nativeConfig.model)
    }

    func baseTurnEnabledToolIDs(for turn: NativeConversationTurn, supportsTools: Bool, grantsAvailable: Bool,
                                profileTool: Bool) -> Set<String> {
        let (authority, consented) = turnToolAuthority(for: turn)
        var enabledToolIDs = supportsTools
            ? NativeScheduleTools.turnEnabledIDs(snapshot: turn.enabledToolIDs, consented: consented, authority: authority,
                                                 hasEngine: nativeTaskEngine.base != nil, hasRepository: nativeTaskRepository != nil,
                                                 hasStore: nativeScheduleStore != nil) : []
        enabledToolIDs.remove(NativeWebTools.researchToolID)
        if turn.mode == .continuous { enabledToolIDs.remove(NativeWebTools.searchToolID) }
        let folderConsented = nativeEnabledToolIDs.contains(NativeFolderTools.toolID)
        let commandsConsented = nativeEnabledToolIDs.contains(NativeCommandTools.toolID)
        if !(supportsTools && folderConsented && grantsAvailable && turn.mode != .continuous) {
            enabledToolIDs.remove(NativeFolderTools.toolID)
        }
        if !(supportsTools && commandsConsented && grantsAvailable && turn.mode != .continuous) {
            enabledToolIDs.remove(NativeCommandTools.toolID)
        }
        if profileTool && supportsTools { enabledToolIDs.insert(NativeCompanionProfileTools.toolID) }
        if isCompanionThread(turn.conversationID) { enabledToolIDs.formIntersection(NativeCompanionRouting.foregroundIDs) }
        return enabledToolIDs
    }

    func performTurn(_ turn: NativeConversationTurn) {
        guard let repository, let nativeTransport, let nativeConfig,
              let location = turnLocation(turn), turnOwned(turn) else { return }
        let id = turn.conversationID
        let user = location.user.map { conversations[location.conversation].messages[$0] }
        let text = user?.text ?? ""
        let records = user?.attachments ?? []
        let routeNote = user?.routeNote
        parameterRejection = nil
        setTurnStatus("Thinking…", turn: turn)
        generating = true
        let typed = typedWords(for: turn)
        let turnGrants = grants(for: id)
        let checkTimeout = instructionCheckTimeout
        forgetMessageNotRead(turn.assistantMessageID)
        let timing = chatTiming ?? (chatComparison.route == .standard ? nil : NativeChatTiming(throughWorker: true))
        let authorizer = turnAuthorizer(transport: nativeTransport, model: nativeConfig.model, answer: turn.assistantMessageID, timing: timing)
        let trusted = turn.companionEvent == nil ? NativeTrustedRequest.typed(typed, messageID: turn.userMessageID, conversationID: id) : nil
        let restrictions = trusted.map { NativeRestrictionCheck(authorizer: authorizer, messageID: $0.messageID, text: $0.text, cache: requestRestrictionCache) }
        let capture = composerSentTurns.removeValue(forKey: turn.id)
        let firstTyped = turn.claims == 1
        let typedHere = CompanionTalkTools.typed(turn, typed, captured: capture != nil)
        let askFirst = NativeAskFirstMark()
        let spokenHeld = NativeSpokenAskHeld()
        let documentHeld = NativeDocumentAnswerHeld()
        let rememberedHeld = NativeRememberedHeld()
        let profileGate = NativeCompanionProfileGate(typedHere: typedHere,
                                                     said: typed.said, earlier: companionTalkEarlier(turn), authorizer: authorizer)
        let built = turnToolRegistry(for: turn, typed: typed, grantsAvailable: !turnGrants.isEmpty,
                                     includeTasks: turnOwned(turn), prepareTasks: true, restrictions: restrictions,
                                     profileGate: profileGate)
        var turnRegistry = built.registry
        let profileTool = built.profileTool
        let talkSetup = companionTalkSetup(for: turn, supportsTools: ModelCapabilityCatalog.resolve(model: nativeConfig.model, overrides: nativeCapabilityOverrides).profile.supportsTools,
                                           typed: typed, capture: capture, authorizer: authorizer, timeout: checkTimeout)
        let talk = talkSetup?.control
        let update = chatProgressUpdate(turn)
        let actions = talk?.entries.flatMap { entry in entry.confirmedProgress.map { entry.what + ": " + $0 } } ?? update?.actions ?? []
        if let talkSetup { turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + talkSetup.tools) }
        let lookBack = lookBackTool(for: turn)
        if let lookBack { turnRegistry = NativeToolRegistry(definitions: turnRegistry.definitions + [lookBack]) }
        let contextBase = nativeConfig.baseURL
        let contextModel = nativeConfig.model
        let contextCeiling = nativeConfig.options.contextCeiling
        let spokenRules = nativeRuleSource
        let toolLoop = NativeToolLoop(
            transport: nativeTransport, registry: turnRegistry,
            authorize: { [weak self] in
                guard let self else { return false }
                return await self.turnMemoryIsCurrent(turn)
            },
            willExecute: { [weak self, turnRegistry] activity in
                guard let self else { return false }
                let changes = turnRegistry.definitions.first { $0.id == activity.toolID && $0.name == activity.name }
                    .map(NativeToolTurnRecord.makesChange) ?? true
                return await self.prepareTurnDispatch(activity, turn: turn, changes: changes)
            },
            confirm: { [weak self, turnRegistry] activity in
                guard let self else { return false }
                let subject = ChatStore.cardSubject(for: activity, definitions: turnRegistry.definitions,
                                                    spoken: spokenRules.resolver(for: turn.conversationID, requestText: ""), asks: askFirst.isSet)
                await self.noteRuleOfferWhy(activity, turn: turn, definitions: turnRegistry.definitions, typed: typed)
                var start: NativeDocumentHoldStart?
                if subject?.action == .documents { start = await self.documentStart(activity, turn: turn, said: typed.said, restrictions: restrictions) }
                return await self.awaitTurnConfirmation(activity, turn: turn, subject: subject, start: start)
            },
            authorizer: authorizer, request: trusted, restrictions: restrictions,
            effects: chatEffectHook(for: turn, definitions: turnRegistry.definitions, typed: typed, askFirst: askFirst, portable: true),
            window: { await NativeModelContext.window(base: contextBase, model: contextModel, ceiling: contextCeiling,
                                                       profile: nativeConfig.contextProfileID, configured: nativeConfig.configuredWindow) },
            outputTokens: NativeTaskConfiguration.outputLimit(nativeConfig.options),
            promise: replyClaimCheck(turn, said: text, transport: nativeTransport, model: nativeConfig.model, spoken: spokenHeld, document: documentHeld,
                                    remembered: rememberedHeld, progress: actions, timing: timing, portable: true),
            systemAccess: { [weak self] toolID, access in await self?.requestSystemAccess(for: toolID, access) })
            .inCompanionThread(isCompanionThread(turn.conversationID))
            .askingFirst(askFirst)
            .compactingAt(compactPoint)
        let capabilityProfile = ModelCapabilityCatalog.resolve(
            model: nativeConfig.model, overrides: nativeCapabilityOverrides).profile
        var enabledToolIDs = baseTurnEnabledToolIDs(for: turn, supportsTools: capabilityProfile.supportsTools,
                                                     grantsAvailable: !turnGrants.isEmpty, profileTool: profileTool != nil)
        if talk != nil { enabledToolIDs.insert(CompanionTalkTools.toolID) }
        if lookBack != nil && capabilityProfile.supportsTools { enabledToolIDs.insert(NativeChatLookBack.toolID) }
        if turn.companionEvent != nil || turn.sharedWindowID != nil { enabledToolIDs = [] }
        let grantNote = NativeFolderTools.turnGrantNote(enabledIDs: enabledToolIDs, grants: turnGrants, typed: typed.said)
        let bridgeConfig = effectiveBridgeConfig
        let bridgeTransportFactory = visionBridgeTransportFactory
        var memorySettings = turn.memorySettings
        if !nativeMemorySettings.enabled { memorySettings.enabled = false }
        let memoryService = nativeMemoryService
        let scopes = ResolvedPromptScopes(persona: turn.persona, userScope: turn.userScope, instructions: turn.instructions)
        let persona = scopes.persona
        let ownerName = nativeOwnerName
        let companionThread = isCompanionThread(id)
        let assistantName = companionThread ? companionName : nil
        let accessNotes = systemAccessNotes(turnRegistry, enabledIDs: enabledToolIDs)
        lastRequestTrace = NativeRequestTrace.make(
            model: nativeConfig.model, streaming: nativeConfig.streaming,
            options: nativeConfig.options, timestamp: Date())
        let checkRevision = chatRevision
        turnExecutions[turn.id]?.task = Task {
            let revisionKey = turn.userMessageID.uuidString
            let revisionTarget = artifactRevisionTarget(messageID: revisionKey)
            if revisionTarget != nil {
                carryArtifactRevisionTarget(from: revisionKey, to: turn.assistantMessageID.uuidString)
            }
            let revisionNote = revisionTarget.flatMap { artifactRevisionNote(target: $0) }
            defer {
                turnNotes[turn.attempt ?? turn.id] = nil
                turnPassages[turn.attempt ?? turn.id] = nil
                turnMemorySelections[turn.attempt ?? turn.id] = nil
                finishTurnExecution(turn)
            }
            var lastCheckpoint = Date.distantPast
            var partialAnswer = false
            do {
                let adapter = try await hostChat(turn, input: text)
                try await ensureTurnCurrent(turn)
                if let trusted, turn.mode == .chat, turn.workflow == nil, turn.sharedWindowID == nil,
                   let request = NativePrivateSiteTool.request(trusted) {
                    let answer = try await privateSiteReply(request, turn: turn)
                    try await ensureTurnCurrent(turn)
                    guard let location = turnLocation(turn) else { throw CancellationError() }
                    setTurnStatus(nil, turn: turn)
                    conversations[location.conversation].messages[location.reply].text = answer
                    conversations[location.conversation].messages[location.reply].state = .complete
                    conversations[location.conversation].updatedAt = Date()
                    let reply = conversations[location.conversation].messages[location.reply]
                    let updated = conversations[location.conversation].updatedAt
                    await awaitTurnCheckpoint(turn)
                    try await finishTurnOffMain(turn, state: .complete, message: reply, ordinal: location.reply, updatedAt: updated)
                    return
                }
                let workflow = try turn.workflow.map { link in
                    guard let local = repository as? LocalChatRepository else { throw WorkflowProblem.missing }
                    return try local.workflow(link).draft.guidance
                } ?? ""
                let attachmentStore = self.attachmentStore
                let imageLoader: (MessageAttachment) -> String? = {
                    attachmentStore.requestDataURL(for: $0)
                }
                if routeNote?.route == .bridged {
                    guard let bridgeConfig else {
                        throw BridgeTurnFailure(
                            message: "The vision bridge is no longer configured. Your message and attachment are saved; nothing was sent.")
                    }
                    setTurnStatus("Describing the attachment…", turn: turn)
                    let bridge = VisionBridge(
                        config: bridgeConfig,
                        transport: bridgeTransportFactory.map { $0(bridgeConfig) })
                    var descriptions: [(name: String, text: String)] = []
                    do {
                        for record in records where record.isImage {
                            try await ensureTurnCurrent(turn)
                            guard turn.profile == turnProfile(for: routeNote), self.effectiveBridgeConfig == bridgeConfig else {
                                throw BridgeTurnFailure(message: "The image destination changed. Review the message and send it again.")
                            }
                            guard let dataURL = attachmentStore.requestDataURL(for: record) else {
                                throw VisionBridgeError.emptyDescription(record.name)
                            }
                            descriptions.append(
                                (record.name, try await bridge.describe(name: record.name, dataURL: dataURL)))
                        }
                    } catch {
                        throw BridgeTurnFailure(
                            message: "The vision bridge couldn't describe the attachment: \(error.localizedDescription). Your message and attachment are saved locally; nothing was sent to the model.")
                    }
                    let disclosure = VisionBridgeDisclosure.block(
                        descriptions: descriptions, bridgeModel: bridgeConfig.model)
                    try await ensureTurnCurrent(turn)
                    if let location = turnLocation(turn), let userIndex = location.user {
                        let i = location.conversation
                        conversations[i].messages[userIndex].routeNote = MessageRouteNote(
                            route: .bridged, bridgeModel: bridgeConfig.model, disclosure: disclosure)
                        try? repository.saveMessage(
                            conversations[i].messages[userIndex], conversationID: id, ordinal: userIndex)
                    }
                    setTurnStatus("Thinking…", turn: turn)
                }
                await settleChatWindow(nativeConfig, transport: nativeTransport)
                try await ensureTurnCurrent(turn)
                var turnMessages = turn.history.map(\.message)
                if let location = turnLocation(turn), let userIndex = location.user, let current = turnMessages.firstIndex(where: { $0.id == turn.userMessageID }) {
                    turnMessages[current].routeNote = conversations[location.conversation].messages[userIndex].routeNote
                    turnMessages = NativeWeatherHistory.restoring(turnMessages, from: conversations[location.conversation].messages[..<userIndex])
                }
                turnMessages = NativeInterruptedHistory.settled(turnMessages, history: turn.history) { [nativeTaskReferences] reply, interrupted in
                    NativeInterruptedHistory.started(by: reply, in: nativeTaskReferences, interrupted: interrupted)
                }
                let directlyBefore = turnLocation(turn).flatMap { location in
                    location.user.flatMap { $0 > 0 ? conversations[location.conversation].messages[$0 - 1].id : nil }
                }
                let interruptedReply = NativeInterruptedHistory.note(
                    turn.history, current: turn.userMessageID, messages: turnMessages, directlyAfter: .some(directlyBefore))
                var preferenceOutcome = turn.sharedWindowID != nil ? NativePreferenceCaptureOutcome.none : await capturePreference(for: turn, text: text, transport: nativeTransport, model: nativeConfig.model)
                if typedHere, capturesPreferences, isCompanionThread(turn.conversationID) {
                    preferenceOutcome = try await NativeSpokenAskCheck.confirmed(preferenceOutcome, said: typed.said,
                                                                                 earlier: companionTalkEarlier(turn), authorizer: authorizer)
                }
                let spokenAskNote = settleSpokenAsk(preferenceOutcome, turn: turn, text: text, typedHere: typedHere, unread: askFirst, held: spokenHeld)
                let documentAnswer = turn.sharedWindowID == nil ? await recalledDocumentAnswer(turn: turn, typedHere: CompanionTalkTools.typed(turn, typed, captured: firstTyped),
                                                                  said: typed.said, authorizer: authorizer) : nil
                documentHeld.hold(documentAnswer)
                let previousReply = NativeDocumentQuestionNote.beside(documentAnswer, previousReply: interruptedReply, directlyBefore: directlyBefore)
                let answerToolIDs = documentAnswer == nil ? enabledToolIDs : enabledToolIDs.subtracting([NativeTaskTools.toolID])
                let offeredTools = turnRegistry.active(enabledIDs: answerToolIDs)
                try await ensureTurnCurrent(turn)
                var selectedMemories: [NativeMemoryRanked] = []
                let retrieval = await retrieveApprovedMemory(text, history: turn.history.filter { $0.id != turn.userMessageID },
                                                             previous: askedBefore(turn.userMessageID, conversationID: id),
                                                             settings: memorySettings, service: memoryService,
                                                             projectID: projectForConversation(id)?.id)
                selectedMemories = retrieval.selected
                if let trace = retrieval.trace { memoryRetrievalTraces[id] = trace }
                let passageMemoryEnabled = memorySettings.enabled
                let groundingAssembly = await filePassages(text, turn: turn, memoryEnabled: passageMemoryEnabled)
                try await ensureTurnCurrent(turn)
                turnPassages[turn.attempt ?? turn.id] = groundingAssembly
                if !nativeMemorySettings.enabled {
                    selectedMemories = []
                } else if let local = repository as? LocalChatRepository {
                    do { selectedMemories = try local.eligibleMemory(selectedMemories, bankScope: nativeMemorySettings.bankScope, sensitive: nativeMemorySettings.sensitiveHandling) }
                    catch {
                        selectedMemories = []
                        memoryServiceState = .retrievalUnavailable("Saved memory could not be checked before sending.")
                    }
                }
                if var finalTrace = memoryRetrievalTraces[id] {
                    finalTrace.injected = selectedMemories.enumerated().map { index, item in
                        NativeMemoryTraceEntry(id: item.record.id, title: item.record.title, source: "injected", rank: index + 1, score: item.score)
                    }
                    memoryRetrievalTraces[id] = finalTrace
                }
                let admittedMemories = selectedMemories
                if let transform = nativeMemorySelectionTransform { selectedMemories = transform(selectedMemories) }
                let priorMessages = turnLocation(turn).map { Array(conversations[$0.conversation].messages.prefix($0.user ?? $0.reply)) } ?? []
                let priorCitations = NativeMemoryCitation.history(priorMessages)
                rememberedHeld.hold(memorySettings.enabled && recallsMemory
                    ? NativeCompanionClaim.citedEarlier(priorMessages, records: memoryRecords)
                        + NativeCompanionClaim.rememberedLines(selectedMemories) : [])
                var contracts = NativePresentationContract.chatDefaults
                if offeredTools.contains(where: { NativeWebTools.researchCapableIDs.contains($0.id) }) {
                    contracts.insert(.citations)
                }
                if groundingAssembly != nil || !selectedMemories.isEmpty { contracts.insert(.citations) }
                try await ensureTurnCurrent(turn)
                if let location = turnLocation(turn) {
                    conversations[location.conversation].messages[location.reply].sources =
                        (groundingAssembly?.sources ?? []) + NativeMemoryCitation.sources(selectedMemories)
                }
                let preferences = activePreferenceStatements()
                let preferenceNote = spokenAskNote ?? currentPreferenceNote(preferenceOutcome, turn: turn)
                var projectNotes = ""
                if let project = turn.noteProjectID, let local = repository as? LocalChatRepository {
                    let notes = try await Task.detached { try local.noteContext(id) }.value
                    try await ensureTurnCurrent(turn)
                    if !notes.isEmpty && notes.allSatisfy({ $0.project == project }) {
                        turnNotes[turn.attempt ?? turn.id] = notes
                        projectNotes = ProjectNote.context(notes)
                    }
                }
                let contextInput = NativeContextInput(
                    persona: persona, userScope: scopes.userScope, preferences: preferences,
                    conversationInstructions: scopes.instructions, projectName: turn.projectName,
                    timestamp: nativePromptNow(), timeZone: .current,
                    ownerName: ownerName, assistantName: assistantName, companionThread: companionThread, memories: selectedMemories,
                    knowledgeGrounding: projectNotes, capabilities: capabilityProfile, tools: offeredTools,
                    contracts: contracts,
                    unavailableNotes: (NativeImageTools.resolvedBase() == nil ? [NativeImageTools.unavailableNote] : [])
                        + (NativeWebSearch.resolvedBase() == nil ? [NativeWebSearch.unavailableNote] : [])
                        + accessNotes
                        + NativeFolderTools.accessNotes(enabledIDs: enabledNativeToolIDs, grants: turnGrants, companionThread: companionThread,
                                                        inProject: projectForConversation(id) != nil,
                                                        projectFolders: companionThread && !allProjectFolders.isEmpty),
                    assistantProfile: turnDotContext(turn),
                    companionReach: companionThread ? companionReach(said: typed.said) : nil)
                turnMessages = companionRequestMessages(turnMessages, turn: turn)
                let otherWorkRule = NativeSystemPrompt.otherWorkRule(talking: talk != nil)
                let companionInstruction = companionProfileInstruction(for: turn)
                let talkSection = talk?.section ?? update?.section
                let eventInstruction = turn.companionEvent?.instruction
                let waitingNote = waitingCheckInNote(conversationID: id)
                let composeSystem: @Sendable (String?, [String], String) -> String = { rules, preferences, passages in
                    var input = contextInput
                    input.filePassages = passages
                    input.rules = rules
                    input.preferences = preferences
                    return NativeSystemPrompt.compose(
                        assembled: NativeContextAssembler.assemble(input), companionInstruction: companionInstruction,
                        talkSection: talkSection, grantNote: grantNote, revisionNote: revisionNote, preferenceNote: preferenceNote,
                        otherWorkRule: otherWorkRule, companionEventInstruction: eventInstruction, waitingNote: waitingNote) + workflow
                }
                let ruleSource = nativeRuleSource
                let readRules: @Sendable () throws -> String? = { try NativeRulePrompt.section(ruleSource, conversationID: id) }
                let preferenceStore = nativePreferenceStore
                let stepPreferences = NativeStepPreferences(opening: preferences) {
                    guard let preferenceStore else { return preferences }
                    return try preferenceStore.active().map(\.statement)
                }
                let openingRules: String?
                do { openingRules = try readRules() } catch { throw NativeChatClient.ClientError.server(NativeRulePrompt.unavailableMessage) }
                let systemPrompt = composeSystem(openingRules, preferences, groundingAssembly?.block ?? "")
                let required = waitingRuleSources(id).intersection(turnMessages.map(\.id))
                let ruledLoop = toolLoop.comparing(adapter, timing: timing).preserving(required) { [weak self] missing in
                    await self?.reportHistoryFit(missing, turn: turn)
                }.refreshing { [weak self] in
                    guard let self else { throw CancellationError() }
                    let passages = try await self.currentPassageBlock(text, turn: turn, memoryEnabled: passageMemoryEnabled)
                    let rules = try readRules()
                    return (composeSystem(rules, stepPreferences.next(), passages), rules?.utf8.count ?? 0)
                }.besideRequest { stepPreferences.latest }.placed(chatRulePlaces(for: id)).compacting { [weak self] history, measure in
                    try await self?.compactBeforeSend(turn: turn, history: history, beside: previousReply, measure: measure)
                }.recalling { [weak self] in
                    await self?.recalledExcerpts(for: turn)
                }.measuring { [weak self] budget in
                    Task { @MainActor in self?.noteChatBudget(budget, conversationID: id) }
                }
                let contextCeiling = nativeConfig.options.contextCeiling
                let documents = (try? (repository as? LocalChatRepository)?.savedDocuments(in: id, messages: turnMessages, event: turn.companionEvent)) ?? [:]
                compactionContexts[turn.id] = NativeChatCompactionContext(messages: turnMessages) { messages in
                    NativeChatHistoryBuilder.build(messages: messages, systemPrompt: "", imageLoader: imageLoader,
                                                   capabilities: capabilityProfile, contextCeiling: contextCeiling, trackingHistory: true,
                                                   documents: documents, priorCitations: priorCitations)
                }
                defer { compactionContexts[turn.id] = nil }
                let summarized = summarizedRequest(turnMessages, conversationID: id)
                let built = NativeChatHistoryBuilder.build(
                    messages: summarized.messages, systemPrompt: systemPrompt,
                    imageLoader: imageLoader, capabilities: capabilityProfile,
                    contextCeiling: nativeConfig.options.contextCeiling, trackingHistory: true, documents: documents, priorCitations: priorCitations)
                var history = NativeInterruptedHistory.beside(
                    summarized.summary.map { NativeChatCompactor.inserting($0, into: built, anchor: summarized.summarySource) } ?? built, note: previousReply)
                if turn.companionEvent?.isOpening == true && !history.contains(where: { $0.role == "user" }) {
                    history.append(NativeCompanionEvent.openingCue)
                }
                turnMemorySelections[turn.attempt ?? turn.id] = admittedMemories
                let outputRules = nativePreferenceStore?.outputRules() ?? NativeOutputRules()
                turnExecutions[turn.id]?.corrects = !outputRules.isEmpty
                var transientRetries = 0
                var streamedAny = false
                var pendingCanvas = NativeCanvasReply()
                while true {
                    if documentAnswer?.canvasSaveFailed == true {
                        try await ensureTurnCurrent(turn)
                        guard let location = turnLocation(turn) else { throw CancellationError() }
                        conversations[location.conversation].messages[location.reply].text = "You approved the document, but it couldn't be saved."
                        break
                    }
                    if let sharing = turn.sharedWindowID {
                        let words = try await guideWindow(sharing, turn: turn, question: text, history: history, chat: nativeTransport,
                                                          required: required, openingRules: openingRules, readRules: readRules)
                        guard let location = turnLocation(turn) else { throw CancellationError() }
                        conversations[location.conversation].messages[location.reply].text = NativeOutputCheck.corrected(words, rules: outputRules)
                        streamedAny = true
                        break
                    }
                    do {
                        for try await snapshot in ruledLoop.stream(
                            messages: history, model: nativeConfig.model, enabledToolIDs: answerToolIDs
                        ) {
                            if !snapshot.content.isEmpty || !snapshot.activities.isEmpty { streamedAny = true }
                            try await ensureTurnCurrent(turn)
                            let settled = turnExecutions[turn.id]?.settlesTo
                            let content = settled == nil
                                ? try await canvasStream(snapshot, turn: turn, said: typed.said, authorizer: authorizer, askFirst: askFirst.isSet,
                                                         answered: documentHeld.answered, revising: revisionTarget, pending: &pendingCanvas)
                                : (snapshot.content == settled ? snapshot.content : "")
                            guard let location = turnLocation(turn) else { throw CancellationError() }
                            let i = location.conversation
                            let replyIndex = location.reply
                            partialAnswer = snapshot.isPartial
                            let retained = settled == nil ? pendingCanvas.retainedInline : nil
                            turnExecutions[turn.id]?.written = settled == nil && retained == nil ? content : nil
                            let shown = settled == nil ? NativeOutputCheck.corrected(content, rules: outputRules, final: false) : content
                            let (afterArt, arts) = Artifact.parse(shown)
                            let (clean, ask) = TandemAsk.parse(afterArt)
                            conversations[i].messages[replyIndex].toolActivities = ReplyWorkModel.stamped(
                                snapshot.activities, earlier: conversations[i].messages[replyIndex].toolActivities,
                                before: conversations[i].messages[replyIndex].text, text: clean, now: Date())
                            conversations[i].messages[replyIndex].text = retained ?? clean
                            if timing != nil, !(retained ?? clean).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                timing?.mark(.firstText)
                            }
                            conversations[i].messages[replyIndex].ask = ask
                            markAnsweredAsk(conversation: i, reply: replyIndex)
                            conversations[i].messages[replyIndex].artifacts = arts
                            for activity in snapshot.activities {
                                guard let image = NativeImageTools.attachment(from: activity),
                                      !conversations[i].messages[replyIndex].attachments.contains(where: { $0.fileName == image.fileName }) else { continue }
                                conversations[i].messages[replyIndex].attachments.append(image)
                                recordImageArtifact(image, activity: activity, conversationID: id,
                                                    messageID: conversations[i].messages[replyIndex].id.uuidString,
                                                    revising: revisionTarget)
                            }
                            let lifted = NativeResearchSources.lift(snapshot.activities)
                            if !lifted.isEmpty {
                                conversations[i].messages[replyIndex].sources =
                                    NativeMemoryCitation.merging(lifted, grounding: turnPassages[turn.attempt ?? turn.id]?.sources ?? [], memories: selectedMemories)
                            }
                            if let latest = arts.last,
                               latest.id != activeArtifact?.id || latest.content != activeArtifact?.content {
                                openArtifact(latest)
                            }
                            setTurnStatus(snapshot.activities.last(where: { $0.state == .pending && $0.toolID != CompanionTalkTools.toolID })
                                .map { "Using \($0.title)…" } ?? (turnCheckpointStalled(turn) ? Self.saveWaitingStatus : nil), turn: turn)
                            if Date().timeIntervalSince(lastCheckpoint) >= 0.25 || settled != nil {
                                var saved = conversations[i].messages[replyIndex]
                                settleWritten(&saved, turn: turn)
                                if let settled { saved.text = settled }
                                scheduleTurnCheckpoint(turn, message: saved, ordinal: replyIndex)
                                recordCanvasArtifacts(arts, conversationID: id,
                                                      messageID: conversations[i].messages[replyIndex].id.uuidString,
                                                      sources: conversations[i].messages[replyIndex].sources,
                                                      revising: revisionTarget)
                                lastCheckpoint = Date()
                            }
                        }
                        break
                    } catch {
                        guard transientRetries == 0, !streamedAny, !(error is CancellationError),
                              NativeTransientFailure.isTransient(error) else { throw error }
                        transientRetries += 1
                        try await ensureTurnCurrent(turn)
                        setTurnStatus(NativeTransientFailure.retryingStatus, turn: turn)
                        try await Task.sleep(for: .seconds(NativeTransientFailure.retryPauseSeconds))
                        try await ensureTurnCurrent(turn)
                    }
                }
                try Task.checkCancellation()
                try await ensureTurnCurrent(turn)
                if turn.sharedWindowID == nil, !partialAnswer, turnExecutions[turn.id]?.settlesTo == nil {
                    try await finishCanvas(pendingCanvas, turn: turn, said: typed.said, askFirst: askFirst.isSet,
                                           answered: documentHeld.answered, revising: revisionTarget)
                }
                setTurnStatus(nil, turn: turn)
                if let location = turnLocation(turn) {
                    settleWritten(&conversations[location.conversation].messages[location.reply], turn: turn)
                    markAnsweredAsk(conversation: location.conversation, reply: location.reply)
                    followArtifact(conversations[location.conversation].messages[location.reply])
                    conversations[location.conversation].messages[location.reply].state = partialAnswer ? .interrupted : .complete
                    conversations[location.conversation].messages[location.reply].failure = partialAnswer ? ReplyStatus.unfinished : nil
                    conversations[location.conversation].updatedAt = Date()
                    let finalMessage = conversations[location.conversation].messages[location.reply]
                    let completedAt = conversations[location.conversation].updatedAt
                    await awaitTurnCheckpoint(turn)
                    try await finishTurnOffMain(turn, state: partialAnswer ? .interrupted : .complete,
                        message: finalMessage, ordinal: location.reply, updatedAt: completedAt)
                    guard let settled = turnLocation(turn) else { throw CancellationError() }
                    if !partialAnswer {
                        if !finalMessage.text.isEmpty { timing?.mark(.firstText) }
                        timing?.mark(.stable)
                    }
                    if checkRevision == chatRevision, nativeConfig == self.nativeConfig, turn.companionEvent == nil {
                        chatCheck = .outcome(streamed: streamedAny, text: finalMessage.text, partial: partialAnswer)
                    }
                    let i = settled.conversation
                    let replyIndex = settled.reply
                    recordCanvasArtifacts(conversations[i].messages[replyIndex].artifacts, conversationID: id,
                                          messageID: conversations[i].messages[replyIndex].id.uuidString,
                                          sources: conversations[i].messages[replyIndex].sources,
                                          revising: revisionTarget)
                    if !partialAnswer, revisionTarget != nil { clearArtifactRevisionTarget(messageID: revisionKey) }
                    if !partialAnswer, conversations[i].messages[replyIndex].id
                        == conversations[i].messages.first(where: { $0.role == .assistant })?.id {
                        generateTitleIfNeeded(conversationID: id)
                    }
                    if turn.sharedWindowID == nil, repository is any NativeMemoryRepository, let userIndex = settled.user {
                        let completedAssistant = conversations[i].messages[replyIndex]
                        let conversationExcluded = conversations[i].memoryExcluded
                        let sourceDate = conversations[i].messages.indices.contains(userIndex)
                            ? conversations[i].messages[userIndex].createdAt : Date()
                        Task {
                            await self.learnFromCompletedTurn(
                                user: text, assistant: completedAssistant,
                                source: NativeMemoryTurnSource(conversationID: id, messageID: turn.userMessageID.uuidString, date: sourceDate),
                                turnKey: id + "|" + turn.userMessageID.uuidString,
                                conversationExcluded: conversationExcluded)
                        }
                    }
                }
            } catch {
                guard await turnCurrency(turn) == .current else { return }
                setTurnStatus(nil, turn: turn)
                if checkRevision == chatRevision, nativeConfig == self.nativeConfig, turn.companionEvent == nil,
                   !Task.isCancelled, let result = SetupReadiness.Chat.failure(error) {
                    chatCheck = result
                }
                if let rejection = ModelParameterRejectionClassifier.classify(
                    error: error, options: nativeConfig.options) {
                    parameterRejection = NativeParameterRejectionPrompt(
                        rejection: rejection, model: nativeConfig.model,
                        detail: error.localizedDescription, conversationID: id)
                }
                if let location = turnLocation(turn) {
                    let i = location.conversation
                    let replyIndex = location.reply
                    let userIndex = location.user
                    settleWritten(&conversations[i].messages[replyIndex], turn: turn)
                    followArtifact(conversations[i].messages[replyIndex])
                    if let settled = turnExecutions[turn.id]?.settlesTo { conversations[i].messages[replyIndex].text = settled }
                    conversations[i].messages[replyIndex].state = .interrupted
                    if !partialAnswer, let user { restoreContextDraft(turn, user: user, error: error) }
                    if let link = turn.workflow, (try? (repository as? LocalChatRepository)?.workflow(link)) == nil {
                        conversations[i].messages[replyIndex].failure = WorkflowProblem.changed.localizedDescription
                    } else {
                        conversations[i].messages[replyIndex].failure = error is CancellationError
                            ? ReplyStatus.stoppedBeforeStep(toolTurnedOff: turnExecutions[turn.id]?.toolTurnedOff == true)
                            : ReplyStatus.failed(error)
                    }
                    conversations[i].updatedAt = Date()
                    try? turnRepository?.finishTurn(turn.id, attempt: turn.attempt, state: .interrupted,
                        message: conversations[i].messages[replyIndex], ordinal: replyIndex)
                    try? repository.saveConversation(conversations[i])
                    recordCanvasArtifacts(conversations[i].messages[replyIndex].artifacts, conversationID: id,
                                          messageID: conversations[i].messages[replyIndex].id.uuidString,
                                          sources: conversations[i].messages[replyIndex].sources,
                                          revising: revisionTarget)
                }
            }
        }
    }

}

enum NativeMemorySourceState: Equatable, Sendable {
    case ok
    case edited
    case deleted
    case excluded

    var message: String {
        switch self {
        case .ok: ""
        case .edited: "This message changed after Tandem remembered it."
        case .deleted: "The source message was deleted, so Tandem opened the conversation instead."
        case .excluded: "This conversation is excluded from memory suggestions."
        }
    }
}

enum NativeMemorySourceSnapshot: Equatable, Sendable {
    case untracked
    case missing
    case text(String)
}

struct NativeMemorySourceNotice: Equatable, Sendable {
    let conversationID: String
    let state: NativeMemorySourceState
    let message: String
}

enum NativeMemorySourceConsentError: Error, LocalizedError {
    case sourceChanged

    var errorDescription: String? {
        "The message this suggestion came from changed or was removed. Dismiss it and review the conversation again."
    }
}
