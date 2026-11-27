import CoreGraphics
import Foundation

/// The switcher session as a pure state machine: the controller feeds it
/// events with a monotonic timestamp and applies the effects it returns.
///
/// A session has no idle timeout, as the native switcher has none:
/// it lasts while ⌘ reads as held, however long. A ⌘ release Tabber never sees (made in a remote
/// window or through Screen Sharing) is ended by Esc or a click, or by the next tick that reads
/// ⌘ up.
nonisolated struct SwitcherState: Sendable, Equatable {
    /// The session's timings, in seconds: the hold-back and the key repeat.
    struct Timing: Sendable, Equatable {
        /// The hold-back: a ⌘⇥ released before this switches without showing the panel.
        var showDelay: TimeInterval = 0.12
        /// The system's key repeat (`NSEvent.keyRepeatDelay` and `keyRepeatInterval`).
        var repeatDelay: TimeInterval
        var repeatInterval: TimeInterval
    }

    /// Where the session is.
    enum Phase: Sendable, Equatable {
        case idle
        /// Session started; the panel appears at `showAt` unless ⌘ is released first.
        case pending(showAt: TimeInterval)
        case shown
    }

    /// What the controller feeds in.
    enum Event: Sendable, Equatable {
        /// ⌘⇥ or ⌘⇧⇥ with no session running; ignored while one is.
        /// `frontmost` is the item for the app in front (its frontmost window in the all-windows mode).
        case open(items: [SwitcherItemID], frontmost: SwitcherItemID?, backward: Bool)
        case tabDown(backward: Bool)
        /// ⇥ or a held arrow released: its repeat stops.
        case tabUp
        case move(by: Int)
        /// ← or → pressed: one step (wrapping at the ends, as natively), then
        /// repeats while held, like ⇥, stopping at the ends.
        case arrowDown(by: Int)
        case tick(commandDown: Bool)
        case hover(Int)
        /// Scrolling over the shown panel (`ScrollStepper`): `steps` items, positive to the right.
        /// The first step wraps round at an end when `firstWraps` (a gesture's first, like a fresh
        /// arrow press); the rest stop there, like a held arrow's repeats.
        case scroll(steps: Int, firstWraps: Bool)
        case click(Int)
        case quitSelected
        case hideSelected
        /// W: closes the selected window (all-windows mode only).
        case closeSelected
        case appTerminated(pid_t)
        /// An app opened while a session is up. As natively (macOS 27.2), it isn't
        /// added to the session's list: it joins the next ⌘⇥'s, at the end (`MRUList.appendNew`).
        case appLaunched(pid_t)
        /// A listed window has gone from the window server's list (after W).
        case windowClosed(CGWindowID)
        /// The session read again while it's open (`TransientWatch`): its items, in place of the old ones.
        case refresh(items: [SwitcherItemID])
        case cancel
    }

    /// What the controller applies, in order.
    enum Effect: Sendable, Equatable {
        /// Start the session: session keys, timer.
        case begin
        case show(items: [SwitcherItemID], selection: Int)
        case select(Int)
        case reload(items: [SwitcherItemID], selection: Int)
        /// Switch to the item: its app, or that window.
        case activate(SwitcherItemID)
        /// Quitting and hiding act on the item's app.
        case quit(pid_t)
        case hide(pid_t)
        /// Closing acts on the item's window.
        case close(SwitcherItemID)
        /// The one teardown for every way a session ends.
        case end

        /// Whether it acts on another app: held back while the screen is locked.
        var actsOnApp: Bool {
            switch self {
            case .activate, .quit, .hide, .close: true
            default: false
            }
        }
    }

    /// A held ⇥ or arrow: its step, and when it next repeats.
    private struct Repeat: Sendable, Equatable {
        var step: Int
        var next: TimeInterval
    }

    let timing: Timing
    private(set) var phase = Phase.idle
    private(set) var items: [SwitcherItemID] = []
    private(set) var selection = 0
    private var held: Repeat?

    init(timing: Timing) {
        self.timing = timing
    }

    var isActive: Bool { phase != .idle }

    /// Whether a ⇥ or arrow is held (its repeat stepping): the session's tick then stays on the 10 ms
    /// poll, so the repeat pace is exactly as before.
    var isRepeating: Bool { isActive && held != nil }

    var selectedItem: SwitcherItemID? { items.indices.contains(selection) ? items[selection] : nil }

    var selectedPID: pid_t? { selectedItem?.pid }

    mutating func handle(_ event: Event, at now: TimeInterval) -> [Effect] {
        switch event {
        case let .open(items, frontmost, backward):
            guard !isActive, !items.isEmpty else { return [] }
            self.items = items
            // Item 0 is normally the frontmost app, so one ⌘⇥ means "previous app".
            let first = items.first == frontmost ? 1 : 0
            selection = backward ? items.count - 1 : min(first, items.count - 1)
            phase = .pending(showAt: now + timing.showDelay)
            held = Repeat(step: backward ? -1 : 1, next: now + timing.repeatDelay)
            return [.begin]

        case let .tabDown(backward):
            // Always a fresh press: Carbon doesn't repeat hot keys, and a lost
            // release mustn't swallow the presses after it.
            guard isActive else { return [] }
            let step = backward ? -1 : 1
            held = Repeat(step: step, next: now + timing.repeatDelay)
            return move(by: step)

        case .tabUp:
            held = nil
            return []

        case let .move(offset):
            guard isActive else { return [] }
            return move(by: offset)

        case let .arrowDown(offset):
            guard isActive else { return [] }
            held = Repeat(step: offset, next: now + timing.repeatDelay)
            return move(by: offset)

        case let .tick(commandDown):
            guard isActive else { return [] }
            guard commandDown else { return commit() }
            var effects: [Effect] = []
            if case let .pending(showAt) = phase, now >= showAt {
                phase = .shown
                effects.append(.show(items: items, selection: selection))
            }
            if let repeating = held, now >= repeating.next {
                // Paced from the last planned step, not from this tick: the 10 ms ticks
                // would otherwise make every step late and slow the run, where the keyboard's
                // repeats come evenly. After a stall (the plan already past) it restarts the
                // pace from now, so it steps once rather than in a burst.
                let planned = repeating.next + timing.repeatInterval
                held?.next = planned > now ? planned : now + timing.repeatInterval
                // As natively, holding ⇥ stops at either end; only a fresh press wraps round.
                effects += move(by: repeating.step, wrapping: false)
            }
            return effects

        case let .hover(index):
            guard phase == .shown, items.indices.contains(index), index != selection else { return [] }
            selection = index
            return [.select(index)]

        case let .scroll(steps, firstWraps):
            guard phase == .shown, steps != 0 else { return [] }
            let first = steps > 0 ? 1 : -1
            let before = selection
            _ = move(by: first, wrapping: firstWraps)
            _ = move(by: steps - first, wrapping: false)
            return selection == before ? [] : [.select(selection)]

        case let .click(index):
            guard phase == .shown, items.indices.contains(index) else { return [] }
            selection = index
            return commit()

        // Also before the panel shows: a quick ⌘⇥ then H hides the previous app.
        case .quitSelected:
            guard isActive, let pid = selectedPID else { return [] }
            return [.quit(pid)]

        case .hideSelected:
            guard isActive, let pid = selectedPID else { return [] }
            return [.hide(pid)]

        // Per window only: in the per-app mode W does nothing, as natively.
        case .closeSelected:
            guard isActive, let item = selectedItem, item.windowID != nil else { return [] }
            return [.close(item)]

        case let .windowClosed(id):
            guard isActive, let index = items.firstIndex(where: { $0.windowID == id }) else { return [] }
            items.remove(at: index)
            guard !items.isEmpty else { return end() }
            // The selection stays in place: the next item takes the closed one's spot, wrapping.
            if index < selection { selection -= 1 }
            if selection >= items.count { selection = 0 }
            return phase == .shown ? [.reload(items: items, selection: selection)] : []

        case .appLaunched:
            // The list stays as it was read at ⌘⇥, as the native switcher's does.
            return []

        case let .appTerminated(pid):
            // Every item of the app goes: one, or each of its windows.
            guard isActive, items.contains(where: { $0.pid == pid }) else { return [] }
            let removedBefore = items[..<selection].count { $0.pid == pid }
            items.removeAll { $0.pid == pid }
            guard !items.isEmpty else { return end() }
            // Removing the selected item selects the next one, wrapping.
            selection -= removedBefore
            if selection >= items.count { selection = 0 }
            return phase == .shown ? [.reload(items: items, selection: selection)] : []

        case let .refresh(newItems):
            // A read that found nothing to list keeps what's shown: the session ends only by the user.
            guard isActive, !newItems.isEmpty else { return [] }
            selection = Self.selection(after: items, selected: selection, in: newItems)
            items = newItems
            return phase == .shown ? [.reload(items: items, selection: selection)] : []

        case .cancel:
            guard isActive else { return [] }
            return end()
        }
    }

    /// Where the selection goes when `old` (with `selected`) is replaced by `new`: the same item if it's still
    /// there; else its app's first item (a temporary window replaced by the app's real one); else the same place,
    /// kept within the list.
    static func selection(after old: [SwitcherItemID], selected: Int, in new: [SwitcherItemID]) -> Int {
        guard !new.isEmpty else { return 0 }
        guard old.indices.contains(selected) else { return min(max(selected, 0), new.count - 1) }
        let item = old[selected]
        if let same = new.firstIndex(of: item) { return same }
        if let app = new.firstIndex(where: { $0.pid == item.pid }) { return app }
        return min(selected, new.count - 1)
    }

    private mutating func move(by offset: Int, wrapping: Bool = true) -> [Effect] {
        guard !items.isEmpty else { return [] }
        let count = items.count
        let next = wrapping ? ((selection + offset) % count + count) % count
                            : min(max(selection + offset, 0), count - 1)
        guard next != selection else { return [] }
        selection = next
        return phase == .shown ? [.select(next)] : []
    }

    private mutating func commit() -> [Effect] {
        guard let item = selectedItem else { return end() }
        return [.activate(item)] + end()
    }

    private mutating func end() -> [Effect] {
        phase = .idle
        items = []
        selection = 0
        held = nil
        return [.end]
    }
}
