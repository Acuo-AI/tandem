import Foundation

@MainActor
enum ImageWorkflowCheckSelftest {
    static func run() async throws {
        let require = NativeTaskFixture.require
        let url = URL(string: "http://studio.local:8188/draw")!
        let graph = try NativeImageGraph.bundled().filled(prompt: "", size: .standard, seed: 1)
        var answers = ["system_stats": Data(#"{"system":{"os":"local"},"devices":[]}"#.utf8)]
        for (key, item) in graph {
            guard let node = item as? [String: Any], let name = node["class_type"] as? String,
                  let inputs = node["inputs"] as? [String: Any] else {
                throw NativeTaskFixture.Failure.assertion("Missing workflow inputs")
            }
            var fields: [String: [Any]] = [:]
            for (input, value) in inputs {
                if let link = value as? [Any], let source = link.first as? String {
                    fields[input] = [source]
                } else if let text = value as? String {
                    fields[input] = text.isEmpty ? ["STRING"] : [[text]]
                } else {
                    fields[input] = ["FLOAT", ["min": 0]]
                }
            }
            if key == "encode" { fields["images"] = ["COMFY_AUTOGROW_V3", ["template": ["min": 0]]] }
            if key == "cache" { fields["device"] = ["COMBO", ["options": ["auto"]]] }
            let record: [String: Any] = ["input": ["required": fields], "output": [key, key]]
            answers[name] = try JSONSerialization.data(withJSONObject: [name: record])
        }

        func run(_ responses: [String: Data]) async throws {
            try await ImageWorkflowCheck.check(url) { location in
                let name = location.lastPathComponent
                let path = name == "system_stats" ? name : "object_info/" + name
                guard location == url.appendingPathComponent(path), let data = responses[name] else {
                    throw NativeTaskFixture.Failure.assertion("Unexpected request during image setup")
                }
                return data
            }
        }
        try await run(answers)
        for address in ["http://test:invalid@studio.local", "https://studio.local/draw?token=test", "https://studio.local/#test"] {
            do {
                try await ImageWorkflowCheck.check(URL(string: address)!) { _ in
                    throw NativeTaskFixture.Failure.assertion("Sent credentials during a workflow check")
                }
                throw NativeTaskFixture.Failure.assertion("Accepted a private address for a public metadata check")
            } catch is ConnectionTest.TestError {}
        }
        let key = NativeImageTools.configKey
        let original = "http://previous.example"
        var written = ""
        var fail = false
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [key: original] },
                                 writeConfiguration: { settings in
            if fail { throw CocoaError(.fileWriteUnknown) }
            written = settings[key] as? String ?? ""
        })
        let draft = ImageServerDraft(value: url.absoluteString)
        try config.save()
        try require(written == original && config[key] == original, "An unrelated save keeps the previous image server")
        fail = true
        do {
            _ = try draft.save(in: config)
            throw NativeTaskFixture.Failure.assertion("A failed image save reported success")
        } catch is CocoaError {}
        fail = false
        try config.save()
        try require(written == original && config[key] == original, "An unsuccessful save cannot change the image server")
        _ = try draft.save(in: config)
        try require(written == url.absoluteString, "An explicit save commits the selected image server")
        for (name, body, reason) in [
            ("UNETLoader", #"{"UNETLoader":{"input":{"required":{"unet_name":["STRING"],"weight_dtype":[["default"]]}},"output":["unet","unet"]}}"#, "UNETLoader"),
            ("system_stats", "{}", "status"),
            ("KSampler", "{}", "KSampler"),
            ("UNETLoader", #"{"UNETLoader":{"input":{"required":{"unet_name":[[]],"weight_dtype":[["default"]]}},"output":["unet","unet"]}}"#, ".safetensors"),
            ("TextEncodeQwenImage21", #"{"TextEncodeQwenImage21":{"input":{"required":{}}}}"#, "TextEncodeQwenImage21"),
            ("QwenImage21Cache", #"{"QwenImage21Cache":{"input":{"required":{"model":["unet"],"device":["COMBO",{"options":["other"]}],"dtype":[["default"]]}},"output":["cache"]}}"#, "QwenImage21Cache")
        ] {
            var changed = answers
            changed[name] = Data(body.utf8)
            do {
                try await run(changed)
                throw NativeTaskFixture.Failure.assertion("Accepted an incompatible \(name)")
            } catch let failure as ConnectionTest.TestError {
                try require(failure.localizedDescription.contains(reason), "Identify what failed the workflow check")
            }
        }

        let state = ImageServerCheck()
        let held = AsyncStream<Void>.makeStream()
        state.start("first") { _ in
            for await _ in held.stream {}
            return "First"
        }
        let old = state.job
        state.start("second") { _ in "Second" }
        await state.job?.value
        held.continuation.finish()
        await old?.value
        try require(state.address == "second" && (try? state.result?.get()) == "Second", "A late result cannot replace another check")
        state.start("third") { _ in "Third" }
        let abandoned = state.job
        state.stop()
        await abandoned?.value
        try require(state.address == nil && state.result == nil && state.job == nil, "Stopping clears the result")
        print("IMAGE WORKFLOW CHECK OK")
    }
}
