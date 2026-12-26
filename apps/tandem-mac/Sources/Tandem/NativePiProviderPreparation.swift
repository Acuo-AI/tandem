import Foundation

enum PiTransportKind: String, Sendable {
    case mock = "app-owned-mock"
    case providerFixture = "app-owned-provider-fixture"
    case openRouter = "app-owned-openrouter"
    var isCloud: Bool { self == .openRouter }
}

struct PiCumulativeBudget: Sendable {
    let id: String
    let ownerBinding: String
    let otherTestSpend: Int64
    let priorProviderUsage: Int64
    let uncertaintyHolds: Int64
    let externalReservations: Int64
    let runAllowance: Int64
    let expires: Date
    init(id: String, ownerBinding: String, otherTestSpend: Int64, priorProviderUsage: Int64, uncertaintyHolds: Int64, externalReservations: Int64, runAllowance: Int64, expires: Date, exclusiveOwner: Bool, now: Date = Date()) throws {
        _ = try checkedUUID(.string(id))
        try nativeCheck(exclusiveOwner && ownerBinding.count == 64 && ownerBinding.allSatisfy { "0123456789abcdef".contains($0) } && expires > now && expires.timeIntervalSince(now) <= 600, .unauthorized)
        try nativeCheck([otherTestSpend, priorProviderUsage, uncertaintyHolds, externalReservations].allSatisfy { (0...200_000_000_000).contains($0) } && (1_000_000...1_000_000_000).contains(runAllowance), .budget)
        self.id = id; self.ownerBinding = ownerBinding; self.otherTestSpend = otherTestSpend
        self.priorProviderUsage = priorProviderUsage; self.uncertaintyHolds = uncertaintyHolds
        self.externalReservations = externalReservations; self.runAllowance = runAllowance; self.expires = expires
        _ = try baseline(observedProviderUsage: priorProviderUsage)
    }
    func validate(_ binding: PiSelectedProfileBinding, now: Date = Date()) throws {
        try nativeCheck(binding.digest == ownerBinding && now < expires, .unauthorized)
    }
    func baseline(observedProviderUsage: Int64) throws -> Int64 {
        try nativeCheck(observedProviderUsage >= priorProviderUsage && observedProviderUsage <= 200_000_000_000, .budget)
        let baseline = otherTestSpend + observedProviderUsage + uncertaintyHolds + externalReservations
        try nativeCheck(baseline <= 200_000_000_000 - runAllowance, .budget)
        return baseline
    }
    var digest: String {
        nativeSHA256(Data([id, ownerBinding, String(otherTestSpend), String(priorProviderUsage), String(uncertaintyHolds), String(externalReservations), String(runAllowance), String(expires.timeIntervalSince1970)].joined(separator: ":").utf8))
    }
}

enum PiProviderPreflight {
    static func amount(_ value: NativeJSONValue) throws -> Decimal {
        let text: String
        if let string = value.stringValue { text = string }
        else if case .number(let number) = value, number.isFinite { text = String(number) }
        else { throw NativeBrokerError.invalid }
        guard text.count <= 80, text.range(of: #"^[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?\z"#, options: .regularExpression) != nil, let decimal = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !decimal.isNaN, decimal >= 0, decimal <= 200 else { throw NativeBrokerError.invalid }
        return decimal
    }
    static func nanos(_ value: NativeJSONValue) throws -> Int64 {
        var amount = try amount(value) * 1_000_000_000
        var rounded = Decimal()
        NSDecimalRound(&rounded, &amount, 0, .up)
        return NSDecimalNumber(decimal: rounded).int64Value
    }
    static func parse(_ data: Data, limit: Int) throws -> NativeJSONValue {
        try nativeCheck(data.count <= limit)
        try NativeTaskJSON.validate(data, maximumBytes: limit)
        return try NativeJSONValue.decodeJSON(JSONSerialization.jsonObject(with: data))
    }
    static func catalog(_ data: Data, model: String) throws {
        let value = try parse(data, limit: 8_000_000)
        guard let entries = value.field("data").arrayValue else { throw NativeBrokerError.invalid }
        let matching = entries.filter { $0.field("id").stringValue == model }
        try nativeCheck(matching.count == 1)
        let selected = matching[0]
        try nativeCheck(selected.field("alias_target") == .null && selected.field("reasoning").field("mandatory") == .bool(false))
        let supported = Set(selected.field("supported_parameters").arrayValue?.compactMap(\.stringValue) ?? [])
        try nativeCheck(Set(["tools", "max_tokens", "reasoning"]).isSubset(of: supported))
        guard let fields = selected.field("pricing").objectValue else { throw NativeBrokerError.invalid }
        let input = try amount(fields["prompt"] ?? .null), output = try amount(fields["completion"] ?? .null)
        try nativeCheck(input <= Decimal(string: "0.00000005")! && output <= Decimal(string: "0.0000001")!)
        for (name, value) in fields where !["prompt", "completion"].contains(name) {
            try nativeCheck(try amount(value) <= (["input_cache_read", "input_cache_write"].contains(name) ? input : 0))
        }
        try nativeCheck(input * 16384 + output * 1024 <= Decimal(string: "0.001")!)
    }
    static func usage(_ data: Data) throws -> Int64 {
        try nanos(parse(data, limit: 65536).field("data").field("usage"))
    }
}

struct PiPreparedExecutor: PiMockModelExecutor {
    let operation: PiSelectedProfileOperation
    let permit: PiCumulativeBudget?
    var journal: PiCheckpointLedger? = nil
    func validateOwner() async throws { try permit?.validate(operation.binding); try await operation.validateOwner() }
    func prepareRequest(_ request: PiModelRequest) async throws -> PiModelRequest { try await operation.prepareRequest(request) }
    func validateRequest(_ request: PiModelRequest) async throws { try await operation.validateRequest(request) }
    func retryDocument(_ subject: String) async throws {
        try await validateOwner()
        try await operation.retryDocument(subject)
        try await validateOwner()
    }
    func sharingMemory(_ bridge: NativeRuntimeMemoryBridge) -> PiPreparedExecutor {
        var operation = operation
        operation.memoryBridge = bridge
        return PiPreparedExecutor(operation: operation, permit: permit, journal: journal)
    }
    func complete(_ request: PiModelRequest) async throws -> NativeJSONValue {
        do { try await validateOwner() } catch where !(error is CancellationError) { throw PiNoSpendRejection(error: error) }
        let reply = try await operation.complete(request)
        try await validateOwner()
        if let journal {
            try nativeCheck({ if case .number(let input) = reply.field("usage").field("input") { return input <= 4096 }; return false }())
            try journal.settle(reply)
        }
        return reply
    }
}

@MainActor
final class PiPreparedProvider {
    let binding: PiSelectedProfileBinding
    let accounting: PiSharedAccounting
    let executor: PiPreparedExecutor
    let transport: PiTransportKind
    private let owner: ConfigStore
    private init(owner: ConfigStore, binding: PiSelectedProfileBinding, accounting: PiSharedAccounting, executor: PiPreparedExecutor, transport: PiTransportKind) {
        self.owner = owner; self.binding = binding; self.accounting = accounting; self.executor = executor; self.transport = transport
    }
    static func production(owner: ConfigStore, binding: PiSelectedProfileBinding, policy: NativePiSpendingPolicy,
                           accountingRoot: URL, admission: NativeInferenceAdmission, http: PiProviderHTTP) async throws -> PiPreparedProvider {
        try policy.observe(PiProviderPreflight.usage(await owner.piProviderMetadata(binding: binding, path: "key", http: http)))
        let pricing = try PiProductionPricing(catalog: await owner.piProviderMetadata(binding: binding, path: "models", http: http))
        let accounting = try PiSharedAccounting(root: accountingRoot, baselineNanos: 0, budgetNanos: policy.state.allowanceNanos,
            ownerBinding: policy.binding, transport: .openRouter, requestLimit: 1000)
        var operation = try owner.piSelectedProfileOperation(binding: binding, admission: admission, accounting: accounting) { outgoing, _ in
            try await http.send(outgoing)
        }
        operation.productionPricing = pricing
        operation.preflight = {
            try await policy.observe(PiProviderPreflight.usage(await owner.piProviderMetadata(binding: binding, path: "key", http: http)))
            let current = try await PiProductionPricing(catalog: owner.piProviderMetadata(binding: binding, path: "models", http: http))
            try nativeCheck(current.signature == pricing.signature, .budget)
        }
        return PiPreparedProvider(owner: owner, binding: binding, accounting: accounting,
            executor: PiPreparedExecutor(operation: operation, permit: nil), transport: .openRouter)
    }
    static func checkpoint(owner: ConfigStore, admission: NativeInferenceAdmission, journal: PiCheckpointLedger, accountingRoot: URL, http: PiProviderHTTP, transport: PiTransportKind) async throws -> PiPreparedProvider {
        try nativeCheck(transport != .mock, .unauthorized)
        let binding = try owner.piSelectedProfileBinding(), permit = try journal.permit(binding: owner.piSelectedProfileBinding())
        try permit.validate(binding)
        try journal.metadata("models")
        let pricing = try PiCheckpointPricing(catalog: await owner.piProviderMetadata(binding: binding, path: "models", http: http))
        try permit.validate(binding)
        try journal.stage("models_returned", additions: ["price_ceilings_per_million": pricing.ceilings, "forecast_nanos": .number(Double(pricing.forecastNanos))])
        try journal.metadata("usage")
        let usage = try PiProviderPreflight.usage(await owner.piProviderMetadata(binding: binding, path: "key", http: http))
        try permit.validate(binding)
        let baseline = try permit.baseline(observedProviderUsage: usage)
        try journal.stage("usage_returned", additions: ["observed_provider_usage_nanos": .number(Double(usage))])
        let accounting = try PiSharedAccounting(root: accountingRoot, baselineNanos: baseline, budgetNanos: baseline + PiCheckpointPricing.reservation, ownerBinding: permit.digest, transport: transport)
        let baseOperation = try owner.piSelectedProfileOperation(binding: binding, admission: admission, accounting: accounting) { outgoing, request in
            do {
                try permit.validate(binding)
                let expected = try pricing.body(request)
                try nativeCheck(outgoing.httpBody == expected, .unauthorized)
                try journal.reserve(baseline: baseline, body: expected)
            } catch { throw PiNoSpendRejection(error: error) }
            let result = try await http.send(outgoing)
            try permit.validate(binding)
            return result
        }
        var operation = PiSelectedProfileOperation(binding: binding, admission: admission, accounting: accounting, validate: {
            try permit.validate(binding)
            try await baseOperation.validateOwner()
        }, send: baseOperation.send)
        operation.checkpointPricing = pricing
        return PiPreparedProvider(owner: owner, binding: binding, accounting: accounting, executor: PiPreparedExecutor(operation: operation, permit: permit, journal: journal), transport: transport)
    }
    static func prepare(owner: ConfigStore, admission: NativeInferenceAdmission?, permit: PiCumulativeBudget, accountingRoot: URL, http: PiProviderHTTP, transport: PiTransportKind) async throws -> PiPreparedProvider {
        guard let admission, transport != .mock else { throw NativeBrokerError.unauthorized }
        let binding = try owner.piSelectedProfileBinding()
        try permit.validate(binding)
        let catalog = try await owner.piProviderMetadata(binding: binding, path: "models", http: http)
        try PiProviderPreflight.catalog(catalog, model: binding.model)
        try permit.validate(binding)
        let usage = try PiProviderPreflight.usage(await owner.piProviderMetadata(binding: binding, path: "key", http: http))
        try permit.validate(binding)
        let baseline = try permit.baseline(observedProviderUsage: usage)
        let accounting = try PiSharedAccounting(root: accountingRoot, baselineNanos: baseline, budgetNanos: baseline + permit.runAllowance, ownerBinding: permit.digest, transport: transport)
        let baseOperation = try owner.piSelectedProfileOperation(binding: binding, admission: admission, accounting: accounting) { request, _ in
            do { try permit.validate(binding) } catch { throw PiNoSpendRejection(error: error) }
            let response = try await http.send(request)
            try permit.validate(binding)
            return response
        }
        let operation = PiSelectedProfileOperation(binding: binding, admission: admission, accounting: accounting, validate: {
            try permit.validate(binding)
            try await baseOperation.validateOwner()
        }, send: baseOperation.send)
        return PiPreparedProvider(owner: owner, binding: binding, accounting: accounting, executor: PiPreparedExecutor(operation: operation, permit: permit), transport: transport)
    }
}
