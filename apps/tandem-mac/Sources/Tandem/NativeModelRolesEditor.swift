import SwiftUI

struct NativeModelRolesEditor: View {
    @Binding var settings: NativeChatSettings

    private var workDetail: String {
        let data = "Assignments, plans, documents, tool results, rules and preferences."
        guard let model = settings.modelRoles.execution?.model ?? settings.activeProfile?.selectedModel, !model.isEmpty else { return data }
        return data + (settings.resolveCapabilities(model: model).profile.supportsTools ? " Uses allowed tools." : " Tools are off for this model.")
    }

    var body: some View {
        Section("Models by role") {
            choice("Planning", selection: $settings.modelRoles.planner, automatic: "Use the work model",
                   detail: "Requests, source material, rules and preferences. No tool access.")
            choice("Images", selection: $settings.modelRoles.images, automatic: "Use chat and vision bridge",
                   detail: "Attached images. A separate model sends descriptions back to chat.", images: true)
            choice("Doing the work", selection: $settings.modelRoles.execution, automatic: "Use the chat model",
                   detail: workDetail)
        }
    }

    private func choice(_ name: String, selection: Binding<NativeModelChoice?>, automatic: String,
                        detail: String, images: Bool = false) -> some View {
        let choices = settings.modelChoices.filter { !images || settings.resolveCapabilities(model: $0.model).profile.acceptsImages }
        let missing = selection.wrappedValue.map { !choices.contains($0) } ?? false
        return VStack(alignment: .leading, spacing: 5) {
            Picker(name, selection: selection) {
                Text(automatic).tag(NativeModelChoice?.none)
                if let selected = selection.wrappedValue, missing {
                    Text(selected.destination).tag(Optional(selected))
                }
                ForEach(choices, id: \.self) { choice in
                    let duplicate = choices.contains { $0 != choice && $0.destination == choice.destination }
                    let profile = settings.profiles.first { $0.id == choice.profileID }
                    let name = profile?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Text(duplicate && !name.isEmpty ? name + " · " + choice.destination : choice.destination).tag(Optional(choice))
                }
            }
            .accessibilityHint(detail)
            if missing {
                Text("Unavailable. Choose another model or restore this connection.")
                    .foregroundStyle(.orange).font(.callout)
            }
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
