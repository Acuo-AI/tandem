import Foundation

struct NativeWeatherLookup {
    private let place: [String]
    private let days: Int
    let title: String

    static func handles(_ definition: NativeToolDefinition) -> Bool {
        definition.id == NativeWeatherTools.toolID && definition.name == NativeWeatherTools.toolName
    }

    init?(_ definition: NativeToolDefinition, _ arguments: [String: NativeJSONValue]) {
        guard Self.handles(definition) else { return nil }
        self.init(arguments)
    }

    init?(_ arguments: [String: NativeJSONValue]) {
        guard let request = try? NativeWeatherRequest(arguments) else { return nil }
        place = request.place.map(Self.parts) ?? []
        days = request.days
        let location = request.place.map { "for " + $0 } ?? "using device location"
        title = "Apple Weather " + location + (days == 1 ? "" : " for \(days) days")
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

    private static let states = [
        "al": "alabama", "ak": "alaska", "az": "arizona", "ar": "arkansas", "ca": "california", "co": "colorado",
        "ct": "connecticut", "de": "delaware", "dc": "district of columbia", "fl": "florida", "ga": "georgia",
        "hi": "hawaii", "id": "idaho", "il": "illinois", "in": "indiana", "ia": "iowa", "ks": "kansas",
        "ky": "kentucky", "la": "louisiana", "me": "maine", "md": "maryland", "ma": "massachusetts", "mi": "michigan",
        "mn": "minnesota", "ms": "mississippi", "mo": "missouri", "mt": "montana", "ne": "nebraska", "nv": "nevada",
        "nh": "new hampshire", "nj": "new jersey", "nm": "new mexico", "ny": "new york", "nc": "north carolina",
        "nd": "north dakota", "oh": "ohio", "ok": "oklahoma", "or": "oregon", "pa": "pennsylvania", "ri": "rhode island",
        "sc": "south carolina", "sd": "south dakota", "tn": "tennessee", "tx": "texas", "ut": "utah", "vt": "vermont",
        "va": "virginia", "wa": "washington", "wv": "west virginia", "wi": "wisconsin", "wy": "wyoming"
    ]

    static func expandedRegions(_ text: String) -> String {
        let expanded = text.replacing(#/,\s*([A-Z]{2})\b/#) { match in
            guard let region = states[match.1.lowercased()] else { return String(match.0) }
            return ", " + region
        }
        return expanded.replacing(#/(?i),\s*([a-z ]+),\s*(?:usa?|united states)\b/#) { match in
            let region = match.1.lowercased().trimmingCharacters(in: .whitespaces)
            return states.values.contains(region) ? ", " + region : String(match.0)
        }
    }

    private static func address(_ place: [String], request: String) -> [String] {
        let us = place.count == 3 && place[2] == "united states"
        guard (place.count == 2 || us), !place.contains("") else { return place }
        let region = Self.states[place[1]] ?? place[1]
        guard let code = Self.states.first(where: { $0.value == region })?.key else { return place }
        let words = request.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let city = NSRegularExpression.escapedPattern(for: place[0])
        let address = "\\b\(city),\\s*(?:\(region)|\(code),\\s*(?:usa?|united states))\\b"
        guard us || words.range(of: address, options: .regularExpression) != nil else { return place }
        return [place[0], region, "united states"]
    }

    func noticeIdentity(request: String) -> String {
        identity(Self.address(place, request: request))
    }

    private func identity(_ parts: [String]) -> String {
        let key = NativeEffectProposal.canonicalArguments(.array([.array(parts.map(NativeJSONValue.string)), .number(Double(days))]))
        return NativeCompanionCheckpoint.actionIdentity(toolID: NativeWeatherTools.toolID, function: NativeWeatherTools.toolName, arguments: key)
    }

    func confirmed(by report: NativeWeatherReport, request: String = "") -> [String] {
        guard report.days.count >= days, !report.condition.isEmpty, !report.temperatureUnit.isEmpty else { return [] }
        let received = Self.parts(report.place)
        guard !received.contains(""), place.isEmpty || place.starts(with: received)
                || Self.address(place, request: request) == Self.address(received, request: request) else { return [] }
        guard place.count == 3, !place.contains(""), Self.countries.contains(place[2]) else { return [action] }
        let local = Array(place.dropLast())
        let named = Self.address(local, request: request)
        guard named.count == 2 || named[2] == place[2] else { return [action] }
        return [action, identity(local)]
    }
}
