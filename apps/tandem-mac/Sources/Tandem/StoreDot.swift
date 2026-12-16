import Foundation

struct CompanionConfigurationError: Equatable, Sendable {
    var lead: String

    var line: CompanionLine { .named(lead) }
    func plain(name: String?) -> String { line.plain(name: name) }
}

enum CompanionErrorCopy {
    static let loadLead = "Scheduled work for {name} is paused because its saved state couldn't be read."
    static let pauseLead = "{name} couldn't be paused. Try again."
    static let resumeLead = "{name} couldn't be resumed. Try again."
    static let saveLead = "{name} couldn't save that. Try again."
    static let threadLead = "{name}'s conversation couldn't be opened. Try again."
    static let resetLead = "{name} couldn't fully start over. Try again."
    static let all = [loadLead, pauseLead, resumeLead, saveLead, threadLead, resetLead]
}

extension ChatStore {
    var isResettingCompanion: Bool { dotResetSignals != nil || dotResetWait != nil }
    var isDotPaused: Bool { dotProfile.isPaused || !dotProfileReady || isResettingCompanion }

    func loadDotProfile() {
        if let local = repository as? LocalChatRepository {
            let store = NativeDotProfileStore(database: local.database)
            nativeDotProfileStore = store
            do {
                dotProfile = try store.load() ?? NativeDotProfile()
                dotProfileReady = true
                resolveCompanionConfigurationError(CompanionErrorCopy.loadLead)
            } catch {
                dotProfile = NativeDotProfile(setupCompleted: true)
                dotProfileReady = false
                reportCompanionConfigurationError(CompanionErrorCopy.loadLead, cause: error)
            }
        } else {
            nativeDotProfileStore = nil
            dotProfile = NativeDotProfile()
            dotProfileReady = true
        }
        dotProfileLoaded = true
    }

    func saveDotProfile(failure: String = CompanionErrorCopy.saveLead, _ mutate: (inout NativeDotProfile) -> Void) {
        var next = dotProfile
        mutate(&next)
        next.updatedAt = Date()
        do {
            try nativeDotProfileStore?.save(next)
        } catch {
            reportCompanionConfigurationError(failure, cause: error)
            return
        }
        dotProfile = next
        if !dotProfileReady {
            dotProfileReady = true
            resolveCompanionConfigurationError(CompanionErrorCopy.loadLead)
        }
        for lead in [CompanionErrorCopy.saveLead, CompanionErrorCopy.pauseLead, CompanionErrorCopy.resumeLead] {
            resolveCompanionConfigurationError(lead)
        }
    }

    func skipDotSetup() {
        saveDotProfile { $0.setupCompleted = true }
    }

    func setDotState(_ state: NativeDotState) {
        guard dotProfile.state != state || !dotProfileReady else { return }
        let now = Date()
        let resuming = (dotProfile.state == .paused || !dotProfileReady) && state == .active
        if resuming {
            skipMissedDotRuns(now: now)
        }
        saveDotProfile(failure: state == .paused ? CompanionErrorCopy.pauseLead : CompanionErrorCopy.resumeLead) {
            $0.state = state
            if resuming { $0.resumedAt = now }
        }
    }

    func skipMissedDotRuns(now: Date) {
        guard let store = nativeScheduleStore else { return }
        for var schedule in (try? store.all()) ?? [] where schedule.runsAsCompanion && schedule.enabled {
            guard let due = schedule.nextRunAt, due <= now else { continue }
            schedule.advance(after: now, from: due)
            do { try store.save(schedule) } catch {
                scheduleError = "A schedule couldn't move to its next time: \(error.localizedDescription)"
            }
        }
        reloadSchedules()
    }

    func turnConsentedToolIDs(conversationID: String, mentions: Set<String>) -> Set<String> {
        let enabled = enabledNativeToolIDs
        guard isCompanionThread(conversationID) else { return enabled.union(mentions) }
        var global = enabled
        for server in nativeMCP?.servers ?? [] {
            for tool in server.tools where nativeMCP?.authority.access.allowed(tool, scope: "focused") == true {
                global.insert(tool.id)
            }
        }
        return dotToolIDs(base: enabled.union(mentions.intersection(global)))
    }

    func turnDotContext(_ turn: NativeConversationTurn) -> String? {
        if let stored = turn.dotContext { return NativeDotContext.retired(stored) }
        guard isCompanionThread(turn.conversationID) else { return nil }
        return dotContext(for: turn.conversationID, requestText: typedWords(for: turn).said)
    }

    func memorySourceIsLive(_ source: NativeMemoryTurnSource?, generation: Int, wasCompanionThread: Bool) -> Bool {
        guard let source else { return true }
        if wasCompanionThread && generation != dotResetGeneration { return false }
        return !discardedConversationIDs.contains(source.conversationID)
    }

    func dotToolIDs(base: Set<String>) -> Set<String> {
        base
    }

    func dotContext(for conversationID: String, requestText: String) -> String? {
        guard isCompanionThread(conversationID) else { return nil }
        return NativeDotContext.render(resolver: ruleResolver(for: conversationID, requestText: requestText))
    }

    func dotRemovalSummary() -> NativeDotRemovalSummary {
        var summary = NativeDotRemovalSummary()
        summary.schedules = ((try? nativeScheduleStore?.all()) ?? schedules).filter(\.runsAsCompanion).count
        guard let threadID = companionThreadID else { return summary }
        let conversation = conversations.first { $0.id == threadID }
        summary.vault = VaultAccess.hasLocalFiles(thread: threadID)
        summary.folders = !(conversation?.grants.isEmpty ?? true)
        summary.rules = !(conversation?.rules.choices.isEmpty ?? true)
            || ruleRecords.contains { $0.scope == .conversation(threadID) && $0.status != .revoked }
        summary.messages = ((try? repository?.messages(conversationID: threadID)) ?? []).count
        if let memoryRepository = repository as? any NativeMemoryRepository {
            summary.memories = ((try? memoryRepository.allMemories()) ?? [])
                .filter { $0.status != .deleted && $0.sourceConversationID == threadID }.count
            summary.proposals = ((try? memoryRepository.pendingProposals()) ?? [])
                .filter { $0.sourceConversationID == threadID }.count
        }
        return summary
    }

    func keepCompanionArtifacts(threadID: String) throws {
        if let companionArtifactKeeper { return try companionArtifactKeeper(threadID) }
        _ = try artifactRepository?.resolveArtifacts(conversationID: threadID, choice: .keepAsCompanion)
    }

    @discardableResult
    func resetDot() -> Bool {
        guard dotResetWait == nil else { return false }
        let threadID = companionThreadID
        if let threadID {
            do {
                try keepCompanionArtifacts(threadID: threadID)
                resolveCompanionConfigurationError(CompanionErrorCopy.resetLead)
            } catch {
                reloadArtifacts()
                reportCompanionConfigurationError(CompanionErrorCopy.resetLead, cause: error)
                return false
            }
        }
        let pending: CompanionResetWork
        do {
            let owned = Set((try nativeScheduleStore?.all() ?? schedules).filter(\.runsAsCompanion).map(\.id))
            pending = try (repository as? LocalChatRepository)?.revokeCompanionWork(thread: threadID, schedules: owned) ?? CompanionResetWork()
        } catch {
            reportCompanionConfigurationError(CompanionErrorCopy.resetLead, cause: error)
            return false
        }
        dotResetGeneration += 1
        let generation = dotResetGeneration
        let turns = conversationTurns.filter { $0.conversationID == threadID }
        let running = turns.compactMap { turnExecutions[$0.id]?.task }
        for turn in turns { stopAnswer(turn.assistantMessageID) }
        for id in pending.references { cancelNativeTask(id.uuidString) }
        if pending.isEmpty && running.isEmpty && dotResetSignals == nil { return finishReset(threadID) }
        let deadline = ContinuousClock.now.advanced(by: dotResetWaitLimit)
        let drained = dotResetSignals ?? CompanionResetSignals()
        if drained.initialDraft == nil, let threadID {
            let initial = resetDraft(threadID)
            drained.initialDraft = CompanionResetDraft(initial.text, initial.images)
        }
        drained.watch(running, workers: pending.local)
        showResetWait(CompanionResetWork.stopping)
        dotResetSignals = drained
        dotResetWait = Task { [weak self] in
            guard let self else { return }
            defer { self.dotResetWait = nil }
            while !Task.isCancelled && self.dotResetGeneration == generation && self.companionThreadID == threadID {
                let stopped = await self.nativeTaskLocalEngine?.dispatcher.stopIfActive(drained.local) ?? true
                if stopped && drained.settled && pending.settled(self.repository as? LocalChatRepository) {
                    self.finishWaitingReset(threadID, signals: drained)
                    return
                }
                guard ContinuousClock.now < deadline else {
                    self.showResetWait(CompanionResetWork.waiting)
                    return
                }
                try? await Task.sleep(for: min(.milliseconds(50), ContinuousClock.now.duration(to: deadline)))
            }
        }
        return false
    }

    func finishReset(_ threadID: String?) -> Bool {
        let viewing = section
        let wasShowing = threadID != nil && selectedID == threadID && (viewing == .companion || viewing == .chat)
        suspendsTurnScheduling = true
        for schedule in ((try? nativeScheduleStore?.all()) ?? schedules) where schedule.runsAsCompanion {
            deleteSchedule(schedule.id)
        }
        if let threadID, let memoryRepository = repository as? any NativeMemoryRepository {
            let note = "Removed when the companion started over"
            for memory in (try? memoryRepository.allMemories()) ?? []
            where memory.status != .deleted && memory.sourceConversationID == threadID {
                do { try memoryRepository.deleteMemory(memory.id, note: note) } catch {
                    memoryServiceState = .failed(memoryProblem(error, "memory_remove_failed", lead: MemoryScreenCopy.couldntRemove))
                }
            }
            for proposal in (try? memoryRepository.pendingProposals()) ?? [] where proposal.sourceConversationID == threadID {
                do { try memoryRepository.decideProposal(proposal.id, status: .dismissed, note: note, memoryID: nil) } catch {
                    memoryServiceState = .failed(memoryProblem(error, "memory_dismiss_failed", lead: MemoryScreenCopy.couldntDismissSuggested))
                }
            }
        }
        discardCompanionThread()
        reloadArtifacts()
        suspendsTurnScheduling = false
        scheduleConversationTurns()
        do {
            try nativeDotProfileStore?.reset()
        } catch {
            reportCompanionConfigurationError(CompanionErrorCopy.resetLead, cause: error)
        }
        dotProfile = NativeDotProfile()
        dotProfile.needsIntroduction = true
        do {
            try nativeDotProfileStore?.save(dotProfile)
            dotProfileReady = true
            resolveCompanionConfigurationError(CompanionErrorCopy.loadLead)
        } catch { reportCompanionConfigurationError(CompanionErrorCopy.resetLead, cause: error) }
        ensureCompanionThread()
        syncRuleSource()
        reloadNativeMemory()
        if wasShowing || section == .companion {
            openCompanionThread()
        } else if selectedID == nil {
            newConversation()
            section = viewing
        }
        return true
    }
}
