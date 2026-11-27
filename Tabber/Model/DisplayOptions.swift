import Foundation

/// The system settings that change the native switcher's look: the accessibility
/// display options and Liquid Glass. The panel is built for one set of them and
/// rebuilt when they change; light and dark mode switch live and aren't part of it.
nonisolated struct DisplayOptions: Sendable, Equatable, CustomStringConvertible {
    var increaseContrast = false
    var reduceTransparency = false
    var showBorders = false
    /// Every value in `SwitcherMaterial` was read at the Dock's look for 1 (Tinted),
    /// so that's the default here; `current` reads the system's.
    var liquidGlass = LiquidGlass.amount(1)

    /// One line for the log at each ⌘⇥.
    var description: String {
        "increaseContrast=\(increaseContrast) reduceTransparency=\(reduceTransparency) "
            + "showBorders=\(showBorders) liquidGlass=\(liquidGlass)"
    }

    /// Every combination of the accessibility options (Liquid Glass at its default), for
    /// tests and the material table.
    static let all: [DisplayOptions] = [false, true].flatMap { contrast in
        [false, true].flatMap { transparency in
            [false, true].map {
                DisplayOptions(increaseContrast: contrast, reduceTransparency: transparency, showBorders: $0)
            }
        }
    }
}
