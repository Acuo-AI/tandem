import Foundation

struct NativeWeatherLookup {
    private let place: [String]
    private let days: Int

    static func handles(_ definition: NativeToolDefinition) -> Bool {
        definition.id == NativeWeatherTools.toolID && definition.name == NativeWeatherTools.toolName
    }

    init?(_ definition: NativeToolDefinition, _ arguments: [String: NativeJSONValue]) {
        guard Self.handles(definition), let request = try? NativeWeatherRequest(arguments) else { return nil }
        place = request.place.map(Self.parts) ?? []
        days = request.days
    }

    private static func parts(_ place: String) -> [String] {
        var parts = place.components(separatedBy: ",").map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }
        if parts.count == 3, (2...3).contains(parts[2].count),
           let country = english.localizedString(forRegionCode: parts[2].uppercased()) {
            parts[2] = country.lowercased()
        }
        return parts
    }

    private static let english = Locale(identifier: "en")
    private static let countries = Set(Locale.Region.isoRegions.compactMap { english.localizedString(forRegionCode: $0.identifier)?.lowercased() })

    var action: String { identity(place) }

    private func identity(_ parts: [String]) -> String {
        let key = NativeEffectProposal.canonicalArguments(.array([.array(parts.map(NativeJSONValue.string)), .number(Double(days))]))
        return NativeCompanionCheckpoint.actionIdentity(toolID: NativeWeatherTools.toolID, function: NativeWeatherTools.toolName, arguments: key)
    }

    func confirmed(by report: NativeWeatherReport) -> [String] {
        guard report.days.count >= days, !report.condition.isEmpty, !report.temperatureUnit.isEmpty else { return [] }
        let received = Self.parts(report.place)
        guard !received.contains(""), place.isEmpty || place.starts(with: received) else { return [] }
        guard place.count == 3, !place.contains(""), Self.countries.contains(place[2]) else { return [action] }
        return [action, identity(Array(place.dropLast()))]
    }
}
