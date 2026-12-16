import SwiftUI

struct SharedModelChoice: View {
    @EnvironmentObject private var config: ConfigStore
    let server: NearbyModelServer
    let endpoint: SharedModelEndpoint
    let finish: () -> Void
    @State private var code = ""
    @State private var pairing = false
    @State private var problem: String?
    @State private var attempt: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: server.name).fontWeight(.medium)
                    Text(verbatim: endpoint.host).foregroundStyle(.secondary)
                }
                Spacer()
                if attempt != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { cancel() }
                } else if !pairing {
                    Button("Use model") {
                        if (try? endpoint.pairedKey()) != nil { connect(pair: false) }
                        else { pairing = true }
                    }
                    .accessibilityLabel("Use \(server.name) on \(endpoint.host)")
                }
            }
            if pairing {
                HStack {
                    SecureField("One-time code", text: $code).textFieldStyle(.roundedBorder)
                        .onSubmit { if !code.isEmpty && attempt == nil { connect(pair: true) } }
                    Button("Pair") { connect(pair: true) }.disabled(code.isEmpty)
                }
                .disabled(attempt != nil)
                Text("On the other Mac, open Settings, then Endpoints and choose Pair a Mac.").foregroundStyle(.secondary)
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .onDisappear { cancel() }
    }

    private func cancel() {
        attempt?.cancel()
        attempt = nil
        code = ""
        pairing = false
        problem = nil
    }

    private func connect(pair: Bool) {
        problem = nil
        let revision = config.serverRevision
        attempt = Task {
            defer { if !Task.isCancelled { attempt = nil } }
            do {
                if pair { try await endpoint.pair(code: code) }
                try Task.checkCancellation()
                code = ""
                pairing = false
                let models = try await ConnectionTest.models(base: server.address, apiKey: "", nearby: true)
                try Task.checkCancellation()
                guard revision == config.serverRevision else { return }
                guard models.count == 1 else { throw URLError(.badServerResponse) }
                config.useNearbyServer(server)
                config.cacheDiscoveredModels(models)
                finish()
            } catch {
                guard !Task.isCancelled else { return }
                problem = pairing ? "Couldn’t pair. Check the code or ask for a new one." :
                    "Couldn’t reach the shared model. Check that sharing is on and try again."
            }
        }
    }
}
