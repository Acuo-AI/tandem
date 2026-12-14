import SwiftUI

struct IconSheetShot: View {
    static let view = "icons"
    static let columns = 5
    static let sizes: [CGFloat] = [16, 20, 24]
    static let cell = CGSize(width: 340, height: 56)
    static let padding: CGFloat = 32

    static var canvas: CGSize {
        let rows = (InterfaceIcon.allCases.count + columns - 1) / columns
        return CGSize(width: cell.width * CGFloat(columns) + padding * 2,
                      height: cell.height * CGFloat(rows) + padding * 2)
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell.width), spacing: 0), count: Self.columns), alignment: .leading, spacing: 0) {
            ForEach(InterfaceIcon.allCases, id: \.self) { icon in
                HStack(spacing: 14) {
                    ForEach(Self.sizes, id: \.self) { size in
                        InterfaceIconView(icon: icon, size: size)
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 24, height: 24)
                    }
                    InterfaceIconView(icon: icon, size: 20)
                        .foregroundStyle(Theme.accent)
                        .frame(width: 24, height: 24)
                    InterfaceIconView(icon: icon, size: 20)
                        .foregroundStyle(Theme.textSecondary.opacity(0.5))
                        .frame(width: 24, height: 24)
                    Text(verbatim: icon.rawValue)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(width: Self.cell.width, height: Self.cell.height, alignment: .leading)
            }
        }
        .padding(Self.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg)
    }
}
