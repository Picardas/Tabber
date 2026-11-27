import AppKit

/// One app or window as the panel shows it: its icon and name.
struct SwitcherItem {
    /// The app or window, so a reload can keep the same items in view.
    var id: SwitcherItemID
    /// The app's icon (Calendar's live one where it's ready); nil draws nothing.
    var icon: NSImage?
    /// The app launch the icon is cached for across sessions (`IconCache`); nil isn't cached.
    var iconKey: IconCache<Any>.Key?
    /// The name under the icon, and VoiceOver's title for the item.
    var name: String
    /// Optional secondary label (e.g. the app's name under a window title in list mode).
    var subtitle: String? = nil
    /// The window's state for dimming and badge cues; nil for apps or when unknown.
    var state: WindowState? = nil
}
