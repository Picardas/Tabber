import CoreGraphics

/// The sanity checks on one ⌘⇥'s window tags (`SpaceSnapshot.tags`). They run here, in the
/// model, because they need the apps' hidden state and Accessibility. Scoped (the audit lead,
/// 23 Nov 2026):
/// - **Structural** (bit 13 against the lists, and the read found filtered, `SpacesReader`): that
///   ⌘⇥ goes without tags, and `Tally.structuralLimit` such ⌘⇥s in a row turn them off for the
///   rest of the run (`WindowSpaces.turnTagsOff`). The lists and the tags are read up to 5 ms
///   apart, so a ⌘W or a minimize at that moment can trip one once.
/// - **Per ⌘⇥** (bit 60 on a shown window, and the tags against the apps' hidden state and
///   Accessibility, which can race a ⌘H or a minimize: mid-minimize a window can still be in the
///   shown list during the Dock animation with bit 60 already set): that ⌘⇥ goes without tags, and `Tally.limit` failing ⌘⇥s in a row turn
///   them off for the run; a passing ⌘⇥ starts the count again.
///
/// Every failure is logged with the window, its tags and the check.
nonisolated enum WindowTagsCheck {
    /// Why a window's tags failed a check.
    enum Reason: String, Sendable {
        case shownNotOrderedIn = "in a shown list without bit 13"
        case fullListOnlyOrderedIn = "in a full list only with bit 13"
        case minimizedWhileShown = "bit 60 while in a shown list"
        case hiddenAppNotHidden = "bit 39 while its app isn't hidden"
        case minimizedDisagreesWithAX = "bit 60 not matching Accessibility's minimized"
        /// The whole read, not one window (`WindowTags.Status.filtered`).
        case filtered = "no shown window of another app reads as ordered in"

        /// Bit 13 against the lists, and filtering: what the window server does, so two ⌘⇥s in a
        /// row turn the tags off for the run. The rest can race a user action (a minimize still
        /// animating, a ⌘H), so it takes `Tally.limit`.
        var isStructural: Bool {
            switch self {
            case .shownNotOrderedIn, .fullListOnlyOrderedIn, .filtered: true
            case .minimizedWhileShown, .hiddenAppNotHidden, .minimizedDisagreesWithAX: false
            }
        }
    }

    /// A window that failed a check.
    struct Failure: Sendable, Equatable, CustomStringConvertible {
        var window: CGWindowID
        var tags: UInt64
        var reason: Reason

        var description: String {
            reason == .filtered ? "the read: \(reason.rawValue)"
                : "window \(window), tags 0x\(String(tags, radix: 16)): \(reason.rawValue)"
        }

        /// The read was found filtered (`SpacesReader`): no one window to name.
        static let filtered = Failure(window: 0, tags: 0, reason: .filtered)
    }

    /// Checks every tagged window in `checked` (the windows that could be listed: layer-0
    /// candidates of switchable apps, never Tabber's own), in window order, and gives the first
    /// structural failure if there is one, else the first per-⌘⇥ one:
    /// - bit 13 is set for every window in a shown list, and clear for every one in a full list only;
    /// - bit 60 only for a window in no shown list;
    /// - bit 39 only for a hidden app's window (`ownerIsHidden`; a window whose app isn't known is skipped);
    /// - bit 60 matches `AXMinimized` wherever a fresh or cached Accessibility read maps the window
    ///   (`axMinimized`).
    ///
    /// A window whose tags lack bit 32 (0 included) is unreadable (`WindowTags.readable`) and isn't checked.
    static func check(_ spaces: SpaceSnapshot, checked: Set<CGWindowID>, ownerIsHidden: [CGWindowID: Bool],
                      axMinimized: [CGWindowID: Bool]) -> Failure? {
        let shown = spaces.shown.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        let listed = spaces.all.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        var perSession: Failure?
        for (window, tags) in spaces.tags.sorted(by: { $0.key < $1.key })
        where WindowTags.isReadable(tags) && checked.contains(window) {
            let orderedIn = WindowTags.has(WindowTags.orderedIn, in: tags)
            let minimized = WindowTags.has(WindowTags.minimized, in: tags)
            func failure(_ reason: Reason) -> Failure { Failure(window: window, tags: tags, reason: reason) }
            if shown.contains(window) {
                if !orderedIn { return failure(.shownNotOrderedIn) }
            } else if listed.contains(window), orderedIn {
                return failure(.fullListOnlyOrderedIn)
            }
            guard perSession == nil else { continue }
            if minimized, shown.contains(window) {
                perSession = failure(.minimizedWhileShown)
            } else if WindowTags.has(WindowTags.hiddenApp, in: tags), ownerIsHidden[window] == false {
                perSession = failure(.hiddenAppNotHidden)
            } else if let ax = axMinimized[window], ax != minimized {
                perSession = failure(.minimizedDisagreesWithAX)
            }
        }
        return perSession
    }

    /// The run's count of failing ⌘⇥s in a row.
    struct Tally: Sendable, Equatable {
        /// This many failing ⌘⇥s in a row, of any kind, turn the tags off for the run.
        static let limit = 3
        /// This many ⌘⇥s in a row with a structural failure turn them off for the run.
        static let structuralLimit = 2
        private(set) var consecutive = 0
        private(set) var consecutiveStructural = 0

        /// What to do after a ⌘⇥ whose checks ran.
        enum Action: Sendable, Equatable {
            case none
            /// This ⌘⇥ went without tags; `count` of `limit` in a row so far.
            case skippedThisTime(count: Int, limit: Int)
            /// Off for the rest of the run.
            case turnOff
        }

        /// Records one ⌘⇥ whose checks ran: passed (nil) or `failure`. A passing ⌘⇥ resets both
        /// counts; a ⌘⇥ without a structural failure resets that one.
        mutating func record(_ failure: Failure?) -> Action {
            guard let failure else {
                consecutive = 0
                consecutiveStructural = 0
                return .none
            }
            consecutive += 1
            consecutiveStructural = failure.reason.isStructural ? consecutiveStructural + 1 : 0
            if consecutive >= Self.limit || consecutiveStructural >= Self.structuralLimit { return .turnOff }
            return failure.reason.isStructural
                ? .skippedThisTime(count: consecutiveStructural, limit: Self.structuralLimit)
                : .skippedThisTime(count: consecutive, limit: Self.limit)
        }
    }
}
