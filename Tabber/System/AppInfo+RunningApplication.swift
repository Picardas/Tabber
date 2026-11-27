import AppKit

/// The filter's plain copy of a running app, taken on the main thread.
extension AppInfo {
    init(_ app: NSRunningApplication) {
        self.init(pid: app.processIdentifier, isRegular: app.activationPolicy == .regular,
                  isHidden: app.isHidden, isTerminated: app.isTerminated,
                  launchDate: app.launchDate, isFinishedLaunching: app.isFinishedLaunching)
    }
}
