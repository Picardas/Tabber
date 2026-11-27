/// How Windows mode lays out its items: as a row of icons (the default, like Apps mode)
/// or as a vertical list with window titles. The raw values are the stored preference's.
nonisolated enum WindowsLayoutStyle: String, Sendable, CaseIterable {
    /// Horizontal row of app icons, one per window. The default.
    case icons
    /// Vertical list showing each window's icon and title.
    case list

    /// The stored value, or `icons` when it's missing or unknown.
    init(preference: String?) {
        self = preference.flatMap(WindowsLayoutStyle.init(rawValue:)) ?? .icons
    }
}
