import CoreGraphics
import Foundation
import Testing
@testable import Tabber

// Fixtures, fakes and helpers shared by more than one test file.

// MARK: - Fixtures

/// The reference display size used in layout and snapshot tests (1470×923).
nonisolated let air = CGSize(width: 1470, height: 923)

/// A 400×300 pt window frame at `x`, for tests that match windows by frame.
func windowFrame(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 100, width: 400, height: 300) }

/// A window of app `pid` in `state`, on screen only when visible.
func classified(_ number: CGWindowID, pid: pid_t, _ state: WindowState, x: CGFloat = 100) -> ClassifiedWindow {
    ClassifiedWindow(window: WindowInfo(ownerPID: pid, bounds: windowFrame(x), isOnscreen: state == .visible,
                                        number: number),
                     state: state)
}

// MARK: - Helpers

extension VisibilityPolicy {
    /// Minimized, hidden and other desktops all on or all off: the cases the
    /// tests written for the original single setting still cover.
    static func all(_ on: Bool) -> VisibilityPolicy {
        VisibilityPolicy(showMinimized: on, showHidden: on, allDesktops: on)
    }
}

/// A fixed pseudo-random sequence, so a failing seed reproduces.
struct Generator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }

    mutating func next(_ bound: Int) -> Int {
        Int((next() >> 33) % UInt64(bound))
    }

    mutating func chance(_ outOf: Int) -> Bool { next(outOf) == 0 }
}

extension SwitcherState.Timing {
    /// The timing most state tests use: a 0.12 s show delay, then repeats after 0.5 s every 0.1 s.
    static let test = SwitcherState.Timing(showDelay: 0.12, repeatDelay: 0.5, repeatInterval: 0.1)
}

/// Lets state tests write an app item as its pid: `[1, 2, 3]`, `.activate(2)`. In Xcode the app is
/// another module, so the conformance is marked retroactive; the Swift package harness builds both
/// into one package, where `@retroactive` is an error.
#if SWIFT_PACKAGE
extension SwitcherItemID: ExpressibleByIntegerLiteral {
    public init(integerLiteral pid: Int32) { self = .app(pid) }
}
#else
extension SwitcherItemID: @retroactive ExpressibleByIntegerLiteral {
    public init(integerLiteral pid: Int32) { self = .app(pid) }
}
#endif

/// A throwaway defaults suite for one test, named by the absolute path of a plist in a folder of its
/// own in the temporary directory, never in Library/Preferences: cfprefsd writes a
/// removed suite back to disk about ten seconds later, so a deleted `TabberTests.<UUID>.plist` there
/// comes back, empty. `remove()` empties the suite and deletes its folder, which that late write-back
/// doesn't re-create; only a write to `defaults` after `remove()` would. With `KEEP_TEST_DEFAULTS=1`
/// it keeps every suite and prints where.
nonisolated struct TestDefaults {
    let defaults: UserDefaults
    /// The suite's name: the plist's absolute path, without `.plist`.
    let name: String
    let folder: URL

    /// Whether suites are kept for inspection (`KEEP_TEST_DEFAULTS=1`).
    static let keepsSuites = ProcessInfo.processInfo.environment["KEEP_TEST_DEFAULTS"] == "1"

    init() {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "TabberTests.\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            Issue.record("Couldn't create a test defaults folder: \(error)")
        }
        name = folder.appending(path: "defaults").path
        defaults = UserDefaults(suiteName: name)!
    }

    /// Empties the suite and deletes its folder, unless suites are kept.
    func remove() {
        if Self.keepsSuites {
            print("KEEP_TEST_DEFAULTS: kept \(name).plist")
            return
        }
        defaults.removePersistentDomain(forName: name)
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            Issue.record("Couldn't remove test defaults at \(folder.path): \(error)")
        }
    }
}

// MARK: - Fakes

/// The window server's symbolic hot keys, with failures to order.
final class FakeHotKeys {
    var enabled: [UInt32: Bool]
    var calls: [(id: UInt32, enabled: Bool)] = []
    /// Ids whose calls return an error.
    var failing: Set<UInt32> = []
    /// Ids whose disable calls return an error.
    var refusingDisable: Set<UInt32> = []
    /// Ids whose enable calls return an error.
    var refusingEnable: Set<UInt32> = []
    /// Ids whose calls report success but change nothing.
    var ignoring: Set<UInt32> = []
    /// A reading that's always "off", whatever the state.
    var misreads = false

    init(_ cmdTab: Bool = true, _ cmdShiftTab: Bool = true) {
        enabled = [1: cmdTab, 2: cmdShiftTab]
    }

    func isEnabled(_ id: UInt32) -> Bool { !misreads && enabled[id]! }

    func set(_ id: UInt32, _ value: Bool) -> Int32 {
        calls.append((id, value))
        if failing.contains(id) || (!value && refusingDisable.contains(id)) || (value && refusingEnable.contains(id)) {
            return 1000
        }
        if !ignoring.contains(id) { enabled[id] = value }
        return 0
    }

    var state: [Bool] { [enabled[1]!, enabled[2]!] }
}

final class MemoryStore: KeyValueStore {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}

/// A store whose removals may not stick, as a full disk or a broken preferences file might do.
final class FailingStore: KeyValueStore {
    var values: [String: Any] = [:]
    var dropsRemovals = false
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { if !dropsRemovals { values[key] = nil } }
}
