import Foundation

struct NativeWindowEvidence: Equatable, Sendable {
    var tokens: Int?
    var instance: String?
    var needsLoadedSize = false
    var conflicting = false

    static func number(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let whole = Int(exactly: number.doubleValue), whole > 0,
              whole <= Int.max / NativeResourcePolicy.charactersPerToken else { return nil }
        return whole
    }

    static func object(_ data: Data?) -> [String: Any]? {
        guard let data else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func resolve(_ sizes: [Int], instance: String? = nil, loaded: Bool = false) -> Self {
        let values = Set(sizes)
        return Self(tokens: values.count == 1 ? values.first : nil, instance: instance,
                    needsLoadedSize: loaded, conflicting: values.count > 1)
    }

    static func ollama(_ data: Data?, model: String) -> Self? {
        guard let models = object(data)?["models"] as? [[String: Any]] else { return nil }
        let active = models.filter { row in
            let names = [row["name"] as? String, row["model"] as? String].compactMap { $0 }
            return names.contains(model) || (!model.contains(":") && names.contains(model + ":latest"))
        }
        let sizes = active.compactMap { number($0["context_length"]) }
        return resolve(active.count == sizes.count ? sizes : [],
                       instance: active.first?["digest"] as? String, loaded: true)
    }

    static func studio(_ data: Data?, model: String) -> Self? {
        guard let models = object(data)?["models"] as? [[String: Any]],
              models.isEmpty || models.contains(where: { $0["loaded_instances"] != nil }) else { return nil }
        let all = models.flatMap { row -> [[String: Any]] in
            let list = row["loaded_instances"] as? [[String: Any]] ?? []
            if row["key"] as? String == model { return list }
            return list.filter { $0["id"] as? String == model }
        }
        let exact = all.filter { $0["id"] as? String == model }
        let active = exact.isEmpty ? all : exact
        let sizes = active.compactMap { number(($0["config"] as? [String: Any])?["context_length"]) }
        return resolve(sizes.count == active.count ? sizes : [],
                       instance: active.first?["id"] as? String, loaded: true)
    }

    static func listing(_ row: [String: Any]) -> Self {
        let loaded = (row["memory"] as? [String: Any])?["effective"] as? [String: Any]
        let instance = row["instance_id"] as? String
        if let size = number(loaded?["n_ctx"]) { return Self(tokens: size, instance: instance) }
        if row["top_provider"] != nil || row["loaded_instances"] != nil { return Self() }
        let sizes = [row["max_model_len"], row["context_length"], row["n_ctx"]].compactMap(number)
        return resolve(sizes, instance: instance)
    }

    static func listed(_ data: Data?) -> [[String: Any]] {
        object(data)?["data"] as? [[String: Any]] ?? []
    }

    static func route(_ data: Data?, model: String, provider: String?) -> Self {
        guard let body = object(data)?["data"] as? [String: Any], body["id"] as? String == model,
              let endpoints = body["endpoints"] as? [[String: Any]] else { return Self() }
        let routes = endpoints.filter { endpoint in
            guard let provider else { return true }
            return [endpoint["provider_name"], endpoint["tag"]].compactMap { $0 as? String }
                .contains { $0.caseInsensitiveCompare(provider) == .orderedSame }
        }
        let sizes = routes.compactMap { number($0["context_length"]) }
        return resolve(sizes.count == routes.count ? sizes : [], instance: provider)
    }

    static func properties(_ data: Data?, model: String) -> Self {
        guard let object = object(data), let settings = object["default_generation_settings"] as? [String: Any] else { return Self() }
        if let id = object["model_alias"] as? String, id != model { return Self() }
        return Self(tokens: number(settings["n_ctx"]))
    }

    static func rejection(_ error: Error) -> Int? {
        guard let client = error as? NativeChatClient.ClientError else { return nil }
        let detail: String
        switch client {
        case .http(let code, let body) where code == 400 || code == 413 || code == 422:
            detail = body
        case .provider(let message, let body):
            detail = body.isEmpty ? message : body
        default: return nil
        }
        guard NativeTransientFailure.tooLong(detail) else { return nil }
        let raw = object(Data(detail.utf8))
        let fields = raw?["error"] as? [String: Any] ?? raw
        let text = NativeTransientFailure.named(detail).message
        var values = [fields?["max_context_length"], fields?["n_ctx"], fields?["max_model_len"]].compactMap(number)
        for match in text.matches(of: #/(?:maximum context length|context window size|maximum context size|context limit|n_ctx)\s*(?:of|is|:|=)?\s*([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)\b(?![,.][0-9])/#) {
            if let size = Int(match.1.replacingOccurrences(of: ",", with: "")), let count = number(size) { values.append(count) }
        }
        return resolve(values).tokens
    }
}

struct NativeWindowProbe: Sendable {
    typealias Read = @Sendable (URL) async -> Data?
    let config: NativeChatConfig
    let read: Read

    var selectedProvider: String? {
        guard case .object(let hints)? = config.options.topLevel.first(where: { $0.key == "provider" })?.value else { return nil }
        if case .array(let only)? = hints["only"], only.count == 1, case .string(let name) = only.first { return name }
        if hints["allow_fallbacks"] == .bool(false), case .array(let order)? = hints["order"],
           order.count == 1, case .string(let name) = order.first { return name }
        return nil
    }

    func inspect() async -> NativeWindowEvidence {
        let first = await lookup()
        return first.conflicting && !Task.isCancelled ? await lookup() : first
    }

    private func lookup() async -> NativeWindowEvidence {
        let service = config.baseURL.deletingLastPathComponent()
        let model = config.model
        let data = await read(config.modelsURL)
        guard !Task.isCancelled else { return NativeWindowEvidence() }
        let rows = NativeWindowEvidence.listed(data)
        let matches = rows.filter { ($0["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == model }
        let row = matches.first ?? [:]
        let owner = (row["owned_by"] as? String)?.lowercased() ?? ""
        if row["top_provider"] != nil {
            let parts = model.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return NativeWindowEvidence() }
            let route = parts.reduce(config.modelsURL) { $0.appendingPathComponent(String($1)) }.appendingPathComponent("endpoints")
            return NativeWindowEvidence.route(await read(route), model: model, provider: selectedProvider)
        }
        let catalogue = NativeWindowEvidence.listing(row)
        if SharedModelEndpoint(config.baseURL) != nil { return catalogue }
        if matches.count > 1 {
            let reports = matches.map(NativeWindowEvidence.listing)
            let sizes = reports.compactMap(\.tokens)
            if sizes.count != matches.count || reports.contains(where: \.conflicting) {
                return NativeWindowEvidence(conflicting: true)
            }
            return NativeWindowEvidence.resolve(sizes)
        }
        if owner == "llamacpp", rows.count == 1, row["status"] == nil, row["meta"] != nil {
            let props = NativeWindowEvidence.properties(await read(service.appendingPathComponent("props")), model: model)
            if props.tokens != nil { return props }
        }
        let sensitive = ["ollama", "lmstudio", "lm-studio", "library"].contains(owner)
        if !sensitive, catalogue.tokens != nil || catalogue.conflicting { return catalogue }
        let api = service.lastPathComponent == "api" ? service : service.appendingPathComponent("api")
        async let running = read(api.appendingPathComponent("ps"))
        async let installed = read(api.appendingPathComponent("v1/models"))
        let ollama = NativeWindowEvidence.ollama(await running, model: model)
        let studio = NativeWindowEvidence.studio(await installed, model: model)
        let readings = [ollama, studio].compactMap { $0 }
        if readings.count == 2, let first = readings.first, let last = readings.last, first.tokens != last.tokens,
           first.tokens != nil, last.tokens != nil { return NativeWindowEvidence(needsLoadedSize: true, conflicting: true) }
        if let known = readings.first(where: { $0.tokens != nil }) ?? readings.first { return known }
        return sensitive ? NativeWindowEvidence(needsLoadedSize: true) : catalogue
    }
}

final class NativeMetadataRequest: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension NativeChatClient {
    func contextEvidence() async -> NativeWindowEvidence {
        let deadline = ContinuousClock.now.advanced(by: .seconds(NativeResourcePolicy.contextLookupSeconds))
        return await NativeWindowProbe(config: config) { url in
            let remaining = nativeTaskSeconds(ContinuousClock.now.duration(to: deadline))
            guard remaining > 0, !Task.isCancelled else { return nil }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.timeoutInterval = remaining
            applyAuthorization(to: &request)
            guard let (data, response) = try? await modelSession.data(for: request, delegate: NativeMetadataRequest()),
                  let reply = response as? HTTPURLResponse, (200..<300).contains(reply.statusCode) else { return nil }
            return data
        }.inspect()
    }
}
