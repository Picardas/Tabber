import CoreGraphics
import Foundation

/// One switcher item: an app, or (in the all-windows mode) one of its windows.
nonisolated enum SwitcherItemID: Hashable, Sendable, CustomStringConvertible {
    case app(pid_t)
    case window(pid_t, CGWindowID)

    /// The app's process: what quitting and hiding act on.
    var pid: pid_t {
        switch self {
        case let .app(pid), let .window(pid, _): pid
        }
    }

    var windowID: CGWindowID? {
        if case let .window(_, id) = self { id } else { nil }
    }

    var description: String {
        switch self {
        case let .app(pid): "app \(pid)"
        case let .window(pid, id): "window \(id) of \(pid)"
        }
    }
}
