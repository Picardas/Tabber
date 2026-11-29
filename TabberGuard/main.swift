import Darwin
import Foundation
import os

// TabberGuard: started by Tabber when it takes ⌘⇥; turns ⌘⇥ (and symbolic hot
// key 27, when armed) back on if Tabber dies without quitting. See
// `ShortcutGuardProtocol`. It reads only its stdin pipe and calls only the
// enable-only hot key function; it has no other code. No version gate, on purpose:
// it only turns hot keys back on, which must still work on a macOS Tabber hasn't
// been checked on. A missing symbol exits before ready (status 2), so Tabber doesn't take ⌘⇥;
// so does a lock another helper still holds after `helperLockWait` (status 3).

private typealias SetEnabled = @convention(c) (UInt32, Bool) -> Int32

private typealias IsEnabled = @convention(c) (UInt32) -> Bool

/// The helper's log, under Tabber's subsystem. A static, so it's made only if a failure is logged.
private enum GuardLog {
    static let log = Logger(category: "TabberGuard")
}

signal(SIGPIPE, SIG_IGN)

// RTLD_DEFAULT: CoreGraphics re-exports them. Resolved, and the window server reached once,
// before saying ready: a helper that couldn't restore mustn't claim to protect ⌘⇥.
private let symbols = UnsafeMutableRawPointer(bitPattern: -2)
guard let setPointer = dlsym(symbols, "CGSSetSymbolicHotKeyEnabled"),
      let isPointer = dlsym(symbols, "CGSIsSymbolicHotKeyEnabled")
else { exit(2) }
private let setEnabled = unsafeBitCast(setPointer, to: SetEnabled.self)
_ = unsafeBitCast(isPointer, to: IsEnabled.self)(ShortcutGuardProtocol.hotKeyIDs[0])

#if DEBUG
private let testLockPath = getenv("TABBER_GUARD_TEST_LOCK").map { String(cString: $0) }
private let isDryRun = getenv("TABBER_GUARD_DRY_RUN").map { String(cString: $0) == "1" } ?? false
#endif

// Held until exit, so a new Tabber waits for this helper's restore before taking ⌘⇥.
// Taken before saying ready, so Tabber never takes ⌘⇥ before the lock is held; the wait is
// bounded, so a helper behind one that never lets go exits instead of waiting forever.
// Finding the path makes Foundation objects (the home folder, the URL, the folder check), and a
// pool is drained only when it ends: this one ends here, rather than holding them until exit.
let lockPath = autoreleasepool { () -> String in
    let lockURL: URL
    #if DEBUG
    if let testLockPath, !testLockPath.isEmpty {
        lockURL = URL(fileURLWithPath: testLockPath)
    } else {
        lockURL = ShortcutGuardProtocol.lockURL
    }
    #else
    lockURL = ShortcutGuardProtocol.lockURL
    #endif
    do {
        try FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
    } catch {
        // Then the lock can't be held, and a new Tabber doesn't wait for this helper's restore.
        let error = error as NSError
        GuardLog.log.error("Creating the lock's folder failed: \(error.domain, privacy: .public) \(error.code, privacy: .public)")
    }
    return lockURL.path
}
switch GuardLock(path: lockPath).hold(timeout: ShortcutGuardProtocol.helperLockWait) {
case .held:
    // Kept open until exit.
    break
case .unavailable:
    GuardLog.log.error("Opening or locking the lock file failed: errno \(errno, privacy: .public)")
case .timedOut:
    GuardLog.log.error("An earlier TabberGuard still holds the lock; exiting without saying ready")
    exit(3)
}

var ready = ShortcutGuardProtocol.ready
_ = write(STDOUT_FILENO, &ready, 1)

// Plain reads on stdin from here; nothing makes an object.
_ = ShortcutGuardProtocol.serve(input: STDIN_FILENO) { windowCycleArmed in
    #if DEBUG
    if isDryRun {
        var outcome: UInt8 = windowCycleArmed ? 0x41 : 0x44
        _ = write(STDOUT_FILENO, &outcome, 1)
        return
    }
    #endif
    for id in ShortcutGuardProtocol.hotKeyIDs { _ = setEnabled(id, true) }
    if windowCycleArmed { _ = setEnabled(ShortcutGuardProtocol.windowCycleHotKeyID, true) }
}
exit(0)
