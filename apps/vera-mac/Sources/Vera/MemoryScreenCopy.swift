import Foundation

enum MemoryScreenCopy {
    static let title = "Memory"
    static let recordFromEvidence = "Record from evidence"
    static let recordFromEvidenceHint = "Creates a record from a saved message for you to review"
    static let settings = "Memory settings"
    static let settingsHint = "Opens Memory settings"
    static let moreMemoryActions = "More memory actions"
    static let clearAll = "Clear all memory"

    static let useMemoryDetail = "Only what you've approved here is used in chats."
    static let searchPastChatsDetail = "Looks back over your recent chats and suggests what to remember."
    static let chatSuggestionsDetail = "Suggests memories as you chat. Nothing is remembered until you approve it."
    static let searchNow = "Search now"
    static let searchNowLabel = "Search past chats now"

    static let changePlaceholderTemplate = "Tell {name} what to change"
    static let composerLabel = "Memory change request"
    static let composerHint = "Describe what Memory should remember, correct, or forget"
    static let addSuggestion = "Add suggestion"
    static let addSuggestionHint = "Adds your request as a change for you to review"

    static let review = "Review"
    static let reviewChanges = "Review changes"
    static let reviewEntryHint = "Opens the changes waiting for you"
    static let clearApproved = "Clear approved memory"
    static let clearQuestion = "Clear all approved memory?"
    static let clearMessage = "This removes approved memory from later chat requests. Conversation history is not changed."
    static let cancel = "Cancel"
    static let search = "Search memory"
    static let project = "Project"
    static let allProjects = "All projects"
    static let filterProject = "Filter by project"
    static let notInUse = "Not in use"
    static let expanded = "Expanded"
    static let collapsed = "Collapsed"
    static let emptyLibrary = "Nothing remembered yet. Say what to remember in the box below."
    static let noMatchInProject = "Nothing remembered in this project."
    static let changedToday = "Updated today"
    static let changedYesterday = "Updated yesterday"

    static let sourceGone = "Source no longer available"
    static let workedOut = "Worked out from your records"
    static let opensDetails = "Opens details"
    static let sensitive = "Contains sensitive text"
    static let view = "View"
    static let edit = "Edit"
    static let forget = "Forget"
    static let useAgain = "Use again"
    static let upcoming = "Upcoming"
    static let upcomingHint = "Shows the planned care and its source"
    static let done = "Done"
    static let upcomingNote = "Nothing here is current yet. Tandem starts using it when the planned date arrives."
    static let openSourceMessage = "Open source message"
    static let openSourceMessageEarlier = "Open source message for this earlier version"
    static let sourceUnavailable = "Original source unavailable"
    static let forgetQuestion = "Forget this memory?"
    static let openSourceConversation = "Open source conversation"
    static let forgetMessage = "Tandem stops using this memory now and after relaunch. The source conversation stays. Delete it separately if you want it gone too."
    static let couldntRestore = "The memory couldn't be put back in use."

    static let dismiss = "Dismiss"
    static let dismissSuggestion = "Dismiss suggestion"
    static let dismissHint = "Approved memory does not change"
    static let close = "Close"
    static let closeReview = "Close review"
    static let closeReviewHint = "Closes without accepting or dismissing"
    static let affectsOne = "Affects this memory"
    static let affectsMany = "Affects these memories"
    static let before = "Before"
    static let after = "After"
    static let nothingCurrent = "Nothing current is established yet"
    static let evidenceAdded = "Evidence being added"
    static let suggestedDetails = "Suggested details"
    static let suggestedDetailsHint = "Edit the details before accepting. Each line is one detail."
    static let requestedInMemory = "Requested in Memory"
    static let approve = "Approve"
    static let acceptRecord = "Accept record"
    static let approveHint = "Applies this change to approved memory"

    static let editTitle = "Edit memory"
    static let cancelHint = "Stops editing without saving"
    static let keptUntilRemoved = "Kept until removed"
    static let changedSinceAnswer = "This memory has changed since the answer. Saving edits the current memory."
    static let name = "Name"
    static let summary = "Summary"
    static let details = "Details"
    static let detailsHint = "Each line is one detail"
    static let calculated = "Calculated from approved evidence. Use Correct to suggest a change."
    static let sourcesAndChanges = "Sources and saved changes"
    static let createdInMemory = "Created in Memory"
    static let forgetMemory = "Forget memory"
    static let forgetHint = "Asks for confirmation before Tandem stops using this memory"
    static let correct = "Correct"
    static let correctHint = "Suggests a correction for you to approve, with the current value filled in"
    static let save = "Save"
    static let saveChanges = "Save changes"
    static let current = "Current"
    static let earlierVersion = "Earlier version"
    static let usedInAnswer = "Used in this answer"
    static let superseded = "Superseded"
    static let savedInMemory = "Saved in Memory"
    static let whyUsed = "Why this was used"

    static let unavailable = "Memory isn't available"
    static let unreachable = "Memory can't be reached right now."
    static let chatStillWorks = "Chat still works."
    static let offDetail = "Memory is off, so Tandem doesn't learn or use memories. Switch on Use memory in chats to bring it back."
    static let setupDetail = "Choose a model in Memory settings so Tandem can suggest memories. The ones you approved work without it."
    static let readyDetail = "Tandem only uses memories you approved."
    static let indexingDetail = "Tandem is preparing your memories or new suggestions."
    static let pendingDetail = "Nothing changes until you accept it."
    static let maintenanceDetail = "Tandem has suggestions for tidying your memories. They only take effect when you approve them."
    static let couldntApprove = "Tandem couldn't approve that suggestion."
    static let couldntDismiss = "Tandem couldn't dismiss that suggestion."

    static let couldntDoThat = "Memory couldn't do that just now. Try again, or check Memory settings."
    static let modelNotSet = "The optional memory model is not configured."
    static let keyRejected = "The memory model rejected its saved credentials."
    static let unreadableReply = "The memory model returned a response Tandem could not review."
    static let noChangeSuggested = "No change was suggested. Try writing it as one plain fact about you."
    static let tooSlow = "The memory model timed out."
    static let skippedSecret = "Memory skipped text that looks like a credential or secret."
    static let scanIsOff = "Search past chats is off. Switch it on in Settings to look back."
    static let sourcesFailed = "Saved sources couldn't be opened."
    static let libraryCouldntOpen = "The local memory library couldn't open."
    static let couldntRemove = "A memory couldn't be removed."
    static let couldntDismissSuggested = "A suggested memory couldn't be dismissed."
    static let couldntDelete = "The memory couldn't be deleted."
    static let couldntSave = "The memory couldn't be saved."
    static let couldntClear = "The memory library couldn't be cleared."
    static let maintenanceFailed = "Memory maintenance couldn't finish."
    static let recordNotCalculated = "The result of this record could not be calculated."
    static let rerankFailed = "No rerank ran: the memory model couldn't answer."

    static let groomFailed = "Tandem couldn't remove expired memories."
    static let relatedSummary = "These memories look like the same thing."
    static let fullTitle = "Memory is full"
    static let fullSummary = "Memory is full. Remove one to make room."

    static func changesToReview(_ count: Int) -> String { count == 1 ? "1 change to review" : "\(count) changes to review" }
    static func updated(_ date: String) -> String { "Updated " + date }
    static func noMatch(_ query: String) -> String { "Nothing matches \u{201C}" + query + "\u{201D}." }
    static func viewMemory(_ title: String) -> String { "View " + title }
    static func editMemory(_ title: String) -> String { "Edit " + title }
    static func forgetMemory(_ title: String) -> String { "Forget " + title }
    static func useAgain(_ title: String) -> String { "Use " + title + " again" }
    static func changePlaceholder(name: String?) -> String { CompanionSentence.plain(changePlaceholderTemplate, name: name) }

    static func groupName(_ group: NativeMemoryGroup) -> String {
        switch group {
        case .profile: "You"
        case .topics: "Topics"
        case .areas: "Areas"
        case .people: "People"
        case .projects: "Projects"
        }
    }
    static func moreActions(_ title: String) -> String { "More actions for " + title }
    static func upcomingOn(_ date: String) -> String { "Upcoming, " + date }
    static func upcomingLabel(_ label: String) -> String { label + ", upcoming" }
    static func openSourceMessage(for text: String) -> String { "Open source message for " + text }
    static func openSourceConversation(for text: String) -> String { "Open source conversation for " + text }
    static func dismissSuggestion(_ title: String) -> String { dismissSuggestion + " " + title }
    static func reviewSuggestion(_ title: String) -> String { "Review suggestion " + title }
    static func takesEffect(_ date: String) -> String { "Takes effect on " + date }
    static func expiresOn(_ date: String) -> String { "Expires on " + date }
    static func expiredOn(_ date: String) -> String { "Expired on " + date }
    static func fromProject(_ name: String) -> String { "From the \(name) project" }
    static func supersededOn(_ date: String) -> String { "Superseded on " + date }

    static func waitingUntilBack(_ count: Int) -> String {
        count == 1 ? "\(unreachable) 1 suggestion is waiting until it's back."
            : "\(unreachable) \(count) suggestions are waiting until it's back."
    }

    static func groomWouldRemove(_ count: Int) -> String {
        "\(count) expired \(count == 1 ? "memory" : "memories") would be removed"
    }

    static func groomDismissed(_ count: Int) -> String {
        "Dismissed \(count) \(count == 1 ? "suggestion" : "suggestions") whose memory is gone"
    }

    static func groomRemoved(_ count: Int) -> String {
        "Removed \(count) expired \(count == 1 ? "memory" : "memories")"
    }

    static func detail(_ state: NativeMemoryServiceState) -> String {
        switch state {
        case .off: offDetail
        case .setupRequired: setupDetail
        case .ready: readyDetail
        case .indexing: indexingDetail
        case .pendingReview: pendingDetail
        case .maintenanceNeeded: maintenanceDetail
        case .unreachable(let waiting): waiting > 0 ? waitingUntilBack(waiting) : unreachable + " " + chatStillWorks
        case .retrievalUnavailable(let detail), .failed(let detail): sentence(detail)
        case .notice: ""
        }
    }

    static func known(_ error: Error) -> String? {
        if let failure = error as? NativeMemoryServiceError {
            switch failure {
            case .notConfigured: return modelNotSet
            case .authentication: return keyRejected
            case .malformed: return unreadableReply
            case .timeout: return tooSlow
            case .sensitiveData: return skippedSecret
            case .unavailable, .unreachable, .serverError: return nil
            }
        }
        if let failure = error as? NativeMemoryEvidenceError { return failure.errorDescription.map(sentence) }
        if let failure = error as? NativeDomainError { return failure.errorDescription.map(sentence) }
        return nil
    }

    static func problem(_ error: Error, lead: String? = nil) -> String {
        guard let known = known(error) else { return lead ?? couldntDoThat }
        return lead.map { $0 + " " + known } ?? known
    }

    static func writtenByApp(_ proposal: NativeMemoryProposal) -> Bool {
        [.consolidate, .cleanup].contains(proposal.kind)
    }

    static func shownTitle(_ proposal: NativeMemoryProposal) -> String {
        writtenByApp(proposal) ? SavedWording.memory(proposal.title) : proposal.title
    }

    static func shownSummary(_ proposal: NativeMemoryProposal) -> String {
        writtenByApp(proposal) ? SavedWording.memory(proposal.summary) : proposal.summary
    }

    static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last, !".!?".contains(last) else { return trimmed }
        return trimmed + "."
    }

    static var fixed: [String] {
        var all: [String] = [title, recordFromEvidence, recordFromEvidenceHint, settings, settingsHint, moreMemoryActions, clearAll,
                             useMemoryDetail, searchPastChatsDetail, chatSuggestionsDetail, searchNow, searchNowLabel, changePlaceholder(name: nil)]
        all += [composerLabel, composerHint, addSuggestion, addSuggestionHint, review, reviewChanges, reviewEntryHint, clearApproved,
                clearQuestion, clearMessage, cancel, search, project, allProjects, filterProject, notInUse, expanded, collapsed]
        all += [emptyLibrary, noMatchInProject, changedToday, changedYesterday, sourceGone, workedOut, opensDetails, sensitive, view, edit, forget,
                useAgain, upcoming, upcomingHint, done, couldntRestore]
        all += [upcomingNote, openSourceMessage, openSourceMessageEarlier, sourceUnavailable, forgetQuestion, openSourceConversation,
                forgetMessage, dismiss, dismissSuggestion, dismissHint, close, closeReview, closeReviewHint, affectsOne, affectsMany, before]
        all += [after, nothingCurrent, evidenceAdded, suggestedDetails, suggestedDetailsHint, requestedInMemory, approve, acceptRecord,
                approveHint, editTitle, cancelHint, keptUntilRemoved, changedSinceAnswer, name, summary, details, detailsHint, calculated]
        all += [sourcesAndChanges, createdInMemory, forgetMemory, forgetHint, correct, correctHint, save, saveChanges, current,
                earlierVersion, usedInAnswer, superseded, savedInMemory, whyUsed, unavailable, unreachable, chatStillWorks, offDetail]
        all += [setupDetail, readyDetail, indexingDetail, pendingDetail, maintenanceDetail, couldntApprove, couldntDismiss, groomFailed,
                relatedSummary, fullTitle, fullSummary]
        all += [couldntDoThat, modelNotSet, keyRejected, unreadableReply, noChangeSuggested, tooSlow, skippedSecret, scanIsOff, sourcesFailed,
                libraryCouldntOpen, couldntRemove, couldntDismissSuggested, couldntDelete, couldntSave, couldntClear, maintenanceFailed]
        all += [recordNotCalculated, rerankFailed]
        all += NativeMemoryGroup.allCases.map(groupName)
        all += [changesToReview(1), changesToReview(3), noMatch("piano"), viewMemory("Maya"), editMemory("Maya"), forgetMemory("Maya"), useAgain("Maya")]
        all += [updated("Nov 16"), moreActions("Maya"), upcomingOn("Jun 14, 2026"), upcomingLabel("Alpacas"),
                openSourceMessage(for: "Maya"), openSourceConversation(for: "Maya"), dismissSuggestion("Maya"), reviewSuggestion("Maya")]
        all += [takesEffect("June 14, 2026"), expiresOn("June 14, 2026"), expiredOn("June 14, 2026"), fromProject("Garden"),
                supersededOn("Jun 14, 2026"), waitingUntilBack(1), waitingUntilBack(3), groomWouldRemove(1), groomWouldRemove(3)]
        all += [groomDismissed(1), groomDismissed(3), groomRemoved(1), groomRemoved(3)]
        return all
    }
}
