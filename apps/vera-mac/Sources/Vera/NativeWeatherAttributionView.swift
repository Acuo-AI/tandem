import SwiftUI

struct NativeWeatherAttributionView: View {
    nonisolated static let markHeight: CGFloat = 12
    let activities: [NativeToolActivity]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.renderSafe) private var renderSafe

    var body: some View {
        if let report = NativeWeatherAttribution.report(in: activities) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(report.alerts.enumerated()), id: \.offset) { _, alert in
                    if NativeWeatherAttribution.allowed(alert.url) {
                        let label = VStack(alignment: .leading, spacing: 3) {
                            Text(alert.headline)
                            Text(alert.source).font(.caption).foregroundStyle(.secondary)
                        }
                        if renderSafe {
                            label.foregroundStyle(Color.accentColor)
                        } else {
                            Link(destination: alert.url) { label }
                        }
                    }
                }
                HStack(alignment: .center, spacing: 6) {
                    let mark = colorScheme == .dark ? report.attribution.darkMarkURL : report.attribution.lightMarkURL
                    if NativeWeatherAttribution.allowed(mark) {
                        AsyncImage(url: mark) { image in
                            NativeWeatherMark(image: image)
                        } placeholder: {
                            Text("Apple Weather").font(.caption).foregroundStyle(.secondary)
                        }
                        .accessibilityLabel("Apple Weather")
                    }
                    if NativeWeatherAttribution.allowed(report.attribution.legalURL) {
                        if renderSafe {
                            Text("Data sources").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Link("Data sources", destination: report.attribution.legalURL)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

struct NativeWeatherMark: View {
    let image: Image

    var body: some View {
        image.resizable().scaledToFit().frame(height: NativeWeatherAttributionView.markHeight)
    }
}

enum NativeWeatherAttribution {
    static func allowed(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, let host = url.host?.lowercased() else { return false }
        return host == "apple.com" || host.hasSuffix(".apple.com")
    }

    static func report(in activities: [NativeToolActivity]) -> NativeWeatherReport? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return activities.reversed().lazy.compactMap { activity -> NativeWeatherReport? in
            guard activity.toolID == NativeWeatherTools.toolID, activity.name == NativeWeatherTools.toolName,
                  activity.state == .succeeded, let data = activity.result?.data(using: .utf8) else { return nil }
            return try? decoder.decode(NativeWeatherReport.self, from: data)
        }.first
    }
}
