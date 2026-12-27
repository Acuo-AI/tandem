import Foundation
import Combine

extension ChatStore {
    func reloadNativeTaskReferences() {
        let loaded = try? nativeTaskRepository?.taskReferences(conversationID: nil)
        if nativeTaskReferences != loaded ?? [] {
            nativeTaskReferences = loaded ?? []
            reloadTaskMarks()
            if let loaded {
                companionReactions.tasks(loaded, thread: companionThreadID, initial: knownTaskReferences == nil)
            }
        }
        if let loaded {
            let known = knownTaskReferences
            knownTaskReferences = (known ?? []).union(loaded.map(\.id))
            if let known { openStartedDocument(known: known) }
        }
        refreshNativeTaskDeliveries()
        prepareCompanionRefinement()
    }

    func recheckDeliveredResults() {
        guard let local = repository as? LocalChatRepository else { return }
        let environment = companionWorkerRelay.environment(database: local.database)
        resultRecheck?.cancel()
        resultRecheck = Task { [weak self] in
            await local.recheckDeliveredResults(environment: environment)
            guard !Task.isCancelled else { return }
            self?.reloadNativeTaskReferences()
            _ = self?.reconcileDeliveredMessages()
        }
    }

    func startNativeTaskRecovery() {
        reloadNativeTaskReferences()
        if nativeTaskTracker == nil, let repository = nativeTaskRepository as? any NativeTaskProjectionRepository,
           let service = nativeTaskService {
            let engine = nativeTaskEngine
            nativeTaskTracker = NativeTaskTracker(repository: repository, client: nativeTaskTrackingClient,
                service: service, transport: nativeTaskLocalEngine?.transport ?? .live,
                configuredBase: { engine.base }, refreshWindow: { [nativeTaskConfiguration] profile in
                    await nativeTaskConfiguration?.refreshWindow(profile)
                }, onUpdate: { [weak self] updates in
                    self?.applyNativeTaskUpdates(updates)
                })
        }
        if let engine = nativeTaskLocalEngine {
            companionWorkerRelay.attach(self)
            recheckDeliveredResults()
            resultConnections = nativeMCP?.$servers
                .map { servers in servers.filter(\.connected).map(\.generation) }
                .removeDuplicates()
                .dropFirst()
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.recheckDeliveredResults() }
                }
            Task { try? await engine.start() }
        }
        if nativeTaskTrackingLoop == nil, let tracker = nativeTaskTracker {
            nativeTaskTrackingLoop = Task { [weak self] in
                while !Task.isCancelled {
                    await tracker.tick()
                    guard self != nil else { await tracker.stop(); return }
                    do { try await Task.sleep(for: .milliseconds(1000 / NativeTaskTracker.ticksPerSecond)) } catch { await tracker.stop(); return }
                }
            }
        }
        if nativeTaskRecoveryLoop == nil, let service = nativeTaskService {
            nativeTaskRecoveryLoop = Task { [weak self] in
                while !Task.isCancelled {
                    await service.recoverPending()
                    guard let self else { return }
                    self.reloadNativeTaskReferences()
                    await self.startSettledChanges()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
        }
        if nativeTaskGenerationLoop == nil, let broker = nativeTaskBroker {
            nativeTaskGenerationLoop = Task {
                while !Task.isCancelled {
                    await broker.poll()
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
            }
        }
    }

    func applyNativeTaskUpdates(_ incoming: [NativeTaskMessageUpdate]) {
        let updates = TasksMarksStore.withoutRemoved(incoming, removed: taskRowsCache.marks.removed)
        var changed = deliverNativeTaskMessages(updates)
        for update in updates {
            for mirror in update.mirrors {
                let holder = conversations.firstIndex { $0.id == update.conversationID && $0.messages.contains { $0.id == mirror } }
                    ?? conversations.firstIndex { $0.messages.contains { $0.id == mirror } }
                guard let conversation = holder,
                      let index = conversations[conversation].messages.firstIndex(where: { $0.id == mirror }) else { continue }
                let own = update.referenceID.map { "task:" + $0.uuidString }
                let cards = update.blocks.filter { block in
                    if case .taskCard = block { return update.copiesShowCard || block.id != own }
                    if case .artifact = block { return true }
                    return false
                }
                var blocks = conversations[conversation].messages[index].displayBlocks
                if let own, !cards.contains(where: { $0.id == own }) {
                    blocks.removeAll { $0.id == own }
                }
                for card in cards {
                    if let existing = blocks.firstIndex(where: { $0.id == card.id }) { blocks[existing] = card } else { blocks.append(card) }
                }
                if blocks != conversations[conversation].messages[index].displayBlocks {
                    conversations[conversation].messages[index].displayBlocks = blocks
                    changed = true
                }
            }
            guard let conversation = conversations.firstIndex(where: { $0.id == update.conversationID }),
                  let message = conversations[conversation].messages.firstIndex(where: { $0.id == update.messageID }) else { continue }
            let kept = conversations[conversation].messages[message].displayBlocks.filter { block in
                switch block {
                case .fileChange, .commandRun: return !update.blocks.contains(where: { $0.id == block.id })
                default: return false
                }
            }
            let merged = Self.keepingSavedAnswers(update.blocks + kept, current: conversations[conversation].messages[message].displayBlocks)
            guard conversations[conversation].messages[message].displayBlocks != merged else { continue }
            conversations[conversation].messages[message].displayBlocks = merged
            changed = true
        }
        if changed { reloadNativeTaskReferences() }
    }

    static func keepingSavedAnswers(_ incoming: [NativeDisplayBlock], current: [NativeDisplayBlock]) -> [NativeDisplayBlock] {
        var merged = incoming
        for block in current {
            guard case .artifact(let artifact) = block, !merged.contains(where: { $0.id == block.id }),
                  let card = merged.firstIndex(where: { $0.id == "task:" + artifact.id }),
                  case .taskCard(let presentation) = merged[card],
                  NativeTaskProjection.answerDocument(presentation) != nil else { continue }
            merged.insert(block, at: card + 1)
        }
        return merged
    }

    var connectedNativeTaskIDs: Set<String> {
        guard let base = nativeTaskEngine.base, let engine = try? NativeTaskEngineIdentity(base) else { return [] }
        return Set(nativeTaskReferences.filter { $0.engine == engine }.map { $0.id.uuidString })
    }

    nonisolated static let workStopFailed = "This couldn't be stopped. Try again."

    nonisolated static func workLine(_ line: String, id: String, failed: Set<String>) -> String {
        failed.contains(id) ? workStopFailed : line
    }

    func cancelNativeTask(_ value: String) {
        guard let id = UUID(uuidString: value) else { return }
        guard requestNativeTaskStop(id), let nativeTaskTracker else { return }
        let presses = nativeTaskStopPresses
        presses.insert(id)
        Task {
            await nativeTaskTracker.deliverCancellation(id)
            presses.remove(id)
        }
    }

    @discardableResult
    func requestNativeTaskStop(_ id: UUID) -> Bool {
        guard let repository = nativeTaskRepository, (try? repository.requestTaskCancellation(id: id)) != nil else {
            nativeTaskStopFailures.insert(id.uuidString)
            return false
        }
        nativeTaskStopFailures.remove(id.uuidString)
        if let projections = repository as? any NativeTaskProjectionRepository {
            let note = (try? projections.taskProjection(id: id))?.connectionNote
            if let update = try? projections.projectTask(id: id, snapshot: nil, cursor: 0, connectionNote: note, lease: nil, generation: nil) {
                applyNativeTaskUpdates([update])
            }
        }
        reloadNativeTaskReferences()
        return true
    }

    func retryNativeTask(_ value: String) {
        guard let id = UUID(uuidString: value), let nativeTaskTracker else { return }
        if let local = nativeTaskRepository as? LocalChatRepository, let pending = try? local.workflowContinuation(id) {
            if selectedID == pending.conversation, draft.isEmpty, attachments.isEmpty,
               let selected = workflowSelections[pending.conversation], selected.id == pending.previous.id,
               (try? local.workflow(selected.link)) != nil {
                continueWorkflow(pending, using: selected.link)
            } else {
                workflowContinuation = pending
            }
            return
        }
        Task { await nativeTaskTracker.retry(id) }
    }

    func continueWorkflow(_ pending: WorkflowContinuation, using link: WorkflowLink) {
        guard let nativeTaskTracker, link.id == pending.previous.id else { return }
        Task {
            guard await nativeTaskTracker.reopen(pending.id, workflow: link) else {
                if let local = nativeTaskRepository as? LocalChatRepository {
                    workflowContinuation = try? local.workflowContinuation(pending.id)
                }
                return
            }
            if selectedID == pending.conversation, draft.isEmpty, attachments.isEmpty, workflowSelections[pending.conversation]?.link == link {
                workflowSelections[pending.conversation] = nil
            }
        }
    }

    func answerNativeTask(_ value: String, choice: String) {
        if choice == "retry" { retryNativeTask(value); return }
        guard let id = UUID(uuidString: value), let nativeTaskTracker else { return }
        Task { await nativeTaskTracker.decide(id, choice: choice) }
    }

    func stopNativeTaskRecovery() {
        resultConnections = nil
        resultRecheck?.cancel()
        resultRecheck = nil
        nativeSchedulerLoop?.cancel()
        nativeSchedulerLoop = nil
        if let engine = nativeTaskLocalEngine { Task { await engine.stop() } }
        nativeTaskRecoveryLoop?.cancel()
        nativeTaskGenerationLoop?.cancel()
        nativeTaskTrackingLoop?.cancel()
        nativeTaskTrackingLoop = nil
        if let nativeTaskTracker { Task { await nativeTaskTracker.stop() } }
        nativeTaskRecoveryLoop = nil
        nativeTaskGenerationLoop = nil
    }
}
