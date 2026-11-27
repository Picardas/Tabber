import AppKit

/// What the panel's layers and the public fallback glass share when drawing.
enum PanelDrawing {
    /// The color space the panel's own colors are drawn in.
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Whether an appearance draws in dark mode.
    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// Icon opacity for a window's state (dimmed when hidden or minimized).
    nonisolated static func iconOpacity(for state: WindowState?) -> Float {
        switch state {
        case .hidden: 0.5
        case .minimized: 0.65
        case .visible, .otherDesktop, .fullScreen, .offscreenUnknown, .helper, nil: 1
        }
    }

    /// SF Symbol name for a window's off-screen state badge; nil when visible or unknown app item.
    nonisolated static func badgeSymbol(for state: WindowState?) -> String? {
        switch state {
        case .minimized: "minus.circle.fill"
        case .hidden: "eye.slash.fill"
        case .otherDesktop: "rectangle.on.rectangle"
        case .fullScreen: "arrow.up.left.and.arrow.down.right"
        case .offscreenUnknown: "rectangle.dashed"
        case .visible, .helper, nil: nil
        }
    }
}
