import Foundation

enum SetupReadiness {
    enum Chat: Equatable {
        case unchecked
        case replied
        case failed

        static func outcome(streamed: Bool, text: String, partial: Bool) -> Self {
            streamed && !partial && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .replied : .failed
        }

        static func failure(_ error: Error) -> Self? {
            if let error = error as? URLError { return error.code == .cancelled ? nil : .failed }
            if error is NativeChatLimitError { return .failed }
            guard let error = error as? NativeChatClient.ClientError else { return nil }
            switch error {
            case .server: return nil
            case .http, .provider, .interrupted, .invalidResponse, .malformedEvent, .noUsableModels: return .failed
            }
        }

        var guidance: String {
            switch self {
            case .unchecked: "Send a message to check that this model can reply."
            case .replied: "This model replied in chat."
            case .failed: "The last reply didn’t finish. Check the server address, key and model, then try again."
            }
        }
    }

    static func isImageServer(_ data: Data) -> Bool {
        guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let system = response["system"] as? [String: Any], !system.isEmpty,
              response["devices"] is [[String: Any]] else { return false }
        return true
    }

    static func imageServer(base: String) async throws -> String {
        guard let url = NativeImageTools.base(from: base) else {
            throw ConnectionTest.TestError.message("Enter your image server address first.")
        }
        var request = URLRequest(url: url.appendingPathComponent("system_stats"))
        request.timeoutInterval = 6
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let response: (Data, URLResponse)
        do {
            response = try await URLSession.shared.data(for: request)
        } catch {
            throw ConnectionTest.TestError.message("Can’t reach the image server. Check its address and try again.")
        }
        guard let http = response.1 as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              isImageServer(response.0) else {
            throw ConnectionTest.TestError.message("Couldn’t read the image server’s status. Check the address and try again.")
        }
        return "The image server answered. Ask for an image in chat to test generation."
    }
}
