import Darwin
import Foundation

/// The pipe between Tabber and TabberGuard, its helper that gives ⌘⇥ (and symbolic hot
/// key 27, when armed) back to macOS if Tabber dies without quitting (a crash, a force quit).
/// Built into both.
///
/// Tabber starts the helper before it turns the system ⌘⇥ off, holding the write
/// end of the helper's stdin. The helper writes `ready` to its stdout once it's
/// set up. While running, Tabber writes `armWindowCycle` before suspending symbolic
/// hot key 27 and `disarmWindowCycle` once it restores it. On a normal quit Tabber
/// writes `cleanQuit`, and the helper exits. If the pipe closes without it, Tabber
/// died: the helper turns ⌘⇥ (and hot key 27 if armed) back on (enable only, the
/// same call Tabber restores with) and exits.
nonisolated enum ShortcutGuardProtocol {
    /// The helper's byte once it's set up: "r".
    static let ready: UInt8 = 0x72
    /// Tabber's byte on a normal quit, once its own restore has worked: "q".
    static let cleanQuit: UInt8 = 0x71
    /// Tabber's byte before suspending symbolic hot key 27: "s".
    static let armWindowCycle: UInt8 = 0x73
    /// Tabber's byte after restoring symbolic hot key 27: "w".
    static let disarmWindowCycle: UInt8 = 0x77

    /// The system hot keys for ⌘⇥ and ⌘⇧⇥ (`NativeSwitcherLedger.hotKeyIDs`).
    static let hotKeyIDs: [UInt32] = [1, 2]
    /// The system hot key for "Move focus to next window" (`WindowCycleHotKeyLedger.hotKeyID`).
    static let windowCycleHotKeyID: UInt32 = 27

    /// Held (flock) by a helper until it exits, in `~/Library/Application Support/Tabber`,
    /// so a relaunched Tabber waits for the old helper's restore before taking ⌘⇥.
    static let lockFileName = "TabberGuard.lock"

    /// How long a starting helper waits for an earlier one's lock. Less than Tabber's ready wait
    /// (`GuardSupervisor.defaultReadyWait`), so a helper that can't get it exits by itself before
    /// Tabber gives up on it. A restoring helper needs milliseconds, and Tabber has already waited
    /// up to 3 s for it before starting this one.
    static let helperLockWait: Duration = .milliseconds(1500)

    /// `lockFileName` in `~/Library/Application Support/Tabber`.
    static var lockURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/Tabber", isDirectory: true)
            .appendingPathComponent(lockFileName)
    }

    /// What the helper does after each read of its stdin.
    enum Action: Equatable, Sendable {
        case keepWaiting
        case armWindowCycle
        case disarmWindowCycle
        case exit
        case restoreAndExit
    }

    /// What the helper does after `read(stdin, 1 byte)` returned `count`, with
    /// `byte` when one was read and `errno` when it failed.
    static func action(count: Int, byte: UInt8?, errno code: Int32 = 0) -> Action {
        switch count {
        case 1:
            switch byte {
            case cleanQuit: return .exit
            case armWindowCycle: return .armWindowCycle
            case disarmWindowCycle: return .disarmWindowCycle
            default: return .keepWaiting
            }
        case 0: return .restoreAndExit                 // EOF: Tabber is gone
        default: return code == EINTR ? .keepWaiting : .restoreAndExit
        }
    }
}
