import CoreGraphics
import Foundation

/// The parts of a `CGWindowListCopyWindowInfo` entry Tabber reads. Window and
/// owner names are never read: they need Screen Recording and aren't needed.
nonisolated struct WindowInfo: Sendable, Equatable, Codable {
    static let minimumSize: CGFloat = 40
    /// Normal windows up to modal panels: an app whose only window is a
    /// floating panel or a modal sheet-like window (sign-in, license prompt)
    /// still has a window. System UI sits higher (Dock 20, menu bar 24,
    /// status items 25, menus 101).
    static let userLayers = Int(CGWindowLevelForKey(.normalWindow))...Int(CGWindowLevelForKey(.modalPanelWindow))

    var ownerPID: pid_t
    var layer: Int
    var alpha: Double
    /// Global display coordinates: origin at the top left of the main display, y down.
    var bounds: CGRect
    var isOnscreen: Bool
    /// The window server's id (`kCGWindowNumber`), stable for the window's
    /// life; 0 when the entry has none.
    var number: CGWindowID

    init(ownerPID: pid_t, layer: Int = 0, alpha: Double = 1, bounds: CGRect, isOnscreen: Bool = true,
         number: CGWindowID = 0) {
        self.number = number
        self.ownerPID = ownerPID
        self.layer = layer
        self.alpha = alpha
        self.bounds = bounds
        self.isOnscreen = isOnscreen
    }

    /// Nil when a required key is missing or malformed. Reads the entry as an
    /// NSDictionary with the CF keys: bridging it to `[String: Any]` costs
    /// several times more than the lookups.
    init?(_ entry: NSDictionary) {
        guard let layer = (entry.object(forKey: kCGWindowLayer) as? NSNumber)?.intValue,
              let pid = (entry.object(forKey: kCGWindowOwnerPID) as? NSNumber)?.int32Value,
              let bounds = Self.rect(entry.object(forKey: kCGWindowBounds))
        else { return nil }
        self.init(
            ownerPID: pid,
            layer: layer,
            alpha: (entry.object(forKey: kCGWindowAlpha) as? NSNumber)?.doubleValue ?? 1,
            bounds: bounds,
            // The key is absent for windows that aren't ordered in.
            isOnscreen: (entry.object(forKey: kCGWindowIsOnscreen) as? NSNumber)?.boolValue ?? false,
            number: (entry.object(forKey: kCGWindowNumber) as? NSNumber)?.uint32Value ?? 0
        )
    }

    /// The `userLayers` windows of a `CGWindowListCopyWindowInfo` list, front
    /// to back. Other layers are skipped unparsed: no user window lives there.
    static func parse(_ list: NSArray) -> [WindowInfo] {
        list.compactMap { element in
            guard let entry = element as? NSDictionary,
                  let layer = (entry.object(forKey: kCGWindowLayer) as? NSNumber)?.intValue,
                  userLayers.contains(layer)
            else { return nil }
            return WindowInfo(entry)
        }
    }

    /// Every window number in a `CGWindowListCopyWindowInfo` list, all layers, by owner
    /// pid: what `AXWindowIDCheck` checks a reported window ID against. Entries without a
    /// number or an owner are skipped.
    static func numbersByOwner(_ list: NSArray) -> [pid_t: Set<CGWindowID>] {
        var numbers: [pid_t: Set<CGWindowID>] = [:]
        for element in list {
            guard let entry = element as? NSDictionary,
                  let pid = (entry.object(forKey: kCGWindowOwnerPID) as? NSNumber)?.int32Value,
                  let number = (entry.object(forKey: kCGWindowNumber) as? NSNumber)?.uint32Value, number != 0
            else { continue }
            numbers[pid, default: []].insert(number)
        }
        return numbers
    }

    /// Built from the four numbers rather than with `CGRect(dictionaryRepresentation:)`,
    /// which raises on a value that isn't a number.
    private static func rect(_ value: Any?) -> CGRect? {
        guard let bounds = value as? NSDictionary,
              let x = bounds.object(forKey: "X") as? NSNumber,
              let y = bounds.object(forKey: "Y") as? NSNumber,
              let width = bounds.object(forKey: "Width") as? NSNumber,
              let height = bounds.object(forKey: "Height") as? NSNumber
        else { return nil }
        return CGRect(x: x.doubleValue, y: y.doubleValue, width: width.doubleValue, height: height.doubleValue)
    }

    /// A normal window the user could switch to, not a panel, overlay,
    /// invisible helper or one-pixel utility window.
    var isUserWindow: Bool {
        Self.userLayers.contains(layer) && alpha > 0
            && bounds.width >= Self.minimumSize && bounds.height >= Self.minimumSize
    }
}
