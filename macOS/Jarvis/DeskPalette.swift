import SwiftUI

/// Keep the sidebar and inset page identical across the desktop and preferences.
enum DeskPalette {
    static func shell(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.063, green: 0.067, blue: 0.075)
            : Color(white: 0.928)
    }

    static func content(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.082, green: 0.086, blue: 0.094)
            : Color(white: 0.972)
    }
}
