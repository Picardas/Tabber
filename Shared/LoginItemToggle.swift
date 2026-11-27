/// *Open at login*: the toggle shows a registration waiting for approval as on (so
/// it can be withdrawn), and it can be turned on only from an Applications folder, where macOS
/// opens login items from.
nonisolated enum LoginItemToggle {
    /// On for a registered login item, approved or waiting for approval.
    static func isOn(_ status: LoginItemStatus) -> Bool {
        status == .enabled || status == .requiresApproval
    }

    /// Whether the toggle can be used: always to turn it off, and to turn it on only from an
    /// Applications folder.
    static func isEnabled(_ status: LoginItemStatus, inApplicationsFolder: Bool) -> Bool {
        isOn(status) || inApplicationsFolder
    }

    /// What a change of the toggle does.
    enum Action: Equatable, Sendable {
        case register, unregister
        /// Turning it on outside an Applications folder: nothing is registered.
        case refuse
    }

    static func action(turningOn: Bool, inApplicationsFolder: Bool) -> Action {
        guard turningOn else { return .unregister }
        return inApplicationsFolder ? .register : .refuse
    }

    /// Whether `path` (the app's, symlinks resolved) is in `/Applications` or `home`'s Applications
    /// folder (`home` is the account's real home directory from `getpwuid`).
    static func isInApplicationsFolder(path: String, home: String?) -> Bool {
        var folders = ["/Applications/"]
        if let home { folders.append((home.hasSuffix("/") ? home : home + "/") + "Applications/") }
        return folders.contains { path.hasPrefix($0) }
    }
}
