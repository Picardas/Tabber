import Foundation

/// Makes a recorded ⌘⇥ (`SessionInputs`) safe to commit before writing.
/// Pure, so its rules are unit-tested.
///
/// - Every window title becomes `title-N` (numbered in order of appearance), except test
///   fixtures' (`keepingTitlesOf`), whose titles the tests name.
/// - Every pid becomes `firstPID`, `firstPID + 1`, … in the order the apps were listed, then any other
///   pid met (a window of an app that's gone), so no real pid is kept.
/// Nothing else in `SessionInputs` names a person: window numbers, frames, space IDs and tags are the
/// window server's, and no path or app name is in it.
nonisolated enum SessionScrub {
    static let firstPID: pid_t = 1001

    /// A placeholder title, as `scrub` writes them.
    static func isPlaceholder(_ title: String) -> Bool {
        title.hasPrefix("title-") && Int(title.dropFirst("title-".count)) != nil
    }

    /// The scrubbed inputs, and each real pid's stand-in (for the bundle IDs and the last-used order).
    static func scrub(_ inputs: SessionInputs, keepingTitlesOf keep: Set<pid_t> = []) -> (SessionInputs, [pid_t: pid_t]) {
        var map: [pid_t: pid_t] = [:]
        func pid(_ real: pid_t) -> pid_t {
            if let mapped = map[real] { return mapped }
            let mapped = firstPID + pid_t(map.count)
            map[real] = mapped
            return mapped
        }
        // The apps first, in their order, so the stand-ins follow it.
        for app in inputs.apps { _ = pid(app.pid) }
        if let front = inputs.frontmost { _ = pid(front.pid) }
        // Then every other pid, in a fixed order (never a dictionary's), so a scene scrubs the same way
        // each time.
        for window in inputs.windows { _ = pid(window.ownerPID) }
        for entry in inputs.windowEntries ?? [] { entry.ownerPID.map { _ = pid($0) } }
        _ = pid(inputs.ownPID)
        if let details = inputs.details {
            let keys = Set(details.windows.keys).union(details.launchDates.keys).union(details.windowNumbers.keys)
            for real in keys.sorted() { _ = pid(real) }
        }

        var out = inputs
        out.apps = inputs.apps.map { var app = $0; app.pid = pid(app.pid); return app }
        out.frontmost = inputs.frontmost.map { var app = $0; app.pid = pid(app.pid); return app }
        out.windows = inputs.windows.map { var window = $0; window.ownerPID = pid(window.ownerPID); return window }
        out.windowEntries = inputs.windowEntries.map { entries in
            entries.map { var entry = $0; entry.ownerPID = entry.ownerPID.map(pid); return entry }
        }
        out.ownPID = pid(inputs.ownPID)
        if let details = inputs.details {
            var next = 1
            var windows: [pid_t: [AccessibilityWindow]] = [:]
            // In a fixed order (by real pid, then as read), so the same scene numbers its titles the same way.
            for real in details.windows.keys.sorted() {
                windows[pid(real)] = details.windows[real]?.map { window in
                    var window = window
                    if !keep.contains(real) {
                        window.title = "title-\(next)"
                        next += 1
                    }
                    return window
                }
            }
            var scrubbed = details
            scrubbed.windows = windows
            scrubbed.launchDates = Dictionary(details.launchDates.map { (pid($0.key), $0.value) },
                                              uniquingKeysWith: { first, _ in first })
            scrubbed.windowNumbers = Dictionary(details.windowNumbers.map { (pid($0.key), $0.value) },
                                                uniquingKeysWith: { $0.union($1) })
            out.details = scrubbed
        }
        return (out, map)
    }
}
