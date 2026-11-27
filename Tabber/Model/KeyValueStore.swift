
import Foundation

/// Where `NativeSwitcherLedger` keeps its marker and `LaunchGuard` its crash count:
/// `UserDefaults` in the app, a fake in tests.
nonisolated protocol KeyValueStore {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

/// `UserDefaults` already has the three methods.
nonisolated extension UserDefaults: KeyValueStore {}
