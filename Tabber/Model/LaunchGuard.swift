import Darwin
import Foundation

/// Counts runs that ended without a normal quit (a crash, or a force quit), so
/// a Tabber that keeps crashing stops taking ⌘⇥ instead of leaving the user
/// without an app switcher again and again. Shared by every risky feature:
/// any crash counts, whatever caused it.
///
/// A marker is saved while Tabber runs and removed on a normal quit; finding it
/// at launch means the last run didn't quit normally.
nonisolated struct LaunchGuard {
    /// Crashes within this window count together.
    static let window: TimeInterval = 10 * 60
    /// This many crashes within the window: safe mode.
    static let limit = 2

    /// What this launch may do with ⌘⇥.
    enum Decision: Equatable {
        case normal
        /// Don't take ⌘⇥; show Settings, which says why and offers to try again.
        case safeMode(crashes: Int)
    }

    /// Where the marker and the crash times are kept: `UserDefaults` in the app, a fake in tests.
    var store: any KeyValueStore
    /// The marker, set while Tabber runs and removed on a normal quit.
    var runningKey = PrefKey.appRunning
    /// The crash times, in seconds since 1970.
    var crashesKey = PrefKey.recentCrashes

    /// The current kernel boot session UUID (`kern.bootsessionuuid`), used to
    /// distinguish an unclean shutdown/reboot from an app crash.
    static func currentBootSession() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        let length = buffer.firstIndex(of: 0) ?? buffer.count
        let session = String(decoding: buffer.prefix(length), as: UTF8.self)
        return session.isEmpty ? nil : session
    }

    /// Call once at launch, by the instance that owns ⌘⇥. Counts the last run
    /// as a crash if it never quit normally in this boot session (or if the
    /// boot session is unavailable / the marker is a legacy timestamp), and marks
    /// this run as running.
    func launch(now: Date = Date(), bootSession: String? = Self.currentBootSession()) -> Decision {
        var crashes = recentCrashes(now: now)
        if markerIsCrash(bootSession: bootSession) { crashes.append(now.timeIntervalSince1970) }
        if crashes.isEmpty {
            store.removeObject(forKey: crashesKey)
        } else {
            store.set(crashes, forKey: crashesKey)
        }
        store.set(bootSession ?? now.timeIntervalSince1970, forKey: runningKey)
        return crashes.count >= Self.limit ? .safeMode(crashes: crashes.count) : .normal
    }

    /// How long the safe mode a launch now would see still lasts: until fewer than `limit`
    /// crashes are left in the window, as the next launch would count them. Nil when a launch
    /// now wouldn't be in safe mode. It only reads: this run's own marker isn't counted, so a
    /// run in safe mode asks this (never `launch` again) to leave it when its time is up.
    func safeModeRemaining(now: Date = Date()) -> TimeInterval? {
        let crashes = recentCrashes(now: now).sorted()
        guard crashes.count >= Self.limit else { return nil }
        // In (0, window]: every crash kept is after the cutoff and not in the future.
        return crashes[crashes.count - Self.limit] + Self.window - now.timeIntervalSince1970
    }

    /// A normal quit: this run doesn't count as a crash.
    func cleanExit() {
        store.removeObject(forKey: runningKey)
    }

    /// The user chose to try again: forget the crashes so far.
    func reset() {
        store.removeObject(forKey: crashesKey)
    }

    private func markerIsCrash(bootSession: String?) -> Bool {
        guard let marker = store.object(forKey: runningKey) else { return false }
        guard let bootSession, let previousSession = marker as? String else { return true }
        return previousSession == bootSession
    }

    /// Crash times within the window, oldest first. Anything unreadable, or
    /// dated in the future (a clock change), is dropped.
    private func recentCrashes(now: Date) -> [Double] {
        let stored = store.object(forKey: crashesKey) as? [Double] ?? []
        let cutoff = now.timeIntervalSince1970 - Self.window
        return stored.filter { $0 > cutoff && $0 <= now.timeIntervalSince1970 }
    }
}
