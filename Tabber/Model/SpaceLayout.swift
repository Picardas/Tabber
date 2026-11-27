import Foundation

/// Which spaces count as "this desktop". Normally each display's current space.
/// Inside a full-screen app, the display's desktop is behind it, and its apps are
/// the ones you'd switch back to (as natively), so that desktop counts too: the
/// last ordinary space seen on the display, else its first ordinary space.
nonisolated enum SpaceLayout {
    static func current(displays: [DisplaySpaces], lastOrdinary: [String: UInt64])
        -> (current: Set<UInt64>, lastOrdinary: [String: UInt64]) {
        var current = Set<UInt64>()
        var last = lastOrdinary
        for display in displays {
            current.insert(display.current)
            if !display.fullScreen.contains(display.current) {
                last[display.display] = display.current
                continue
            }
            let ordinary = display.spaces.filter { !display.fullScreen.contains($0) }
            if let remembered = last[display.display], ordinary.contains(remembered) {
                current.insert(remembered)
            } else if let first = ordinary.first {
                current.insert(first)
            }
        }
        return (current, last)
    }

    /// The window server reports a space's type as a number (or, seen once, a numeric
    /// string). 4 is a full-screen app's space; anything else, or unreadable, is ordinary.
    static func isFullScreen(type value: Any?) -> Bool {
        switch value {
        case let number as NSNumber: number.intValue == 4
        case let text as String: Int(text) == 4
        default: false
        }
    }
}
