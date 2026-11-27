import AppKit

/// Snapshots of the window server's state, taken fresh for every invocation.
enum WindowList {
    /// The windows `policy` needs: off-screen ones too when it lists any, and always in Apps
    /// mode (`VisibilityPolicy.needsOffscreenWindows`).
    static func windows(for policy: VisibilityPolicy) -> [WindowInfo] {
        windows(includeOtherSpaces: policy.needsOffscreenWindows)
    }

    /// With `includeOtherSpaces`, off-screen windows too (other desktops, minimized, hidden).
    static func windows(includeOtherSpaces: Bool) -> [WindowInfo] {
        read(includeOtherSpaces: includeOtherSpaces).windows
    }

    /// One read of the list: its user-layer windows, and every window number in it (all
    /// layers) by owner pid, which Accessibility's window IDs are checked against (`AXWindowIDCheck`).
    static func read(for policy: VisibilityPolicy) -> (windows: [WindowInfo], numbers: [pid_t: Set<CGWindowID>]) {
        read(includeOtherSpaces: policy.needsOffscreenWindows)
    }

    static func read(includeOtherSpaces: Bool) -> (windows: [WindowInfo], numbers: [pid_t: Set<CGWindowID>]) {
        let options: CGWindowListOption = includeOtherSpaces
            ? [.optionAll, .excludeDesktopElements]
            : [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) else { return ([], [:]) }
        let array = list as NSArray
        return (WindowInfo.parse(array), WindowInfo.numbersByOwner(array))
    }

    /// The whole list now, all of it (for finding a window again at commit), as `read`.
    nonisolated static func readAll() -> (windows: [WindowInfo], numbers: [pid_t: Set<CGWindowID>], onscreen: Set<CGWindowID>) {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) else { return ([], [:], []) }
        let array = list as NSArray
        let windows = WindowInfo.parse(array)
        return (windows, WindowInfo.numbersByOwner(array), Set(windows.filter(\.isOnscreen).map(\.number)))
    }

    /// Whether the window server still has the window (on screen or not).
    static func exists(_ id: CGWindowID) -> Bool {
        guard id != 0, let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]] else {
            return false
        }
        return list.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }
    }

    /// Display bounds in the same global coordinates as window bounds.
    static func screenBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.prefix(Int(count)).map(CGDisplayBounds)
    }
}
