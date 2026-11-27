import Accessibility
import AppKit
import Foundation

/// Reading `DisplayOptions` from the system, which needs AppKit and Accessibility
/// and so stays out of the Model type.
extension DisplayOptions {
    /// The current settings: Increase Contrast and Reduce Transparency from
    /// NSWorkspace, Show borders from Accessibility, and Liquid Glass from `defaults`.
    static func current(defaults: UserDefaults) -> DisplayOptions {
        let workspace = NSWorkspace.shared
        let liquidGlass = LiquidGlass(stored: defaults.object(forKey: LiquidGlass.defaultsKey))
        return DisplayOptions(increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
                              reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
                              showBorders: AccessibilitySettings.showBordersEnabled,
                              liquidGlass: liquidGlass)
    }

    /// The current settings: Increase Contrast and Reduce Transparency from
    /// NSWorkspace, Show borders from Accessibility, and Liquid Glass from the global
    /// default the Dock reads.
    static var current: DisplayOptions {
        current(defaults: .standard)
    }
}
