import AppKit
import ApplicationServices
import CoreFoundation
import CoreGraphics
import Dispatch
import Foundation
import os
import Synchronization

/// Takes scroll events anywhere on screen while the switcher's panel shows, as the native switcher does
/// (it moves its selection with the pointer anywhere, and the window under the pointer doesn't scroll).
///
/// An active event tap (`CGEvent.tapCreate`, `.defaultTap`) for scroll-wheel events only, made lazily at
/// the first session that shows the panel, on its own thread's run loop so a busy main thread never holds
/// the system's scrolling up, and enabled only from the panel's show to the session's end
/// (`SessionRunner`). Each event goes to `onScroll` on the main thread and is swallowed. An active tap
/// needs Accessibility: without it, with the kill switch `switcher.disableScrollTap`, or if the tap can't
/// be made, there's none, and only scrolls over the panel move the selection (`SwitcherItemsView`).
/// The system turns off a tap whose callback is too slow; it's turned back on only while still wanted.
final class ScrollTap {
    nonisolated fileprivate static let log = Logger(category: "ScrollTap")

    /// A scroll taken, on the main thread.
    var onScroll: ((ScrollStepper.Input) -> Void)?

    private let store: any KeyValueStore
    private let isTrusted: () -> Bool
    private var shared: ScrollTapShared?
    /// Set once making the tap failed this launch: not tried again until the permission changes.
    private var failedWhileTrusted = false
    /// The tap's state as last logged by `enable`: logged again only when it changes.
    private var loggedState: (valid: Bool, on: Bool)?

    init(store: any KeyValueStore = UserDefaults.standard,
         isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() }) {
        self.store = store
        self.isTrusted = isTrusted
    }

    /// Whether the kill switch `switcher.disableScrollTap` is enabled in `store`.
    static func isDisabled(store: any KeyValueStore = UserDefaults.standard) -> Bool {
        store.storedBool(forKey: PrefKey.disableScrollTap)
    }

    /// The panel shows: takes scrolls anywhere, if allowed. Returns whether it does.
    @discardableResult
    func enable(store: (any KeyValueStore)? = nil) -> Bool {
        guard !Self.isDisabled(store: store ?? self.store) else {
            tearDown()
            return false
        }
        guard isTrusted() else {
            // Once granted again, a tap that couldn't be made (or was revoked) is tried again.
            failedWhileTrusted = false
            tearDown()
            return false
        }
        if let existing = shared, existing.isTripped || !existing.isPortValid {
            tearDown()
        }
        var createdHere = false
        if shared == nil, !failedWhileTrusted {
            shared = makeTap()
            createdHere = true
        }
        guard let current = shared, let port = current.tapPort else { return false }
        current.setWanted(true)
        logState(of: port)
        // If Accessibility was revoked and re-granted between sessions, the old port may fail
        // to re-enable even if it appeared valid: tear it down and recreate once.
        if !CFMachPortIsValid(port) || !CGEvent.tapIsEnabled(tap: port) {
            tearDown()
            guard !createdHere, !failedWhileTrusted,
                  let fresh = makeTap(), let freshPort = fresh.tapPort
            else { return false }
            shared = fresh
            fresh.setWanted(true)
            logState(of: freshPort)
            return CFMachPortIsValid(freshPort) && CGEvent.tapIsEnabled(tap: freshPort)
        }
        return true
    }

    /// "Scroll tap: enabled (valid=…, on=…)", once per change: whether the tap's port is still valid and the
    /// system has it on after `enable`. A tap that stops working after Accessibility was revoked and granted
    /// again shows here as `valid=false` or `on=false`.
    private func logState(of port: CFMachPort) {
        let state = (valid: CFMachPortIsValid(port), on: CGEvent.tapIsEnabled(tap: port))
        guard loggedState.map({ $0 != state }) ?? true else { return }
        loggedState = state
        Self.log.info("Scroll tap: enabled (valid=\(state.valid, privacy: .public), on=\(state.on, privacy: .public))")
    }

    /// The session ended: scrolls go where they would.
    func disable() {
        guard let shared else { return }
        if shared.isTripped {
            tearDown()
            return
        }
        shared.setWanted(false)
    }

    /// Invalidates the tap port and stops its run loop so a fresh tap can be made later.
    func tearDown() {
        loggedState = nil
        guard let current = shared else { return }
        shared = nil
        current.stop()
    }

    /// The tap, on a thread of its own, disabled until `enable`; nil (logged) if it can't be made.
    private func makeTap() -> ScrollTapShared? {
        let shared = ScrollTapShared(
            deliver: { [weak self] input in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.onScroll?(input) } }
            },
            onTrip: { [weak self] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.shared?.isTripped == true else { return }
                        self.shared = nil
                        self.loggedState = nil
                    }
                }
            }
        )
        let info = Unmanaged.passRetained(shared).toOpaque()
        let mask = CGEventMask(1) << CGEventMask(CGEventType.scrollWheel.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: scrollTapCallback, userInfo: info)
        else {
            Unmanaged<ScrollTapShared>.fromOpaque(info).release()
            failedWhileTrusted = true
            Self.log.error("Scroll tap: couldn't be made; only scrolls over the panel move the selection")
            return nil
        }
        CGEvent.tapEnable(tap: port, enable: false)
        // Set before the tap's thread starts (and never again), so its callback always sees it.
        shared.tapPort = port
        let source = RunLoopSourceBox(CFMachPortCreateRunLoopSource(nil, port, 0))
        let infoBox = RawPointerBox(info)
        let thread = Thread {
            let runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(runLoop, source.source, .commonModes)
            if let runLoop, shared.attachRunLoop(runLoop) {
                CFRunLoopRun()
            }
            if let port = shared.tapPort { CFMachPortInvalidate(port) }
            if let runLoop, let src = source.source { CFRunLoopRemoveSource(runLoop, src, .commonModes) }
            // Release only after CFRunLoopRun has exited and the port is invalidated.
            Unmanaged<ScrollTapShared>.fromOpaque(infoBox.pointer).release()
        }
        thread.name = "com.picardas.Tabber.ScrollTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        Self.log.notice("Scroll tap: made (scrolls anywhere move the selection while the switcher shows)")
        return shared
    }
}

/// What the tap thread's callback reads: whether events are wanted, the tap to turn back on,
/// its run loop, circuit breaker, and where events go.
/// Unchecked: `tapPort` is set once, on the main thread, before the tap's thread starts, and only read
/// after; `wanted` is atomic; `state` is protected by `Mutex`.
nonisolated final class ScrollTapShared: @unchecked Sendable {
    private struct State {
        var runLoop: RunLoopBox?
        var wanted = false
        var stopped = false
        var tripped = false
        var breaker = ScrollTapDecision.Breaker()
    }

    private let wanted = Atomic<Bool>(false)
    private let state = Mutex(State())
    var tapPort: CFMachPort?
    private let deliver: @Sendable (ScrollStepper.Input) -> Void
    private let onTrip: @Sendable () -> Void

    init(deliver: @escaping @Sendable (ScrollStepper.Input) -> Void,
         onTrip: @escaping @Sendable () -> Void) {
        self.deliver = deliver
        self.onTrip = onTrip
    }

    var isWanted: Bool { wanted.load(ordering: .sequentiallyConsistent) }
    func setWanted(_ value: Bool) {
        state.withLock { state in
            guard !state.stopped else {
                state.wanted = false
                wanted.store(false, ordering: .sequentiallyConsistent)
                return
            }
            state.wanted = value
            wanted.store(value, ordering: .sequentiallyConsistent)
            if let port = tapPort {
                CGEvent.tapEnable(tap: port, enable: value)
            }
        }
    }
    var isTripped: Bool { state.withLock { $0.tripped } }
    var isPortValid: Bool { tapPort.map(CFMachPortIsValid) ?? false }
    func send(_ input: ScrollStepper.Input) { deliver(input) }

    func decide(_ kind: ScrollTapDecision.Event, commandDown: () -> Bool) -> ScrollTapDecision {
        if kind != .tapDisabled {
            return ScrollTapDecision.decide(kind, wanted: isWanted, commandDown: commandDown)
        }
        return state.withLock { state in
            guard !state.stopped else { return .pass }
            let decision = ScrollTapDecision.decide(kind, wanted: state.wanted, breaker: &state.breaker,
                                                    commandDown: commandDown)
            if decision == .reenable, let port = tapPort {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return decision
        }
    }

    func attachRunLoop(_ runLoop: CFRunLoop) -> Bool {
        let box = RunLoopBox(runLoop)
        return state.withLock { state in
            guard !state.stopped else { return false }
            state.runLoop = box
            return true
        }
    }

    func stop(tripped: Bool = false) {
        let (shouldStop, box, shouldNotifyTrip) = state.withLock { state -> (Bool, RunLoopBox?, Bool) in
            let wasTripped = state.tripped
            if tripped { state.tripped = true }
            let notify = tripped && !wasTripped
            state.wanted = false
            wanted.store(false, ordering: .sequentiallyConsistent)
            guard !state.stopped else { return (false, nil, notify) }
            state.stopped = true
            if let port = tapPort {
                CGEvent.tapEnable(tap: port, enable: false)
            }
            let box = state.runLoop
            state.runLoop = nil
            return (true, box, notify)
        }
        if shouldStop, let port = tapPort {
            CFMachPortInvalidate(port)
        }
        if let rl = box?.runLoop {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) {
                CFRunLoopStop(rl)
            }
            CFRunLoopStop(rl)
            CFRunLoopWakeUp(rl)
        }
        if shouldNotifyTrip {
            onTrip()
        }
    }

    /// Processes a tap event and returns `nil` when swallowed or an unretained `event` when passed through.
    func handle(type: CGEventType, event: CGEvent, commandDown: () -> Bool) -> Unmanaged<CGEvent>? {
        let kind: ScrollTapDecision.Event = switch type {
        case .scrollWheel: .scroll
        case .tapDisabledByTimeout, .tapDisabledByUserInput: .tapDisabled
        default: .other
        }
        let decision = decide(kind, commandDown: commandDown)
        switch decision {
        case .reenable:
            return Unmanaged.passUnretained(event)
        case .trip:
            ScrollTap.log.error("Scroll tap: disabled repeatedly; tearing down")
            stop(tripped: true)
            return Unmanaged.passUnretained(event)
        case .swallow:
            return autoreleasepool {
                guard let ns = NSEvent(cgEvent: event) else { return Unmanaged.passUnretained(event) }
                send(ScrollStepper.Input(ns))
                return nil
            }
        case .pass:
            return Unmanaged.passUnretained(event)
        }
    }
}

/// The tap's run-loop source, handed to its thread once. Unchecked: only that thread uses it after.
private nonisolated final class RunLoopSourceBox: @unchecked Sendable {
    let source: CFRunLoopSource?
    init(_ source: CFRunLoopSource?) { self.source = source }
}

/// The tap's run loop, stored until `stop()` stops it.
private nonisolated struct RunLoopBox: @unchecked Sendable {
    let runLoop: CFRunLoop
    init(_ runLoop: CFRunLoop) { self.runLoop = runLoop }
}

/// Retained `userInfo` pointer passed to the tap thread so it is released only after `CFRunLoopRun` exits.
private nonisolated struct RawPointerBox: @unchecked Sendable {
    let pointer: UnsafeMutableRawPointer
    init(_ pointer: UnsafeMutableRawPointer) { self.pointer = pointer }
}

/// The tap's callback, on its thread (`ScrollTapDecision`): a scroll while wanted and with ⌘ down goes to
/// the main thread and is swallowed; anything else passes. ⌘ is read from the combined session state, as
/// the session reads it, so the two can't disagree. A tap the system turned off (too slow, or user input)
/// is turned back on only while wanted, until the breaker trips and tears the tap down.
private nonisolated func scrollTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                               info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    let shared = Unmanaged<ScrollTapShared>.fromOpaque(info).takeUnretainedValue()
    return shared.handle(type: type, event: event) {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
    }
}
