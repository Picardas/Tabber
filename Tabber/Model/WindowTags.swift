import CoreGraphics

/// A window's tags from the window server (read in one batched query for the candidates,
/// `WindowTags.batchRead`), and the bits Tabber reads, by name only. Measured on macOS 27.2.1:
/// a window shown somewhere has `orderedIn`; a minimized one has
/// `minimized`; a hidden app's window has `hiddenApp`; a window closed or ordered out that its
/// app keeps has none of the three, though it stays in its space's full list.
nonisolated enum WindowTags {
    /// Bit 60: minimized into the Dock.
    static let minimized = 60
    /// Bit 39: its app is hidden.
    static let hiddenApp = 39
    /// Bit 13: ordered in, shown on some space.
    static let orderedIn = 13
    /// Bit 7: a window Mission Control ignores (`kCGSIgnoreForExposeTagBit` in reverse-engineered
    /// headers; unverified on 27 beyond recorded data). Set on every full-screen
    /// app's title-bar strip (Finder, Safari, Preview, PowerPoint, UTM: 40 to 52 pt high across the
    /// top of the full-screen space, 0x08040401400c2080 for UTM's) and on no real window seen; a
    /// real full-screen window, a slideshow's included, reads 0x0300040100082401 (bit 7 clear).
    static let ignoredByMissionControl = 7

    static func has(_ bit: Int, in tags: UInt64) -> Bool { (tags >> UInt64(bit)) & 1 == 1 }

    /// Bit 32: set on every real window measured. A value without it (including 0) is unreadable:
    /// the per-window call returns 0 for other apps without Screen Recording, or a window gone
    /// between the lists and the read, or a WindowManager proxy under Stage Manager. Unreadable
    /// values are excluded from sanity checks, never drop a window, and keep the lists' verdict
    /// (noted "tags: unreadable").
    static let readable = 32

    /// Whether `tags` can be used at all (`readable`).
    static func isReadable(_ tags: UInt64) -> Bool { has(readable, in: tags) }

    /// Readable, and ordered in: what every shown window should read.
    static func readsOrderedIn(_ tags: UInt64) -> Bool { isReadable(tags) && has(orderedIn, in: tags) }

    /// How many windows one ⌘⇥'s first read gave, for the log: never a window or an app.
    struct Counts: Sendable, Equatable {
        /// Values the read gave.
        var read = 0
        /// Of those, with bit 32 (`readable`).
        var readable = 0
        /// Shown windows in the sample that read as ordered in (`readsOrderedIn`).
        var shownOrderedIn = 0

        /// "Window tags: N read, M with bit 32, K shown with bit 13".
        var line: String {
            "Window tags: \(read) read, \(readable) with bit 32, \(shownOrderedIn) shown with bit 13"
        }
    }

    /// How a ⌘⇥'s tags went, as logged when it changes.
    enum Status: String, Sendable, Codable {
        /// Read in time: they can confirm a minimized or hidden window.
        case usable
        /// Not read for this snapshot: a stale one (tags never stand in), or none were asked for.
        case notRead
        /// Not back by the caller's deadline; the late result is thrown away.
        case late
        /// An earlier ⌘⇥'s tags read never came back, so none is made.
        case stuck
        /// The kill switch, the gate or a symbol.
        case gate
        /// The query failed (no result, an unexpected type), or it returned none of the windows asked for.
        case failed
        /// More windows than `SpacesReader.TagsReading.cap` in one query.
        case capped
        /// A sanity check failed (`WindowTagsCheck`): off for the run.
        case sanity
        /// No shown window of another app in the sample read as ordered in, though values came
        /// back: the window server is filtering the tags (as it does the per-window call's without
        /// Screen Recording). Structural, so off for the run.
        case filtered
        /// Every value read lacked bit 32 (`readable`): nothing to use this ⌘⇥.
        case unreadable
    }
}
