import SwiftUI

struct DocumentEditor: View {
    let title: String
    @Binding var text: String
    let fills: Bool
    let renderSafe: Bool

    static let font = Font.system(size: 13, design: .monospaced)

    var body: some View {
        Group {
            if renderSafe {
                Color.clear.overlay(alignment: .topLeading) {
                    Text(text).font(Self.font).foregroundStyle(Theme.textPrimary).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 5)
                }
                .clipped()
            } else {
                TextEditor(text: $text)
                    .font(Self.font)
                    .foregroundStyle(Theme.textPrimary)
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .background(Theme.bg)
                    .accessibilityLabel(DocumentEditCopy.editor(title))
            }
        }
        .padding(24)
        .frame(maxWidth: WorkDocumentMetrics.textWidth, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: fills ? .top : .topLeading)
    }
}

struct DocumentEditStrip: View {
    let held: DocumentEdits.Held
    var blank = false
    let saveMine: () -> Void
    let discardMine: () -> Void

    var body: some View {
        if held.changed || held.failed {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 10) {
                    InterfaceIconView(icon: .warning, size: InterfaceIconSize.small)
                        .foregroundStyle(Color.orange)
                        .accessibilityHidden(true)
                    Text(held.failed ? DocumentEditCopy.failedLine : DocumentEditCopy.changedLine)
                        .font(.system(size: 12)).foregroundStyle(Theme.textPrimary)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if held.changed {
                        HStack(spacing: 14) {
                            control(DocumentEditCopy.saveMine, action: saveMine).disabled(blank)
                            control(DocumentEditCopy.discardMine, action: discardMine)
                        }
                        .fixedSize()
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 9)
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
            .background(Theme.surface)
            .accessibilityElement(children: .contain)
        }
    }

    private func control(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(Theme.accent)
            .accessibilityLabel(title)
    }
}
