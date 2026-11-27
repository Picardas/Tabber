import CoreGraphics
import Foundation

/// Everything one ⌘⇥ read, as one value: what `SwitcherSnapshot.take` makes the list
/// from. `SwitcherController.readSession` assembles it from its four reads (the window list, the
/// running apps, the spaces and tags, Accessibility); recorded sessions write it as JSON,
/// and the recorded-session tests replay it through the same `take`.
///
/// Titles are private data: recorded sessions replace them (`title-N`) before writing, and a recorded
/// session never holds a path.
nonisolated struct SessionInputs: Sendable, Equatable, Codable {
    /// The recorded format's version; a reader refuses another.
    static let schemaVersion = 1

    var schema = SessionInputs.schemaVersion
    /// The window list as parsed (`WindowInfo`), front to back.
    var windows: [WindowInfo]
    /// The raw window-list entries the recorder found, titles and owner names left out, when
    /// recorded; replayed through the real parser (`WindowInfo.init?(NSDictionary)`) by
    /// `parsingEntries()`. Nil in the app, which parses as it reads.
    var windowEntries: [WindowEntry]?
    var apps: [AppInfo]
    var frontmost: AppInfo?
    /// The screens' frames, when the policy needs off-screen windows.
    var screens: [CGRect]
    var policy: VisibilityPolicy
    var spaces: SpaceSnapshot?
    var details: WindowDetailsSnapshot?
    var stageManager: StageManagerState
    var ownPID: pid_t

    init(windows: [WindowInfo], windowEntries: [WindowEntry]? = nil, apps: [AppInfo], frontmost: AppInfo?,
         screens: [CGRect], policy: VisibilityPolicy, spaces: SpaceSnapshot?, details: WindowDetailsSnapshot?,
         stageManager: StageManagerState, ownPID: pid_t) {
        self.windows = windows
        self.windowEntries = windowEntries
        self.apps = apps
        self.frontmost = frontmost
        self.screens = screens
        self.policy = policy
        self.spaces = spaces
        self.details = details
        self.stageManager = stageManager
        self.ownPID = ownPID
    }

    /// With `windows` parsed again from the raw entries, when there are any, through the parser
    /// the app uses (user layers only, as `WindowInfo.parse` keeps).
    func parsingEntries() -> SessionInputs {
        guard let windowEntries else { return self }
        var copy = self
        copy.windows = WindowInfo.parse(windowEntries.map(\.dictionary) as NSArray)
        return copy
    }

    /// One `CGWindowListCopyWindowInfo` entry, as far as Tabber reads it: the keys
    /// `WindowInfo.init?(NSDictionary)` takes, each optional as in the list. Never a title or an
    /// owner name.
    struct WindowEntry: Sendable, Equatable, Codable {
        var number: CGWindowID?
        var ownerPID: pid_t?
        var layer: Int?
        var bounds: CGRect?
        var alpha: Double?
        var isOnscreen: Bool?

        init(number: CGWindowID?, ownerPID: pid_t?, layer: Int?, bounds: CGRect?, alpha: Double?, isOnscreen: Bool?) {
            self.number = number
            self.ownerPID = ownerPID
            self.layer = layer
            self.bounds = bounds
            self.alpha = alpha
            self.isOnscreen = isOnscreen
        }

        /// From a raw entry: only these keys are kept.
        init(_ entry: NSDictionary) {
            number = (entry.object(forKey: kCGWindowNumber) as? NSNumber)?.uint32Value
            ownerPID = (entry.object(forKey: kCGWindowOwnerPID) as? NSNumber)?.int32Value
            layer = (entry.object(forKey: kCGWindowLayer) as? NSNumber)?.intValue
            alpha = (entry.object(forKey: kCGWindowAlpha) as? NSNumber)?.doubleValue
            isOnscreen = (entry.object(forKey: kCGWindowIsOnscreen) as? NSNumber)?.boolValue
            bounds = (entry.object(forKey: kCGWindowBounds) as? NSDictionary).flatMap {
                CGRect(dictionaryRepresentation: $0 as CFDictionary)
            }
        }

        /// The entry again, with the window server's keys and types.
        var dictionary: NSDictionary {
            let entry = NSMutableDictionary()
            if let number { entry[kCGWindowNumber] = NSNumber(value: number) }
            if let ownerPID { entry[kCGWindowOwnerPID] = NSNumber(value: ownerPID) }
            if let layer { entry[kCGWindowLayer] = NSNumber(value: layer) }
            if let alpha { entry[kCGWindowAlpha] = NSNumber(value: alpha) }
            if let isOnscreen { entry[kCGWindowIsOnscreen] = NSNumber(value: isOnscreen) }
            if let bounds { entry[kCGWindowBounds] = bounds.dictionaryRepresentation }
            return entry
        }
    }
}

extension SwitcherSnapshot {
    /// `take` on one ⌘⇥'s inputs, with the session's last-used order and time.
    static func take(_ inputs: SessionInputs, mru: MRUList, now: Date,
                     includeWindowlessApps: Bool = false) -> Result {
        take(windows: inputs.windows, apps: inputs.apps, frontmost: inputs.frontmost, mru: mru,
             screens: inputs.screens, policy: inputs.policy, spaces: inputs.spaces, ownPID: inputs.ownPID,
             now: now, details: inputs.details, stageManager: inputs.stageManager,
             includeWindowlessApps: includeWindowlessApps)
    }
}
