import CoreFoundation
import Foundation

/// Reading `StageManagerState` from WindowManager's defaults, which needs `UserDefaults`
/// and `CFPreferences` access and so stays out of the Model type.
nonisolated extension StageManagerState {
    /// Whether Stage Manager is enabled in `com.apple.WindowManager`.
    static var current: StageManagerState {
        let appValue = CFPreferencesCopyAppValue(globallyEnabledKey as CFString, defaultsSuite as CFString)
        if let appValue {
            return resolve(suiteReadable: true, globallyEnabled: appValue)
        }
        let domain = UserDefaults.standard.persistentDomain(forName: defaultsSuite)
        let keys = CFPreferencesCopyKeyList(defaultsSuite as CFString,
                                            kCFPreferencesCurrentUser,
                                            kCFPreferencesAnyHost)
        return resolve(appValue: nil, persistentDomain: domain, hasKeyList: keys != nil)
    }
}
