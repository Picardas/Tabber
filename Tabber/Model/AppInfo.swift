import Foundation

/// What the filter needs to know about a running app.
nonisolated struct AppInfo: Sendable, Equatable, Codable {
    var pid: pid_t
    /// `activationPolicy == .regular`: has a Dock icon and can be switched to.
    var isRegular: Bool = true
    var isHidden: Bool = false
    var isTerminated: Bool = false
    var launchDate: Date? = nil
    var isFinishedLaunching: Bool = true
}
