/// *Open at login*: Tabber's login item as `SMAppService.mainApp` reports it. Only Tabber
/// can ask (the service is the app's own), so Settings gets it in `SettingsState`.
nonisolated enum LoginItemStatus: String, Codable, CaseIterable, Sendable {
    case notRegistered
    case enabled
    /// Registered, but waiting for the user's approval in System Settings' Login Items.
    case requiresApproval
    case notFound
}
