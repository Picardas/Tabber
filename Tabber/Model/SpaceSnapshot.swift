import CoreGraphics

/// The window server's desktops and the windows in each, as read by
/// `WindowSpaces`: per space, the windows it shows (options 0x2) and all
/// its windows, minimized ones included (options 0x7).
nonisolated struct SpaceSnapshot: Sendable, Equatable, Codable {
    /// The space each display is showing.
    var current: Set<UInt64>
    var shown: [UInt64: Set<CGWindowID>]
    var all: [UInt64: Set<CGWindowID>]
    /// Spaces that are a full-screen app's own (type 4).
    var fullScreen: Set<UInt64> = []
    /// An earlier read standing in for a late one: windows made since then
    /// aren't in it, so a window it doesn't list isn't taken to be a helper.
    var isStale = false
    /// Each window's tags (`WindowTags`), read once the lists were back, for the off-screen
    /// candidates in a full list only and a sample of shown ones. Only with `tagsStatus`
    /// `.usable`; a stale snapshot never has any.
    var tags: [CGWindowID: UInt64] = [:]
    /// The same windows' tags read again at the end of the stage, for the ones the tags alone
    /// would call closed: a window mid-transition may differ between the two.
    var tagsReread: [CGWindowID: UInt64] = [:]
    var tagsStatus: WindowTags.Status = .notRead
    /// The run's tags have been verified: in this ⌘⇥ or an earlier one, a sampled shown window of
    /// another app read with bits 32 and 13, so the window server isn't filtering them (that's per
    /// process, so it holds for the run). Until then tags may only confirm a window, never drop one.
    var tagsVerified = false
}
