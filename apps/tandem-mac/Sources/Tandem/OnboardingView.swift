import SwiftUI

struct OnboardingSheet: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var step = 0
    @State private var loaded = false
    @StateObject private var setup = FirstChatSetup()
    @StateObject private var imageCheck = ImageServerCheck()
    @State private var imageDraft = ImageServerDraft()
    @State private var imagesOpen = false
    @State private var namesOpen = false
    var previewImages = false

    static let steps = ["Connection", "Model", "Options"]

    private var title: String {
        switch step {
        case 0: "Connect to a model"
        case 1: "Choose a chat model"
        default: "Memory and images"
        }
    }

    private var button: String {
        switch step {
        case 0: setup.problem == nil ? "Connect" : "Try again"
        case 1: "Continue"
        default: "Start chatting"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                TandemMark(size: 34)
                Text(title).font(.system(size: 22, weight: .semibold))
                Spacer()
            }
            HStack(spacing: 8) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, name in
                    HStack(spacing: 5) {
                        if index < step {
                            InterfaceIconView(icon: .done, size: InterfaceIconSize.mark)
                        }
                        Text(name)
                    }
                    .font(.system(size: 12, weight: index == step ? .semibold : .regular))
                    .foregroundStyle(index <= step ? Theme.accent : Theme.textSecondary)
                    .accessibilityAddTraits(index == step ? .isSelected : [])
                    if index < Self.steps.count - 1 { Divider().frame(width: 20, height: 1) }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch step {
                    case 0:
                        NearbyModelPicker(onSharedConnection: {
                            setup.cancel()
                            config.prepareModelSelection()
                            move(to: 2)
                        })
                        Divider()
                        NativeEndpointEditor(addsOnEntry: true)
                            .labeledContentStyle(SetupFieldStyle())
                        if !isShared {
                            Text(ModelSettingsCopy.setupNote)
                                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        DisclosureGroup("Your name and your companion’s name", isExpanded: $namesOpen) {
                            IdentityOnboardingEditor()
                                .labeledContentStyle(SetupFieldStyle()).padding(.top, 10)
                        }
                    case 1:
                        NativeModelEditor(inSetup: true)
                    default:
                        options
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .id(step)
            if let error = setup.problem {
                Label { Text(error).fixedSize(horizontal: false, vertical: true) }
                    icon: { InterfaceIconView(icon: .failed, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.red)
            }
            HStack {
                Button("Skip for now") {
                    setup.cancel()
                    if config.nativeResolved != nil {
                        finish(skipping: true)
                    } else {
                        config.skipOnboarding()
                        if !config.nativeSettings.hasValidConfiguration { store.disconnectNativeChat() }
                    }
                }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Spacer()
                if setup.job != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { setup.cancel() }
                } else {
                    if step > 0 {
                        Button("Back") { move(to: FirstChatSetup.back(from: step, profile: config.activeNativeProfile)) }
                    }
                    Button(button) { advance() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 620, height: step == 2 && imagesOpen ? 580 : 460)
        .onChange(of: config.serverRevision) { _, _ in
            if step == 0 { setup.cancel() }
        }
        .onChange(of: config.activeNativeProfile?.selectedModel) { _, _ in
            if step == 1 { setup.problem = nil }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            imagesOpen = previewImages
            step = config.nativeSettings.resumeStep()
            if step == 1 && config.activeNativeProfile?.discoveredModels.count == 1 && config.nativeResolved != nil {
                step = 2
            }
            if step == 1 { config.prepareModelSelection() }
            if config.nativeSettings.onboardingState != .inProgress || config.nativeSettings.onboardingStep != step {
                config.updateOnboarding(step: step)
            }
        }
        .onDisappear {
            setup.cancel()
            imageCheck.stop()
        }
    }

    private var isShared: Bool {
        guard let base = URL(string: config.nativeDiscoveryConfiguration.baseURL) else { return false }
        return SharedModelEndpoint(base) != nil
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let resolved = config.nativeResolved {
                HStack {
                    Text("Chat model").foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text(verbatim: resolved.model).fontWeight(.medium).lineLimit(2).truncationMode(.middle)
                }
                Divider()
            }
            NativeMemoryOnboardingEditor()
            Divider()
            DisclosureGroup(isExpanded: $imagesOpen) {
                VStack(alignment: .leading, spacing: 12) {
                    ImageServerFields(draft: $imageDraft, check: imageCheck)
                        .textFieldStyle(.roundedBorder)
                        .labeledContentStyle(SetupFieldStyle())
                    if imageDraft.value?.isEmpty == false && imageCheck.job == nil && imageCheck.result == nil {
                        Text("Check this address to use it for images.")
                            .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(.top, 12)
            } label: {
                if imageDraft.value == "" && config.envOverride(NativeImageTools.configKey) == nil {
                    Text("Image generation off")
                } else if FirstChatSetup.shouldSaveImage(imageDraft, check: imageCheck, config: config) {
                    Label { Text("Image server ready") } icon: { InterfaceIconView(icon: .done, size: InterfaceIconSize.small) }
                } else {
                    Text("Set up image generation").font(.system(size: 14, weight: .medium))
                }
            }
        }
        .onChange(of: imagesOpen) { _, expanded in
            if !expanded { imageCheck.cancelPending() }
        }
        .onChange(of: imageDraft.value) { _, value in
            if imageCheck.address != value { imageCheck.stop() }
        }
    }

    private func advance() {
        setup.problem = nil
        switch step {
        case 0:
            setup.connect(config) { move(to: $0) }
        case 1:
            guard config.nativeResolved != nil else {
                setup.problem = "Choose a chat model to continue."
                return
            }
            move(to: 2)
        default: finish()
        }
    }

    private func move(to value: Int) {
        setup.problem = nil
        if value != 2 { imageCheck.cancelPending() }
        if value == 1 { config.prepareModelSelection() }
        else { config.discardUntouchedEntryProfile() }
        step = value
        config.updateOnboarding(step: value)
    }

    private func finish(skipping: Bool = false) {
        guard let resolved = config.nativeResolved else {
            setup.problem = "Go back and check the server address and your chat model."
            return
        }
        do {
            if !skipping && FirstChatSetup.shouldSaveImage(imageDraft, check: imageCheck, config: config) {
                _ = try imageDraft.save(in: config)
            } else {
                try config.save()
            }
        } catch {
            setup.problem = ServicesSettingsCopy.saveFailure(error)
            return
        }
        store.adoptNative(
            resolved,
            systemPrompt: config.nativeSettings.systemPrompt,
            activePersonaID: config.nativeSettings.activePersonaID,
            ownerName: config.ownerName,
            companion: CompanionSubject(config.suppliedAssistantName),
            enabledToolIDs: config.nativeSettings.enabledToolIDs,
            capabilityOverrides: config.nativeSettings.capabilityOverrides,
            visionBridge: config.visionBridgeResolved,
            memorySettings: config.nativeSettings.memory,
            memoryService: config.nativeMemoryService,
            rules: config.nativeSettings.rules,
            capabilityDeclarations: config.capabilityTools.declarations)
        if skipping {
            config.skipOnboarding()
        } else {
            config.completeOnboarding()
            FirstChatSetup.offerQuestion(in: store)
        }
    }
}

private struct SetupFieldStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.frame(width: 132, alignment: .leading)
            configuration.content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct NativeMemoryOnboardingEditor: View {
    @EnvironmentObject var config: ConfigStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: config.memoryBoolBinding(\.enabled)) {
                Text("Use memory in chats").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .accessibilityLabel("Use memory in chats")
            .font(.system(size: 14, weight: .medium))
            Text("Tandem keeps details you approve on this Mac and can use them in future replies.")
                .fixedSize(horizontal: false, vertical: true)
            if config.nativeSettings.memory.generateFromChats {
                Text("With your current settings, turning on memory also lets Tandem suggest details from finished chats for your review.")
            }
        }
        .font(.system(size: 13))
    }
}

struct IdentityOnboardingEditor: View {
    @EnvironmentObject var config: ConfigStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Companion's name") {
                TextField("Optional", text: config.binding("assistant_name"))
                    .accessibilityLabel("Companion's name")
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 360)
            }
            LabeledContent("Your name") {
                TextField("Optional", text: config.binding("owner_name"))
                    .accessibilityLabel("Your name")
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 360)
            }
        }
    }
}
