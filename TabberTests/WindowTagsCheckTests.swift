import CoreGraphics
import Foundation
import Testing
@testable import Tabber

private let shownTags: UInt64 = 0x0300_0001_0048_2001
private let minimizedTags: UInt64 = 0x1300_0001_0048_0001
private let closedTags: UInt64 = 0x0300_0001_0048_0001
private let hiddenTags: UInt64 = 0x0300_0081_0048_0001
/// Unreadable values: 0, and the closed window's without bit 32.
private nonisolated let zeroTags: UInt64 = 0
private nonisolated let noBit32Tags: UInt64 = 0x0300_0000_0048_0001

/// Window 5 shown, 6 minimized, 7 closed, 8 a hidden app's.
private func spaces(_ tags: [CGWindowID: UInt64]) -> SpaceSnapshot {
    var spaces = SpaceSnapshot(current: [1], shown: [1: [5]], all: [1: [5, 6, 7, 8]])
    spaces.tags = tags
    spaces.tagsStatus = .usable
    spaces.tagsVerified = true
    return spaces
}

private let good: [CGWindowID: UInt64] = [5: shownTags, 6: minimizedTags, 7: closedTags, 8: hiddenTags]
private let owners: [CGWindowID: Bool] = [5: false, 6: false, 7: false, 8: true]
private let every: Set<CGWindowID> = [5, 6, 7, 8, 9]

@Suite struct WindowTagsCheckTests {
    @Test func aShownWindowWithoutBit13Fails() {
        var tags = good
        tags[5] = closedTags
        #expect(WindowTagsCheck.check(spaces(tags), checked: every, ownerIsHidden: owners, axMinimized: [:])?.reason
            == .shownNotOrderedIn)
    }

    @Test func aFullListOnlyWindowWithBit13Fails() {
        var tags = good
        tags[7] = shownTags
        let failure = WindowTagsCheck.check(spaces(tags), checked: every, ownerIsHidden: owners, axMinimized: [:])
        #expect(failure == WindowTagsCheck.Failure(window: 7, tags: shownTags, reason: .fullListOnlyOrderedIn))
        #expect(failure?.description == "window 7, tags 0x300000100482001: in a full list only with bit 13")
    }

    @Test func bit39WithoutAHiddenAppFails() {
        var hidden = owners
        hidden[8] = false
        #expect(WindowTagsCheck.check(spaces(good), checked: every, ownerIsHidden: hidden, axMinimized: [:])?.reason
            == .hiddenAppNotHidden)
    }

    @Test func bit60OnAShownWindowFails() {
        var tags = good
        tags[5] = shownTags | (1 << 60)
        #expect(WindowTagsCheck.check(spaces(tags), checked: every, ownerIsHidden: owners, axMinimized: [:])?.reason
            == .minimizedWhileShown)
    }

    // Fresh or cached alike: a read that maps the window.
    @Test func bit60AgainstAccessibilitysMinimizedFailsEitherWay() {
        #expect(WindowTagsCheck.check(spaces(good), checked: every, ownerIsHidden: owners, axMinimized: [6: false])?.reason
            == .minimizedDisagreesWithAX)
        #expect(WindowTagsCheck.check(spaces(good), checked: every, ownerIsHidden: owners, axMinimized: [7: true])?.reason
            == .minimizedDisagreesWithAX)
    }

    // A failed check through the snapshot: no tags this ⌘⇥ (the closed window keeps the lists'
    // verdict), and the caller is told to turn them off for the run.
    @Test func aFailedCheckTakesTheTagsAwayForTheSession() {
        var tags = good
        tags[5] = closedTags
        var spaces = spaces(tags)
        spaces.tagsReread = [7: closedTags]
        let windows: [WindowInfo] = [CGWindowID(5), 6, 7, 8].map { (id: CGWindowID) -> WindowInfo in
            let pid: pid_t = id == 8 ? 2 : 1
            return WindowInfo(ownerPID: pid, bounds: windowFrame(CGFloat(id) * 100), isOnscreen: id == 5, number: id)
        }
        let apps = [AppInfo(pid: 1), AppInfo(pid: 2, isHidden: true)]
        let result = SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: nil, mru: MRUList(),
                                           screens: [CGRect(x: 0, y: 0, width: 1470, height: 923)],
                                           policy: VisibilityPolicy(showMinimized: true, allWindows: true),
                                           spaces: spaces, ownPID: 99, now: .now, stageManager: .off)
        #expect(result.tagsFailure?.reason == .shownNotOrderedIn)
        #expect(result.windows.map(\.window.number).contains(7))
        #expect(result.phantoms.tagsReasons == ["sanity": 3])
    }
}

@Suite struct WindowTagsCheckScopeTests {
    private let perSession = WindowTagsCheck.Failure(window: 8, tags: hiddenTags, reason: .hiddenAppNotHidden)
    private let structural = WindowTagsCheck.Failure(window: 5, tags: closedTags, reason: .shownNotOrderedIn)

    @Test func theChecksAgainstTheListsAreStructuralAndTheRestPerSession() {
        #expect(WindowTagsCheck.Reason.shownNotOrderedIn.isStructural)
        #expect(WindowTagsCheck.Reason.fullListOnlyOrderedIn.isStructural)
        #expect(!WindowTagsCheck.Reason.minimizedWhileShown.isStructural)
        #expect(!WindowTagsCheck.Reason.hiddenAppNotHidden.isStructural)
        #expect(!WindowTagsCheck.Reason.minimizedDisagreesWithAX.isStructural)
    }

    // A structural failure wins over a per-⌘⇥ one found first.
    @Test func aStructuralFailureIsReportedFirst() {
        var tags = good
        tags[9] = shownTags
        var lists = spaces(tags)
        lists.shown[1] = [5]
        lists.all[1] = [5, 6, 7, 8, 9]
        var hidden = owners
        hidden[8] = false
        #expect(WindowTagsCheck.check(lists, checked: every, ownerIsHidden: hidden, axMinimized: [:])?.reason == .fullListOnlyOrderedIn)
    }

    // A window mid-minimize can still be in the shown list during the Dock animation with bit 60 already
    // set: that ⌘⇥ goes without tags, and it counts toward the three in a row, but a bit-13 failure
    // elsewhere in the same ⌘⇥ still wins.
    @Test func bit60OnAShownWindowSkipsTagsForThatSessionOnly() {
        var tags = good
        tags[5] = shownTags | (1 << 60)
        let failure = WindowTagsCheck.check(spaces(tags), checked: every, ownerIsHidden: owners, axMinimized: [:])
        #expect(failure?.reason == .minimizedWhileShown)
        var tally = WindowTagsCheck.Tally()
        #expect(tally.record(failure) == .skippedThisTime(count: 1, limit: 3))
        #expect(tally.record(failure) == .skippedThisTime(count: 2, limit: 3))
        #expect(tally.record(failure) == .turnOff)
        tags[7] = shownTags
        #expect(WindowTagsCheck.check(spaces(tags), checked: every, ownerIsHidden: owners, axMinimized: [:])?.reason
            == .fullListOnlyOrderedIn)
    }

    @Test func threePerSessionFailuresInARowTurnTheTagsOff() {
        var tally = WindowTagsCheck.Tally()
        #expect(tally.record(perSession) == .skippedThisTime(count: 1, limit: 3))
        #expect(tally.record(perSession) == .skippedThisTime(count: 2, limit: 3))
        #expect(tally.record(perSession) == .turnOff)
    }

    @Test func aPassingSessionStartsTheCountAgain() {
        var tally = WindowTagsCheck.Tally()
        _ = tally.record(perSession)
        _ = tally.record(perSession)
        #expect(tally.record(nil) == .none)
        #expect(tally.consecutive == 0)
        #expect(tally.record(perSession) == .skippedThisTime(count: 1, limit: 3))
        #expect(tally.record(perSession) == .skippedThisTime(count: 2, limit: 3))
    }

    // The lists and the tags are up to 5 ms apart, so a ⌘W or a minimize between them can trip a
    // structural check once: that ⌘⇥ goes without tags, and only two in a row turn them off.
    @Test(arguments: [WindowTagsCheck.Reason.shownNotOrderedIn, .fullListOnlyOrderedIn, .filtered])
    func twoStructuralFailuresInARowTurnTheTagsOff(reason: WindowTagsCheck.Reason) {
        let failure = WindowTagsCheck.Failure(window: 7, tags: closedTags, reason: reason)
        var once = WindowTagsCheck.Tally()
        #expect(once.record(failure) == .skippedThisTime(count: 1, limit: 2))
        #expect(once.record(nil) == .none)
        #expect(once.record(failure) == .skippedThisTime(count: 1, limit: 2))
        #expect(once.record(failure) == .turnOff)
    }

    // A per-⌘⇥ failure between two structural ones breaks the structural run, but three failing
    // ⌘⇥s in a row of any kind still turn the tags off.
    @Test func structuralFailuresMustBeConsecutive() {
        var tally = WindowTagsCheck.Tally()
        #expect(tally.record(structural) == .skippedThisTime(count: 1, limit: 2))
        #expect(tally.record(perSession) == .skippedThisTime(count: 2, limit: 3))
        #expect(tally.record(structural) == .turnOff)
        var mixed = WindowTagsCheck.Tally()
        _ = mixed.record(structural)
        _ = mixed.record(nil)
        _ = mixed.record(perSession)
        #expect(mixed.record(structural) == .skippedThisTime(count: 1, limit: 2))
    }

    @Test func theFilteredFailureNamesNoWindow() {
        #expect(WindowTagsCheck.Failure.filtered.description == "the read: no shown window of another app reads as ordered in")
        #expect(WindowTagsCheck.Reason.filtered.isStructural)
    }

    // A per-⌘⇥ failure: this ⌘⇥ uses no tags, so the closed window falls back to Accessibility, then
    // the lists' verdict, while the same scene with the check passing leaves it out by the tags.
    @Test func aPerSessionFailureFallsBackForThatSession() {
        var lists = spaces(good)
        lists.tagsReread = [7: closedTags]
        let windows: [WindowInfo] = [CGWindowID(5), 6, 7, 8].map { (id: CGWindowID) -> WindowInfo in
            let pid: pid_t = id == 8 ? 2 : 1
            return WindowInfo(ownerPID: pid, bounds: windowFrame(CGFloat(id) * 100), isOnscreen: id == 5, number: id)
        }
        func take(hidden: Bool) -> SwitcherSnapshot.Result {
            SwitcherSnapshot.take(windows: windows, apps: [AppInfo(pid: 1), AppInfo(pid: 2, isHidden: hidden)],
                                  frontmost: nil, mru: MRUList(), screens: [CGRect(x: 0, y: 0, width: 1470, height: 923)],
                                  policy: VisibilityPolicy(showMinimized: true, showHidden: true, allWindows: true),
                                  spaces: lists, ownPID: 99, now: .now, stageManager: .off)
        }
        let passing = take(hidden: true)
        #expect(passing.tagsChecked)
        #expect(passing.tagsFailure == nil)
        #expect(!passing.windows.map(\.window.number).contains(7))
        // App 2 not hidden, yet its window has bit 39: this ⌘⇥ goes without tags.
        let failing = take(hidden: false)
        #expect(failing.tagsChecked)
        #expect(failing.tagsFailure?.reason == .hiddenAppNotHidden)
        #expect(failing.windows.map(\.window.number).contains(7))
    }
}

/// From the sandbox probe (23 Nov 2026): a window with tags 0 (gone moments after Tabber's launch,
/// or WindowManager's proxies under Stage Manager) tripped the bit-13 check and turned the tags off.
@Suite struct WindowTagsCheckSampleTests {
    private let screen = CGRect(x: 0, y: 0, width: 1470, height: 923)

    /// App 1's window 5 shown and 7 closed (kept); `extra` is window 9, shown, owned by `owner`.
    private func take(extraTags: UInt64, owner: AppInfo, ownPID: pid_t = 99) -> SwitcherSnapshot.Result {
        var lists = SpaceSnapshot(current: [1], shown: [1: [5, 9]], all: [1: [5, 7, 9]])
        lists.tags = [5: shownTags, 7: closedTags, 9: extraTags]
        lists.tagsReread = [7: closedTags]
        lists.tagsStatus = .usable
        lists.tagsVerified = true
        let windows = [WindowInfo(ownerPID: 1, bounds: windowFrame(100), number: 5),
                       WindowInfo(ownerPID: owner.pid, bounds: windowFrame(500), number: 9),
                       WindowInfo(ownerPID: 1, bounds: windowFrame(900), isOnscreen: false, number: 7)]
        var apps = [AppInfo(pid: 1)]
        if owner.pid != 1 { apps.append(owner) }
        return SwitcherSnapshot.take(windows: windows, apps: apps, frontmost: nil, mru: MRUList(), screens: [screen],
                                     policy: VisibilityPolicy(showMinimized: true, allWindows: true), spaces: lists,
                                     ownPID: ownPID, now: .now, stageManager: .off)
    }

    @Test func tabbersOwnShownWindowWithNoTagsDoesntTripTheCheck() {
        let result = take(extraTags: zeroTags, owner: AppInfo(pid: 99), ownPID: 99)
        #expect(result.tagsChecked)
        #expect(result.tagsFailure == nil)
        // Nor would a non-zero value: Tabber's own windows aren't sampled.
        #expect(take(extraTags: closedTags, owner: AppInfo(pid: 99), ownPID: 99).tagsFailure == nil)
    }

    @Test func anAccessoryAppsShownWindowWithNoTagsDoesntTripTheCheck() {
        let windowManager = AppInfo(pid: 570, isRegular: false)
        #expect(take(extraTags: zeroTags, owner: windowManager).tagsFailure == nil)
        #expect(take(extraTags: closedTags, owner: windowManager).tagsFailure == nil)
    }

    // A switchable app's window with no tags at all is left out of the checks too.
    @Test func aSwitchableAppsWindowWithNoTagsIsntChecked() {
        #expect(take(extraTags: zeroTags, owner: AppInfo(pid: 3)).tagsFailure == nil)
    }

    @Test func aSwitchableAppsShownWindowWithTagsLackingBit13StillTripsItRunWide() {
        let failure = take(extraTags: closedTags, owner: AppInfo(pid: 3)).tagsFailure
        #expect(failure?.reason == .shownNotOrderedIn)
        #expect(failure?.window == 9)
        var tally = WindowTagsCheck.Tally()
        #expect(tally.record(failure) == .skippedThisTime(count: 1, limit: 2))
        #expect(tally.record(failure) == .turnOff)
    }

    // A full-list-only window with unreadable tags (no bit 32, 0 included): tags can't drop it; with
    // nothing else to go on it keeps the lists' verdict, noted as "tags: unreadable".
    @Test(arguments: [zeroTags, noBit32Tags])
    func aFullListOnlyWindowWithUnreadableTagsIsntDroppedByTags(tags: UInt64) {
        let result = takeClosed(tags: [5: shownTags, 7: tags], reread: [7: tags])
        #expect(result.windows.map(\.window.number) == [5, 7])
        #expect(result.phantoms.leftOutByTags == 0)
        #expect(result.phantoms.tagsReasons == ["unreadable": 1])
        #expect(result.phantoms.line.hasSuffix("unconfirmed 1 (tags: unreadable 1)"))
    }

    // A shown window with tags lacking bit 32 isn't checked either.
    @Test func aShownWindowWithoutBit32IsntChecked() {
        #expect(take(extraTags: noBit32Tags, owner: AppInfo(pid: 3)).tagsFailure == nil)
    }

    // The Phantoms line's reasons: a window the read didn't give, and a read found filtered.
    @Test func thePhantomsLineSaysWhyEachWindowWasKept() {
        let missing = takeClosed(tags: [5: shownTags], reread: [:])
        #expect(missing.phantoms.tagsReasons == ["missing": 1])
        let filtered = takeClosed(tags: [:], reread: [:], status: .filtered)
        #expect(filtered.windows.map(\.window.number) == [5, 7])
        // A filtered ⌘⇥ counts as a structural failure for the tally.
        #expect(filtered.tagsChecked)
        #expect(filtered.tagsFailure == .filtered)
        #expect(filtered.phantoms.line == "Phantoms: 0 left out by tags; kept by re-read 0; vetoed 0; unconfirmed 1 (tags: filtered 1)")
        let unreadable = takeClosed(tags: [:], reread: [:], status: .unreadable)
        #expect(unreadable.phantoms.tagsReasons == ["unreadable": 1])
        #expect(!unreadable.tagsChecked)
    }

    // An empty sample can't verify the tags: until a ⌘⇥ of the run has, they confirm but never drop.
    @Test func unverifiedTagsNeverDrop() {
        let unverified = takeClosed(tags: [7: closedTags], reread: [7: closedTags], verified: false)
        #expect(unverified.windows.map(\.window.number) == [5, 7])
        #expect(unverified.phantoms.tagsReasons == ["unverified": 1])
        let verified = takeClosed(tags: [7: closedTags], reread: [7: closedTags], verified: true)
        #expect(verified.windows.map(\.window.number) == [5])
        #expect(verified.phantoms.leftOutByTags == 1)
        // Confirming needs no verification: a minimized window stays minimized either way.
        let minimized = takeClosed(tags: [7: minimizedTags], reread: [:], verified: false)
        #expect(minimized.windows.map(\.state) == [.visible, .minimized])
        #expect(minimized.phantoms.isEmpty)
    }

    /// App 1's window 5 shown and 7 in the full list only, with these tags and this status.
    private func takeClosed(tags: [CGWindowID: UInt64], reread: [CGWindowID: UInt64],
                            status: WindowTags.Status = .usable, verified: Bool = true) -> SwitcherSnapshot.Result {
        var lists = SpaceSnapshot(current: [1], shown: [1: [5]], all: [1: [5, 7]])
        lists.tags = tags
        lists.tagsReread = reread
        lists.tagsStatus = status
        lists.tagsVerified = verified
        let windows = [WindowInfo(ownerPID: 1, bounds: windowFrame(100), number: 5),
                       WindowInfo(ownerPID: 1, bounds: windowFrame(900), isOnscreen: false, number: 7)]
        return SwitcherSnapshot.take(windows: windows, apps: [AppInfo(pid: 1)], frontmost: nil, mru: MRUList(),
                                     screens: [screen], policy: VisibilityPolicy(showMinimized: true, allWindows: true),
                                     spaces: lists, ownPID: 99, now: .now, stageManager: .off)
    }
}
