import CoreGraphics

/// Classifies windows into visible, minimized, other-desktop, full-screen, hidden, and helper states.
///
/// Uses window-server space lists (checked on macOS 27.2.1 without extra permissions): minimized windows
/// remain in their space's full list only, while other-desktop windows appear in that space's shown list.
/// For windows in a full list only, `WindowTags` (rules 2–3) distinguishes real minimized/hidden windows
/// from closed/ordered-out windows kept in memory; without usable tags, the space-list verdict stands.
nonisolated struct WindowClassifier {
    /// Apps keep small windows they never show (Finder has a 64×64 one); an
    /// off-screen window this small isn't counted as one the user can return to
    /// when there's nothing better to go on.
    static let minimumOffscreenSize: CGFloat = 100

    /// What, beyond the lists, can decide a window in a full list only.
    struct Evidence: Sendable {
        /// The tags passed every per-⌘⇥ condition (gate, in time, sanity checks): they can
        /// confirm a window minimized or hidden.
        var tagsUsable: Bool
        /// Why not, for the log, when they aren't.
        var tagsReason: String
        /// Tags may drop a window only when Stage Manager is ruled out.
        var stageManager: StageManagerState
        /// The windows an Accessibility read the session made anyway (Windows mode's titles) maps,
        /// fresh or cached: the tags never drop one of them (the veto). Nothing is read for it.
        var mappedByAX: Set<CGWindowID>

        init(tagsUsable: Bool = false, tagsReason: String = "not read", stageManager: StageManagerState = .unknown,
             mappedByAX: Set<CGWindowID> = []) {
            self.tagsUsable = tagsUsable
            self.tagsReason = tagsReason
            self.stageManager = stageManager
            self.mappedByAX = mappedByAX
        }
    }

    /// A window's state, and for one in a full list only, how it was decided.
    struct Verdict: Sendable, Equatable {
        var state: WindowState
        var note: PhantomReport.Note?
    }

    private let screens: [CGRect]
    private let hasSpaces: Bool
    private let shownCurrent: Set<CGWindowID>
    private let shownOther: Set<CGWindowID>
    private let shownFullScreen: Set<CGWindowID>
    /// Windows in the shown list of a full-screen space, current or not.
    private let onFullScreenSpace: Set<CGWindowID>
    private let listed: Set<CGWindowID>
    /// Windows in an ordinary (not full-screen) space's full list.
    private let listedOrdinary: Set<CGWindowID>
    private let isStale: Bool
    /// The readable tags (bit 32), when usable.
    private let tags: [CGWindowID: UInt64]
    /// The windows read whose tags lacked bit 32, for the log.
    private let unreadable: Set<CGWindowID>
    private let tagsReread: [CGWindowID: UInt64]
    /// The run's tags were verified (`SpaceSnapshot.tagsVerified`): only then may they drop a window.
    private let tagsVerified: Bool
    private let evidence: Evidence

    /// `screens` in global display coordinates, as window bounds are.
    init(spaces: SpaceSnapshot?, screens: [CGRect], evidence: Evidence = Evidence()) {
        self.screens = screens
        self.evidence = evidence
        hasSpaces = spaces != nil
        isStale = spaces?.isStale ?? false
        // Tags never come with a stale read; checked again here all the same. A window whose tags
        // lack bit 32 (0 included) is unreadable (`WindowTags.readable`): they're never used.
        let read = evidence.tagsUsable && spaces?.isStale == false ? spaces?.tags ?? [:] : [:]
        tags = read.filter { WindowTags.isReadable($0.value) }
        unreadable = Set(read.keys).subtracting(tags.keys)
        tagsReread = spaces?.tagsReread ?? [:]
        tagsVerified = spaces?.tagsVerified ?? false
        var shownCurrent = Set<CGWindowID>(), shownOther = Set<CGWindowID>(), listed = Set<CGWindowID>()
        var shownFullScreen = Set<CGWindowID>(), listedOrdinary = Set<CGWindowID>()
        var onFullScreenSpace = Set<CGWindowID>()
        if let spaces {
            for (space, windows) in spaces.shown {
                if spaces.fullScreen.contains(space) { onFullScreenSpace.formUnion(windows) }
                if spaces.current.contains(space) {
                    shownCurrent.formUnion(windows)
                } else if spaces.fullScreen.contains(space) {
                    shownFullScreen.formUnion(windows)
                } else {
                    shownOther.formUnion(windows)
                }
            }
            for (space, windows) in spaces.all {
                listed.formUnion(windows)
                if !spaces.fullScreen.contains(space) { listedOrdinary.formUnion(windows) }
            }
            listed.formUnion(shownCurrent)
            listed.formUnion(shownOther)
        }
        self.shownCurrent = shownCurrent
        self.shownOther = shownOther
        self.shownFullScreen = shownFullScreen
        self.onFullScreenSpace = onFullScreenSpace
        self.listed = listed
        self.listedOrdinary = listedOrdinary
    }

    /// The smallest window counted when the window server lists it as shown on this
    /// desktop: Stage Manager draws the windows in its strip as small thumbnails (38 pt
    /// wide was seen), still real windows. Anything else keeps `WindowInfo.minimumSize`.
    static let minimumShownSize: CGFloat = 20

    /// Whether the window can be one the user switches to: a user window, or a smaller
    /// one the window server lists as shown on this desktop when Stage Manager isn't ruled
    /// out (a Stage Manager thumbnail).
    func isCandidate(_ window: WindowInfo) -> Bool {
        if window.isUserWindow { return true }
        guard evidence.stageManager != .off else { return false }
        return hasSpaces && window.number != 0 && shownCurrent.contains(window.number)
            && window.layer == 0 && window.alpha > 0
            && window.bounds.width >= Self.minimumShownSize && window.bounds.height >= Self.minimumShownSize
    }

    func state(of window: WindowInfo, appIsHidden: Bool) -> WindowState {
        verdict(of: window, appIsHidden: appIsHidden).state
    }

    func verdict(of window: WindowInfo, appIsHidden: Bool) -> Verdict {
        guard isCandidate(window) else { return Verdict(state: .helper) }
        // A full-screen app's title-bar strip: its own window, shown (on screen too, on its own
        // full-screen desktop), but no window to switch to. Before the on-screen check for that.
        if isFullScreenStrip(window) { return Verdict(state: .helper, note: .fullScreenStrip) }
        if isIgnoredSmallWindow(window) { return Verdict(state: .helper) }
        if appIsHidden {
            // Rule 3: a hidden app's (layer-0) window in an ordinary space's full list and in no shown list.
            let id = window.number
            if hasSpaces, id != 0, window.layer == 0, listedOrdinary.contains(id), !isShown(id) {
                return decide(window, real: .hidden, fallback: hiddenByPlausibility(window))
            }
            // Otherwise the lists aren't relied on for a hidden app's windows.
            return Verdict(state: hiddenByPlausibility(window))
        }
        if window.isOnscreen { return Verdict(state: .visible) }
        // Off-screen panels are ignored: apps keep hidden ones around.
        guard window.layer == 0 else { return Verdict(state: .helper) }
        guard hasSpaces, window.number != 0 else {
            return Verdict(state: isPlausibleOffscreen(window) ? .offscreenUnknown : .helper)
        }
        let id = window.number
        if shownOther.contains(id) { return Verdict(state: .otherDesktop) }
        if shownFullScreen.contains(id) { return Verdict(state: .fullScreen) }
        if !listed.contains(id) {
            return Verdict(state: isStale && isPlausibleOffscreen(window) ? .offscreenUnknown : .helper)
        }
        // Rule 2: in a full list only: minimized, or closed or ordered out and kept.
        if !shownCurrent.contains(id) { return decide(window, real: .minimized, fallback: .minimized) }
        // Shown on this desktop yet not drawn: Stage Manager's strip, the desktop behind a
        // full-screen app, or a window coming back from the Dock. It's on this desktop;
        // `isCandidate` already checked its size. Stage Manager parks a strip window it isn't
        // drawing just past the screen's edge (121×99 at x −137 was seen), so one within its
        // own size of a screen counts; one parked far away doesn't.
        return Verdict(state: isNearAScreen(window) ? .visible : .helper)
    }

    /// Rules 2 and 3 for a window in a full list only: `real` is what it is if it's real
    /// (minimized, or a hidden app's), `fallback` the lists' verdict alone, without the tags.
    /// 1. No usable tags for the window: the fallback, noted with why (the stage's status, or for this
    ///    window "unreadable", read without bit 32, or "missing", not given by the read).
    /// 2. Its bit (60, or for a hidden app's window 39 or 60) confirms it.
    /// 3. Tags that may drop (Stage Manager ruled out, the run's tags verified, the re-read
    ///    agreeing) with those bits clear call it closed: left out, unless a read made anyway maps
    ///    it (the veto).
    /// 4. Otherwise (Stage Manager not ruled out, tags not yet verified, or the re-read
    ///    disagreeing): the fallback.
    private func decide(_ window: WindowInfo, real: WindowState, fallback: WindowState) -> Verdict {
        let id = window.number
        guard let windowTags = tags[id] else {
            let reason = !evidence.tagsUsable ? evidence.tagsReason : unreadable.contains(id) ? "unreadable" : "missing"
            return Verdict(state: fallback, note: .unconfirmed(tags: reason))
        }
        if confirms(windowTags, as: real) { return Verdict(state: real, note: .confirmed) }
        guard evidence.stageManager.allowsTagDrops else {
            return Verdict(state: fallback, note: .unconfirmed(tags: "Stage Manager"))
        }
        guard tagsVerified else { return Verdict(state: fallback, note: .unconfirmed(tags: "unverified")) }
        guard tagsReread[id] == windowTags else { return Verdict(state: fallback, note: .keptByReread) }
        if evidence.mappedByAX.contains(id) { return Verdict(state: real, note: .vetoedByAX) }
        return Verdict(state: .helper, note: .leftOutByTags)
    }

    /// Whether the tags alone say the window is real: minimized (bit 60), or for a hidden
    /// app's window, hidden (bit 39) or minimized.
    private func confirms(_ tags: UInt64, as state: WindowState) -> Bool {
        if WindowTags.has(WindowTags.minimized, in: tags) { return true }
        return state == .hidden && WindowTags.has(WindowTags.hiddenApp, in: tags)
    }

    /// The tags usable this ⌘⇥ and verified for the run, and the window's readable (bit 32), with bit 7
    /// (`WindowTags.ignoredByMissionControl`), in a full-screen space's shown list. Otherwise
    /// (no usable tags, an unreadable value) the other rules decide.
    private func isFullScreenStrip(_ window: WindowInfo) -> Bool {
        let id = window.number
        // Only once the run's tags are verified, as for every other drop by tags.
        guard tagsVerified, id != 0, onFullScreenSpace.contains(id), let windowTags = tags[id] else { return false }
        return WindowTags.has(WindowTags.ignoredByMissionControl, in: windowTags)
    }

    /// A sub-`minimumSize` window admitted only as a potential Stage Manager thumbnail, but
    /// marked ignored by Mission Control (bit 7), such as Safari's 20 pt link-hover status bar.
    private func isIgnoredSmallWindow(_ window: WindowInfo) -> Bool {
        guard !window.isUserWindow, tagsVerified, let windowTags = tags[window.number] else { return false }
        return WindowTags.has(WindowTags.ignoredByMissionControl, in: windowTags)
    }

    private func isShown(_ id: CGWindowID) -> Bool {
        shownCurrent.contains(id) || shownOther.contains(id) || shownFullScreen.contains(id)
    }

    /// The rule without the tags or Accessibility for a hidden app's window: on screen, or a
    /// plausible off-screen one.
    private func hiddenByPlausibility(_ window: WindowInfo) -> WindowState {
        window.isOnscreen || isPlausibleOffscreen(window) ? .hidden : .helper
    }

    private func isNearAScreen(_ window: WindowInfo) -> Bool {
        let size = window.bounds.size
        return screens.contains { $0.insetBy(dx: -size.width, dy: -size.height).intersects(window.bounds) }
    }

    private func isOnAScreen(_ window: WindowInfo) -> Bool {
        screens.contains { $0.intersects(window.bounds) }
    }

    private func isPlausibleOffscreen(_ window: WindowInfo) -> Bool {
        window.layer == 0
            && window.bounds.width >= Self.minimumOffscreenSize && window.bounds.height >= Self.minimumOffscreenSize
            && isOnAScreen(window)
    }
}
