import SwiftUI

struct WeatherCreditShot: View {
    static let view = "weather-credit"

    private var activity: NativeToolActivity {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let raw = (try? encoder.encode(NativeWeatherSelftest.report())).map { String(decoding: $0, as: UTF8.self) }
        return NativeToolActivity(id: "weather-shot", toolID: NativeWeatherTools.toolID, name: NativeWeatherTools.toolName,
                                  title: "Weather", round: 1, request: "{}", result: raw, state: .succeeded, confirmationRequired: false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("It's clear and 8° in Paris right now, with a high of 10° and a low of 5°.")
                .font(.system(size: ConversationMetrics.bodySize)).foregroundStyle(Theme.textPrimary)
            NativeWeatherAttributionView(activities: [activity])
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.conversationBackground)
    }
}
