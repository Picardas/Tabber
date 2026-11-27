
/// Whether Stage Manager is on, as far as the window tags go: the one switch that lets the
/// tags drop a window (`WindowClassifier`).
///
/// The risk was that a window of a set not on stage might be in a full list only with bits 60
/// and 39 clear, which the tags would call closed. Measured under Stage Manager: set
/// windows are in the shown list, so tags don't misread them. A minimized window under Stage
/// Manager or one app's windows split across sets should never show a real window that's
/// full-list-only with bits 60 and 39 clear; if one ever does,
/// `current` goes back to `.unknown`.
nonisolated enum StageManagerState: Sendable, Equatable, Codable {
    case off, on, unknown

    /// WindowManager's defaults suite and key for Stage Manager.
    static let defaultsSuite = "com.apple.WindowManager"
    static let globallyEnabledKey = "GloballyEnabled"

    /// Resolves Stage Manager's state from WindowManager's defaults: `.unknown` when the suite
    /// couldn't be opened or holds an unexpected value, `.off` when the key isn't set yet, and
    /// `.on` / `.off` for a boolean.
    static func resolve(suiteReadable: Bool, globallyEnabled: Any?) -> StageManagerState {
        guard suiteReadable else { return .unknown }
        guard let globallyEnabled else { return .off }
        switch globallyEnabled {
        case let enabled as Bool: return enabled ? .on : .off
        default: return .unknown
        }
    }

    /// Resolves Stage Manager's state from `CFPreferencesCopyAppValue` and fallback domain/key-list
    /// probes so a missing or unreadable domain yields `.unknown`.
    static func resolve(appValue: Any?, persistentDomain: [String: Any]?, hasKeyList: Bool) -> StageManagerState {
        if let appValue {
            return resolve(suiteReadable: true, globallyEnabled: appValue)
        }
        return resolve(suiteReadable: persistentDomain != nil || hasKeyList,
                       globallyEnabled: persistentDomain?[globallyEnabledKey])
    }

    /// Tags may drop a window only when Stage Manager is ruled out; otherwise they only confirm.
    var allowsTagDrops: Bool { self == .off }
}
