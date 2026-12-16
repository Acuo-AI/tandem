import SwiftUI
import AppKit

/// Headless screenshot helper — renders a surface to a PNG with no window, no screen-capture
/// permission needed. Used for design review (shots dropped into iCloud).
@MainActor
enum Shot {
    static func render(view: String, to path: String, appearance: String = "dark") {
        if SavedRunShot.views.contains(view) {
            SavedRunShot.render(view: view, to: path, appearance: appearance)
        }
        if CompanionProfileOpeningShot.views.contains(view) {
            CompanionProfileOpeningShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if TypingDotsShot.views.contains(view) {
            TypingDotsShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if CompanionNoSettingsShot.views.contains(view) {
            CompanionNoSettingsShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if SpokenAskShot.views.contains(view) {
            SpokenAskShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if TasksShot.views.contains(view) {
            TasksShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if TasksPaneShot.views.contains(view) {
            TasksPaneShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if TasksSuggestedShot.views.contains(view) {
            TasksSuggestedShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if DocumentAskShot.views.contains(view) {
            DocumentAskShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if DocumentSaveShot.views.contains(view) {
            DocumentSaveShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if SourcesOnceShot.views.contains(view) {
            SourcesOnceShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if ReplyWorkShot.views.contains(view) {
            ReplyWorkShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if SidebarSearchShot.views.contains(view) {
            SidebarSearchShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if CompanionSummaryShot.views.contains(view) {
            CompanionSummaryShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if ChatContextShot.views.contains(view) {
            ChatContextShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view == "companion-attention" {
            CompanionAttentionShot.render(to: path)
            return
        }
        if MessageActionsShot.views.contains(view) {
            MessageActionsShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if NewReplyShot.views.contains(view) {
            NewReplyShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("message-layout-") {
            ConversationShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if NativeToolAccessShot.views[view] != nil {
            NativeToolAccessShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix(RealMemoryShot.prefix) {
            RealMemoryShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if LegacyScreensShot.views.contains(view) {
            LegacyScreensShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix(SettingsTabShot.prefix) {
            SettingsTabShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view == ResultHighlightShot.view {
            ResultHighlightShot.render(to: path, appearance: appearance)
            return
        }
        if view == MarkdownRepairShot.view {
            MarkdownRepairShot.render(to: path, appearance: appearance)
            return
        }
        if view == "rules" || view.hasPrefix("rules-") {
            RulesShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("composer-") {
            ComposerShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("session-") {
            NativeSessionShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("refusal-") {
            RefusalShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("words-") {
            WordsShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("icons-") {
            IconShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("card-") {
            CardShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view == "companion-schedule-card" {
            CardShot.render(view: "card-schedule-anything-ada", to: path, appearance: appearance)
            return
        }
        if view == "companion-schedule-card-own-chat" {
            CardShot.render(view: "card-schedule-anything-own-ada", to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("task-card") || view.hasPrefix("document-card-") || ["work-list-unfinished", "work-list-no-tool", "work-partly-done", "work-verified"].contains(view) {
            NativeTaskCardShot.render(view: view, to: path, appearance: appearance)
            return
        }
        // Both color systems must agree headlessly: NSApp.appearance resolves the dynamic
        // NSColor brand tokens, the SwiftUI environment resolves the semantic colors.
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        LibraryPreviewCache.decodesInline = true
        let artifactSeed = view.hasPrefix("artifacts") ? ArtifactShotFixture.store(variant: view) : nil
        let projectSeed = view.hasPrefix("projects") ? ProjectShotFixture.store(variant: view) : nil
        let integrationsSeed = view.hasPrefix("integrations") ? IntegrationsShotFixture.store(variant: view.replacingOccurrences(of: "integrations-detail", with: "integrations")) : nil
        let documentEdit = WorkDocumentShot.editViews.contains(view) ? WorkDocumentShot.editStore(view: view) : nil
        let workSeed = documentEdit?.store ?? (view == "conversation-work" || view == "conversation-narrow" ? OngoingWorkFixture.store()
            : WorkDocumentShot.views.contains(view) ? WorkDocumentShot.store(finished: view == "document-beside-chat-finished", companion: view == "document-beside-companion",
                                                                               stopped: view == "document-beside-chat-stopped",
                                                                               failed: view == "document-beside-chat-failed") : nil)
        unsetenv("TANDEM_ASSISTANT_NAME")
        if CompanionNameShot.views.contains(view) {
            CompanionNameShot.render(to: path, appearance: appearance)
            return
        }
        if NameStylingShot.views.contains(view) {
            NameStylingShot.render(to: path, view: view, appearance: appearance)
            return
        }
        if PromptIdentityShot.views.contains(view) {
            PromptIdentityShot.render(to: path, view: view, appearance: appearance)
            return
        }
        let store = artifactSeed?.store ?? projectSeed?.store ?? integrationsSeed?.store ?? workSeed ?? ChatStore()
        CompanionNameShot.apply(to: store)
        let size: CGSize
        if view.hasPrefix("settings-window-") {
            size = CGSize(width: 580, height: 186)
        } else if view == "integrations-wide" {
            size = CGSize(width: 1900, height: 760)
        } else if view.hasPrefix("integrations") && view.hasSuffix("narrow") {
            size = CGSize(width: 920, height: 760)
        } else if view.hasPrefix("integrations-manage") {
            size = CGSize(width: 1180, height: 1320)
        } else if view.hasPrefix("settings-roles") {
            size = CGSize(width: view.hasSuffix("narrow") ? 490 : 690, height: 385)
        } else if view.hasPrefix("settings-advanced") {
            size = CGSize(width: 1180, height: 1500)
        } else if view == IconSheetShot.view {
            size = IconSheetShot.canvas
        } else if view == WeatherCreditShot.view {
            size = CGSize(width: 640, height: 200)
        } else if view == "image-placeholder" {
            size = CGSize(width: 1800, height: 640)
        } else if view.hasPrefix("greeting-hello-") {
            size = CGSize(width: 640, height: 200)
        } else if view.hasPrefix("brand-header-") {
            size = CGSize(width: 240, height: 56)
        } else if view.hasPrefix("image-reveal") {
            size = CGSize(width: 560, height: 420)
        } else if view.hasPrefix("send-arrival-") {
            size = CGSize(width: 760, height: 300)
        } else if view == "brand-gallery" || view.hasPrefix("chats-image-save") {
            size = CGSize(width: 900, height: 640)
        } else if view == "scheduled-editor" {
            size = CGSize(width: 740, height: 560)
        } else if view == "scheduled-editor-advanced" {
            size = CGSize(width: 740, height: 640)
        } else if view == "scheduled-narrow" {
            size = CGSize(width: 860, height: 760)
        } else if view == "brand-marks" {
            size = CGSize(width: 900, height: 320)
        } else if view == "companion-picker" {
            size = CGSize(width: 640, height: 560)
        } else if view == "companion-states-small" {
            size = CGSize(width: 520, height: 300)
        } else if view == "companion-states" {
            size = CGSize(width: 900, height: 760)
        } else if view == "result-failed-detail" || view == "result-failed-overview" || view == "companion-activity-detail" || ["companion-saved-detail", "companion-aside-detail", "companion-going-detail", "companion-changed-detail", "companion-newer-detail"].contains(view) {
            size = CGSize(width: CompanionProfileMetrics.width + 40, height: 700)
        } else if view == "result-two-at-once" {
            size = CGSize(width: 1180, height: 1380)
        } else if view == "top-bar-menu" {
            size = CGSize(width: 1100, height: 420)
        } else if view == "top-bar-menu-chat" || view == "top-bar-menu-project" {
            size = CGSize(width: 420, height: 440)
        } else if view == "companion-thread" || view == "companion-thread-collapsed" || CompanionShotFixture.workingViews.contains(view) || NativeTaskDeliveryShot.views.contains(view) {
            size = CGSize(width: 1180, height: 1040)
        } else if view.hasPrefix("companion-profile-"), view.hasSuffix("-narrow") {
            size = CGSize(width: 920, height: 900)
        } else if view.hasPrefix("companion-profile-") {
            size = CGSize(width: 1180, height: 900)
        } else if view == "companion" || view == "companion-recovery" || CompanionShotFixture.waitingViews.contains(view) {
            size = CompanionPanelController.size
        } else if view.hasPrefix("artifacts"), view.hasSuffix("-narrow") {
            size = CGSize(width: 900, height: 760)
        } else if view == "conversation-narrow" {
            size = CGSize(width: 1000, height: 760)
        } else if WorkDocumentShot.narrowViews.contains(view) {
            size = CGSize(width: 920, height: 760)
        } else if WorkDocumentShot.views.contains(view) {
            size = CGSize(width: 1400, height: 860)
        } else {
            size = CGSize(width: 1180, height: 760)
        }

        let content: AnyView
        if view == "projects-preview", let project = store.projects.first {
            content = AnyView(ProjectPreview(project: project, onEdit: {})
                .environmentObject(store).environment(\.renderSafe, true))
        } else if view == "projects-editor", let project = store.projects.first {
            content = AnyView(ProjectEditor(project: project)
                .environmentObject(store).environment(\.renderSafe, true))
        } else if view == "voice" {
            content = AnyView(
                VoiceView(phase: .listening)
                    .environment(\.renderSafe, true)
                    .environmentObject(store)
                    .frame(width: size.width, height: size.height)
                    .background(Color.black)
            )
        } else if view == "companion" || view == "companion-recovery" || CompanionShotFixture.waitingViews.contains(view) {
            let seeded = CompanionShotFixture.store()
            CompanionNameShot.apply(to: seeded)
            CompanionShotFixture.seedWaiting(seeded, outer: store, view: view)
            if view == "companion-recovery", let id = seeded.companionThreadID,
               let first = seeded.conversations.first(where: { $0.id == id })?.messages.first {
                seeded.historyLosses[id] = NativeHistoryLoss(first: first.id, last: first.id, reviewed: false)
            }
            content = AnyView(
                CompanionPanelView(renderSafe: true)
                    .environment(\.renderSafe, true)
                    .environmentObject(seeded)
                    .environmentObject(ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in }))
                    .environmentObject(CompanionPanelController(store: seeded, config: ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })))
                    .frame(width: CompanionPanelController.size.width, height: CompanionPanelController.size.height)
            )
        } else if view == "blocks" {
            let demo = """
            Here's how Openda's output stacks up, and why the Juventus dip is system, not talent. [1]

            ```tandem:stats
            {"cards":[{"value":"33","label":"goals","sub":"69 Bundesliga games"},{"value":"0.23","label":"G+A / 90","sub":"at Juventus"},{"value":"6.64","label":"xG","sub":"this season"}]}
            ```

            | Club | Goals | Apps | Mins/Goal |
            | --- | --- | --- | --- |
            | Leipzig | 14 | 20 | 128 |
            | Juventus | 2 | 34 | 1500 |

            ```tandem:chart
            {"type":"groupedBar","title":"League goals by season","yLabel":"goals","series":[{"name":"Openda","points":[{"x":"22-23","y":11},{"x":"23-24","y":14},{"x":"24-25","y":2}]}]}
            ```

            Bottom line: a system that fit his runs, and one that didn't. [1,2]
            """
            let demoSources = [PulseSource(n: 1, title: "BBC Sport", url: "https://www.bbc.co.uk/sport"),
                               PulseSource(n: 2, title: "The Athletic", url: "https://theathletic.com")]
            content = AnyView(
                VStack(alignment: .leading, spacing: 16) {
                    MessageRow(message: Message(role: .assistant, text: demo, sources: demoSources))
                }
                .padding(24).frame(width: size.width, height: size.height, alignment: .top)
                .background(Theme.bg).environmentObject(store)
            )
        } else if view.hasPrefix("chats-image-save") {
            content = AnyView(ArtifactShotFixture.chatImage(variant: view)
                .frame(width: size.width, height: size.height).background(Theme.conversationBackground)
                .environment(\.renderSafe, true).environmentObject(store))
        } else if view.hasPrefix("send-arrival-") {
            let amount = Double(view.dropFirst("send-arrival-".count)).map { $0 / 100 } ?? 0
            let sent = Message(role: .user, text: "Which of these would do best on a north-facing windowsill?")
            content = AnyView(
                VStack(alignment: .leading, spacing: 22) {
                    MessageRow(message: Message(role: .assistant, text: "Basil, mint and chives all start well from seed indoors in March."))
                    MessageRow(message: sent).modifier(SendArrivalModifier(sent.id, send: ComposerSend(), frozen: amount))
                }
                .padding(28).frame(width: size.width, height: size.height, alignment: .top)
                .background(Theme.conversationBackground).environment(\.renderSafe, true).environmentObject(store))
        } else if view.hasPrefix("image-reveal-") {
            let amount = Double(view.dropFirst("image-reveal-".count)).map { $0 / 100 } ?? 0
            content = AnyView(ArtifactShotFixture.imageReveal(frames: [amount])
                .frame(width: size.width, height: size.height).background(Theme.conversationBackground)
                .environment(\.renderSafe, true).environmentObject(store))
        } else if view.hasPrefix("brand-header-") {
            let parts = view.dropFirst("brand-header-".count).split(separator: "-")
            let cue = parts.first.flatMap { TandemLogoCue(rawValue: $0.capitalized) } ?? .gather
            let amount = parts.dropFirst().first.flatMap { Double($0) }.map { $0 / 100 } ?? 0
            let pose = TandemMotionLibrary.sequence(named: cue.rawValue)
                .map { TandemMotionLibrary.pose(in: $0, at: min(max(amount, 0), 1)) } ?? .rest
            content = AnyView(
                HStack(spacing: 6) {
                    TandemLogoStage(pose: pose)
                        .frame(width: SidebarBrandHeader.markSize * TandemLogoGeometry.aspectRatio, height: SidebarBrandHeader.markSize)
                    Text("Tandem").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                }
                .padding(.leading, 4)
                .frame(width: size.width, height: size.height, alignment: .leading).padding(.leading, 16)
                .background(Theme.sidebar)
                .environment(\.renderSafe, true).environmentObject(store))
        } else if view.hasPrefix("greeting-hello-") {
            let amount = Double(view.dropFirst("greeting-hello-".count)).map { $0 / 100 } ?? 0
            let pose = TandemMotionLibrary.sequence(named: GreetingHello.sequence)
                .map { TandemMotionLibrary.pose(in: $0, at: min(max(amount, 0), 1)) } ?? .rest
            content = AnyView(
                HStack(spacing: 14) {
                    TandemLogoStage(pose: pose).frame(width: 56 * TandemLogoGeometry.aspectRatio, height: 56)
                    Text("Good afternoon, Jordan").font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.warmTextPrimary)
                }
                .frame(width: size.width, height: size.height).background(Theme.conversationBackground)
                .environment(\.renderSafe, true).environmentObject(store))
        } else if view == IconSheetShot.view {
            content = AnyView(IconSheetShot().frame(width: size.width, height: size.height))
        } else if view == WeatherCreditShot.view {
            content = AnyView(
                WeatherCreditShot()
                    .environment(\.renderSafe, true)
                    .frame(width: size.width, height: size.height)
            )
        } else if view == "image-placeholder" {
            func activity(_ id: String, _ step: Int, size: String = "1024x1024") -> NativeToolActivity {
                NativeToolActivity(
                    id: id, toolID: NativeImageTools.toolID, name: NativeImageTools.toolName,
                    title: NativeImageTools.title, round: 1, request: "{\"prompt\":\"a cabin in the snow\",\"size\":\"\(size)\"}",
                    result: nil, state: .pending, confirmationRequired: false,
                    progress: NativeToolProgress(completed: step, total: 40, label: "Step \(step) of 40"))
            }
            content = AnyView(
                HStack(alignment: .top, spacing: 24) {
                    ImageGenerationPlaceholder(activity: activity("dots", 10), onCancel: {}, effectOverride: .dots, frozenTime: 1.3)
                    ImageGenerationPlaceholder(activity: activity("raster", 22), onCancel: {}, effectOverride: .raster, frozenTime: 2.1)
                    ImageGenerationPlaceholder(activity: activity("mosaic", 31), onCancel: {}, effectOverride: .mosaic, frozenTime: 0.7)
                    ImageGenerationPlaceholder(activity: activity("tall", 4, size: "256x2048"), onCancel: {}, effectOverride: .dots, frozenTime: 0.2)
                }
                .padding(28).frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(Theme.bg).environmentObject(store)
            )
        } else if view == "copy-feedback" {
            let still = CopyFeedback(clipboard: CopyClipboard(writeText: { _ in true }, writeImage: { _ in true }), schedule: { _, _ in }, announce: { _ in })
            still.copy("copied") { .text("A reply") }
            still.copy("unread") { .unavailable(CopyOutcome.unreadableFile) }
            func control(_ id: String, _ icon: InterfaceIcon, _ line: String) -> some View {
                VStack(alignment: .leading, spacing: 10) {
                    Text(line).font(.system(size: ConversationMetrics.bodySize)).foregroundStyle(Theme.warmTextPrimary)
                    HStack(spacing: 14) {
                        InterfaceIconView(icon: icon, size: InterfaceIconSize.regular).foregroundStyle(Theme.warmTextSecondary)
                            .frame(width: 24, height: 20)
                            .copyFeedback(still, id: id, placement: .after)
                        Spacer()
                    }
                }
            }
            content = AnyView(
                VStack(alignment: .leading, spacing: 34) {
                    control("copied", .tick, "The schedule is set for Monday at nine.")
                    control("unread", .copy, "Spring planting notes")
                    control("idle", .copy, "A reply nobody has copied yet.")
                }
                .padding(28).frame(width: 520, height: 300, alignment: .topLeading)
                .background(Theme.conversationBackground).environment(\.renderSafe, true).environmentObject(store)
            )
        } else if view == "tool-activity" {
            let activities = [
                NativeToolActivity(
                    id: "pending", toolID: "apple-reminders", name: "apple_reminders_list",
                    title: "List reminders", round: 1, request: "{\"list\":\"Errands\"}",
                    result: nil, state: .pending, confirmationRequired: false),
                NativeToolActivity(
                    id: "success", toolID: "apple-reminders", name: "apple_reminders_create",
                    title: "Create reminder", round: 1, request: "{\"list\":\"Errands\",\"title\":\"Pick up milk\"}",
                    result: "{\"reminder\":{\"title\":\"Pick up milk\"}}", state: .succeeded,
                    confirmationRequired: false),
                NativeToolActivity(
                    id: "failure", toolID: "apple-reminders", name: "apple_reminders_complete",
                    title: "Complete reminder", round: 2, request: "{\"id\":\"missing\"}",
                    result: "{\"error\":\"Reminder not found\"}", state: .failed,
                    confirmationRequired: true),
            ]
            content = AnyView(
                VStack(alignment: .leading, spacing: 16) {
                    MessageRow(message: Message(
                        role: .assistant,
                        text: "I checked Apple Reminders and kept the completed and failed activity visible.",
                        toolActivities: activities))
                }
                .padding(28).frame(width: size.width, height: size.height, alignment: .top)
                .background(Theme.bg).environmentObject(store)
            )
        } else if view == "chat-media" {
            let swatch = NSImage(size: NSSize(width: 320, height: 240), flipped: false) { rect in
                NSGradient(colors: [NSColor(calibratedRed: 0.72, green: 0.45, blue: 0.2, alpha: 1),
                                    NSColor(calibratedRed: 0.13, green: 0.16, blue: 0.26, alpha: 1)])?
                    .draw(in: rect, angle: 60)
                return true
            }
            let sent = MessageAttachment(
                name: "bookshelf.png", ext: "PNG", isImage: true,
                thumbnailData: swatch.pngData, fileName: "demo.png", mime: "image/png")
            let missing = MessageAttachment(
                name: "missing.heic", ext: "HEIC", isImage: true, fileName: "gone.heic", mime: "image/heic")
            content = AnyView(
                VStack(alignment: .leading, spacing: 16) {
                    MessageRow(message: Message(
                        role: .user, text: "What do you make of these shelves?",
                        attachments: [sent, missing]))
                    MessageRow(message: Message(
                        role: .assistant,
                        text: "The first photo shows a sturdy setup; the second image didn't come through, so I described what I could see."))
                    AuthedAsyncImage(url: "/pulse/media/unreachable.jpg", natural: true, placeholderHeight: 160)
                        .frame(width: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(24).frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(Theme.bg).environmentObject(store)
            )
        } else if view == "pulse-chat" {
            let card = PulseCard.deepMock()
            content = AnyView(
                VStack(alignment: .leading, spacing: 16) {
                    MessageRow(message: Message(role: .assistant, text: card.body, pulse: card))
                    MessageRow(message: Message(role: .user, text: "Who would you target to replace Anderson?"))
                }
                .padding(24)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(Theme.bg)
                .environmentObject(store)
            )
        } else if view == "integrations-sign-in", let seed = Optional(IntegrationsShotFixture.store(variant: "integrations-signed-in")) {
            seed.config.nativeMCP.authority.access.replaceServers(seed.config.nativeMCP.servers.map(\.configuration))
            content = AnyView(
                Group {
                    if let review = seed.config.nativeMCP.beginOAuthReview(IntegrationsShotFixture.wikiID) {
                        NativeMCPOAuthReviewEditor(manager: seed.config.nativeMCP, review: review)
                    }
                }
                .background(Theme.surface)
                .frame(width: size.width, height: size.height)
                .background(Theme.bg)
                .environment(\.renderSafe, true)
            )
        } else if view.hasPrefix("integrations-manage"), let seed = integrationsSeed {
            content = AnyView(
                IntegrationsManageSheet(target: IntegrationsManageTarget(id: ["integrations-manage-reports", "integrations-manage-rules", "integrations-manage-allowed"].contains(view) ? IntegrationsShotFixture.reportsID : IntegrationsShotFixture.codeID),
                                        filled: ["integrations-manage-reports", "integrations-manage-rules", "integrations-manage-allowed"].contains(view)
                                            ? seed.config.nativeMCPServerRows.first { $0["id"] as? String == IntegrationsShotFixture.reportsID } ?? IntegrationsShotFixture.reportsRow
                                            : IntegrationsShotFixture.codeRow,
                                        advancedOpen: view == "integrations-manage-advanced",
                                        changingAddress: view == "integrations-manage-address") { _ in }
                    .background(Theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
                    .environment(\.renderSafe, true)
                    .environmentObject(seed.store)
                    .environmentObject(seed.config)
            )
        } else if view.hasPrefix("integrations-detail"), let seed = integrationsSeed {
            content = AnyView(
                IntegrationsDetailSheet(manager: seed.config.nativeMCP, target: IntegrationsShotFixture.detail(view, seed: seed))
                    .background(Theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
                    .environment(\.renderSafe, true)
                    .environmentObject(seed.store)
                    .environmentObject(seed.config)
            )
        } else if view.hasPrefix("integrations-install"), let seed = integrationsSeed, let draft = IntegrationsShotFixture.installDraft(view) {
            content = AnyView(
                IntegrationsInstallSheet(draft: draft, writesOpen: view == "integrations-install-open") { _ in }
                    .background(Theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
                    .environment(\.renderSafe, true)
                    .environmentObject(seed.store)
                    .environmentObject(seed.config)
            )
        } else if view.hasPrefix("settings-roles") {
            var saved = NativeChatSettings.fresh
            saved.profiles = ["writing", "vision", "reasoning"].map { name in
                NativeEndpointProfile(id: name, name: name.capitalized, baseURL: "https://\(name).example/v1",
                                      discoveredModels: [name], selectedModel: name)
            }
            saved.activeProfileID = "writing"
            saved.capabilityOverrides["vision"] = .vision
            if view.contains("tools-off") {
                saved.capabilityOverrides["writing"] = .textOnly
                saved.capabilityOverrides["writing"]?.supportsTools = false
            }
            if !view.hasSuffix("automatic") {
                saved.modelRoles.planner = NativeModelChoice(saved.profiles[2], model: "reasoning")
                saved.modelRoles.images = NativeModelChoice(saved.profiles[1], model: "vision")
            }
            let settings = saved
            let scheme: ColorScheme = appearance == "light" ? .light : .dark
            NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            let root = Form { NativeModelRolesEditor(settings: .constant(settings)) }.formStyle(.grouped)
                .environment(\.colorScheme, scheme).frame(width: size.width, height: size.height).background(Theme.bg)
            EndpointsShot.capture(root, size: size, scheme: scheme, to: path)
            return
        } else if view.hasPrefix("settings-window-") {
            let reported = view.hasSuffix("-reported")
            let configured = view.hasSuffix("-configured")
            let loaded = view.hasSuffix("-unloaded")
            let reading = NativeWindowReading(evidence: NativeWindowEvidence(tokens: reported || configured ? 32_768 : nil,
                                                                             needsLoadedSize: loaded),
                                              checked: true, configured: configured ? 16_384 : nil,
                                              ceiling: reported ? 8_192 : nil)
            content = AnyView(Form {
                Section("Capabilities") {
                    NativeWindowField(reading: reading, override: .constant(reading.configured))
                }
            }.formStyle(.grouped).frame(width: size.width, height: size.height))
            CompanionShotFixture.removeLeftovers()
            EndpointsShot.capture(content, size: size, scheme: scheme, to: path)
            return
        } else if view == "settings-endpoints-empty" {
            EndpointsShot.render(to: path, appearance: appearance)
            return
        } else if view == "settings" {
            content = AnyView(
                SettingsShotView()
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view.hasPrefix("settings-native-") {
            content = AnyView(
                NativeSettingsShotView(variant: view)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view.hasPrefix("settings-advanced") {
            content = AnyView(
                AdvancedControlsShotView(variant: view)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "prompt-library" {
            content = AnyView(
                PromptLibraryShotView(variant: view)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "onboarding" {
            content = AnyView(
                OnboardingShotView()
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "update" {
            content = AnyView(
                UpdateShotView()
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "brand-gallery" {
            content = AnyView(
                TandemMotionGalleryView(renderSafe: true)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .clipped()
                    .background(Theme.bg)
            )
        } else if view == "brand-marks" {
            content = AnyView(
                ShotBrandMarks()
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "companion-picker" {
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(),
                                     readConfiguration: { CompanionNameShot.name(environment: ProcessInfo.processInfo.environment).map { ["assistant_name": $0] } ?? [:] },
                                     writeConfiguration: { _ in })
            let fixture = CompanionAppearanceFixtureStore()
            fixture.stored = CompanionAppearance(shape: .fold, color: .periwinkle)
            content = AnyView(
                CompanionAppearancePicker(config: config, store: fixture, renderSafe: true)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "companion-states-small" {
            content = AnyView(
                ShotCompanionStates(figure: 20)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "companion-states" {
            content = AnyView(
                ShotCompanionStates()
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view.hasPrefix("memory-") {
            content = AnyView(
                NativeMemoryShotSurface(variant: view)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "result-failed-overview" || view == "result-failed-detail" {
            _ = NativeTaskDeliveryShot.seed(store, view: view)
            let model = store.companionOverviewModel()
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                CompanionThreadPanel(fixed: model, selectedID: view == "result-failed-detail" ? model.activity.first?.id : nil)
                    .environment(\.renderSafe, true).environmentObject(store).environmentObject(config)
                    .padding(20)
                    .frame(width: size.width, height: size.height, alignment: .top).background(Theme.bg)
            )
        } else if NativeTaskDeliveryShot.views.contains(view) {
            let section = NativeTaskDeliveryShot.seed(store, view: view)
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                ShotView(store: store, section: section, dotHeader: false, height: size.height,
                         transcript: store.selected?.messages ?? [], width: size.width)
                    .environment(\.renderSafe, true)
                    .environment(\.scheduleChat, store.selected?.originType == ChatStore.scheduleOriginType)
                    .environmentObject(store)
                    .environmentObject(config)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "companion-saved-detail", let delivered = try? OngoingWorkFixture.deliveredDocumentStore() {
            let model = CompanionOverviewModel(name: CompanionSubject(CompanionNameShot.name(environment: ProcessInfo.processInfo.environment)).leading, rules: "", paused: false,
                                               activity: [delivered.item], outputs: [])
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                CompanionThreadPanel(fixed: model, selectedID: delivered.item.id)
                    .environment(\.renderSafe, true).environmentObject(delivered.store).environmentObject(config)
                    .padding(20)
                    .frame(width: size.width, height: size.height, alignment: .top).background(Theme.bg)
            )
        } else if view == "companion-activity-detail" {
            let fixture = OngoingWorkFixture.store()
            let reference = fixture.nativeTaskReferences.last!
            let display = try! NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot)
            let item = CompanionOverviewModel.taskItem(card: display.card, reference: reference, decision: nil,
                                                       hasArtifact: true, date: Date())
            let model = CompanionOverviewModel(name: CompanionSubject(CompanionNameShot.name(environment: ProcessInfo.processInfo.environment)).leading, rules: "", paused: false,
                                               activity: [item], outputs: [])
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                CompanionThreadPanel(fixed: model, selectedID: item.id)
                    .environment(\.renderSafe, true).environmentObject(fixture).environmentObject(config)
                    .padding(20)
                    .frame(width: size.width, height: size.height, alignment: .top).background(Theme.bg)
            )
        } else if ["companion-aside-detail", "companion-going-detail", "companion-changed-detail", "companion-newer-detail"].contains(view) {
            let fixture = OngoingWorkFixture.asideStore()
            let position = ["companion-going-detail": 0, "companion-aside-detail": 1,
                            "companion-changed-detail": 2, "companion-newer-detail": 3][view] ?? 0
            let items = OngoingWorkFixture.asideItems(fixture)
            let item = items[position]
            let model = CompanionOverviewModel(name: CompanionSubject(CompanionNameShot.name(environment: ProcessInfo.processInfo.environment)).leading, rules: "", paused: false,
                                               activity: items, outputs: [])
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                CompanionThreadPanel(fixed: model, selectedID: item.id)
                    .environment(\.renderSafe, true).environmentObject(fixture).environmentObject(config)
                    .padding(20)
                    .frame(width: size.width, height: size.height, alignment: .top).background(Theme.bg)
            )
        } else if ["companion-profile-closed", "companion-profile-open", "companion-profile-aside", "companion-profile-empty", "companion-profile-unnamed",
                    "companion-profile-closed-narrow", "companion-profile-open-narrow"].contains(view) {
            NativeDotShotFixture.populate(store, paused: false, setupCompleted: true)
            if view == "companion-profile-unnamed" { store.adoptAssistantName(nil) }
            let filled = ["companion-profile-open", "companion-profile-aside", "companion-profile-closed", "companion-profile-open-narrow",
                          "companion-profile-closed-narrow"].contains(view)
            let model = filled ? CompanionOverviewFixture.profileModel(name: store.companion.leading,
                                                                       extraTasks: view == "companion-profile-aside" ? OngoingWorkFixture.asideItems(OngoingWorkFixture.asideStore()) : [])
                : CompanionOverviewModel.build(name: store.companion.leading, profile: store.dotProfile,
                                               rules: "", activity: [], results: [],
                                               lastMessage: store.conversations.first { $0.id == store.companionThreadID }?.messages.last?.createdAt)
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                ShotView(store: store, section: .companion, dotHeader: false, companionPanel: model, companionSelection: nil,
                         companionProfileOpen: !view.hasPrefix("companion-profile-closed"),
                         companionNewSince: Date().addingTimeInterval(-CompanionOverviewFixture.newSinceMinutes * 60),
                         height: size.height, width: size.width)
                    .environment(\.renderSafe, true)
                    .environmentObject(store)
                    .environmentObject(config)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "top-bar-menu" {
            content = AnyView(TopBarMenuProposal(cards: ConversationTopBarShot.cards())
                .frame(width: size.width, height: size.height))
        } else if view == "top-bar-menu-chat" || view == "top-bar-menu-project" {
            let title = view == "top-bar-menu-chat" ? "A chat" : "A chat in a project"
            content = AnyView(TopBarMenuProposal(cards: ConversationTopBarShot.cards().filter { $0.title == title })
                .padding(24).frame(width: size.width, height: size.height, alignment: .topLeading))
        } else if ["companion-thread", "companion-thread-collapsed", "companion-thread-fullscreen", "companion-thread-scrolled", "companion-thread-unnamed", "companion-working-one", "companion-working-three", "companion-working-two-left", "companion-working-writing", "companion-working-changing", "companion-working-attention", "companion-thread-empty", "companion-thread-error", "companion-introduction", "companion-refinement", "companion-setup"].contains(view) {
            let introduction = view == "companion-introduction" || view == "companion-setup"
            let refinement = view == "companion-refinement"
            let populated = view != "companion-thread-empty" && view != "companion-thread-error"
            NativeDotShotFixture.populate(store, paused: false, setupCompleted: true)
            if CompanionShotFixture.workingViews.contains(view) { CompanionShotFixture.seedWorking(store, view: view) }
            if view == "companion-thread-scrolled", let id = store.companionThreadID,
               let index = store.conversations.firstIndex(where: { $0.id == id }) {
                let history = store.conversations[index].messages
                store.conversations[index].messages += history.map { Message(role: $0.role, text: $0.text) }
            }
            if view == "companion-thread-unnamed" { store.adoptAssistantName(nil) }
            if view == "companion-thread-error" { store.chatConfigurationError = "Messages couldn’t load. Try opening the conversation again." }
            if !populated, let id = store.companionThreadID, let index = store.conversations.firstIndex(where: { $0.id == id }) {
                store.conversations[index].messages = []
            }
            if introduction || refinement, let id = store.companionThreadID, let index = store.conversations.firstIndex(where: { $0.id == id }) {
                store.conversations[index].messages = [Message(role: .assistant, text: introduction
                    ? "Hi, I'm Ada. What would you like to call me?"
                    : "Would it help if I focused the weekly greenhouse note on what needs your attention?")]
                if introduction { store.dotProfile = NativeDotProfile() }
            }
            let model = populated && !introduction && !refinement ? CompanionOverviewFixture.model(name: store.companion.leading)
                : CompanionOverviewModel.build(name: store.companion.leading, profile: store.dotProfile,
                                               rules: store.companionRulesSummary, activity: [], results: [])
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                ShotView(store: store, section: .companion, emptyChat: !populated, collapsedSidebar: view == "companion-thread-collapsed" || view == "companion-thread-fullscreen",
                         fullScreenShot: view == "companion-thread-fullscreen",
                         dotHeader: false, companionPanel: model, companionSelection: nil, height: size.height)
                    .environment(\.companionLiveState, CompanionStateMapper.state(CompanionPresence.snapshot(store: store)))
                    .environment(\.renderSafe, true)
                    .environmentObject(store)
                    .environmentObject(config)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "scheduled-editor" || view == "scheduled-editor-advanced" {
            store.adoptAssistantName(NativeDotShotFixture.name)
            var draft = NativeScheduleDraft()
            draft.workerType = NativeSchedule.companionWorkerType
            draft.owner = .dot
            draft.title = NativeScheduleShotFixture.anythingElseTitle
            draft.instruction = NativeScheduleShotFixture.anythingElseInstruction
            content = AnyView(
                ScheduleEditor(target: .new, draft: draft, advanced: view == "scheduled-editor-advanced", onSave: { _ in })
                    .environment(\.renderSafe, true)
                    .environmentObject(store)
                    .padding(.leading, 30)
                    .padding(.top, 19)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .background(Theme.bg)
            )
        } else if view == "companion-header" {
            NativeDotShotFixture.populate(store, paused: true, setupCompleted: true)
            content = AnyView(
                ShotView(store: store, section: .companion, dotHeader: true)
                    .environment(\.renderSafe, true)
                    .environmentObject(store)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else {
            let section: AppSection
            switch view {
            case "companion":
                section = .companion
                store.ensureCompanionThread()
                store.openCompanionThread()
            case "chats", "chats-dictating", "chats-streaming", "chats-mentions", "chats-jump", "chats-folder", "chats-folder-missing", "chats-folder-offline", "chats-folder-denied", "chats-command", "chats-schedule",
                 "conversation-work", "conversation-narrow": section = .chat
            case "projects", "projects-empty": section = .projects
            case "artifacts", "artifacts-image", "artifacts-file-change", "artifacts-trashed", "artifacts-empty",
                 "artifacts-filter-images", "artifacts-no-results", "artifacts-saved", "artifacts-save-failed",
                 "artifacts-save-missing", "artifacts-cited-code", "artifacts-recovered", "artifacts-sources-open",
                 "artifacts-ambiguous", "artifacts-cited-code-narrow", "artifacts-recovered-narrow", "artifacts-collapsed",
                 "artifacts-grid", "artifacts-list", "artifacts-grid-narrow", "artifacts-list-narrow", "artifacts-sort-name",
                 "artifacts-edited", "artifacts-focus", "artifacts-list-focus": section = .artifacts
            case "scheduled", "scheduled-paused", "scheduled-caught-up", "scheduled-anything", "scheduled-narrow", "scheduled-menu",
                 "scheduled-empty", "scheduled-focus", "scheduled-header", "scheduled-header-chat": section = .scheduled
            case "integrations", "integrations-public", "integrations-empty", "integrations-changes", "integrations-reports", "integrations-reconnecting", "integrations-failed", "integrations-signed-in", "integrations-locked",
                 "integrations-public-installed", "integrations-no-match", "integrations-states", "integrations-listed", "integrations-wide", "integrations-long", "integrations-long-narrow", "integrations-narrow", "integrations-menu": section = .integrations
            case "memory": section = .memory
            case "companion-connection":
                section = .companion
                store.ensureCompanionThread()
                store.openCompanionThread()
            case "document-beside-companion": section = .companion
            default: section = .chat
            }
            store.section = section
            if ConversationTopBarShot.titledViews.contains(view) { ConversationTopBarShot.seedTitledChat(store) }
            if view == "chat-long-title" {
                var chat = ConversationTopBarShot.titledChat()
                chat.title = String(repeating: "Planning the spring garden beds, soil amendments and planting dates ", count: 4)
                store.conversations.insert(chat, at: 0)
                store.selectedID = chat.id
            }
            if view == "scheduled-header" || view == "scheduled-header-chat" {
                NativeScheduleShotFixture.populate(store)
                if let index = store.schedules.firstIndex(where: { $0.id == "shot-digest" }) {
                    if view == "scheduled-header-chat" {
                        var chat = ConversationTopBarShot.titledChat()
                        chat.title = store.schedules[index].title
                        store.conversations.insert(chat, at: 0)
                        store.schedules[index].conversationID = chat.id
                    }
                    store.openSchedule(store.schedules[index].id)
                }
            }
            if ["scheduled", "scheduled-paused", "scheduled-caught-up", "scheduled-anything", "scheduled-narrow", "scheduled-menu", "scheduled-focus"].contains(view) {
                NativeScheduleShotFixture.populate(store, assistantPaused: view == "scheduled-paused", caughtUp: view == "scheduled-caught-up",
                                                   anythingElse: view == "scheduled-anything",
                                                   table: ["scheduled", "scheduled-narrow", "scheduled-menu", "scheduled-focus"].contains(view))
            }
            content = AnyView(
                ShotView(store: store, section: section,
                         emptyChat: view == "empty" || view == "attach" || view == "sidebar-collapsed" || view == "companion-connection",
                         needsConnection: view == "companion-connection",
                         attachDemo: view == "attach",
                         streaming: view == "chats-streaming",
                         folder: view.hasPrefix("chats-folder"),
                         folderState: view == "chats-folder-missing" ? .missing : view == "chats-folder-offline" ? .offline("Notes")
                             : view == "chats-folder-denied" ? .denied : .usable,
                         command: view == "chats-command",
                         schedule: view == "chats-schedule",
                         collapsedSidebar: view == "sidebar-collapsed" || view == "chat-collapsed" || view == "artifacts-collapsed" || view == "chat-fullscreen" || view == "chat-long-title",
                         fullScreenShot: view == "chat-fullscreen",
                         mentions: view == "chats-mentions",
                         jumpToLatest: view == "chats-jump",
                         height: WorkDocumentShot.views.contains(view) ? size.height : 760,
                         artifactSelection: artifactSeed?.selection,
                         artifactFilter: artifactSeed?.filter ?? .all,
                         artifactSearch: artifactSeed?.search ?? "",
                         artifactNotice: artifactSeed?.notice,
                         artifactSort: artifactSeed?.sort ?? .lastOpened,
                         artifactLayout: artifactSeed?.layout,
                         projectSelection: projectSeed?.selection,
                         integrationsSeed: integrationsSeed,
                         workColumn: view == "conversation-work",
                         workCollapsed: view == "conversation-narrow",
                         voiceAvailability: ComposerVoiceAvailability(dictation: view == "chats-dictating", voiceChat: view == "chats-dictating"),
                         dictating: view == "chats-dictating",
                         width: size.width,
                         documentEdits: documentEdit?.edits)
                    .environment(\.renderSafe, true)
                    .environment(\.sourcesListExpanded, view == "artifacts-sources-open")
                    .environment(\.scheduledShotMenu, view == "scheduled-menu" ? "shot-garden" : nil)
                    .environment(\.rowShotFocusFirst, ["artifacts-focus", "artifacts-list-focus", "scheduled-focus"].contains(view))
                    .environmentObject(store)
                    .environmentObject(integrationsSeed?.config ?? ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in }))
                    .overlay(alignment: .topLeading) {
                        if view == "integrations-menu", let seed = integrationsSeed, let server = seed.config.nativeMCP.servers.first(where: { $0.id == seed.selection }) {
                            IntegrationsMenuShot(actions: IntegrationsPageModel.menu(seed.config.nativeMCP.connection(server))).padding(.leading, 705).padding(.top, 388)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        }

        let renderer = ImageRenderer(content: content.environment(\.colorScheme, scheme)
            .environment(\.companionName, store.companionDisplayName))
        renderer.scale = 2.0
        guard let nsImage = renderer.nsImage,
              let tiff = nsImage.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            CompanionShotFixture.removeLeftovers()
            FileHandle.standardError.write(Data("render failed\n".utf8))
            exit(1)
        }
        CompanionShotFixture.removeLeftovers()
        do {
            try png.write(to: AppLocations.checkedOutput(path))
            print("wrote \(path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("write failed: \(error)\n".utf8))
            exit(1)
        }
    }
}

/// Render-safe mirror of the Settings window (ImageRenderer can't draw live TextFields or the
/// tabbed Settings chrome) — Connection tab with sample values and an inline test result.
struct SettingsShotView: View {
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 3) {
                    shotTab("Endpoints", .link, active: true)
                    shotTab("Model", .model, active: false)
                    shotTab("Persona", .person, active: false)
                    shotTab("Tools", .tool, active: false)
                }
                .padding(3).background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline, lineWidth: 1))

                VStack(alignment: .leading, spacing: 10) {
                    Text("SAVED ENDPOINTS").font(.system(size: 10, weight: .semibold)).tracking(0.5)
                        .foregroundStyle(Theme.textSecondary)
                    fieldRow("Endpoint", "Home model server")
                    fieldRow("Base URL", "https://models.example/v1")
                    fieldRow("API key", "Saved in Mac keychain")
                    HStack(spacing: 10) {
                        Text("Add endpoint").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Theme.surfaceHover).clipShape(RoundedRectangle(cornerRadius: 6))
                        Text("API keys stay out of chat history and the settings file.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        Spacer()
                    }
                }
                HStack {
                    Text("Saved").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text("Save").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background(Theme.accent.opacity(0.9)).foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(22).frame(width: 560)
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 1))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.textPrimary)
        .environment(\.colorScheme, .dark)
    }

    private func shotTab(_ title: String, _ icon: InterfaceIcon, active: Bool) -> some View {
        HStack(spacing: 6) {
            InterfaceIconView(icon: icon, size: InterfaceIconSize.small)
            Text(title).font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
        .frame(maxWidth: .infinity).padding(.vertical, 5)
        .background(active ? Theme.surfaceHover : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func fieldRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .frame(width: 90, alignment: .trailing)
            Text(value).font(.system(size: 12))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.hairline, lineWidth: 1))
        }
    }
}

struct AdvancedControlsShotView: View {
    let variant: String

    private var restricted: Bool { variant.hasSuffix("restricted") }
    private var model: String { "qwen3-30b-a3b" }
    private var profile: ModelCapabilityProfile {
        ModelCapabilityProfile(
            acceptsImages: false, supportsTools: true, supportsStreaming: !restricted,
            maxImagesPerRequest: 0, supportsReasoning: !restricted)
    }
    private var overrides: ModelParameterOverrides {
        var values: [ModelParameterID: ModelParameterValue] = [
            .temperature: .number(0.6),
            .maxOutputTokens: .integer(2048),
        ]
        if !restricted {
            values[.reasoningEffort] = .choice("high")
            values[.streaming] = .flag(false)
        }
        return ModelParameterOverrides(
            values: values,
            custom: [CustomModelParameter(
                id: "shot", key: "repetition_penalty", kind: .number, raw: "1.05")])
    }
    private var trace: NativeRequestTrace {
        let options = NativeChatRequestOptions.resolve(
            overrides: overrides, profile: profile,
            savedTemplateKwargs: nil, environmentTemplateKwargs: nil)
        return NativeRequestTrace.make(
            model: model,
            streaming: profile.supportsStreaming && (options.streamingOverride ?? true),
            options: options, timestamp: Date())
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    InterfaceIconView(icon: .expand, size: InterfaceIconSize.mark)
                        .foregroundStyle(Theme.textSecondary)
                    Text("Advanced controls").font(.system(size: 13, weight: .medium))
                    Text("\(overrides.values.count + overrides.custom.count) overridden")
                        .font(.system(size: 11)).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Theme.accent.opacity(0.15)).clipShape(Capsule())
                    Spacer()
                }
                Text("These settings apply to \(model) on this endpoint only. A control left at its endpoint default is never sent, so the endpoint keeps its own behavior.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                ForEach(
                    [ModelParameterGroup.sampling, .tokens, .reasoning, .streamingContext],
                    id: \.self
                ) { group in
                    groupBox(group)
                }
                providerBox
                traceBox
            }
            .padding(22).frame(width: 660)
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 1))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.textPrimary)
    }

    @ViewBuilder private func groupBox(_ group: ModelParameterGroup) -> some View {
        let declarations = ModelParameterCatalog.all.filter { $0.group == group }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(group.label).font(.system(size: 12, weight: .semibold))
                Spacer()
                if declarations.contains(where: { overrides.values[$0.id] != nil }) {
                    Text("Reset group").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            ForEach(declarations) { declaration in
                row(declaration)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func row(_ declaration: ModelParameterDeclaration) -> some View {
        let value = overrides.values[declaration.id]
        let supported = declaration.capability.supported(by: profile)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(declaration.name).font(.system(size: 12, weight: .medium))
                Text(declaration.scope.label)
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Theme.textSecondary.opacity(0.12)).clipShape(Capsule())
                Spacer()
                if !supported {
                    Text("Unavailable").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                } else if let value {
                    Text(value.display).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.accent)
                    Text("Reset").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                } else {
                    Text("Endpoint default").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    Text("Override").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            if !supported {
                Text(declaration.capability.requirement)
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var providerBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ModelParameterGroup.provider.label).font(.system(size: 12, weight: .semibold))
            Text("Custom parameters travel in the request's chat template kwargs object, the escape hatch for provider-specific knobs the controls above do not model.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            HStack(spacing: 8) {
                Text("repetition_penalty").font(.system(size: 11, design: .monospaced))
                Text("Number").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                Text("1.05").font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.accent)
                Spacer()
                Text("Sent as chat_template_kwargs.repetition_penalty")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var traceBox: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Last request").font(.system(size: 12, weight: .semibold))
            ForEach(trace.items) { item in
                HStack(spacing: 8) {
                    Text(item.key).font(.system(size: 11, design: .monospaced))
                    Text(item.value).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text(item.source).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    Text(item.destination)
                        .font(.system(size: 10)).foregroundStyle(Theme.textSecondary.opacity(0.7))
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct NativeSettingsShotView: View {
    let variant: String

    private var tab: String {
        if variant.hasSuffix("persona") { return "Persona" }
        if variant.hasSuffix("tools") { return "Tools" }
        return "Model"
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 3) {
                    shotTab("Endpoints", .link)
                    shotTab("Model", .model)
                    shotTab("Persona", .person)
                    shotTab("Tools", .tool)
                }
                .padding(3).background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline, lineWidth: 1))
                bodyContent
                HStack {
                    Spacer()
                    Text("Save").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background(Theme.accent.opacity(0.9)).foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(22).frame(width: 620)
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 1))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.textPrimary)
    }

    @ViewBuilder private var bodyContent: some View {
        if tab == "Persona" {
            VStack(alignment: .leading, spacing: 10) {
                Text("PROMPT LIBRARY").font(.system(size: 10, weight: .semibold)).tracking(0.5)
                    .foregroundStyle(Theme.textSecondary)
                Text(NativeChatSettings.defaultSystemPrompt)
                    .font(.system(size: 13)).padding(12).frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                    .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
                HStack { Spacer(); Text("View full prompt · History · Export") }
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        } else if tab == "Tools" {
            VStack(alignment: .leading, spacing: 12) {
                Text("TOOLS").font(.system(size: 10, weight: .semibold)).tracking(0.5)
                    .foregroundStyle(Theme.textSecondary)
                HStack(spacing: 10) {
                    InterfaceIconView(icon: .checkboxOn, size: InterfaceIconSize.regular).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Apple Reminders").font(.system(size: 12, weight: .medium))
                        Text("Reads and updates your reminder lists.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Text("Enabled").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.accent)
                }
                .padding(10).background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
                Text("UNAVAILABLE").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                unavailable("Connected services", "Connected services are managed under Plugins.")
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("CHOOSE A MODEL").font(.system(size: 10, weight: .semibold)).tracking(0.5)
                    .foregroundStyle(Theme.textSecondary)
                HStack {
                    Text("Home model server").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text("Refresh model list").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(Theme.surfaceHover).clipShape(RoundedRectangle(cornerRadius: 6))
                }
                if variant.hasSuffix("error") {
                    Label { Text("Authentication failed. Check the API key, save it, then retry.") } icon: { InterfaceIconView(icon: .locked, size: InterfaceIconSize.small) }
                        .font(.system(size: 12)).foregroundStyle(.red)
                } else {
                    Label { Text("Loaded 3 model identifiers.") } icon: { InterfaceIconView(icon: .done, size: InterfaceIconSize.small) }
                        .font(.system(size: 12)).foregroundStyle(.green)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("SELECTED MODEL").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                    Text("qwen3-30b-a3b").font(.system(.body, design: .monospaced))
                    Text("You chose this model.").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
                ForEach(["qwen3-30b-a3b", "qwen3-coder-30b", "qwen3-vl-8b"], id: \.self) { model in
                    HStack {
                        InterfaceIconView(icon: model == "qwen3-30b-a3b" ? .radioOn : .radioOff, size: InterfaceIconSize.regular)
                        Text(model).font(.system(.body, design: .monospaced))
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func shotTab(_ title: String, _ icon: InterfaceIcon) -> some View {
        HStack(spacing: 5) { InterfaceIconView(icon: icon, size: InterfaceIconSize.small); Text(title) }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(title == tab ? Theme.textPrimary : Theme.textSecondary)
            .frame(maxWidth: .infinity).padding(.vertical, 5)
            .background(title == tab ? Theme.surfaceHover : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func unavailable(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label { Text(title) } icon: { InterfaceIconView(icon: .withheld, size: InterfaceIconSize.small) }
            Text(detail).font(.system(size: 11)).foregroundStyle(.orange)
        }
        .padding(9).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Render-safe mirror of the first-run onboarding sheet.
struct OnboardingShotView: View {
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    TandemMark(size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Set up Tandem").font(.system(size: 20, weight: .semibold))
                        Text("Connect a model. Memory is optional and can be set up later in Settings.")
                            .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                }
                HStack(spacing: 8) {
                    ForEach(Array(OnboardingSheet.steps.enumerated()), id: \.offset) { index, title in
                        step(String(index + 1), title, done: index == 0)
                        if index < OnboardingSheet.steps.count - 1 { Divider().frame(width: 14, height: 1) }
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    fieldRow("Saved name", "Home model server")
                    fieldRow("Model endpoint", "https://models.example/v1")
                    fieldRow("API key (optional)", "Saved in Mac keychain")
                    HStack(spacing: 10) {
                        Text("Add endpoint").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Theme.surfaceHover).clipShape(RoundedRectangle(cornerRadius: 6))
                        Text("You can save more endpoints later in Settings.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        Spacer()
                    }
                }
                HStack {
                    Spacer()
                    Text("Skip for now").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    Text("Continue").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Theme.accent.opacity(0.9)).foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(24).frame(width: 480)
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 1))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.textPrimary)
    }

    private func step(_ number: String, _ title: String, done: Bool) -> some View {
        HStack(spacing: 4) {
            if done {
                InterfaceIconView(icon: .done, size: InterfaceIconSize.mark)
            } else {
                Text(number)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.surface)
                    .frame(width: InterfaceIconSize.mark, height: InterfaceIconSize.mark)
                    .background(Circle().fill(Theme.textSecondary))
            }
            Text(title)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(done ? Theme.accent : Theme.textSecondary)
    }

    private func fieldRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textSecondary)
            Text(value).font(.system(size: 12))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.hairline, lineWidth: 1))
        }
    }
}

/// Render-safe update surfaces: the sidebar banner (with a mock newer release) and the
/// About versions block with a minor-version mismatch showing.
@MainActor
struct UpdateShotView: View {
    private let checker: UpdateChecker

    init() {
        let c = UpdateChecker()
        c.available = ReleaseInfo(
            tag_name: "v0.2.0",
            html_url: "https://github.com/DisplacedForest/tandem/releases/latest",
            body: nil,
            assets: [.init(name: "Tandem.app.zip", browser_download_url: "https://example.invalid/Tandem.app.zip")])
        checker = c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Sidebar banner").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            UpdateBanner().environmentObject(checker).frame(width: 300)

            Text("Settings · About").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("App").foregroundStyle(Theme.textSecondary); Spacer(); Text("0.1.0") }
                HStack { Text(AboutSettingsCopy.server).foregroundStyle(Theme.textSecondary); Spacer(); Text("0.2.0") }
                Label {
                    Text("App and server minor versions differ. Update the older side when convenient.")
                } icon: {
                    InterfaceIconView(icon: .warning, size: InterfaceIconSize.mark)
                }
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            .font(.system(size: 13))
            .padding(14).frame(width: 300)
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline, lineWidth: 1))

            Spacer(minLength: 0)
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Theme.textPrimary)
        .environment(\.colorScheme, .dark)
    }
}

private struct ShotBrandMarks: View {
    private let markSizes: [CGFloat] = [16, 18, 22, 32, 44, 120]
    private let templateSizes: [CGFloat] = [16, 18, 22, 32]

    var body: some View {
        VStack(spacing: 0) {
            strip(dark: true)
            strip(dark: false)
        }
    }

    private func strip(dark: Bool) -> some View {
        HStack(alignment: .center, spacing: 22) {
            ForEach(markSizes, id: \.self) { size in
                TandemLogoMark(size: size)
            }
            Divider().frame(height: 60)
            ForEach(templateSizes, id: \.self) { size in
                Image(nsImage: TandemTemplate.image(pointSize: size))
                    .renderingMode(.template)
                    .foregroundStyle(dark ? Color.white : Color.black)
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(dark ? Color(red: 0.07, green: 0.08, blue: 0.09) : Color(red: 0.96, green: 0.96, blue: 0.94))
    }
}

private struct ShotCompanionStates: View {
    private let appearance = CompanionAppearance(shape: .pebble, color: .sage)
    var figure: CGFloat = 120

    var body: some View {
        Grid(horizontalSpacing: 48, verticalSpacing: figure < 60 ? 24 : 36) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { column in
                        cell(CompanionState.allCases[row * 3 + column])
                    }
                }
            }
        }
    }

    private func cell(_ state: CompanionState) -> some View {
        VStack(spacing: 14) {
            CompanionAvatarView(appearance: appearance, state: state, size: figure, renderSafe: true)
            Text(state.displayName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

@MainActor
enum CompanionShotFixture {
    private static var leftovers: [URL] = []

    static func removeLeftovers() {
        for folder in leftovers { try? FileManager.default.removeItem(at: folder) }
        leftovers = []
    }

    static func store() -> ChatStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tandem-companion-shot-\(UUID().uuidString.lowercased())", isDirectory: true)
        leftovers.append(root)
        let artifacts = root.appendingPathComponent("artifacts", isDirectory: true)
        try? FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        guard let repository = try? LocalChatRepository(inMemory: true, artifactDirectory: artifacts) else { return ChatStore() }
        let store = ChatStore(
            nativeConfig: nil, nativeTransport: nil, repository: repository,
            attachmentStore: NativeAttachmentStore(directory: artifacts),
            artifactPersistenceEnabled: false)
        store.companionDefaults = AppLocations.scratchPreferences()
        store.ensureCompanionThread()
        guard let id = store.companionThreadID, let index = store.conversations.firstIndex(where: { $0.id == id }) else { return store }
        let now = Date()
        store.conversations[index].messages = [
            Message(role: .user, text: "What did we decide about the greenhouse vents?", createdAt: now.addingTimeInterval(-600)),
            Message(role: .assistant, text: "We agreed to open them at 24 degrees and close them at dusk. The group wanted a short note so everyone follows the same routine.", createdAt: now.addingTimeInterval(-540)),
            Message(role: .user, text: "Draft the note for the group", createdAt: now.addingTimeInterval(-60)),
        ]
        store.setCompanionSeenReplyForTesting("")
        store.companionDraft = "Keep it to three lines"
        return store
    }
}

extension PulseCard {
    static func deepMock() -> PulseCard {
        let body = """
        I'm surfacing this because Ashvale's entire summer hinges on one number, and it happens to be a club record. [1]

        ```tandem:stats
        {"cards":[{"value":"£70m","label":"reported fee","sub":"club record"},{"value":"34","label":"league apps","sub":"this season"},{"value":"7","label":"goal contributions"}]}
        ```

        Joe Carter is being lined up as potentially the most expensive sale in the club's history [1], with reported interest pushing toward the £70m mark after a breakout campaign in midfield. [2]

        [[img:1]]

        That fee reshapes the rebuild. With the window closing on September 1, the manager is said to favour reinvesting in one deep-lying playmaker rather than spreading the budget across three squad pieces. [2,3]

        ```tandem:chart
        {"type":"bar","title":"Midfield minutes, 2025-26","yLabel":"mins","series":[{"name":"mins","points":[{"x":"Carter","y":2890},{"x":"Okafor","y":2100},{"x":"Reyes","y":2750}]}]}
        ```

        So what: if the Carter sale completes, the tell will be the reinvestment. Watch for a single marquee midfielder, not a scattering of depth signings. [3]
        """
        return PulseCard(
            id: "deep", title: "Ashvale's record-breaking summer", preview: "Carter sale could fund the rebuild.",
            subtitle: "Pulse", imageURL: "", tint: "#472f22",
            sourceList: [
                PulseSource(n: 1, title: "Ashvale eye club-record fee for Carter", url: "https://sport.example.com/ashvale-record-fee"),
                PulseSource(n: 2, title: "Inside Ashvale Rovers' transfer plan", url: "https://news.example.com/ashvale-transfer-plan"),
                PulseSource(n: 3, title: "The manager's midfield priority for the window", url: "https://local.example.com/midfield-priority"),
            ],
            inlineImages: [
                PulseInlineImage(n: 1, url: "", caption: "Joe Carter in midfield this season", sourceN: 2),
            ],
            body: body)
    }
}
