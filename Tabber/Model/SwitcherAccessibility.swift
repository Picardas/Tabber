import Foundation

/// What the switcher tells VoiceOver, copied from the native one (an accessibility
/// log of the Dock on macOS 27.2): a "process switcher list" of buttons titled with
/// the apps' names, the selected one focused. Tabber's list itself isn't focused.
nonisolated enum SwitcherAccessibility {
    /// Undocumented, but what the Dock's list reports; VoiceOver reads it as a
    /// switcher rather than a dialog. AppKit doesn't describe it, so the role
    /// description is set alongside, in the user's language as the Dock's is.
    static let subrole = "AXProcessSwitcherList"
    /// The list's role description, as VoiceOver says it for the Dock's switcher.
    static var roleDescription: String {
        String(localized: "process switcher list",
               comment: "VoiceOver's name for the switcher's list of apps, as it says it for the Dock's own switcher.")
    }

    /// The accessibility list orientation for a layout style.
    enum Orientation: Equatable, Sendable {
        case horizontal
        case vertical
    }

    /// Orientation reported to VoiceOver for `style`.
    static func orientation(for style: WindowsLayoutStyle) -> Orientation {
        switch style {
        case .icons: .horizontal
        case .list: .vertical
        }
    }

    /// An accessibility notification, or an announcement, for the panel to post.
    enum Event: Equatable, Sendable {
        case selectedChildrenChanged
        case created
        case focusedElementChanged
        case destroyed
        /// Spoken by VoiceOver: the selected app's name.
        case announce(String)
    }

    /// The notifications for a change in what the panel shows, in the Dock's
    /// order: on show, the selection, then the list's creation, then focus; on
    /// each change of the selected app while shown (a step, a hover, a reload
    /// that moves it), the selection; on dismiss, the list going away. A quick
    /// tap that never shows posts nothing.
    ///
    /// Natively VoiceOver says just the selected app's name, on show and at each
    /// step. VoiceOver follows the panel, which takes keyboard focus, but is given
    /// no focused element there; an announcement of the name says the same as
    /// natively, and only when the selected app changes.
    static func events(wasShown: Bool, isShown: Bool, selectionChanged: Bool, selectedName: String = "") -> [Event] {
        let announcement: [Event] = selectedName.isEmpty ? [] : [.announce(selectedName)]
        switch (wasShown, isShown) {
        case (false, true): return [.selectedChildrenChanged, .created, .focusedElementChanged] + announcement
        case (true, true): return selectionChanged ? [.selectedChildrenChanged] + announcement : []
        case (true, false): return [.destroyed]
        case (false, false): return []
        }
    }
}
