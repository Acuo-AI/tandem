import Foundation

enum ImageWorkflowCheck {
    typealias Failure = ConnectionTest.TestError
    typealias Read = @Sendable (URL) async throws -> Data

    static func check(_ url: URL, read: Read) async throws {
        guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, url.host?.isEmpty == false else {
            throw Failure.message("Use the server address without sign-in details or query parameters to check the workflow.")
        }
        let status = try await read(url.appendingPathComponent("system_stats"))
        guard SetupReadiness.isImageServer(status) else {
            throw Failure.message("Couldn’t read the image server’s status. Check the address and try again.")
        }
        let graph = try NativeImageGraph.bundled().filled(prompt: "", size: .standard, seed: 1)
        let nodes = try graph.mapValues { record -> String in
            guard let node = (record as? [String: Any])?["class_type"] as? String else {
                throw Failure.message("Couldn’t read the image workflow.")
            }
            return node
        }
        var catalog: [String: [String: Any]] = [:]
        for name in Set(nodes.values).sorted() {
            try Task.checkCancellation()
            let data = try await read(url.appendingPathComponent("object_info").appendingPathComponent(name))
            guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure.message("Couldn’t read the image server’s list of nodes.")
            }
            guard let node = response[name] as? [String: Any] else {
                throw Failure.message("This server needs the \(name) node for Qwen Image 2.1.")
            }
            catalog[name] = node
        }
        try Task.checkCancellation()
        for (key, name) in nodes.sorted(by: { $0.key < $1.key }) {
            let failure = Failure.message("Check the \(name) node on this server. It doesn’t match the Qwen Image 2.1 workflow.")
            guard let input = catalog[name]?["input"] as? [String: Any],
                  let required = input["required"] as? [String: [Any]],
                  let values = (graph[key] as? [String: Any])?["inputs"] as? [String: Any] else { throw failure }
            let fields = required.merging(input["optional"] as? [String: [Any]] ?? [:]) { first, _ in first }
            for (field, spec) in required where values[field] == nil {
                guard spec.first as? String == "COMFY_AUTOGROW_V3",
                      let template = (spec.last as? [String: Any])?["template"] as? [String: Any],
                      template["min"] as? Int == 0 else { throw failure }
            }
            for (field, value) in values {
                guard let spec = fields[field], let format = spec.first else { throw failure }
                let options = spec.last as? [String: Any]
                if let link = value as? [Any], let source = link.first as? String, let index = link.last as? Int {
                    guard let sourceName = nodes[source], let outputs = catalog[sourceName]?["output"] as? [String],
                          outputs.indices.contains(index), outputs[index] == format as? String else { throw failure }
                } else if let choice = value as? String {
                    if format as? String == "STRING", !choice.hasSuffix(".safetensors") { continue }
                    let choices = format as? [String] ?? (format as? String == "COMBO" ? options?["options"] as? [String] : nil)
                    guard let choices else { throw failure }
                    if !choices.contains(choice) {
                        if choice.hasSuffix(".safetensors") { throw Failure.message("This server needs \(choice).") }
                        throw failure
                    }
                } else if let number = value as? NSNumber {
                    guard let type = format as? String, type == "INT" || type == "FLOAT",
                          number.doubleValue >= (options?["min"] as? Double ?? -.infinity),
                          number.doubleValue <= (options?["max"] as? Double ?? .infinity) else { throw failure }
                } else {
                    throw failure
                }
            }
        }
    }
}
