import Foundation
import ShareKit

final class Relay: NSObject, URLSessionTaskDelegate {
    let settings: ShareSettings

    init(_ settings: ShareSettings) {
        self.settings = settings
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func serve(_ link: ShareLink) async throws {
        let body = try await link.receive()
        if body == Data("models".utf8) {
            let catalog: [String: Any] = ["data": [["id": settings.model, "object": "model"]], "object": "list"]
            try await link.send(Data("200".utf8))
            try await link.send(JSONSerialization.data(withJSONObject: catalog))
            try await link.send(Data())
            return
        }
        guard var payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              payload["messages"] is [[String: Any]] else {
            try await link.send(Data("400".utf8))
            try await link.send(Data())
            return
        }
        for key in ["models", "fallbacks", "provider", "api_key", "api_base", "base_url", "extra_headers", "extra_body"] {
            payload.removeValue(forKey: key)
        }
        payload["model"] = settings.model
        var request = URLRequest(url: settings.endpoint.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = settings.authorization, !token.isEmpty {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let outgoing = request
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [self] in try await forward(outgoing, to: link) }
            group.addTask {
                _ = try await link.receive()
                throw URLError(.cancelled)
            }
            defer {
                group.cancelAll()
                link.connection.cancel()
            }
            _ = try await group.next()
        }
    }

    private func filtered(_ data: Data) -> String {
        let failure = #"{"error":{"message":"The shared model could not answer. Check the host server."}}"#
        guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              response["error"] == nil, response["choices"] is [Any] || response["usage"] != nil else { return failure }
        let result = response.filter { ["choices", "usage"].contains($0.key) }
        guard let bytes = try? JSONSerialization.data(withJSONObject: result, options: .withoutEscapingSlashes) else { return failure }
        let text = String(decoding: bytes, as: UTF8.self)
        if let token = settings.authorization, !token.isEmpty, text.contains(token) { return failure }
        return text
    }

    private func forward(_ request: URLRequest, to link: ShareLink) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try await withTaskCancellationHandler {
            let (stream, response) = try await session.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 502
            try await link.send(Data(String(status).utf8))
            if status == 400 {
                var detail = Data()
                for try await byte in stream {
                    detail.append(byte)
                    if detail.count == 65536 { break }
                }
                let reason = String(decoding: detail, as: UTF8.self).lowercased()
                if reason.contains("stream_options") || reason.contains("include_usage") {
                    try await link.send(Data(#"{"error":{"message":"Unsupported stream_options"}}"#.utf8))
                }
            } else if status == 200 {
                let payload = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
                if payload?["stream"] as? Bool == true {
                    for try await line in stream.lines where line.hasPrefix("data:") {
                        try Task.checkCancellation()
                        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if data.isEmpty { continue }
                        let value = data == "[DONE]" ? data : filtered(Data(data.utf8))
                        try await link.send(Data("data: \(value)\n\n".utf8))
                        if data == "[DONE]" { break }
                    }
                } else {
                    var body = Data()
                    for try await byte in stream {
                        try Task.checkCancellation()
                        body.append(byte)
                    }
                    try await link.send(Data(filtered(body).utf8))
                }
            }
            try await link.send(Data())
        } onCancel: { session.invalidateAndCancel() }
    }
}
