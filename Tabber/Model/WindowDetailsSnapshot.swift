import CoreGraphics
import Foundation

/// What one Accessibility read found, for the apps it could read in time.
nonisolated struct WindowDetailsSnapshot: Sendable, Equatable, Codable {
    var windows: [pid_t: [AccessibilityWindow]]
    /// The launch date of the app each pid's read was made for, where it's known. A window
    /// ID is accepted only when it matches the session's app (`AXWindowIDCheck`), so a
    /// reused pid can't lend its windows to a new process.
    var launchDates: [pid_t: Date] = [:]
    /// Every window number in this ⌘⇥'s raw window-server list (all layers), by owner pid
    /// (`WindowList`): what the IDs are checked against.
    var windowNumbers: [pid_t: Set<CGWindowID>] = [:]
    /// Learned remote elements re-read for this read (`RemoteWindowScan.quickLimit` per app at most),
    /// for the Titles line.
    var remoteRereads = 0
}
