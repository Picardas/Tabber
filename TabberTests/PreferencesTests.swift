import Foundation
import Testing
@testable import Tabber

/// Each test gets its own preferences domain, read back as stored on disk
/// (`persistentDomain`), so registered defaults don't count as stored.
@Suite struct PreferencesTests {
    private static func withSuite(_ body: (UserDefaults, String) -> Void) {
        let name = "TabberTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults, name)
    }

    @Test func registeringDefaultsGivesTheShippedValues() {
        Self.withSuite { defaults, _ in
            Preferences.registerDefaults(defaults)
            // As the native switcher: every app with a window is listed, minimized, hidden, on another
            // desktop or full screen; apps with no open windows too; restoring only with ⌥.
            #expect(defaults.object(forKey: PrefKey.showMinimized) as? Bool == true)
            #expect(defaults.object(forKey: PrefKey.showHidden) as? Bool == true)
            #expect(defaults.object(forKey: PrefKey.allDesktops) as? Bool == true)
            #expect(defaults.object(forKey: PrefKey.showFullScreen) as? Bool == true)
            #expect(defaults.object(forKey: PrefKey.allWindows) as? Bool == false)
            #expect(defaults.object(forKey: PrefKey.hideAppsWithoutWindows) as? Bool == false)
            #expect(defaults.string(forKey: PrefKey.restoreOnSwitch) == "withOption")
            #expect(defaults.string(forKey: PrefKey.windowsLayout) == "icons")
            #expect(defaults.string(forKey: PrefKey.backwardShortcut) == "cmd+50")
            #expect(defaults.object(forKey: PrefKey.showMenuBarIcon) as? Bool == false)
        }
    }

    @Test func registeringStoresNothing() {
        Self.withSuite { defaults, name in
            Preferences.registerDefaults(defaults)
            #expect((defaults.persistentDomain(forName: name) ?? [:]).isEmpty)
        }
    }

    @Test func settingsTheUserChangedAreLeftAlone() {
        Self.withSuite { defaults, name in
            defaults.set(false, forKey: PrefKey.showHidden)
            defaults.set(true, forKey: PrefKey.allWindows)
            Preferences.registerDefaults(defaults)
            Preferences.registerDefaults(defaults)
            let stored = defaults.persistentDomain(forName: name) ?? [:]
            #expect(stored[PrefKey.showHidden] as? Bool == false)
            #expect(stored[PrefKey.allWindows] as? Bool == true)
            #expect(stored.count == 2)
        }
    }
}
