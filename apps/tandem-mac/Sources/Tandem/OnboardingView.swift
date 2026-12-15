import SwiftUI

struct OnboardingSheet: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var step = 0
    @State private var loaded = false
    @State private var error: String?

    static let steps = ["Connection", "Model", "Memory"]

    static func validAddress(_ address: String) -> Bool {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let host = url.host, !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return false }
        return (url.scheme == "http" || url.scheme == "https") && url.lastPathComponent == "v1"
    }

    private var title: String {
        switch step {
        case 0: "Connect to a model server"
        case 1: "Choose a chat model"
        default: "Should Tandem remember details?"
        }
    }

    private var detail: String {
        switch step {
        case 0: "Paste the address ending in /v1 from the app or service that runs your model."
        case 1: "Load the list from your server and choose the model you want to chat with."
        default: "You can finish with memory off and turn it on later in Settings."
        }
    }

    private let steps = OnboardingSheet.steps

    static func startingStep(saved: Int) -> Int {
        min(max(saved, 0), steps.count - 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                VeraMark(size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 20, weight: .semibold))
                    Text(detail)
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
            }

            HStack(spacing: 8) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, title in
                    HStack(spacing: 5) {
                        if index < step {
                            InterfaceIconView(icon: .done, size: InterfaceIconSize.mark)
                        } else {
                            Text("\(index + 1)")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Theme.surface)
                                .frame(width: InterfaceIconSize.mark, height: InterfaceIconSize.mark)
                                .background(Circle().fill(index <= step ? Theme.accent : Theme.textSecondary))
                        }
                        Text(title)
                    }
                    .font(.system(size: 11, weight: index == step ? .semibold : .regular))
                    .foregroundStyle(index <= step ? Theme.accent : Theme.textSecondary)
                    if index < steps.count - 1 { Divider().frame(width: 18, height: 1) }
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch step {
                    case 0:
                        VStack(alignment: .leading, spacing: 12) {
                            NativeEndpointEditor(addsOnEntry: true)
                            Text(ModelSettingsCopy.setupNote)
                                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Divider().padding(.vertical, 6)
                            IdentityOnboardingEditor()
                        }
                        .labeledContentStyle(SetupFieldStyle())
                    case 1: NativeModelEditor(inSetup: true)
                    default: NativeMemoryOnboardingEditor()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }

            if let error {
                Label { Text(error) } icon: { InterfaceIconView(icon: .failed, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.red)
            }

            HStack {
                Button("Skip for now") { config.skipOnboarding() }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Spacer()
                if step > 0 { Button("Back") { move(to: step - 1) } }
                Button(step == steps.count - 1 ? "Finish" : "Continue") { advance() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 620, height: 460)
        .onChange(of: config.activeNativeProfile?.baseURL) { _, _ in
            if step == 0 { error = nil }
        }
        .onChange(of: config.activeNativeProfile?.selectedModel) { _, _ in
            if step == 1 { error = nil }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            step = Self.startingStep(saved: config.nativeSettings.onboardingStep)
            if config.nativeSettings.onboardingState != .inProgress {
                config.updateOnboarding(step: step)
            }
        }
    }

    private func advance() {
        error = nil
        switch step {
        case 0:
            guard let profile = config.activeNativeProfile, Self.validAddress(profile.baseURL) else {
                error = "Enter the full server address, starting with http:// or https:// and ending in /v1."
                return
            }
        case 1:
            guard config.activeNativeProfile?.selectedModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                error = config.activeNativeProfile?.discoveredModels.isEmpty == false
                    ? "Choose a chat model from the list to continue."
                    : "Load the model list first. Go back if you need to change the address or key."
                return
            }
        default:
            finish()
            return
        }
        move(to: step + 1)
    }

    private func move(to value: Int) {
        error = nil
        config.discardUntouchedEntryProfile()
        step = value
        config.updateOnboarding(step: value)
    }

    private func finish() {
        do { try config.save() } catch let saveError {
            error = "Tandem could not save these settings: \(saveError.localizedDescription)"
            return
        }
        guard let resolved = config.nativeResolved else {
            error = "Go back and check the server address and your chat model."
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
        config.completeOnboarding()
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
            } else {
                Text("You can turn on suggestions from finished chats in Settings under Memory.")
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
