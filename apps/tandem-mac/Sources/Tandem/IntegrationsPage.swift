import SwiftUI

struct IntegrationsPageHeader: View {
    @Binding var search: String
    let stacked: Bool
    let add: () -> Void

    var body: some View {
        if stacked {
            VStack(alignment: .leading, spacing: 14) {
                heading
                controls
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                heading
                Spacer(minLength: 12)
                controls.fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Plugins").font(.system(size: 20, weight: .medium)).accessibilityAddTraits(.isHeader)
            CompanionNamedText(template: IntegrationsPageModel.subtitle)
                .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            IntegrationsSearchField(text: $search)
                .frame(minWidth: stacked ? 0 : 200, maxWidth: stacked ? .infinity : 200)
            IntegrationsPageAdd(action: add)
        }
    }
}

private struct IntegrationsPageAdd: View {
    @Environment(\.renderSafe) private var renderSafe
    let action: () -> Void

    var body: some View {
        let label = Text("Add").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Theme.accent).clipShape(Capsule())
            .contentShape(Capsule())
        if renderSafe { label } else {
            Button(action: action) { label }.buttonStyle(.plain)
                .accessibilityLabel("Add your own service").help("Add your own")
        }
    }
}

protocol PagePillOption: CaseIterable, Identifiable, Hashable {
    var title: String { get }
}

extension IntegrationsTab: PagePillOption {}

typealias IntegrationsPagePills = PagePills<IntegrationsTab>

struct PagePills<Option: PagePillOption>: View {
    @Binding var selection: Option

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(Option.allCases)) { option in
                let selected = option == selection
                Button { selection = option } label: {
                    Text(option.title).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(selected ? Theme.surfaceSelected : Color.clear)
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
    }
}

struct IntegrationsPageSection<Content: View>: View {
    let title: String
    let open: Bool
    let toggle: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    InterfaceIconView(icon: open ? .expand : .next, size: InterfaceIconSize.mark)
                        .foregroundStyle(Theme.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityValue(open ? "Open" : "Closed")
            .accessibilityAddTraits(.isHeader)
            if open { content() }
        }
    }
}

struct IntegrationsPageGrid<Content: View>: View {
    let columns: Int
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 16), count: columns), alignment: .leading, spacing: 0) { content() }
    }
}

struct IntegrationsPageRow<Trailing: View>: View {
    let icon: String?
    let name: String
    let line: String
    var lineHelp: String? = nil
    var state: String? = nil
    let open: () -> Void
    @ViewBuilder let trailing: () -> Trailing
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: open) {
                HStack(spacing: 10) {
                    IntegrationsEntryIcon(name: icon, size: 20)
                        .frame(width: 28, height: 28)
                        .background(Theme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name).font(.system(size: 13)).lineLimit(1).truncationMode(.tail).help(Text(verbatim: name))
                        if !line.isEmpty {
                            Text(verbatim: line).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                                .lineLimit(1).truncationMode(.tail).help(Text(verbatim: lineHelp ?? line))
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: [name, state, line == state ? nil : line].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")))
            .accessibilityHint("Opens its details")
            trailing()
        }
        .padding(.horizontal, 8)
        .frame(height: 53)
        .background(hovering ? Theme.surfaceHover : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, -8)
        .onHover { hovering = $0 }
    }
}

struct IntegrationsPagePlus: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            InterfaceIconView(icon: .add, size: InterfaceIconSize.regular).foregroundStyle(Theme.textSecondary)
                .frame(width: 22, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Install")
        .accessibilityLabel("Install \(name)")
    }
}

struct IntegrationsPageAdded: View {
    let name: String

    var body: some View {
        InterfaceIconView(icon: .tick, size: InterfaceIconSize.regular).foregroundStyle(Theme.textSecondary)
            .frame(width: 22, height: 28)
            .help(IntegrationsPageModel.added)
            .accessibilityElement()
            .accessibilityLabel("\(name), \(IntegrationsPageModel.added)")
    }
}

struct IntegrationsPageReconnect: View {
    @Environment(\.renderSafe) private var renderSafe
    let name: String
    let action: () -> Void

    var body: some View {
        let label = Text(IntegrationsPageModel.reconnect).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
            .contentShape(Capsule())
        if renderSafe { label } else {
            Button(action: action) { label }.buttonStyle(.plain)
                .help(IntegrationsPageModel.reconnect)
                .accessibilityLabel("\(IntegrationsPageModel.reconnect) \(name)")
        }
    }
}

struct IntegrationsPageMenu: View {
    struct Item: Identifiable {
        let id: String
        let name: String
        let actions: [IntegrationsPageModel.MenuAction]
        let help: String?
    }

    @Environment(\.renderSafe) private var renderSafe
    let name: String
    let items: [Item]
    let perform: (IntegrationsPageModel.MenuAction, String) -> Void

    var body: some View {
        let dots = InterfaceIconView(icon: .more, size: InterfaceIconSize.regular).foregroundStyle(Theme.textSecondary)
            .frame(width: 22, height: 28).contentShape(Rectangle())
        if renderSafe { dots } else {
            Menu {
                if items.count == 1, let item = items.first {
                    buttons(item)
                } else {
                    ForEach(items) { item in Menu(item.name) { buttons(item) } }
                }
            } label: { dots }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("More")
            .accessibilityLabel("More for \(name)")
        }
    }

    @ViewBuilder
    private func buttons(_ item: Item) -> some View {
        ForEach(item.actions) { action in
            if action == .remove { Divider() }
            Button(role: action == .remove ? .destructive : nil) { perform(action, item.id) } label: {
                Label { Text(action.title) } icon: { InterfaceTabImage.image(action.icon) }
            }
            .help(action == .disconnect ? item.help ?? "" : "")
        }
    }
}

struct IntegrationsMenuShot: View {
    let actions: [IntegrationsPageModel.MenuAction]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(actions) { action in
                if action == .remove { Rectangle().fill(Theme.hairline).frame(height: 1) }
                Label { Text(action.title) } icon: { InterfaceIconView(icon: action.icon, size: InterfaceIconSize.regular) }.font(.system(size: 13))
                    .foregroundStyle(action == .remove ? Color.red : Theme.textPrimary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
            }
        }
        .padding(6).frame(width: 170, alignment: .leading)
        .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 1))
    }
}

struct IntegrationsCappedHeight: Layout {
    let cap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let size = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? size.width, height: min(size.height, cap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct IntegrationsCappedScroll<Content: View>: View {
    let renderSafe: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        if renderSafe {
            VStack(spacing: 0) { content() }.frame(maxWidth: .infinity, alignment: .topLeading)
        } else {
            ScrollView { content() }
        }
    }
}
