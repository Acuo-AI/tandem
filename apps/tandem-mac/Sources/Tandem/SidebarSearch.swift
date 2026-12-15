import SwiftUI

enum SidebarSearch {
    static let shownScalars = 40

    static func shown(_ query: String) -> String {
        let clean = query.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard clean.unicodeScalars.count > shownScalars else { return clean }
        return String(String.UnicodeScalarView(clean.unicodeScalars.prefix(shownScalars - 3))) + "..."
    }

    static func line(_ query: String) -> String {
        "No results for \u{201C}" + shown(query) + "\u{201D}."
    }

    static let clear = "Clear search"
}

struct SidebarNoMatches: View {
    let query: String
    let onClear: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(SidebarSearch.line(query))
                .font(.system(size: SidebarMetrics.labelSize))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(SidebarSearch.clear, action: onClear)
                .buttonStyle(.plain)
                .font(.system(size: SidebarMetrics.labelSize, weight: .medium))
                .foregroundStyle(Theme.accent)
                .pointerCursor()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SidebarMetrics.inset)
    }
}
