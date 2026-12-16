import Foundation
import ShareKit

@MainActor
enum SharedModelSelftest {
    static func run() async throws {
        let require = NativeTaskFixture.require
        guard AppLocations.isHeadless,
              let raw = ProcessInfo.processInfo.environment["TANDEM_SHARE_FIXTURE_PORT"], let upstream = UInt16(raw),
              let base = URL(string: "http://127.0.0.1:\(upstream)/v1") else {
            throw NativeTaskFixture.Failure.assertion("Run the loopback sharing check with its fixture server")
        }
        let config = NativeChatConfig(baseURL: base, apiKey: "fixture-host", model: "personal", chatTemplateKwargs: nil)
        let host = SharedModelHost(credentials: NativeCredentialFixtureStore())
        defer { host.stop() }
        func wait(_ until: () -> Bool) async throws {
            for _ in 0..<250 {
                if until() { return }
                if let message = host.message, host.model == nil { throw NativeTaskFixture.Failure.assertion(message) }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw NativeTaskFixture.Failure.assertion("Sharing did not reach the expected state")
        }
        func refuse(_ test: () async throws -> Void) async throws {
            do { try await test() } catch { return }
            throw NativeTaskFixture.Failure.assertion("Unexpected access to a shared model")
        }
        try require(host.model == nil, "Sharing starts off")
        host.start(config, model: "chosen")
        try await wait { host.port != nil }
        guard let id = host.identity, let port = host.port,
              let address = URL(string: "https://127.0.0.1:\(port)/tandem-share/\(id.uuidString)/v1"),
              let guest = SharedModelEndpoint(address) else { throw URLError(.badURL) }
        let client = NativeChatClient(config: NativeChatConfig(baseURL: address, apiKey: nil, model: "stale", chatTemplateKwargs: nil))
        try await refuse { _ = try await client.discoverModels() }
        host.invite()
        try await wait { host.invitation != nil }
        guard let code = host.invitation else { throw URLError(.badServerResponse) }
        let bad = String(code.prefix(while: { $0 != "." })) + "." + String(repeating: "A", count: 22)
        try await refuse { try await guest.pair(code: bad) }
        let firstStore = NativeCredentialFixtureStore()
        try await guest.pair(code: code, credentials: firstStore)
        try await wait { host.invitation == nil }
        try await refuse { try await guest.pair(code: code) }
        let first = try guest.pairedKey(in: firstStore)
        try await refuse { _ = try await client.discoverModels() }
        host.invite()
        try await wait { host.invitation != nil }
        guard let secondCode = host.invitation else { throw URLError(.badServerResponse) }
        try require(code != secondCode, "Each guest needs a fresh code")
        try await guest.pair(code: secondCode)
        let second = try guest.pairedKey()
        try require(first.secret != second.secret, "Each paired Mac has an independent key")
        try await refuse { _ = try await direct(port: second.port, id: id, key: first.secret) }
        let catalog = try await client.discoverModels()
        try require(catalog == ["chosen"], "Only the shared model is listed")
        async let firstReply = direct(port: first.port, id: id, key: first.secret)
        async let secondReply = chat(client)
        let replies = try await (secondReply, firstReply)
        try require(replies.1.contains("chosen") && replies.0 == "chosen", "Both chats reach the host choice")
        try require(config.model == "personal", "The host's own choice is independent")
        let unauthorized = URLRequest(url: address.appendingPathComponent("admin"))
        try await refuse { _ = try await SharedModelTransport.session.data(for: unauthorized) }
        host.stop()
        try await wait { host.model == nil }
        try await refuse { _ = try await client.discoverModels() }
        host.start(config, model: "changed")
        try await wait { host.port != nil }
        try require(host.identity == id && host.port == port, "Sharing resumes with the saved identity")
        let refreshed = try await client.discoverModels()
        try require(refreshed == ["changed"], "The new selection replaces the old one")
        let reconnected = try await chat(client)
        try require(reconnected == "changed", "A saved client uses the host choice after restarting")
        let pending = try client.request(messages: [.init(role: "user", content: "hold")], model: "old", tools: [])
        let (bytes, _) = try await SharedModelTransport.session.bytes(for: pending)
        for try await _ in bytes { break }
        bytes.task.cancel()
        let after = try await chat(client, prompt: "after")
        try require(after == "changed" && host.port == port, "The host stays active after the upstream request is cancelled")
        for streaming in [true, false] {
            let check = NativeChatClient(config: NativeChatConfig(baseURL: address, apiKey: nil, model: "old",
                                                                 chatTemplateKwargs: nil, streaming: streaming))
            let request = try check.request(messages: [.init(role: "user", content: "error")], model: "old", tools: [])
            let (data, _) = try await SharedModelTransport.session.data(for: request)
            let reply = String(decoding: data, as: UTF8.self)
            try require(reply.contains("error") && !reply.contains("fixture-host"), "The host's credential stays off the wire")
        }
        let retried = try await chat(client.withUsage(), prompt: "retry")
        try require(retried == "changed", "The guest can retry a server that refuses usage reporting")
        print("SHARED MODEL SELFTEST OK")
    }

    private static func direct(port: UInt16, id: UUID, key: Data) async throws -> String {
        let link = try ShareLink(host: "127.0.0.1", port: port, secret: key, identity: id, pairing: false, isolated: true)
        return try await link.exchange {
            let body = #"{"model":"other","models":["other"],"messages":[{"role":"user","content":"first"}],"stream":false}"#
            try await link.send(Data(body.utf8))
            guard try await link.receive() == Data("200".utf8) else { throw URLError(.badServerResponse) }
            var result = Data()
            while true {
                let part = try await link.receive()
                if part.isEmpty { break }
                result.append(part)
            }
            return String(decoding: result, as: UTF8.self)
        }
    }

    private static func chat(_ client: NativeChatClient, prompt: String = "second") async throws -> String {
        var result = ""
        for try await reply in client.stream(messages: [.init(role: "user", content: prompt)], model: "old", tools: []) {
            result = reply.content
        }
        return result
    }
}
