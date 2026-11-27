import AppKit
import CoreGraphics
import Dispatch
import Foundation

/// Mouse and VoiceOver over the drawn panel: hover and click pick an item.
/// For VoiceOver it's the Dock's "process switcher list", not focused itself (see
/// `SwitcherPanel.show`): its children are buttons titled with the apps' names (only
/// those in view), the selected one focused and the list's selected child.
/// Flipped to match `SwitcherLayout`.
final class SwitcherItemsView: NSView {
    /// The pointer moved onto the item at this index.
    var onHover: ((Int) -> Void)?
    /// The item at this index was clicked, or pressed with VoiceOver.
    var onClick: ((Int) -> Void)?
    /// A scroll chevron was clicked.
    var onChevronClick: ((SwitcherLayout.ChevronHit) -> Void)?
    /// VoiceOver's cancel action on the list.
    var onCancel: (() -> Void)?
    /// Scrolled with the pointer over the panel: the event's values (`ScrollStepper`).
    var onScroll: ((ScrollStepper.Input) -> Void)?
    /// Delay before speaking the initially shown item's name, to cut short VoiceOver's list reading.
    var announcementDelay: TimeInterval = SwitcherItemsView.showAnnouncementDelay
    /// Hook for accessibility notifications and announcements; defaults to `NSAccessibility.post`.
    var postNotification: (
        _ element: Any,
        _ notification: NSAccessibility.Notification,
        _ userInfo: [NSAccessibility.NotificationUserInfoKey: Any]?
    ) -> Void = { element, notification, userInfo in
        if let userInfo {
            NSAccessibility.post(element: element, notification: notification, userInfo: userInfo)
        } else {
            NSAccessibility.post(element: element, notification: notification)
        }
    }

    private var names: [String] = []
    private var layout = SwitcherLayout(count: 0, available: .zero)
    /// None until the first configure, as after every clear.
    private var selection = -1
    /// Reused across reloads, so VoiceOver keeps its place.
    private var elements: [SwitcherItemElement] = []
    var elementCount: Int { elements.count }
    /// Hover selects only once the mouse has moved from where it was when the
    /// panel appeared under it.
    private var pointerAtShow: NSPoint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func isAccessibilityElement() -> Bool { true }
    override func isAccessibilityEnabled() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        NSAccessibility.Subrole(rawValue: SwitcherAccessibility.subrole)
    }
    override func accessibilityRoleDescription() -> String? { SwitcherAccessibility.roleDescription }
    override func accessibilityOrientation() -> NSAccessibilityOrientation {
        switch SwitcherAccessibility.orientation(for: layout.style) {
        case .horizontal: .horizontal
        case .vertical: .vertical
        }
    }
    // Not focused: see `SwitcherPanel.show`.
    override func isAccessibilityFocused() -> Bool { false }
    override func accessibilitySelectedChildren() -> [Any]? {
        names.indices.contains(selection) ? [elements[selection]] : []
    }
    override func accessibilityVisibleChildren() -> [Any]? { accessibilityChildren() }
    // The Dock's list offers confirm (switch to the selection) and cancel.
    override func accessibilityPerformConfirm() -> Bool {
        guard names.indices.contains(selection), let onClick else { return false }
        onClick(selection)
        return true
    }
    override func accessibilityPerformCancel() -> Bool {
        guard let onCancel else { return false }
        onCancel()
        return true
    }

    // The item under a screen point (VoiceOver's cursor following the pointer), else the list.
    // AppKit calls it on the main thread, though the protocol doesn't say so. Should a client
    // ever reach it from another thread, the list itself is the answer: no trap (a crash would
    // leave ⌘⇥ dead) and no wait on the main thread (which could stall or deadlock).
    nonisolated override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard Thread.isMainThread else { return self }
        // `MainActor.assumeIsolated` returns only Sendable values, and an element (`Any`) isn't one.
        nonisolated(unsafe) var hit: Any?
        MainActor.assumeIsolated { hit = element(atScreenPoint: point) }
        return hit
    }

    private func element(atScreenPoint point: NSPoint) -> Any {
        guard let window else { return self }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        guard let index = layout.index(at: local), names.indices.contains(index) else { return self }
        return elements[index]
    }

    /// Titles an element per item, reusing those it has, and selects one.
    func configure(_ names: [String], selection: Int, layout: SwitcherLayout) {
        self.names = names
        self.layout = layout
        while elements.count < names.count {
            // VoiceOver's press switches to the app, as a click does.
            let index = elements.count
            let element = SwitcherItemElement { [weak self] in self?.onClick?(index) }
            element.setAccessibilityRole(.button)
            element.setAccessibilityParent(self)
            elements.append(element)
        }
        for (index, name) in names.enumerated() {
            elements[index].setAccessibilityTitle(name)
            elements[index].setAccessibilityFocused(false)
        }
        self.selection = -1
        scroll(to: layout)
        select(selection)
    }

    /// Only the items showing are elements, at their current places.
    func scroll(to layout: SwitcherLayout) {
        self.layout = layout
        let visible = layout.visibleRange.clamped(to: 0..<names.count)
        for index in visible {
            let frame = layout.style == .list ? layout.rowFrame(at: index) : layout.iconFrame(at: index)
            elements[index].setAccessibilityFrameInParentSpace(frame)
        }
        setAccessibilityChildren(Array(elements[visible]))
    }

    /// Moves the focused child; call after `scroll(to:)`, so it's among the children.
    func select(_ index: Int) {
        guard names.indices.contains(index) else { return }
        if names.indices.contains(selection) { elements[selection].setAccessibilityFocused(false) }
        selection = index
        elements[index].setAccessibilityFocused(true)
    }

    /// The item's name, or empty if there's none at `index`.
    func name(at index: Int) -> String {
        names.indices.contains(index) ? names[index] : ""
    }

    /// Posts the native switcher's notifications, on the list, and the name to
    /// speak on the app (where VoiceOver takes announcements from background apps).
    func post(_ events: [SwitcherAccessibility.Event]) {
        let isShow = events.contains(.created)
        let delay = announcementDelay
        for event in events {
            let notification: NSAccessibility.Notification
            switch event {
            case .selectedChildrenChanged: notification = .selectedChildrenChanged
            case .created: notification = .created
            case .focusedElementChanged: notification = .focusedUIElementChanged
            case .destroyed: notification = .uiElementDestroyed
            case let .announce(name):
                // On show VoiceOver starts reading the list ("application … selected button
                // (2 of 7)"); the name, a moment later and at high priority, cuts that short,
                // so it says just the name as natively. Steps announce at once.
                if isShow {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.announce(name)
                    }
                } else {
                    announce(name)
                }
                continue
            }
            postNotification(self, notification, nil)
        }
    }

    /// How long after a show the name is announced, to cut short VoiceOver's reading of the list.
    private static let showAnnouncementDelay: TimeInterval = 0.2

    /// Speaks the name, if it's still the selected app's: the panel may have closed or moved on.
    private func announce(_ name: String) {
        guard names.indices.contains(selection), names[selection] == name else { return }
        postNotification(NSApp as Any, .announcementRequested, [
            .announcement: name, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// Hover selects nothing until the pointer leaves where it was at the show.
    func armHover(after pointer: NSPoint) {
        pointerAtShow = pointer
    }

    /// Untitles every element and empties the list once the panel is hidden.
    func clear() {
        names = []
        selection = -1
        elements.forEach {
            $0.setAccessibilityTitle(nil)
            $0.setAccessibilityFocused(false)
        }
        setAccessibilityChildren(nil)
    }

    /// Keeps at most `count` elements, after `clear()`; a later session adds more as it needs them.
    func trim(to count: Int) {
        guard elements.count > count, names.isEmpty else { return }
        elements.removeSubrange(count...)
    }

    override func mouseMoved(with event: NSEvent) {
        if let pointerAtShow {
            guard NSEvent.mouseLocation != pointerAtShow else { return }
            self.pointerAtShow = nil
        }
        if let index = index(of: event) { onHover?(index) }
    }

    // Scroll events go to the window under the pointer, key or not, so the panel gets them without
    // taking focus or activating Tabber, and with no permission. Swallowed: nothing behind scrolls. With
    // the scroll tap on (`ScrollTap`), the tap takes them first, anywhere on screen.
    override func scrollWheel(with event: NSEvent) {
        onScroll?(ScrollStepper.Input(event))
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let chevron = layout.chevronHit(at: point) {
            onChevronClick?(chevron)
            return
        }
        if let index = layout.index(at: point) { onClick?(index) }
    }

    private func index(of event: NSEvent) -> Int? {
        layout.index(at: convert(event.locationInWindow, from: nil))
    }
}
