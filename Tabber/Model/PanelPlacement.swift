import CoreGraphics

/// Where the switcher panel goes on a display, in AppKit screen coordinates.
/// Like the native switcher, it's centered on the display's full frame (menu
/// bar and Dock included) and may use all of it but a 30 pt margin each side
/// (the Dock's layers on macOS 27.2 put it between 28 and 31 pt).
nonisolated enum PanelPlacement {
    static let screenMargin: CGFloat = 30

    /// The room `SwitcherLayout` may use. `topInset` is the display's
    /// `safeAreaInsets.top` (the camera housing), 0 without one. The layout
    /// only needs the width (one row always fits the height).
    static func availableSize(screenFrame: CGRect, topInset: CGFloat) -> CGSize {
        CGSize(width: max(screenFrame.width - 2 * screenMargin, 0),
               height: max(screenFrame.height - 2 * screenMargin - topInset, 0))
    }

    /// `size` centered on `screenFrame`, rounded down to whole points as
    /// natively (on 2× displays too), so its contents stay on whole pixels.
    static func frame(for size: CGSize, centeredIn screenFrame: CGRect) -> CGRect {
        CGRect(x: (screenFrame.midX - size.width / 2).rounded(.down),
               y: (screenFrame.midY - size.height / 2).rounded(.down),
               width: size.width, height: size.height)
    }
}
