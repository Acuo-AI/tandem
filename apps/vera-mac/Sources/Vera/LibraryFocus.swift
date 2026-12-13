import SwiftUI

enum RowFocus {
    static let outline: CGFloat = 1.5

    static func showsMenu(hovering: Bool, focused: Bool, menuFocused: Bool) -> Bool {
        hovering || focused || menuFocused
    }

    static func kept(_ id: String?, in ids: [String]) -> String? {
        guard let id, ids.contains(id) else { return nil }
        return id
    }
}

extension EnvironmentValues {
    @Entry var rowShotFocusFirst = false
}
