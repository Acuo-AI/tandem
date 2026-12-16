import AppKit
import SwiftUI

extension ChatStore {
    func privateSiteReply(_ request: PrivateSiteRequest, turn: NativeConversationTurn) async throws -> String {
        guard let thread = companionThreadID else { return PrivateSiteError.closed.message }
        let source = try controlLedger(for: turn)
        let ruleSource = source.rules
        let grants = source.grants
        let job = PrivateSiteJob(task: NativeEffectProposal.turnTaskID(source.turnID), generation: 0, turn: source.turnID,
                                 attempt: source.attempt, thread: thread, ledger: source.ledger, authority: {
            .init(resolver: ruleSource.resolver(for: request.source.conversationID, requestText: request.source.text,
                                                typed: NativeTypedWords(typed: request.source.text)),
                  grantsRevision: grants.revision)
        }, active: { [weak self] in
            self?.turnOwned(turn) == true && self?.companionThreadID == thread
        })
        return await usePrivateSite(request, job: job)
    }

    func usePrivateSite(_ request: PrivateSiteRequest, job: PrivateSiteJob) async -> String {
        guard let repository, job.active(), job.thread == companionThreadID,
              let conversation = conversations.first(where: { $0.id == request.source.conversationID }),
              typedMessageText(conversationID: conversation.id, messageID: request.source.messageID) == request.source.text else {
            return PrivateSiteError.closed.message
        }
        do {
            let access: VaultAccess
            if AppLocations.isHeadless, let fixture = privateSites.fixture {
                access = fixture()
            } else {
                access = try VaultAccess.local(thread: job.thread, repository: repository, root: VaultAccess.localRoot)
            }
            defer { access.revoke() }
            var bound = job
            bound.active = { [weak self] in
                job.active() && self?.companionThreadID == job.thread &&
                    self?.typedMessageText(conversationID: request.source.conversationID, messageID: request.source.messageID) == request.source.text
            }
            return try await privateSites.perform(request, job: bound, access: access, title: conversation.title)
        } catch {
            return PrivateSiteError.closed.message
        }
    }
}

extension NativeCompanionRun {
    func privateSiteResult(_ checkpoint: NativeCompanionCheckpoint) async throws -> NativeTaskStepResult? {
        guard let perform = environment.privateSite, !origin.unattended, dot.mode == "manual",
              let original = typedOrigin, let kept = await environment.typedMessage?(original.conversationID, original.userMessageID),
              let source = NativeTrustedRequest.handedOff(dot, origin: original, typed: kept),
              let request = NativePrivateSiteTool.request(source) else { return nil }
        let live = environment.authority
        let kind = origin
        let id = task.id
        let halted = haltProbe
        let job = PrivateSiteJob(task: id, generation: task.generation, turn: nil, attempt: nil, thread: context.threadID,
                                 ledger: environment.ledger, authority: {
            NativeCompanionWorker.authority(live(source.conversationID, source.text), taskID: id, origin: kind)
        }, active: { !halted() })
        let answer = await perform(request, job)
        try Task.checkCancellation()
        return try NativeCompanionWorker.report(checkpoint, assignment: dot.assignment, text: answer, keep: false, inReply: dot.inReply)
    }
}

@MainActor
final class PrivateSites: NSObject, ObservableObject {
    @Published private(set) var profiles: [String: PrivateBrowser] = [:]
    var fixture: (() -> VaultAccess)?
    private var active: (origin: String, panel: PrivatePanel)?
    private var tab: ChromeTab?

    override init() {
        super.init()
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(endAll), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(endAll), name: .init("com.apple.screenIsLocked"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(endAll), name: VaultPrivacy.capture, object: nil)
    }

    @objc func endAll() {
        active?.panel.stop()
        tab?.stop()
        tab = nil
        for profile in profiles.values { profile.revoke() }
        profiles.removeAll()
    }

    func revoke(_ origin: String) {
        profiles.removeValue(forKey: origin)?.revoke()
        if active?.origin == origin { active?.panel.stop() }
    }

    func perform(_ request: PrivateSiteRequest, job: PrivateSiteJob, access: VaultAccess, title: String) async throws -> String {
        let origin = try PrivateSiteRequest.origin(request.site)
        guard active == nil else { return "Finish or cancel the open private step first." }
        let browser = profiles[origin] ?? PrivateBrowser(top: origin)
        profiles[origin] = browser
        let panel = PrivatePanel(title: title)
        active = (origin, panel)
        defer {
            panel.stop()
            active = nil
            browser.takeOver()
        }
        if tab?.connected != true { tab = try ChromeTab.shared() }
        browser.chrome = nil
        if let tab {
            guard let shared = try await tab.call("hello").url, job.active(), profiles[origin] === browser else {
                throw PrivateSiteError.closed
            }
            if try PrivateSiteRequest.origin(shared) == origin {
                guard request.site == shared else { return "Share the Chrome tab with the page you asked me to use." }
                browser.chrome = tab
            }
        }
        let monitor = Task { @MainActor in
            while !Task.isCancelled {
                if !job.active() || (try? access.verify()) == nil || browser.chrome?.connected == false {
                    self.revoke(origin)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { monitor.cancel() }
        var personal: URL?
        let result = await NativePrivateSiteTool.perform(request, job: job, access: access, browser: browser) { prompt in
            let answer = await panel.ask(prompt)
            if case .takeOver = answer { personal = browser.current?.url ?? request.site }
            return answer
        }
        if let personal, job.active(), profiles[origin] === browser {
            try access.verify()
            if let chrome = browser.chrome {
                chrome.stop()
                self.tab = nil
                browser.chrome = nil
                return "You have control of the Chrome tab."
            }
            let returned = try await browser.personalPage(personal, present: panel.personal)
            if returned {
                return "You handed the site back. Tell me what you’d like to do next."
            }
            return "I stopped controlling the site."
        }
        if let chrome = browser.chrome {
            do { _ = try await chrome.call("finish") }
            catch { chrome.stop(); tab = nil }
        }
        return result
    }
}

struct PrivateSiteSessions: View {
    @ObservedObject var sites: PrivateSites
    @State private var setup: String?

    var body: some View {
        Section {
            HStack {
                Text("Use a Chrome tab")
                Spacer()
                Button("Set Up Chrome") {
                    do {
                        let source = try ChromeHost.setup()
                        NSWorkspace.shared.activateFileViewerSelecting([source])
                        setup = "In Chrome, open Extensions, turn on Developer mode and choose Load unpacked. Select the Chrome folder shown in Finder. Click Tandem in the tab you want to share. Click it again to stop."
                    } catch {
                        setup = "I couldn’t set up Chrome. Check that Tandem can write to Chrome’s application support folder."
                    }
                }
            }
            if let setup { Text(setup).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        if !sites.profiles.isEmpty {
            Section {
                ForEach(sites.profiles.keys.sorted(), id: \.self) { origin in
                    HStack {
                        Text(origin)
                        Spacer()
                        Button("Revoke access") { sites.revoke(origin) }
                    }
                }
            } header: {
                Text("Site access")
            } footer: {
                Text("Revoking access stops work and clears the local session. The site may keep you signed in elsewhere.")
            }
        }
    }
}
