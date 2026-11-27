import CoreGraphics
import Foundation

/// The panel's drawn icons, kept across sessions (`SwitcherRenderView`), so a ⌘⇥ redraws only the
/// icons that changed. One drawing per app launch (its pid and launch date: a reused pid is
/// another launch), for one icon size and scale.
///
/// A drawing is used only for the very image it was drawn from (held, so its identity can't be
/// reused while cached): Calendar's live icon, a new one each day, is drawn again. An app that
/// quits is forgotten (`forget(pid:)`), memory pressure empties it (`removeAll`), and it never
/// holds more than `costLimit` bytes of drawings, the least recently used going first.
nonisolated struct IconCache<Contents> {
    /// One launch of an app.
    struct Key: Hashable, Sendable {
        var pid: pid_t
        var launchDate: Date?
    }

    private struct Entry {
        var image: AnyObject
        var contents: Contents
        var cost: Int
        var lastUse: UInt64
    }

    /// About 12 MB: 48 icons at the full 128 pt at 2×, more at the smaller sizes many apps get.
    static var defaultCostLimit: Int { 12 << 20 }

    let costLimit: Int
    /// The icon size and scale the drawings are for; another empties the cache.
    private(set) var pointSize: CGFloat = 0
    private(set) var scale: CGFloat = 0
    private(set) var totalCost = 0
    private var entries: [Key: Entry] = [:]
    private var uses: UInt64 = 0

    init(costLimit: Int = IconCache.defaultCostLimit) {
        self.costLimit = costLimit
    }

    var count: Int { entries.count }

    /// The bytes a drawing of `pointSize` at `scale` takes: 4 per pixel.
    static func cost(pointSize: CGFloat, scale: CGFloat) -> Int {
        let pixels = Int((pointSize * scale).rounded(.up))
        return pixels * pixels * 4
    }

    /// Sets the size and scale the drawings are for; a change forgets every drawing.
    mutating func prepare(pointSize: CGFloat, scale: CGFloat) {
        guard pointSize != self.pointSize || scale != self.scale else { return }
        removeAll()
        self.pointSize = pointSize
        self.scale = scale
    }

    /// The drawing of `image` for `key`, if this very image was drawn; marks it used.
    mutating func contents(for key: Key, image: AnyObject) -> Contents? {
        guard var entry = entries[key], entry.image === image else { return nil }
        uses += 1
        entry.lastUse = uses
        entries[key] = entry
        return entry.contents
    }

    /// The same, without marking it used.
    func peek(_ key: Key, image: AnyObject) -> Contents? {
        guard let entry = entries[key], entry.image === image else { return nil }
        return entry.contents
    }

    /// Keeps `contents`, drawn from `image` at the current size, for `key`, replacing an older
    /// drawing, then drops the least recently used drawings over `costLimit` (never this one).
    mutating func store(_ contents: Contents, for key: Key, image: AnyObject) {
        let cost = Self.cost(pointSize: pointSize, scale: scale)
        if let old = entries[key] { totalCost -= old.cost }
        uses += 1
        entries[key] = Entry(image: image, contents: contents, cost: cost, lastUse: uses)
        totalCost += cost
        guard totalCost > costLimit else { return }
        for (oldKey, entry) in entries.sorted(by: { $0.value.lastUse < $1.value.lastUse }) {
            guard totalCost > costLimit else { break }
            guard oldKey != key else { continue }
            entries[oldKey] = nil
            totalCost -= entry.cost
        }
    }

    /// An app quit: its drawings go (any launch).
    mutating func forget(pid: pid_t) {
        for (key, entry) in entries where key.pid == pid {
            entries[key] = nil
            totalCost -= entry.cost
        }
    }

    mutating func removeAll() {
        entries = [:]
        totalCost = 0
    }
}
