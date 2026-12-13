import SwiftUI

struct LibraryHeader: View {
    @Environment(\.renderSafe) private var renderSafe
    @Binding var state: ArtifactLibrarySelection
    let layout: LibraryLayout
    let showsControls: Bool
    let setLayout: (LibraryLayout) -> Void

    static let contentWidth: CGFloat = 1040
    static let gutter: CGFloat = 32
    static let title = "Library"
    static let searchPrompt = "Search your Library"

    static func layoutLabel(_ layout: LibraryLayout) -> String { layout == .grid ? "Show as list" : "Show as grid" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Self.title).font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if showsControls {
                HStack(spacing: 6) {
                    search.frame(minWidth: 140, maxWidth: 340)
                    Spacer(minLength: 12)
                    filterMenu
                    sortMenu
                    layoutToggle
                }
            }
        }
        .padding(.top, 34)
        .frame(maxWidth: Self.contentWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Self.gutter)
    }

    private var filtered: Bool { state.filter != .all }

    private var search: some View {
        HStack(spacing: 6) {
            InterfaceIconView(icon: .search, size: InterfaceIconSize.small).foregroundStyle(Theme.textSecondary)
            if renderSafe {
                Text(state.search.isEmpty ? Self.searchPrompt : state.search).font(.system(size: 13))
                    .foregroundStyle(state.search.isEmpty ? Theme.textSecondary : Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            } else {
                TextField(Self.searchPrompt, text: $state.search).textFieldStyle(.plain).font(.system(size: 13))
                    .accessibilityLabel(Self.searchPrompt)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 1))
    }

    private func glyph(_ icon: InterfaceIcon, active: Bool = false) -> some View {
        InterfaceIconView(icon: icon, size: InterfaceIconSize.regular)
            .foregroundStyle(active ? Theme.accent : Theme.textSecondary)
            .frame(width: 30, height: 30)
            .background(RoundedRectangle(cornerRadius: 7).fill(active ? Theme.surfaceSelected : Color.clear))
            .contentShape(Rectangle())
    }

    private func checked(_ title: String, _ on: Bool) -> some View {
        Label { Text(title) } icon: { on ? InterfaceTabImage.image(.tick) : nil }
    }

    @ViewBuilder
    private var filterMenu: some View {
        if renderSafe {
            glyph(.filter, active: filtered)
        } else {
            Menu {
                ForEach(ArtifactKindFilter.allCases) { option in
                    Button { state.filter = option } label: { checked(option.title, state.filter == option) }
                }
                if state.conversationFilter != nil {
                    Divider()
                    Button("Show every conversation") { state.conversationFilter = nil }
                }
            } label: { glyph(.filter, active: filtered).accessibilityHidden(false) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Filter")
                .accessibilityLabel("Filter")
                .accessibilityValue(state.filter.title)
        }
    }

    @ViewBuilder
    private var sortMenu: some View {
        if renderSafe {
            glyph(.sort)
        } else {
            Menu {
                ForEach(LibrarySort.allCases) { option in
                    Button { state.sort = option } label: { checked(option.title, state.sort == option) }
                }
            } label: { glyph(.sort).accessibilityHidden(false) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Sort")
                .accessibilityLabel("Sort")
                .accessibilityValue(state.sort.title)
        }
    }

    @ViewBuilder
    private var layoutToggle: some View {
        let other: LibraryLayout = layout == .grid ? .list : .grid
        if renderSafe {
            glyph(other == .list ? .list : .grid)
        } else {
            Button { setLayout(other) } label: { glyph(other == .list ? .list : .grid) }
                .buttonStyle(.plain)
                .help(Self.layoutLabel(layout))
                .accessibilityLabel(Self.layoutLabel(layout))
        }
    }
}
