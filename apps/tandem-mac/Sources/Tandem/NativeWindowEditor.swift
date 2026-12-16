import SwiftUI

struct NativeWindowEditor: View {
    @EnvironmentObject private var config: ConfigStore
    @EnvironmentObject private var store: ChatStore
    @Environment(\.renderSafe) private var renderSafe
    @ObservedObject private var context = NativeModelContext.shared

    var body: some View {
        if let active = config.nativeResolved {
            let saved = store.windowLookup(for: active)
            NativeWindowField(reading: context.reading(active), override: Binding(
                get: { config.activeNativeProfile?.window(for: active.baseURL, model: active.model) },
                set: { tokens in
                    guard config.nativeResolved == active else { return }
                    config.setWindowSize(tokens, for: active)
                }))
            .id(NativeModelContext.key(active))
            .task(id: saved) {
                if let saved, !renderSafe { await store.refreshSavedWindow(saved) }
            }
        }
    }
}

struct NativeWindowField: View {
    let reading: NativeWindowReading
    @Binding var override: Int?
    @State private var invalid = false

    private var status: String {
        if let configured = reading.configured {
            if let measured = reading.evidence.tokens, measured != configured {
                return "\(configured.formatted()) configured, \(measured.formatted()) reported"
            }
            return "\(configured.formatted()) configured"
        }
        if let reported = reading.evidence.tokens { return "\(reported.formatted()) reported" }
        if let bound = reading.offered, bound.source == .inferred {
            return "\(bound.tokens.formatted()) inferred from a rejected request"
        }
        if let previous = reading.previous {
            if let estimate = reading.offered {
                return "\(estimate.tokens.formatted()) assumed. Last report of \(previous.formatted()) is out of date."
            }
            return "Last report of \(previous.formatted()) is out of date. Check the loaded model or enter its size."
        }
        if reading.evidence.conflicting { return "Conflicting sizes. Enter the size in use." }
        if reading.evidence.needsLoadedSize { return "Load the model or enter its size." }
        if let estimate = reading.offered { return "\(estimate.tokens.formatted()) assumed" }
        return "Size unavailable"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Context window (tokens)") {
                Text(status).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
            if let effective = reading.effective, effective.source == .ceiling {
                LabeledContent("Ceiling", value: "\(effective.tokens.formatted()) tokens")
            }
            HStack {
                TextField("Set size", value: Binding<Int?>(
                    get: { override },
                    set: { newValue in
                        invalid = newValue != nil && NativeWindowEvidence.number(newValue) == nil
                        if !invalid { override = newValue }
                    }), format: .number, prompt: Text("Automatic"))
                .multilineTextAlignment(.trailing)
                if override != nil {
                    Button("Use automatic size") { invalid = false; override = nil }
                }
            }
            if invalid { Text("Enter a positive whole number.").foregroundStyle(.red) }
        }
    }
}
