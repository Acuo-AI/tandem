import Carbon.HIToolbox
import SwiftUI
import os

struct SettingsView: View {
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var config: ConfigStore
    var vaultFixture: VaultModel?
    var body: some View {
        TabView(selection: $store.settingsTab) {
            ForEach(SettingsTab.allCases) { tab in
                page(tab).tabItem { Label { Text(tab.title) } icon: { InterfaceTabImage.image(tab.icon) } }.tag(tab)
            }
        }
        .tabViewStyle(.grouped)
        .frame(width: 860, height: 640)
        .onChange(of: config.serverRevision) { _, _ in store.resetChatCheck() }
        .onChange(of: config.activeNativeProfile?.selectedModel) { _, _ in store.resetChatCheck() }
    }

    @ViewBuilder private func page(_ tab: SettingsTab) -> some View {
        switch tab {
        case .connection: ConnectionTab()
        case .model: ModelTab()
        case .persona: PersonaTab()
        case .memory: NativeMemorySettingsTab()
        case .nativeTools: NativeToolsTab()
        case .rules: RulesSettingsTab()
        case .vault: VaultSettingsTab(fixture: vaultFixture)
        case .image: ImageTab()
        case .search: SearchTab()
        case .identity: IdentityTab()
        case .about: AboutTab()
        }
    }
}

extension SettingsTab {
    var title: String {
        switch self {
        case .connection: "Endpoints"
        case .model: "Model"
        case .persona: "Persona"
        case .memory: MemorySettingsCopy.tab
        case .nativeTools: "Tools"
        case .rules: "Rules"
        case .vault: "Vault"
        case .image: "Image"
        case .search: "Search"
        case .identity: "Identity"
        case .about: "About"
        }
    }

    var icon: InterfaceIcon {
        switch self {
        case .connection: .link
        case .model: .model
        case .persona: .companion
        case .memory: .memory
        case .nativeTools: .tool
        case .rules: .rules
        case .vault: .key
        case .image: .image
        case .search: .search
        case .identity: .person
        case .about: .info
        }
    }
}

// MARK: - Tabs

struct ConnectionTab: View {
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var config: ConfigStore
    var body: some View {
        Form {
            Section {
                NativeEndpointEditor()
                NearbyModelPicker()
            } header: {
                HStack(spacing: 6) {
                    Text("Saved endpoints")
                    InfoTip(text: ModelSettingsCopy.endpointsTip)
                }
            }
            if config.sharedModelHost.model != nil || config.nativeResolved.map({ SharedModelEndpoint($0.baseURL) == nil }) == true {
                SharedModelSection(host: config.sharedModelHost)
            }
            Section {
                if let resolved = config.nativeResolved {
                    Text(store.chatGuidance(for: resolved))
                } else if NativeChatSettings.validAddress(config.activeNativeProfile?.baseURL ?? "") {
                    Button("Choose a chat model") { store.settingsTab = .model }
                }
                Button("Resume setup guide") { config.beginOnboarding() }
            } header: {
                HStack(spacing: 6) {
                    Text("Setup guide")
                    InfoTip(text: ModelSettingsCopy.setupGuideTip)
                }
            }
            SaveSection()
        }
        .formStyle(.grouped)
    }
}

struct ModelTab: View {
    @EnvironmentObject var config: ConfigStore

    var body: some View {
        Form {
            Section("Choose a model") {
                NativeModelEditor()
            }
            Section {
                NativeCapabilityEditor()
                NativeWindowEditor()
            } header: {
                HStack(spacing: 6) {
                    Text("Capabilities")
                    InfoTip(text: ModelSettingsCopy.capabilitiesTip)
                }
            }
            NativeModelRolesEditor(settings: $config.nativeSettings)
            if config.nativeSettings.modelRoles.images == nil {
                Section {
                    NativeVisionBridgeEditor()
                } header: {
                    HStack(spacing: 6) {
                        Text("Vision bridge")
                        InfoTip(text: ModelSettingsCopy.visionBridgeTip)
                    }
                }
            }
            Section {
                NativeAdvancedControlsEditor()
            }
            SaveSection()
        }
        .formStyle(.grouped)
    }
}

struct PersonaTab: View {
    static let preferencesID = "preferences"
    @State private var preferencesFocus = 0

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section("Preferences") { PreferencesSettingsView(focusRequest: preferencesFocus) }
                    .id(Self.preferencesID)
                Section("Prompt library") {
                    PromptLibraryView(
                        reveal: { target in withAnimation { proxy.scrollTo(target, anchor: .top) } },
                        onEditPreferences: {
                            withAnimation { proxy.scrollTo(Self.preferencesID, anchor: .top) }
                            preferencesFocus += 1
                        })
                }
                SaveSection()
            }
            .formStyle(.grouped)
        }
    }
}

struct NativeToolsTab: View {
    var body: some View {
        Form {
            Section("Tools") { NativeToolEditor() }
            SaveSection()
        }
        .formStyle(.grouped)
    }
}

struct NativeEndpointEditor: View {
    @EnvironmentObject var config: ConfigStore
    var addsOnEntry = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if config.nativeSettings.profiles.isEmpty {
                Text(ModelSettingsCopy.noEndpoint)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Button("Add endpoint") { config.addNativeProfile() }
            } else {
                if !addsOnEntry || !config.editingFirstServer {
                    HStack(spacing: 10) {
                        Picker(addsOnEntry ? "Server" : "Endpoint", selection: Binding(
                            get: { config.nativeSettings.activeProfileID ?? "" },
                            set: { config.selectProfile($0) })) {
                            ForEach(config.nativeSettings.profiles) { profile in
                                Text(addsOnEntry && profile.name == NativeEndpointProfile.defaultName
                                     ? (URL(string: profile.baseURL)?.host ?? "New server") : profile.name).tag(profile.id)
                            }
                        }
                        Button("Add") { config.addNativeProfile() }
                    }
                }
                if !addsOnEntry {
                    LabeledContent("Saved name") {
                        TextField("", text: config.activeProfileBinding(\.name),
                                  prompt: Text(verbatim: ModelSettingsCopy.namePlaceholder))
                            .labelsHidden().accessibilityLabel("Saved name").textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                    }
                }
                if let raw = config.activeNativeProfile?.baseURL, let url = URL(string: raw),
                   let shared = SharedModelEndpoint(url) {
                    LabeledContent("Shared by", value: shared.host)
                } else {
                    LabeledContent(addsOnEntry ? "Server address" : "Base URL") {
                        TextField("", text: addsOnEntry ? config.setupAddress : config.activeProfileBinding(\.baseURL),
                                  prompt: Text(verbatim: ModelSettingsCopy.baseURLPlaceholder))
                            .labelsHidden().accessibilityLabel(addsOnEntry ? "Server address" : "Base URL")
                            .textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(maxWidth: 360)
                    }
                    LabeledContent("API key") {
                        SecureField("", text: config.apiKeyBinding(),
                                    prompt: Text(verbatim: ModelSettingsCopy.optionalPlaceholder))
                            .labelsHidden().accessibilityLabel("API key").textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                    }
                }
                if let error = config.credentialError {
                    Text(error).font(.system(size: 12)).foregroundStyle(.orange)
                }
                if let override = config.envOverride("model_base") {
                    Text(SettingsEnvironmentCopy.overridesEndpoint(override))
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
        }
        .onAppear {
            if addsOnEntry { config.addNativeProfileOnEntry() }
        }
    }
}

struct NativeModelEditor: View {
    @EnvironmentObject var store: ChatStore
    var onSingleModel: (() -> Void)?
    private var inSetup: Bool { onSingleModel != nil }
    @EnvironmentObject var config: ConfigStore
    @State private var discovery: ModelDiscoveryState = .idle
    @State private var request: Task<Void, Never>?
    @State private var choiceSaveFailure: String?

    private var profile: NativeEndpointProfile? { config.activeNativeProfile }
    private var models: [String] {
        switch discovery {
        case .models(let values): return values
        default: return profile?.discoveredModels ?? []
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let profile {
                if !inSetup {
                    Text("Endpoint: \(profile.name)")
                        .font(.system(size: 12, weight: .medium))
                }
                Button(discovery == .loading ? ModelSettingsCopy.looking : (inSetup && models.isEmpty ? "Load model list" : "Refresh model list")) { discover() }
                    .disabled(discovery == .loading)
                    .help(discovery == .idle && !models.isEmpty ? ModelSettingsCopy.savedListHelp : "")
                discoveryMessage
                if !inSetup && needsConnection {
                    Button("Edit connection") { store.settingsTab = .connection }
                }
                if !profile.selectedModel.isEmpty && (!inSetup || config.envOverride("model") != nil || !models.contains(profile.selectedModel)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Selected model").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textSecondary)
                        Text(config.nativeResolved?.model ?? profile.selectedModel).font(.system(.body, design: .monospaced))
                        Text(config.envOverride("model").map(SettingsEnvironmentCopy.selectsModel)
                            ?? profile.selectionBasis?.explanation
                            ?? "Choose a model below.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        if !profile.discoveredModels.isEmpty,
                           !profile.discoveredModels.contains(profile.selectedModel) {
                            Text("This saved selection was not in the latest model list. It stays selected until you choose another model.")
                                .font(.system(size: 11)).foregroundStyle(.orange)
                        }
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                if models.isEmpty {
                    if discovery == .idle && !inSetup {
                        Text("Refresh the list to see which models this server offers.")
                            .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                } else {
                    VStack(spacing: 0) {
                        ForEach(models, id: \.self) { model in
                            Button { choose(model) } label: {
                                HStack {
                                    InterfaceIconView(icon: profile.selectedModel == model ? .radioOn : .radioOff, size: InterfaceIconSize.regular)
                                    Text(model).font(.system(.body, design: .monospaced))
                                    Spacer()
                                }
                                .contentShape(Rectangle()).padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(profile.selectedModel == model ? .isSelected : [])
                            if model != models.last { Divider() }
                        }
                    }
                }
                if let choiceSaveFailure {
                    Text(choiceSaveFailure)
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(ModelSettingsCopy.endpointFirst)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                if !inSetup {
                    Button("Set up a server") { store.settingsTab = .connection }
                }
            }
        }
        .onChange(of: config.serverRevision) { _, _ in
            request?.cancel()
            discovery = .idle
            choiceSaveFailure = nil
        }
        .onDisappear {
            request?.cancel()
            if discovery == .loading { discovery = .idle }
        }
    }

    private var needsConnection: Bool {
        switch discovery {
        case .idle, .models, .loading: false
        default: true
        }
    }

    @ViewBuilder private var discoveryMessage: some View {
        if let text = ModelSettingsCopy.discoveryMessage(discovery, inSetup: inSetup) {
            switch discovery {
            case .idle:
                EmptyView()
            case .loading:
                HStack { ProgressView().controlSize(.small); Text(verbatim: text) }
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            case .models:
                Label { Text(text) } icon: { InterfaceIconView(icon: .done, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.green)
            case .empty:
                Label { Text(text) } icon: { InterfaceIconView(icon: .info, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            case .noUsableModels:
                Label { Text(text) } icon: { InterfaceIconView(icon: .warning, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.orange)
            case .authenticationFailed:
                Label { Text(text) } icon: { InterfaceIconView(icon: .locked, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.red)
            case .networkFailed:
                Label { Text(text) } icon: { InterfaceIconView(icon: .offline, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.red)
            case .malformed:
                Label { Text(text) } icon: { InterfaceIconView(icon: .document, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.red)
            case .failed:
                Label { Text(text) } icon: { InterfaceIconView(icon: .failed, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.red)
            }
        }
    }

    private func choose(_ model: String) {
        do {
            try config.chooseNativeModel(model)
            choiceSaveFailure = nil
        } catch {
            choiceSaveFailure = ServicesSettingsCopy.saveFailure(error)
        }
    }

    private func discover() {
        guard let profile else { return }
        request?.cancel()
        let active = config.nativeDiscoveryConfiguration
        let revision = config.serverRevision
        discovery = .loading
        request = Task {
            do {
                let values = try await ConnectionTest.models(base: active.baseURL, apiKey: active.apiKey, nearby: profile.nearby == true)
                guard !Task.isCancelled, revision == config.serverRevision else { return }
                config.cacheDiscoveredModels(values)
                let advance = inSetup && FirstChatSetup.selectOnlyModel(in: config)
                discovery = values.isEmpty ? .empty : .models(values)
                do {
                    try config.save()
                    choiceSaveFailure = nil
                    if advance { onSingleModel?() }
                } catch {
                    choiceSaveFailure = ServicesSettingsCopy.saveFailure(error)
                }
            } catch {
                guard !Task.isCancelled, revision == config.serverRevision else { return }
                discovery = ModelDiscoveryState.classify(error)
            }
        }
    }
}

struct NativeCapabilityEditor: View {
    @EnvironmentObject var config: ConfigStore

    private var model: String {
        config.nativeResolved?.model
            ?? config.activeNativeProfile?.selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
    }
    private var resolution: ModelCapabilityCatalog.Resolution {
        config.nativeSettings.resolveCapabilities(model: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isEmpty {
                Text(ModelSettingsCopy.chooseModel)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            } else {
                if resolution.source == .override {
                    Button("Use defaults") { config.clearCapabilityOverride(model: model) }
                }
                Toggle("Accepts image input", isOn: capabilityBinding(\.acceptsImages))
                if resolution.profile.acceptsImages {
                    Stepper(
                        "Images per request: \(resolution.profile.maxImagesPerRequest)",
                        value: Binding(
                            get: { resolution.profile.maxImagesPerRequest },
                            set: { value in
                                config.updateCapability(model: model) { $0.maxImagesPerRequest = value }
                            }),
                        in: 1...16)
                }
                Toggle(ModelSettingsCopy.usesTools, isOn: capabilityBinding(\.supportsTools))
                Toggle("Supports streaming replies", isOn: capabilityBinding(\.supportsStreaming))
                Toggle("Supports reasoning controls", isOn: capabilityBinding(\.supportsReasoning))
            }
        }
    }

    private func capabilityBinding(_ keyPath: WritableKeyPath<ModelCapabilityProfile, Bool>) -> Binding<Bool> {
        Binding(
            get: { resolution.profile[keyPath: keyPath] },
            set: { value in
                config.updateCapability(model: model) { profile in
                    profile[keyPath: keyPath] = value
                    if keyPath == \.acceptsImages, value, profile.maxImagesPerRequest < 1 {
                        profile.maxImagesPerRequest = ModelCapabilityProfile.vision.maxImagesPerRequest
                    }
                }
            })
    }
}

struct NativeVisionBridgeEditor: View {
    @EnvironmentObject var config: ConfigStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Base URL") {
                TextField("", text: config.visionBridgeBinding(\.baseURL),
                          prompt: Text(verbatim: ModelSettingsCopy.visionBaseURLPlaceholder))
                    .labelsHidden().accessibilityLabel("Base URL").textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(maxWidth: 360)
            }
            LabeledContent("Model") {
                TextField("", text: config.visionBridgeBinding(\.model),
                          prompt: Text(verbatim: ModelSettingsCopy.visionModelPlaceholder))
                    .labelsHidden().accessibilityLabel("Model").textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(maxWidth: 360)
            }
            LabeledContent("API key") {
                SecureField("", text: $config.visionBridgeAPIKey,
                            prompt: Text(verbatim: ModelSettingsCopy.optionalPlaceholder))
                    .labelsHidden().accessibilityLabel("API key").textFieldStyle(.roundedBorder).frame(maxWidth: 360)
            }
            if let error = config.credentialError {
                Text(error).font(.system(size: 12)).foregroundStyle(.orange)
            }
            if config.nativeSettings.visionBridge.isConfigured {
                Label {
                    Text("The bridge is configured. Unsupported attachments are described here, with disclosure on every bridged turn.")
                } icon: {
                    InterfaceIconView(icon: .done, size: InterfaceIconSize.small)
                }
                    .font(.system(size: 12)).foregroundStyle(.green)
            }
        }
    }
}

enum ModelSettingsCopy {
    static let endpointsTip = "API keys are kept in your Mac keychain. The address is the one your model server gives for its OpenAI-compatible API, usually ending in /v1."
    static let capabilitiesTip = "These describe what the chosen model can do. Tandem doesn't check them for you."
    static let visionBridgeTip = "If the chosen model can't read images, Tandem can send them to a second model that can and pass its description along. Without one, Tandem asks before sending a message without its attachment."
    static let setupGuideTip = "You can return to setup at any time. Your saved servers, prompt, tools and chat history stay in place."
    static let setupNote = "Only enter an API key if your server needs one. Tandem saves it in your Mac’s keychain."
    static let namePlaceholder = "Home model server"
    static let baseURLPlaceholder = "https://model-host.example/v1"
    static let visionBaseURLPlaceholder = "https://vision-host.example/v1"
    static let visionModelPlaceholder = "Model name"
    static let optionalPlaceholder = "Optional"
    static let savedWithoutModel = "Saved. Add a model server and choose a model to start chatting."
    static let savedListHelp = "This is the list from the last time it loaded."
    static let loading = "Loading models…"
    static let noEndpoint = "Add a model server to begin."
    static let endpointFirst = "Add a model server first."
    static let chooseModel = "Choose a model to see what it can do."
    static let looking = "Looking for models…"
    static let usesTools = "Can use tools"
    static let empty = "This server has no models yet. Load a chat model on the server, then refresh the list."
    static let noUsableModels = "Tandem couldn’t find model names in the list. Check the server or try another address."
    static let authenticationFailed = "The server didn’t accept the API key. Check the key and try again."
    static let networkFailed = "Can’t reach the server. Check the address and your network, then try again."
    static let malformed = "Tandem couldn’t read the model list. Check that the server supports the OpenAI API and try again."

    static var fixedStrings: [String] {
        [endpointsTip, capabilitiesTip, visionBridgeTip, setupGuideTip, setupNote, namePlaceholder, baseURLPlaceholder, visionBaseURLPlaceholder,
         visionModelPlaceholder, optionalPlaceholder, savedWithoutModel, savedListHelp, loading, noEndpoint, endpointFirst,
         chooseModel, looking, usesTools, empty, noUsableModels,
         authenticationFailed, networkFailed, malformed]
    }

    static func loaded(_ count: Int) -> String {
        "Loaded \(count) model\(count == 1 ? "" : "s")"
    }

    static func discoveryMessage(_ state: ModelDiscoveryState, inSetup: Bool = false) -> String? {
        if inSetup {
            switch state {
            case .authenticationFailed: return "The server didn’t accept the API key. Go back to check it, then try again."
            case .networkFailed: return "Can’t reach the server. Check your network or go back to check the address."
            case .failed: return "The server couldn’t provide a model list. Go back to check the address and API key."
            default: break
            }
        }
        switch state {
        case .idle: return nil
        case .loading: return loading
        case .models(let values): return loaded(values.count)
        case .empty: return empty
        case .noUsableModels: return noUsableModels
        case .authenticationFailed: return authenticationFailed
        case .networkFailed: return networkFailed
        case .malformed: return malformed
        case .failed(let message): return message
        }
    }
}

enum SettingsToolsCopy {
    static let empty = "No tools are available."
    static let services = "Connected services are managed under Plugins."
    static let openIntegrations = "Open Plugins"
    static let openSearch = "Open Search"
    static let openImage = "Open Image"

    static var fixedStrings: [String] {
        [empty, services, openIntegrations, openSearch, openImage]
    }

    static let fieldTypes = "string, boolean, integer or number"

    static func failureLine(_ failure: NativeToolDeclarationFailure) -> String {
        failureLine(file: failure.file, problem: failure.problem)
    }

    static func failureLine(file: String, problem: NativeToolDeclarationProblem) -> String {
        "\((file as NSString).lastPathComponent) wasn't loaded. " + fix(problem)
    }

    static func fix(_ problem: NativeToolDeclarationProblem) -> String {
        switch problem {
        case .unreadable: return "Tandem couldn't open it. Check that the file can be read, then save it again."
        case .notJSON: return "Tandem couldn't read what's in it. Check its brackets, commas and quotes, then save."
        case .missing(let key): return "It needs a \"\(key)\". Add one and save."
        case .badName: return "The name can only use plain letters, numbers and _, and must start with a letter. Rename it and save."
        case .badParameters: return "Its \"parameters\" must say \"type\": \"object\" and list its fields under \"properties\". Fix it and save."
        case .badField(let field): return "The field \"\(field)\" needs a \"type\" of \(fieldTypes). Fix it and save."
        case .unsupportedType(let field, let type): return "The field \"\(field)\" is \"\(type)\", which Tandem can't check. Use \(fieldTypes), then save."
        case .unsupportedKeyword(let keyword): return "It uses \"\(keyword)\", which Tandem can't check. Remove it and save."
        case .badValue(let field, let keyword): return "The \"\(keyword)\" on the field \"\(field)\" isn't a value Tandem can use. Fix it and save."
        case .badRequired: return "Its \"required\" must list only fields that are under \"properties\". Fix it and save."
        case .repeatedRequired: return "A field is listed twice as required. Remove the repeat and save."
        case .badEndpoint: return "Its \"endpoint\" must be an http or https address, or a path on your Tandem server. Fix it and save."
        case .badMethod: return "Its \"method\" must be \"GET\" or \"POST\". Fix it and save."
        case .badConfirmation: return "Its \"confirmation\" must be \"none\" or \"required\". Fix it and save."
        case .badTimeout: return "Its \"timeout_s\" must be a number from 1 to 300. Fix it and save."
        case .badEnabled: return "Its \"enabled\" must be true or false. Fix it and save."
        case .badJSONFields: return "Its \"json_fields\" must map each text field to its own request field, and only works with \"POST\". Fix it and save."
        case .badSendsTo: return "Its \"sends_to\" must list text fields once each, and only works with \"POST\". Fix it and save."
        case .duplicateName(let name): return "Another file already uses the name \"\(name)\". Rename one of them and save."
        case .reservedName(let name): return "The name \"\(name)\" belongs to a tool built into Tandem. Rename it and save."
        case .other: return "Check the file and save it again."
        }
    }

    static func tab(for toolID: String) -> SettingsTab? {
        switch toolID {
        case NativeWebTools.searchToolID: return .search
        case NativeImageTools.toolID: return .image
        default: return nil
        }
    }

    static func buttonTitle(for toolID: String) -> String? {
        switch tab(for: toolID) {
        case .search: return openSearch
        case .image: return openImage
        default: return nil
        }
    }

    static func listed(
        declarations: [NativeToolDeclaration], serverConnected: Bool,
        imageConfigured: Bool, searchConfigured: Bool
    ) -> [NativeChatToolDescriptor] {
        let hidden = Set(declarations.filter { $0.needsAPIBase && !serverConnected }.map(\.id))
        return NativeChatToolCatalog.tools(
            tandemAPIConfigured: serverConnected, imageConfigured: imageConfigured,
            searchConfigured: searchConfigured, declarations: declarations)
            .filter { !hidden.contains($0.id) }
    }
}

struct NativeToolEditor: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore

    private var catalog: [NativeChatToolDescriptor] {
        SettingsToolsCopy.listed(
            declarations: config.capabilityTools.declarations,
            serverConnected: config.tandemAPIBase != nil,
            imageConfigured: config.imageBase != nil,
            searchConfigured: config.searchBase != nil)
    }
    private var failures: [NativeToolDeclarationFailure] { config.capabilityTools.failures }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if catalog.isEmpty {
                Label { Text(SettingsToolsCopy.empty) } icon: { InterfaceIconView(icon: .tool, size: InterfaceIconSize.small) }
                    .font(.system(size: 12, weight: .medium))
            }
            ForEach(catalog) { tool in
                if tool.available {
                    Toggle(isOn: Binding(
                        get: { config.nativeSettings.enabledToolIDs.contains(tool.id) },
                        set: { config.setNativeTool(tool.id, enabled: $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.name)
                            if !tool.summary.isEmpty {
                                Text(tool.summary).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                    if config.nativeSettings.enabledToolIDs.contains(tool.id), let access = store.toolAccess(tool.id) {
                        NativeToolAccessRow(access: access)
                    }
                } else {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.name)
                            Text(tool.setup).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        if let tab = SettingsToolsCopy.tab(for: tool.id), let title = SettingsToolsCopy.buttonTitle(for: tool.id) {
                            Button(title) { store.settingsTab = tab }
                        }
                    }
                }
            }
            ForEach(failures) { failure in
                Text(SettingsToolsCopy.failureLine(failure))
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            HStack(spacing: 10) {
                Text(SettingsToolsCopy.services)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Button(SettingsToolsCopy.openIntegrations) {
                    store.section = .integrations
                    NSApp.keyWindow?.performClose(nil)
                }
            }
        }
    }
}

enum MemorySettingsCopy {
    static let tab = "Memory"
    static let useMemory = "Use memory in chats"
    static let useMemoryTip = "Memory is kept on this Mac. Only items you've approved are used, and anything suggested waits for you to review it."
    static let searchPastChats = "Search past chats"
    static let searchPastChatsTip = "Lets Tandem look through finished chats on this Mac to suggest things to remember. Chats aren't copied into memory."
    static let suggest = "Suggest memories from finished chats"
    static let suggestTip = "Suggestions show up on the Memory page for you to review. Nothing is remembered until you accept it."
    static let sensitive = "Sensitive information"
    static let endpointTip = "The OpenAI-compatible endpoint that serves your embeddings, extraction and rerank models. Switching chat profiles never changes it."
    static let test = "Test memory endpoint"
    static let baseURL = "Base URL"
    static let apiKey = "API key"
    static let optional = "Optional"
    static let addressExample = "http://my-memory-host:11434/v1"
    static let notSaved = "This change applies now, but it couldn't be saved for the next launch."
    static let statusPrefix = "Memory endpoint status"
    static let needsAddress = "Enter an HTTP or HTTPS memory endpoint ending in /v1."
    static let noModels = "Reachable, but it lists no models."

    static func found(_ count: Int) -> String {
        "Found \(count) model\(count == 1 ? "" : "s")."
    }
    static let models = "Memory models"
    static let modelsTip = "Suggesting memories and finding them by meaning send the current message and your saved memories to the memory endpoint above, never to the chat endpoint."
    static let embeddings = "Embeddings model"
    static let embeddingsTip = "Optional. Lets memory be found by meaning, not only by matching words. Without one, memory is searched by words on this Mac."
    static let extraction = "Extraction model"
    static let extractionTip = "Needed for suggestions. It reads a finished chat, or what you type on the Memory page, and drafts memories for you to review."
    static let rerank = "Rerank model"
    static let rerankTip = "Optional. Puts the most relevant memories first."
    static let scope = "Recall scope"
    static let bank = "Memory bank"
    static let banks = [("all", "All banks"), ("personal", "Personal"), ("work", "Work"), ("family", "Family"), ("projects", "Projects")]
    static let local = "Local memory"
    static let endpoint = "Memory endpoint"
    static let save = "Save"
    static let saved = "Saved"

    static var fixed: [String] {
        [tab, useMemory, useMemoryTip, searchPastChats, searchPastChatsTip, suggest, suggestTip, sensitive, endpointTip, test, modelsTip,
         embeddings, embeddingsTip, extraction, extractionTip, rerank, rerankTip, bank, save, saved, local, endpoint, models, scope,
         baseURL, apiKey, optional, addressExample, notSaved, statusPrefix, needsAddress, noModels, found(1), found(3)]
            + banks.map(\.1)
    }
}

struct MemoryEndpointEditor: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var testing = false
    @State private var testResult: String?
    @State private var check: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 6) {
            TextField(MemorySettingsCopy.baseURL, text: config.memoryEndpointBinding(\.baseURL), prompt: Text(MemorySettingsCopy.addressExample))
                .autocorrectionDisabled()
            if let env = config.memoryEndpointEnvironmentOverride {
                InfoTip(text: SettingsEnvironmentCopy.setBy(env))
            } else {
                InfoTip(text: MemorySettingsCopy.endpointTip)
            }
        }
        SecureField(MemorySettingsCopy.apiKey, text: $config.memoryEndpointAPIKey, prompt: Text(MemorySettingsCopy.optional))
        if let credentialError = config.credentialError {
            Text(credentialError).font(.system(size: 11)).foregroundStyle(.orange)
        }
        HStack(spacing: 10) {
            Button(MemorySettingsCopy.test) { test() }.disabled(testing)
            if testing { ProgressView().controlSize(.small) }
            if let testResult {
                Text(testResult).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .onChange(of: config.memoryServerRevision) { _, _ in clearCheck() }
        .onDisappear { clearCheck() }
        if !config.nativeSettings.memoryEndpoint.isConfigured && config.memoryEndpointEnvironmentOverride == nil && testResult == nil {
            Text("You can search approved memories on this Mac without a memory server.")
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
        }
        if let progress = store.memoryIndexingProgress {
            HStack(spacing: 8) {
                ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                    .progressViewStyle(.linear).frame(width: 160)
                Text(progress.label).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func clearCheck() {
        check?.cancel()
        testing = false
        testResult = nil
    }

    private func test() {
        clearCheck()
        config.loadMemoryCredentialIfNeeded(retry: true)
        guard let resolved = config.memoryEndpointResolved else {
            testResult = MemorySettingsCopy.needsAddress
            return
        }
        let revision = config.memoryServerRevision
        testing = true
        check = Task {
            do {
                let models = try await ConnectionTest.models(base: resolved.baseURL.absoluteString, apiKey: resolved.apiKey ?? "")
                guard !Task.isCancelled, revision == config.memoryServerRevision else { return }
                config.cacheMemoryModels(models)
                testResult = models.isEmpty ? MemorySettingsCopy.noModels : MemorySettingsCopy.found(models.count)
            } catch {
                guard !Task.isCancelled, revision == config.memoryServerRevision else { return }
                testResult = ModelSettingsCopy.discoveryMessage(.classify(error))
            }
            testing = false
        }
    }
}

struct NativeMemorySettingsTab: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var saved = false

    private func live<Value>(_ keyPath: WritableKeyPath<NativeMemorySettings, Value>) -> Binding<Value> {
        let binding = config.liveMemoryBinding(keyPath, store: store)
        return Binding(get: { binding.wrappedValue }, set: { value in
            saved = false
            binding.wrappedValue = value
        })
    }

    private func tipped(_ title: String, _ tip: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            InfoTip(text: tip)
        }
    }

    var body: some View {
        Form {
            Section(MemorySettingsCopy.local) {
                if let notice = store.memorySettingsNotice {
                    Label { Text(notice) } icon: { InterfaceIconView(icon: .warning, size: InterfaceIconSize.mark) }
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                Toggle(isOn: live(\.enabled)) { tipped(MemorySettingsCopy.useMemory, MemorySettingsCopy.useMemoryTip) }
                Toggle(isOn: live(\.searchPastChats)) { tipped(MemorySettingsCopy.searchPastChats, MemorySettingsCopy.searchPastChatsTip) }
                Toggle(isOn: live(\.generateFromChats)) { tipped(MemorySettingsCopy.suggest, MemorySettingsCopy.suggestTip) }
                Picker(selection: live(\.sensitiveHandling)) {
                    ForEach(NativeMemorySensitiveHandling.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                } label: {
                    tipped(MemorySettingsCopy.sensitive, config.nativeSettings.memory.sensitiveHandling.caption)
                }
            }
            Section(MemorySettingsCopy.endpoint) {
                MemoryEndpointEditor()
            }
            Section {
                DiscoveredModelPicker(title: MemorySettingsCopy.embeddings,
                                      models: config.nativeSettings.memoryEndpoint.discoveredModels,
                                      selection: config.memoryStringBinding(\.embeddingsModel), tip: MemorySettingsCopy.embeddingsTip)
                if let status = store.memoryVectorStatus, !status.model.isEmpty {
                    Label { Text(status.label) } icon: { InterfaceIconView(icon: status.complete ? .done : .refresh, size: InterfaceIconSize.mark) }
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                DiscoveredModelPicker(title: MemorySettingsCopy.extraction,
                                      models: config.nativeSettings.memoryEndpoint.discoveredModels,
                                      selection: config.memoryStringBinding(\.extractionModel), tip: MemorySettingsCopy.extractionTip)
                DiscoveredModelPicker(title: MemorySettingsCopy.rerank,
                                      models: config.nativeSettings.memoryEndpoint.discoveredModels,
                                      selection: config.memoryEndpointBinding(\.rerankModel), tip: MemorySettingsCopy.rerankTip)
            } header: {
                tipped(MemorySettingsCopy.models, MemorySettingsCopy.modelsTip)
            }
            Section(MemorySettingsCopy.scope) {
                Picker(MemorySettingsCopy.bank, selection: config.memoryStringBinding(\.bankScope)) {
                    ForEach(MemorySettingsCopy.banks, id: \.0) { bank in
                        Text(bank.1).tag(bank.0)
                    }
                }
            }
            Section {
                HStack {
                    Text(saved ? MemorySettingsCopy.saved : (store.memoryIndexingProgress?.label ?? store.memoryServiceState.label))
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button(MemorySettingsCopy.save) {
                        do {
                            try config.save()
                            store.updateNativeMemory(
                                settings: config.nativeSettings.memory,
                                service: config.nativeMemoryService)
                            store.memorySettingsNotice = nil
                            saved = true
                        } catch {
                            saved = false
                        }
                    }
                    .keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .formStyle(.grouped)
    }
}

@MainActor
final class ImageServerCheck: ObservableObject {
    @Published private(set) var result: Result<String, Error>?
    @Published private(set) var job: Task<Void, Never>?
    private(set) var address: String?

    func stop() {
        job?.cancel()
        job = nil
        address = nil
        result = nil
    }

    func cancelPending() {
        if job != nil { stop() }
    }

    func start(_ base: String, check: @escaping @Sendable (String) async throws -> String = SetupReadiness.imageServer) {
        stop()
        address = base
        job = Task { [weak self] in
            let value: Result<String, Error>
            do { value = .success(try await check(base)) }
            catch { value = .failure(error) }
            guard !Task.isCancelled else { return }
            self?.result = value
            self?.job = nil
        }
    }
}

@MainActor
struct ImageServerDraft {
    var value: String?

    func address(in config: ConfigStore) -> String {
        if let override = config.envOverride(NativeImageTools.configKey), !override.value.isEmpty { return override.value }
        return value ?? config[NativeImageTools.configKey]
    }

    func save(in config: ConfigStore) throws -> Bool {
        let key = NativeImageTools.configKey
        let previous = config[key]
        let enabled = config.nativeSettings.enabledToolIDs.contains(NativeImageTools.toolID)
        let configured = NativeImageTools.base(from: address(in: config)) != nil
        if let value { config[key] = value }
        if configured && !enabled { config.setNativeTool(NativeImageTools.toolID, enabled: true) }
        do { try config.save() } catch {
            config[key] = previous
            if configured && !enabled { config.setNativeTool(NativeImageTools.toolID, enabled: false) }
            throw error
        }
        return configured
    }
}

struct ImageServerFields: View {
    @EnvironmentObject var config: ConfigStore
    @Binding var draft: ImageServerDraft
    @ObservedObject var check: ImageServerCheck
    var preview: [NearbyModelServer] = []

    private var address: String { draft.address(in: config) }

    var body: some View {
        ConfigField(label: "ComfyUI URL", key: NativeImageTools.configKey, placeholder: "http://my-comfyui-host:8188",
                    tip: "The ComfyUI server that renders images. Leave it empty to turn image generation off.",
                    draft: Binding(get: { draft.value ?? config[NativeImageTools.configKey] }, set: { draft.value = $0 }))
        if config.envOverride(NativeImageTools.configKey) == nil {
            NearbyModelPicker(imageSelection: { server in
                draft.value = server.address
                check.start(server.address)
            }, preview: preview)
        }
        HStack(spacing: 10) {
            if check.job != nil {
                ProgressView().controlSize(.small)
                Button("Stop checking") { check.stop() }
            } else {
                Button("Check workflow") { check.start(address) }
            }
            if address == check.address {
                switch check.result {
                case .success(let text):
                    Label { Text(text) } icon: { InterfaceIconView(icon: .done, size: InterfaceIconSize.small) }
                        .font(.system(size: 12)).foregroundStyle(.green)
                case .failure(let error):
                    Label { Text(error.localizedDescription) } icon: { InterfaceIconView(icon: .failed, size: InterfaceIconSize.small) }
                        .font(.system(size: 12)).foregroundStyle(.red)
                case nil: EmptyView()
                }
            }
            Spacer(minLength: 0)
        }
        if check.result == nil {
            Text("Requires Qwen Image 2.1 on the image server.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
    }
}

struct ImageTab: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var status: String?
    @StateObject private var check = ImageServerCheck()
    var preview: [NearbyModelServer] = []

    @State private var draft = ImageServerDraft()

    private var address: String { draft.address(in: config) }

    var body: some View {
        Form {
            Section("Image generation") {
                ImageServerFields(draft: $draft, check: check, preview: preview)
            }
            Section {
                HStack(spacing: 10) {
                    if let status {
                        Text(status).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button("Save") { save() }.keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: address) { _, value in
            status = nil
            if check.address != value { check.stop() }
        }
        .onDisappear { check.stop() }
    }

    private func save() {
        let configured: Bool
        do {
            configured = try draft.save(in: config)
            draft.value = nil
        } catch {
            status = ServicesSettingsCopy.saveFailure(error)
            return
        }
        store.updateNativeToolConsent(config.nativeSettings.enabledToolIDs)
        status = configured ? "Saved. Ask for an image in any chat." : "Saved. Image generation is off."
    }
}

struct SearchTab: View {
    static let savedOn = "Saved. Ask to search the web or start research in any chat."
    static let pagesNote = "Searches run from this Mac against your own search server. Research also reads the pages it finds."

    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var status: String?

    init(status: String? = nil) {
        _status = State(initialValue: status)
    }

    var body: some View {
        Form {
            PassageSettings()
            Section("Web search") {
                ConfigField(label: "SearXNG URL", key: NativeWebSearch.configKey, placeholder: "http://my-search-host:8088",
                            tip: "The SearXNG instance that answers web searches. Leave it empty to turn web search and research off.")
                InlineTest(title: "Test search") {
                    try await ConnectionTest.search(base: config.serviceAddress(NativeWebSearch.configKey))
                }
                .id(config.serviceAddress(NativeWebSearch.configKey))
                Text(Self.pagesNote)
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            }
            Section {
                HStack(spacing: 10) {
                    if let status {
                        Text(status).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button("Save") { save() }.keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: config.serviceAddress(NativeWebSearch.configKey)) { _, _ in status = nil }
    }

    private func save() {
        let configured = NativeWebSearch.base(from: config.serviceAddress(NativeWebSearch.configKey)) != nil
        if configured {
            for id in [NativeWebTools.searchToolID, NativeWebTools.fetchToolID, NativeWebTools.researchToolID]
                where !config.nativeSettings.enabledToolIDs.contains(id) {
                config.setNativeTool(id, enabled: true)
            }
        }
        do { try config.save() } catch {
            status = ServicesSettingsCopy.saveFailure(error)
            return
        }
        store.updateNativeToolConsent(config.nativeSettings.enabledToolIDs)
        status = configured ? Self.savedOn : "Saved. Web search is off."
    }
}

enum ServicesSettingsCopy {
    static let saveFailed = "Tandem couldn't save your settings. Check that its settings folder can be changed."

    static func saveFailure(_ error: Error) -> String {
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "settings").error("\(error.localizedDescription, privacy: .public)")
        return saveFailed
    }

    static var fixed: [String] { [saveFailed] }
}

enum IdentitySettingsCopy {
    static let section = "Identity"
    static let companionName = "Companion's name"
    static let namePlaceholder = "Name"
    static let companionNameTip = "What your companion is called in chat and in the work it does for you."
    static let yourName = "Your name"
    static let yourNamePlaceholder = "What your companion calls you"
    static let yourNameTip = "Drives the greeting and the sidebar chip. Leave empty for a nameless greeting."
    static let companion = "Companion"
    static let changeAppearance = "Change appearance"
    static let appearance = "Appearance"
    static let system = "System"
    static let light = "Light"
    static let dark = "Dark"
    static let menuBar = "Menu bar"
    static let keepRunning = "Keep running in the menu bar"
    static let keepRunningTip = "Closing the window leaves Tandem in the menu bar so scheduled work keeps running. It turns on by itself once you create a schedule."
    static let quickAsk = "Quick ask"
    static let shortcut = "Shortcut"
    static let resetShortcut = "Reset to default"

    static var fixed: [String] {
        [section, companionName, namePlaceholder, companionNameTip, yourName, yourNamePlaceholder, yourNameTip, companion, changeAppearance,
         appearance, system, light, dark, menuBar, keepRunning, keepRunningTip, quickAsk, shortcut, resetShortcut]
    }
}

struct IdentityTab: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var changingAppearance = false
    @EnvironmentObject var companion: CompanionCoordinator
    var body: some View {
        Form {
            Section(IdentitySettingsCopy.section) {
                ConfigField(label: IdentitySettingsCopy.companionName, key: "assistant_name", placeholder: IdentitySettingsCopy.namePlaceholder,
                            tip: IdentitySettingsCopy.companionNameTip)
                ConfigField(label: IdentitySettingsCopy.yourName, key: "owner_name", placeholder: IdentitySettingsCopy.yourNamePlaceholder,
                            tip: IdentitySettingsCopy.yourNameTip)
            }
            Section(IdentitySettingsCopy.companion) {
                HStack(spacing: 14) {
                    CompanionAvatar(size: 36)
                    Text("\(config.companionAppearance.shape.displayName) in \(config.companionAppearance.color.displayName)")
                    Spacer()
                    Button(IdentitySettingsCopy.changeAppearance) { changingAppearance = true }
                }
            }
            Section(IdentitySettingsCopy.appearance) {
                Picker(IdentitySettingsCopy.appearance, selection: config.binding("appearance")) {
                    Text(IdentitySettingsCopy.system).tag("")
                    Text(IdentitySettingsCopy.light).tag("light")
                    Text(IdentitySettingsCopy.dark).tag("dark")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel(IdentitySettingsCopy.appearance)
            }
            Section(IdentitySettingsCopy.menuBar) {
                Toggle(IdentitySettingsCopy.keepRunning, isOn: Binding(
                    get: { store.keepsRunningInMenuBar },
                    set: { value in
                        config.setMenuBarKeepRunning(value)
                        store.menuBarPreference = value
                        try? config.save()
                    }))
                .help(IdentitySettingsCopy.keepRunningTip)
            }
            Section(IdentitySettingsCopy.quickAsk) {
                LabeledContent(IdentitySettingsCopy.shortcut) {
                    HStack(spacing: 10) {
                        CompanionShortcutRecorder()
                        Button(IdentitySettingsCopy.resetShortcut) { apply(nil) }
                            .disabled(config.companionShortcut == .default)
                    }
                }
                if let problem = config.companionShortcutProblem {
                    Label { Text(problem) } icon: { InterfaceIconView(icon: .warning, size: InterfaceIconSize.mark) }
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            SaveSection()
        }
        .formStyle(.grouped)
        .sheet(isPresented: $changingAppearance) {
            CompanionAppearancePicker(config: config, store: ConfigCompanionAppearanceStore(config: config), chat: store)
        }
    }

    private func apply(_ shortcut: CompanionShortcut?) {
        companion.apply(shortcut)
    }
}

struct CompanionShortcutRecorder: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var companion: CompanionCoordinator
    @State private var recording = false
    @State private var rejected = false
    @State private var monitor: Any?
    @State private var resignObserver: NSObjectProtocol?
    @State private var host = RecorderWindowBox()

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button(action: toggle) {
                Text(recording ? "Press a shortcut" : config.companionShortcut.symbols)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(recording ? Theme.accent : Theme.textPrimary)
                    .frame(minWidth: 96)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().strokeBorder(recording ? Theme.accent : Theme.hairline, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Press it from any app to open a small message box over the companion thread. Escape hides it.")
            .accessibilityLabel("Quick ask shortcut")
            .accessibilityValue(recording ? "Press a shortcut" : config.companionShortcut.displayName)
            .accessibilityHint("Click, then press the keys you want.")
            if recording && rejected {
                Text("Use at least one of Control, Option or Command with a key.")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        }
        .background(WorkflowCanvasWindowReader { [host] window in host.window = window })
        .onDisappear(perform: stop)
    }

    private func toggle() {
        recording ? stop() : start()
    }

    private func start() {
        stop()
        guard let window = host.window ?? NSApp.keyWindow else { return }
        host.window = window
        recording = true
        rejected = false
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated { stop() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window, event.window === window else { return event }
            if event.keyCode == UInt16(kVK_Escape) && event.modifierFlags.intersection([.control, .option, .shift, .command]).isEmpty {
                stop()
                return nil
            }
            guard let shortcut = CompanionShortcut(event: event) else {
                rejected = true
                return nil
            }
            companion.apply(shortcut)
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        recording = false
        rejected = false
    }
}

@MainActor
private final class RecorderWindowBox {
    weak var window: NSWindow?
}

enum AboutSettingsCopy {
    static let app = "Tandem"
    static let appRow = "App"
    static let versions = "Versions"
    static let server = "Tandem server"
    static let unavailable = "N/A"
    static let versionsDiffer = "App and server minor versions differ. Update the older side when convenient."
    static let updates = "Updates"
    static let selfBuilt = "Built from source. Update with git pull."
    static let checking = "Checking\u{2026}"
    static let check = "Check for Updates"
    static let project = "Project"

    static func version(_ value: String) -> String { "Version \(value)" }
    static func showsServer(base: String) -> Bool { !base.trimmingCharacters(in: .whitespaces).isEmpty }
    static func install(_ tag: String) -> String { "Install \(tag)" }

    static var fixed: [String] {
        [app, appRow, versions, server, unavailable, versionsDiffer, updates, selfBuilt, checking, check, project, version("1.0.0"), install("v1.0.0"), UpdateError.checkFailed, UpdateError.installFailed]
    }
}

struct AboutTab: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var updates: UpdateChecker
    @State private var serverVersion: String?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    LiveTandemLogo(size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AboutSettingsCopy.app).font(.system(size: 17, weight: .semibold))
                        Text(AboutSettingsCopy.version(AppVersion.current))
                            .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
            }
            if AboutSettingsCopy.showsServer(base: config["tandem_api_base"]) {
                Section(AboutSettingsCopy.versions) {
                    LabeledContent(AboutSettingsCopy.appRow, value: AppVersion.current)
                    LabeledContent(AboutSettingsCopy.server, value: serverVersion ?? AboutSettingsCopy.unavailable)
                    if let server = serverVersion,
                       Semver.minor(server) != Semver.minor(AppVersion.current) {
                        Label { Text(AboutSettingsCopy.versionsDiffer) } icon: { InterfaceIconView(icon: .warning, size: InterfaceIconSize.mark) }
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            Section(AboutSettingsCopy.updates) {
                if AppVersion.isSelfBuilt {
                    Text(AboutSettingsCopy.selfBuilt)
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                } else {
                    HStack(spacing: 10) {
                        Button(updates.checking ? AboutSettingsCopy.checking : AboutSettingsCopy.check) {
                            Task { await updates.check(manual: true) }
                        }
                        .disabled(updates.checking)
                        if let release = updates.available {
                            Button(AboutSettingsCopy.install(release.tag_name)) { Task { await updates.install() } }
                                .disabled(updates.installing)
                        }
                        if let result = updates.lastResult {
                            Text(result).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            Section(AboutSettingsCopy.project) {
                Button("github.com/\(UpdateChecker.repo)") {
                    openExternal("https://github.com/\(UpdateChecker.repo)")
                }
                .buttonStyle(.link)
            }
        }
        .formStyle(.grouped)
        .task { await loadServerVersion() }
    }

    private func loadServerVersion() async {
        let base = config["tandem_api_base"].trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty, let url = URL(string: "\(base)/version") else { return }
        if let (data, _) = try? await URLSession.shared.data(from: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            serverVersion = obj["version"] as? String
        }
    }
}

// MARK: - Building blocks

/// One editable config.json field. Env-overridden keys stay editable (edits land in the
/// file as usual) but an InfoTip explains that the environment value wins at resolution.
private struct ConfigField: View {
    @EnvironmentObject var config: ConfigStore
    let label: String
    let key: String
    var secure = false
    var placeholder = ""
    var tip = ""
    var draft: Binding<String>?

    var body: some View {
        HStack(spacing: 6) {
            if secure {
                SecureField(label, text: config.binding(key), prompt: Text(placeholder))
            } else {
                TextField(label, text: draft ?? config.binding(key), prompt: Text(placeholder))
                    .autocorrectionDisabled()
            }
            if let env = config.envOverride(key) {
                InfoTip(text: SettingsEnvironmentCopy.setBy(env))
            } else if !tip.isEmpty {
                InfoTip(text: tip)
            }
        }
    }
}

/// A test button with its result inline (never a silent pass/fail).
private struct InlineTest: View {
    let title: String
    let run: () async throws -> String
    private enum Phase: Equatable { case idle, running, ok(String), fail(String) }
    @State private var phase: Phase = .idle

    var body: some View {
        HStack(spacing: 10) {
            Button(title) {
                phase = .running
                Task {
                    do { phase = .ok(try await run()) }
                    catch { phase = .fail(error.localizedDescription) }
                }
            }
            .disabled(phase == .running)
            switch phase {
            case .idle: EmptyView()
            case .running: ProgressView().controlSize(.small)
            case .ok(let m):
                Label { Text(m) } icon: { InterfaceIconView(icon: .done, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.green)
            case .fail(let m):
                Label { Text(m) } icon: { InterfaceIconView(icon: .failed, size: InterfaceIconSize.small) }
                    .font(.system(size: 12)).foregroundStyle(.red)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct SaveSection: View {
    @EnvironmentObject var config: ConfigStore
    @EnvironmentObject var store: ChatStore
    @State private var status: String?

    var body: some View {
        Section {
            HStack(spacing: 10) {
                if let status {
                    Text(status).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button("Save") { save() }.keyboardShortcut("s", modifiers: .command)
            }
        }
    }

    private func save() {
        do { try config.save() } catch {
            status = ServicesSettingsCopy.saveFailure(error)
            return
        }
        guard let resolved = config.nativeResolved else {
            store.disconnectNativeChat()
            store.reloadCapabilityTools(config.capabilityTools.declarations)
            status = NativeChatSettings.validAddress(config.activeNativeProfile?.baseURL ?? "")
                ? "Saved. Choose a chat model in Model." : ModelSettingsCopy.savedWithoutModel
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
        status = "Saved"
    }
}

struct NativeToolAccessRow: View {
    let access: NativeToolAccess
    @State private var refresh = 0

    var body: some View {
        let state = access.state()
        Group {
            if let status = access.status(state) {
                HStack(spacing: 10) {
                    InterfaceIconView(icon: .warning, size: InterfaceIconSize.regular).foregroundStyle(.orange).accessibilityHidden(true)
                    Text(status.line).font(.system(size: 12))
                    Spacer()
                    Button(status.action) {
                        if state == .notAsked {
                            Task {
                                _ = await access.request()
                                refresh += 1
                            }
                        } else if let pane = access.settingsPane {
                            NSWorkspace.shared.open(pane)
                        }
                    }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .id(refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh += 1 }
    }
}

private final class WorkflowCanvasWindowProbe: NSView {
    var onWindow: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }
}

struct WorkflowCanvasWindowReader: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WorkflowCanvasWindowProbe()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
