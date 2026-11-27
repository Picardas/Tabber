
/// When switching to an app brings back its lone minimized window. (A hidden
/// app is always shown, as natively.) The raw values are the stored preference's.
nonisolated enum RestoreMode: String, Sendable, CaseIterable {
    case always
    /// Only with ⌥ held when the switch is made, as the native switcher does. The default.
    case withOption

    /// The stored value, or `withOption` when it's missing or unknown.
    init(preference: String?) {
        self = preference.flatMap(RestoreMode.init(rawValue:)) ?? .withOption
    }
}
