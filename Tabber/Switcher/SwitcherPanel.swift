import AppKit
import CoreGraphics
import Dispatch
import Foundation
import QuartzCore

/// Screen geometry and backing scale for `SwitcherPanel`, injectable for live tests.
struct DisplayTarget: Equatable, Sendable {
    var frame: NSRect
    var topInset: CGFloat = 0
    var backingScaleFactor: CGFloat = 2
}

/// The switcher's window: key without activating Tabber, shown above
/// everything on every desktop. Created once and reused.
final class SwitcherPanel: NSPanel {
    /// Public glass, only when the Dock's glass can't be rebuilt.
    let fallbackGlass: FallbackGlass?
    let renderView: SwitcherRenderView
    let itemsView = SwitcherItemsView()
    private var layout = SwitcherLayout(count: 0, available: .zero)
    var currentLayout: SwitcherLayout { layout }
    private var ids: [SwitcherItemID] = []
    /// The item selected while shown and where, so VoiceOver hears a name only when
    /// the item changes, and of a move when its place does.
    private var selectedID: SwitcherItemID?
    private var selectedIndex: Int?
    /// Kept for the session, so a reload doesn't jump to the pointer's new screen.
    private var sessionScreen: NSScreen?
    private let displayProvider: ((NSPoint) -> DisplayTarget?)?
    private var sessionTarget: DisplayTarget?
    /// The accessibility display settings this panel's glass was made for.
    let displayOptions: DisplayOptions
    /// Icon layers and VoiceOver elements kept between sessions; beyond this a dismiss
    /// drops the rest (a session with more than 64 items makes them again).
    private static let keptItems = 64
    /// The commit's fade-out curve (`DismissFade` has its duration and whether Esc fades), fitted
    /// to native's fade frame by frame: RMS error about 0.004 against 0.026 for linear.
    static let fadeCurve = CAMediaTimingFunction(controlPoints: 0.35, 0.3, 0.55, 0.95)
    private static let fadeTiming = TimingCurve(fadeCurve)
    /// How long past its end a fade waits for its last frame before hiding the panel anyway
    /// (the display link stops if the display sleeps).
    private static let fadeBackstop: Duration = .milliseconds(250)
    /// The fade under way, if any (`dismiss(fading:)`), and the display link stepping it.
    private var fade = DismissFade()
    private var fadeLink: CADisplayLink?
    private var fadeStart: CFTimeInterval = 0
    /// When the fade began, on the events' clock (`NSEvent.timestamp`, seconds since startup).
    private var fadeBegan: TimeInterval = 0
    /// Tiny transparent non-accessible panel used to give up key without ordering this panel off screen.
    private var keyReleasePanel: KeyReleasePanel?

    /// A fade has hidden the panel with no session following: it ran its course, or a key cut it
    /// short (not called when a new ⌘⇥ or the panel closing cuts it).
    var onFadeEnd: (() -> Void)?
    /// A modifier key changed while the panel is key (after `cutFade`), so a ⌘ release commits at
    /// once. The event's own flags aren't passed: the session reads the combined state.
    var onModifiersChanged: (() -> Void)?
    /// The panel became key (true) or stopped being key (false).
    var onKeyChanged: ((Bool) -> Void)?

    /// Whether the panel is fading out after a commit: dismissed, though still on screen.
    var isFading: Bool { fade.isRunning }

    /// The pointer moved onto the item at this index (once it has moved since the show).
    var onHover: ((Int) -> Void)? {
        get { itemsView.onHover }
        set { itemsView.onHover = newValue }
    }

    /// The item at this index was clicked, or pressed with VoiceOver.
    var onClick: ((Int) -> Void)? {
        get { itemsView.onClick }
        set { itemsView.onClick = newValue }
    }

    /// Scrolled with the pointer over the panel (`SwitcherItemsView.scrollWheel`).
    var onScroll: ((ScrollStepper.Input) -> Void)? {
        get { itemsView.onScroll }
        set { itemsView.onScroll = newValue }
    }

    /// VoiceOver's cancel action on the list, as on the Dock's.
    var onCancel: (() -> Void)? {
        get { itemsView.onCancel }
        set { itemsView.onCancel = newValue }
    }

    /// How far the window reaches past the panel on every side.
    static let margin = SwitcherMaterial.maximumBackdropMargin

    init(
        displayOptions: DisplayOptions,
        defaults: UserDefaults = .standard,
        useDockGlass: Bool? = nil,
        displayProvider: ((NSPoint) -> DisplayTarget?)? = nil
    ) {
        self.displayOptions = displayOptions
        self.displayProvider = displayProvider
        let glass: DockGlass? = switch useDockGlass {
        case false: nil
        case true, nil: DockGlass.make(options: displayOptions, defaults: defaults)
        }
        renderView = SwitcherRenderView(glass: glass, options: displayOptions)
        fallbackGlass = glass == nil ? FallbackGlass(options: displayOptions) : nil
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                   defer: true)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient,
                              .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        // The native switcher's glass has no window shadow around it.
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none

        // Sized in show(): the panel sits `margin` inside the window.
        let content = NSView()
        for view in [fallbackGlass, renderView, itemsView].compactMap({ $0 }) {
            content.addSubview(view)
        }
        contentView = content
        itemsView.onChevronClick = { [weak self] in self?.chevronClicked($0) }
    }

    // The Dock's list has no window around it in the accessibility tree; a
    // window here makes VoiceOver say "has new window" (and, as a borderless
    // non-activating panel, "system dialog"). The list is the app's element.
    override func isAccessibilityElement() -> Bool { false }

    /// Shows the panel on the screen with the mouse pointer, or refreshes it in place.
    func show(_ items: [SwitcherItem], selection: Int, style: WindowsLayoutStyle = .icons) {
        // A fade still under way ends first, so this is a fresh show (the controller cuts it at ⌘⇥).
        cutFade()
        let pointer = NSEvent.mouseLocation
        let target: DisplayTarget
        if let displayProvider {
            if sessionTarget == nil {
                sessionTarget = displayProvider(pointer)
            }
            guard let resolved = sessionTarget else { return }
            target = resolved
        } else {
            let screens = NSScreen.screens
            if sessionScreen.map({ !screens.contains($0) }) ?? true {
                sessionScreen = ScreenChoice.index(of: pointer, in: screens.map(\.frame)).map { screens[$0] }
                    ?? NSScreen.main
            }
            guard let screen = sessionScreen else { return }
            target = DisplayTarget(frame: screen.frame,
                                   topInset: screen.safeAreaInsets.top,
                                   backingScaleFactor: screen.backingScaleFactor)
        }
        // The whole display, as natively: the panel floats above the menu bar and Dock.
        let available = PanelPlacement.availableSize(screenFrame: target.frame,
                                                     topInset: target.topInset)
        var layout = SwitcherLayout(count: items.count, available: available, style: style)
        let newIDs = items.map(\.id)
        // A reload keeps the same item first in view, as far as it can.
        let previous = (isVisible && self.layout.style == style) ? (self.layout, ids) : nil
        layout.place(after: previous, ids: newIDs, selection: selection)
        self.layout = layout
        ids = newIDs
        fallbackGlass?.cornerRadius = layout.panelCornerRadius
        // The window reaches `margin` past the panel, as the Dock's full-screen one
        // does: its rim and Show borders' outline draw just outside the panel, and
        // the glass samples what's behind out to there. Nothing else is drawn in the
        // margin, so clicks there fall through to what's below.
        let margin = Self.margin
        let panelFrame = PanelPlacement.frame(for: layout.size, centeredIn: target.frame)
        setFrame(panelFrame.insetBy(dx: -margin, dy: -margin), display: false)
        let panelRect = NSRect(origin: NSPoint(x: margin, y: margin), size: layout.size)
        for view in contentView?.subviews ?? [] where view.frame != panelRect { view.frame = panelRect }
        // Laid out once the window is on its screen, so alignment uses that screen's scale.
        renderView.configure(items, selection: selection, layout: layout, scale: target.backingScaleFactor)
        itemsView.configure(items.map(\.name), selection: selection, layout: layout)
        displayIfNeeded()
        let wasShown = isVisible
        if !wasShown {
            itemsView.armHover(after: pointer)
            orderFrontRegardless()
            // Take key focus without activating Tabber so VoiceOver tracks the panel while the active
            // app stays undimmed; leave focused UI element nil so the announcement reads just the name.
            makeKey()
        }
        renderView.didShow()
        let shownID = newIDs.indices.contains(selection) ? newIDs[selection] : nil
        postSelection(wasShown: wasShown, index: selection, id: shownID)
    }

    /// Moves the selection while shown, scrolling the viewport if the item is out of view.
    func select(_ index: Int) {
        let before = layout
        layout.scroll(toShow: index)
        if layout != before {
            renderView.scroll(to: layout, selecting: index)
            itemsView.scroll(to: layout)
        } else {
            renderView.select(index)
        }
        itemsView.select(index)
        postSelection(wasShown: true, index: index, id: ids.indices.contains(index) ? ids[index] : nil)
    }

    // The selection moved if the item or its place did; the name is spoken only for a new item.
    private func postSelection(wasShown: Bool, index: Int, id: SwitcherItemID?) {
        let newApp = !wasShown || id != selectedID
        let moved = newApp || index != selectedIndex
        selectedID = id
        selectedIndex = index
        let name = newApp ? itemsView.name(at: index) : ""
        itemsView.post(SwitcherAccessibility.events(wasShown: wasShown, isShown: true, selectionChanged: moved,
                                                    selectedName: name))
    }

    // Key without activating Tabber (a non-activating panel), so VoiceOver follows it.
    // Never again while it fades out: it's dismissed.
    override var canBecomeKey: Bool { !fade.isRunning }

    // Swallow unhandled keys while key; during a dismiss fade (`giveUpKey` already ran), any key
    // stamped at or after `fadeBegan` cuts the fade immediately without leaking a beep.
    override func keyDown(with event: NSEvent) {
        cutFade(forKeyAt: event.timestamp)
    }

    override func keyUp(with event: NSEvent) {
        cutFade(forKeyAt: event.timestamp)
        super.keyUp(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        cutFade(forKeyAt: event.timestamp)
        super.flagsChanged(with: event)
        onModifiersChanged?()
    }

    override func becomeKey() {
        super.becomeKey()
        onKeyChanged?(true)
    }

    override func resignKey() {
        super.resignKey()
        onKeyChanged?(false)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        !cutFade(forKeyAt: event.timestamp)
    }

    /// A key reached the panel: if it fades and the key came after the fade began, the fade
    /// ends now. Whether it did, so the key isn't swallowed.
    @discardableResult
    private func cutFade(forKeyAt timestamp: TimeInterval) -> Bool {
        guard fade.isRunning, timestamp >= fadeBegan else { return false }
        cutFade()
        // After this event is handled, as what waited for the fade may close the panel.
        DispatchQueue.main.async { [weak self] in self?.onFadeEnd?() }
        return true
    }

    /// At a fade's start: the panel stops being key without leaving the screen, so the keys
    /// typed while it fades reach the app in front rather than the panel. `canBecomeKey` is
    /// already false; a lazy 1×1 transparent non-accessible panel briefly takes key and
    /// immediately orders out, returning key to the active app's window with zero 1-frame blink.
    private func giveUpKey() {
        guard isKeyWindow else { return }
        let helper = keyReleasePanel ?? {
            let panel = KeyReleasePanel()
            keyReleasePanel = panel
            return panel
        }()
        helper.orderFrontRegardless()
        helper.makeKey()
        helper.orderOut(nil)
    }

    /// Hides the panel and forgets the session, keeping the layers for the next one.
    /// With `fading` (a commit, as natively) the window fades out over `DismissFade.total`
    /// before it's ordered out; VoiceOver's elements, the keyboard and the mouse are done with
    /// at once, so nothing is announced, focused, typed into, hovered or clicked during the fade,
    /// and a dismiss while it fades leaves it to finish. Reduce Motion doesn't change it: native
    /// fades either way.
    func dismiss(fading: Bool = false) {
        guard !fade.isRunning else { return }
        if isVisible {
            itemsView.post(SwitcherAccessibility.events(wasShown: true, isShown: false,
                                                        selectionChanged: false))
        }
        itemsView.clear()
        NSApp.setAccessibilityApplicationFocusedUIElement(nil)
        guard fading, isVisible else { return finishDismiss() }
        // Hidden, the items view leaves VoiceOver's tree and takes no hover or click; it draws
        // nothing itself. The window's `ignoresMouseEvents` is left alone: once set, AppKit
        // can't go back to letting clicks through the transparent margin (`show`).
        itemsView.isHidden = true
        let generation = fade.start()
        fadeStart = CACurrentMediaTime()
        fadeBegan = ProcessInfo.processInfo.systemUptime
        giveUpKey()
        let link = displayLink(target: self, selector: #selector(stepFade(_:)))
        link.add(to: .main, forMode: .common)
        fadeLink = link
        DispatchQueue.main.asyncAfter(deadline: .now() + (DismissFade.total + Self.fadeBackstop).dispatchInterval) {
            [weak self] in self?.endFade(generation)
        }
    }

    /// Ends a fade under way at once (a new ⌘⇥, memory pressure, the panel closing): the
    /// panel is hidden now, as it was without a fade, and its fade never acts later.
    func cutFade() {
        guard fade.cut() else { return }
        stopFadeLink()
        finishDismiss()
    }

    override func close() {
        cutFade()
        keyReleasePanel?.close()
        keyReleasePanel = nil
        super.close()
    }

    // Each frame of the fade: the window's opacity (the window server composites it) for when
    // the frame shows, until the fade has run its course.
    @objc private func stepFade(_ link: CADisplayLink) {
        let elapsed = Duration.seconds(link.targetTimestamp - fadeStart)
        guard elapsed < DismissFade.total else { return endFade(fade.generation) }
        alphaValue = DismissFade.alpha(after: elapsed, curve: Self.fadeTiming)
    }

    /// The fade of `generation` is over: hides the panel if it's still the fade under way.
    private func endFade(_ generation: Int) {
        guard fade.finish(generation) else { return }
        stopFadeLink()
        finishDismiss()
        onFadeEnd?()
    }

    private func stopFadeLink() {
        fadeLink?.invalidate()
        fadeLink = nil
    }

    /// The rest of a dismiss, once the panel is to go: out of view, back to full opacity
    /// for the next show, and the session forgotten.
    private func finishDismiss() {
        orderOut(nil)
        alphaValue = 1
        itemsView.isHidden = false
        renderView.clear()
        trimItems()
        ids = []
        selectedID = nil
        selectedIndex = nil
        sessionScreen = nil
        sessionTarget = nil
    }

    /// Under memory pressure, while hidden: gives back what a session with many items
    /// left behind (layers and VoiceOver elements beyond `keptItems`) and the cached icon
    /// drawings. Nothing while the panel shows; the next session draws afresh.
    func trimResources() {
        guard !isVisible else { return }
        trimItems()
        renderView.dropIconCache()
    }

    /// An app quit: its cached icon drawings go.
    func forgetIcons(pid: pid_t) {
        renderView.forgetIcons(pid: pid)
    }

    private func trimItems() {
        renderView.trim(to: Self.keptItems)
        itemsView.trim(to: Self.keptItems)
    }

    /// Scrolls backward (`.left`, or up in `.list` mode) or forward (`.right`, or down in `.list` mode).
    private func chevronClicked(_ chevron: SwitcherLayout.ChevronHit) {
        let target: Int
        switch chevron {
        case .left:
            guard layout.canScrollBackward else { return }
            target = max(0, layout.firstVisible - 1)
        case .right:
            guard layout.canScrollForward else { return }
            target = min(ids.count - 1, layout.visibleRange.upperBound)
        }
        guard ids.indices.contains(target) else { return }
        onHover?(target)
    }
}

/// 1×1 transparent non-accessible panel that briefly takes key from `SwitcherPanel` during a
/// dismiss fade and orders out at once, transferring key back to the active app without blinking
/// the main panel.
private final class KeyReleasePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: true)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .transient,
                              .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override func isAccessibilityElement() -> Bool { false }
}
