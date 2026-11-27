/// How long a ⌘⇥'s reads held it, for one info line logged with "first show N ms after ⌘⇥", so the
/// show-time table can be read without signposts (which may not reach `log show` without Instruments):
///
///     Show stages: lists 3.2 ms, tags 0.8 ms (usable), details 12.4 ms (titles), apps 0.6 ms, windows 1.1 ms,
///     snapshot 0.9 ms, draw 9.8 ms
///
/// The rest of the ⌘⇥ path follows the first three, each when timed: reading the
/// running apps, the window list, taking the snapshot, and drawing the panel at its show. The first three
/// keep their place so timing logs remain consistent.
/// Milliseconds to 0.1. A stage that didn't run is left out: no lists without a fresh spaces read,
/// "tags (status)" with no time when the tags didn't come back in time or weren't read, nothing for
/// tags that weren't asked for, and "details none" when there was no Accessibility read to wait for.
/// Only durations and statuses: nothing about any app or window.
nonisolated struct ShowStages: Sendable, Equatable {
    /// The spaces read's lists (stage 1), when they came back in time.
    var lists: Duration?
    /// The tags stage (stage 2), when it came back in time.
    var tags: Duration?
    /// The tags' status for this ⌘⇥; nil when no tags were asked for.
    var tagsStatus: WindowTags.Status?
    /// The ⌘⇥'s wait for the Accessibility read, when one was needed.
    var details: Duration?
    /// Which read that was.
    var detailsRead: DetailsRead = .none
    /// Reading the running apps (`NSWorkspace.runningApplications` into `AppInfo`s).
    var apps: Duration?
    /// Reading the window list (`WindowList.read`).
    var windows: Duration?
    /// Taking the snapshot (`SwitcherSnapshot.take`).
    var snapshot: Duration?
    /// Drawing the panel at its show.
    var draw: Duration?

    var line: String {
        var parts: [String] = []
        if let lists { parts.append("lists \(Self.milliseconds(lists)) ms") }
        if let tagsStatus, tagsStatus != .notRead {
            parts.append(tags.map { "tags \(Self.milliseconds($0)) ms (\(tagsStatus.rawValue))" }
                         ?? "tags (\(tagsStatus.rawValue))")
        }
        switch (detailsRead, details) {
        case (.none, _), (_, nil): parts.append("details none")
        case let (.states, wait?): parts.append("details \(Self.milliseconds(wait)) ms (states)")
        case let (.titles, wait?): parts.append("details \(Self.milliseconds(wait)) ms (titles)")
        }
        for (name, time) in [("apps", apps), ("windows", windows), ("snapshot", snapshot), ("draw", draw)] {
            if let time { parts.append("\(name) \(Self.milliseconds(time)) ms") }
        }
        return "Show stages: " + parts.joined(separator: ", ")
    }

    /// Milliseconds to one decimal place, rounded half up ("12.4").
    static func milliseconds(_ duration: Duration) -> String {
        let tenths = (duration.components.seconds * 10_000
                      + (duration.components.attoseconds + 50_000_000_000_000) / 100_000_000_000_000)
        return "\(tenths / 10).\(tenths % 10)"
    }
}
