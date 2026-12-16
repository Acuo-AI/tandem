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
        let session = NearbyListSession.make()
        defer { session.invalidateAndCancel() }
        try await ImageWorkflowCheck.check(url) { address in
            var request = URLRequest(url: address)
            request.timeoutInterval = 6
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: request)
            } catch {
                try Task.checkCancellation()
                throw ConnectionTest.TestError.message("Can’t reach the image server. Check its address and try again.")
            }
            guard let response = result.1 as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                throw ConnectionTest.TestError.message("Couldn’t check the image workflow. Check the server address and access.")
            }
            return result.0
        }
        return "The server lists the files and nodes for Qwen Image 2.1."
    }
}
