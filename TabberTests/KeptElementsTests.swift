import CoreGraphics
import Foundation
import Testing
@testable import Tabber

private let launched = Date(timeIntervalSinceReferenceDate: 700_000_000)

/// A stand-in Accessibility element: the window it reports, its title (changeable between reads),
/// and how it answers.
private final class FakeElement {
    var window: CGWindowID
    var title: String
    var answer: Answer = .normal

    enum Answer { case normal, invalid, notAWindow, stalls, idFails }

    init(_ window: CGWindowID, title: String = "") {
        self.window = window
        self.title = title
    }

    var handle: KeptHandle { KeptHandle(object: self) }

    /// As `WindowDetails.reread` asks: the window ID, then the role and pid, then the title.
    static func read(_ handle: KeptHandle, _ window: CGWindowID) -> KeptElements.RereadAnswer {
        let element = handle.object as! FakeElement
        switch element.answer {
        case .invalid: return .invalid
        case .notAWindow: return .mismatch
        case .stalls: return .stalled
        case .idFails: return .unverified
        case .normal: break
        }
        guard element.window == window else { return .mismatch }
        return .window(title: element.title)
    }
}

private func kept(_ elements: [FakeElement], pid: pid_t = 1) -> KeptElements {
    var kept = KeptElements()
    for element in elements { kept.keep(element.handle, pid: pid, launchDate: launched, window: element.window) }
    return kept
}

private func reread(_ kept: KeptElements, pid: pid_t = 1, reported: Set<CGWindowID> = []) -> KeptElements.RereadResult {
    KeptElements.reread(kept.rereads(pid: pid, launchDate: launched, reported: reported), isPast: { false },
                        read: FakeElement.read)
}

@Suite struct KeptElementsStoreTests {
    @Test func aKeptWindowIsRereadOnlyWhenAXWindowsDidntListIt() {
        let store = kept([FakeElement(184), FakeElement(185)])
        #expect(Set(store.rereads(pid: 1, launchDate: launched, reported: [185]).map(\.window)) == [184])
        #expect(store.rereads(pid: 1, launchDate: launched, reported: [184, 185]).isEmpty)
        // Another launch of the pid, or another pid: nothing.
        #expect(store.rereads(pid: 1, launchDate: launched.addingTimeInterval(1), reported: []).isEmpty)
        #expect(store.rereads(pid: 2, launchDate: launched, reported: []).isEmpty)
    }

    @Test func atMostSixteenAreRereadMostRecentlyUsedFirst() {
        var store = kept((1...40).map { FakeElement(CGWindowID($0)) })
        store.touch(pid: 1, window: 3)
        let rereads = store.rereads(pid: 1, launchDate: launched, reported: [])
        #expect(rereads.count == KeptElements.quickLimit)
        #expect(rereads.first?.window == 3)
        #expect(rereads.dropFirst().first?.window == 40)
    }

    @Test func theLeastRecentlyUsedGoFirstPastEachLimit() {
        var store = kept((1...70).map { FakeElement(CGWindowID($0)) })
        #expect(store.entries.count == KeptElements.perAppLimit)
        #expect(store.handle(pid: 1, launchDate: launched, window: 1) == nil)
        #expect(store.handle(pid: 1, launchDate: launched, window: 70) != nil)
        // Touched, an old one stays while the next least recent goes.
        store.touch(pid: 1, window: 7)
        store.keep(FakeElement(71).handle, pid: 1, launchDate: launched, window: 71)
        #expect(store.handle(pid: 1, launchDate: launched, window: 7) != nil)
        #expect(store.handle(pid: 1, launchDate: launched, window: 8) == nil)
        // The total: five apps of 60 keep 256 in all, the first app's oldest gone.
        var many = KeptElements()
        for pid in pid_t(1)...5 {
            for window in 1...60 { many.keep(FakeElement(CGWindowID(window)).handle, pid: pid, launchDate: launched,
                                              window: CGWindowID(window)) }
        }
        #expect(many.entries.count == KeptElements.totalLimit)
        #expect(many.handle(pid: 1, launchDate: launched, window: 1) == nil)
        #expect(many.handle(pid: 5, launchDate: launched, window: 60) != nil)
    }

    // A pid macOS gave to a new process: the old launch's elements go.
    @Test func aNewLaunchOfThePidReplacesTheOld() {
        var store = kept([FakeElement(184), FakeElement(185)])
        store.keep(FakeElement(900).handle, pid: 1, launchDate: launched.addingTimeInterval(5), window: 900)
        #expect(store.windows(pid: 1, launchDate: launched).isEmpty)
        #expect(store.windows(pid: 1, launchDate: launched.addingTimeInterval(5)) == [900])
    }

    @Test func aWindowGoneFromTheRawListIsDropped() {
        var store = kept([FakeElement(184), FakeElement(185)])
        store.keep(FakeElement(7).handle, pid: 2, launchDate: launched, window: 7)
        // Pid 2 has no windows in the list at all.
        let dropped = store.prune(windowNumbers: [1: [184, 3]], shown: nil, listed: [:])
        #expect(dropped == 2)
        #expect(store.windows(pid: 1, launchDate: launched) == [184])
        #expect(store.windows(pid: 2, launchDate: launched).isEmpty)
    }

    // A closed window its app keeps (Activity Monitor's after ⌘W): neither listed nor shown, so not
    // re-read until it shows again.
    @Test func aWindowNeitherListedNorShownSleepsUntilItShows() {
        var store = kept([FakeElement(184), FakeElement(700)])
        store.prune(windowNumbers: [1: [184, 700]], shown: [184], listed: [1: []])
        #expect(store.rereads(pid: 1, launchDate: launched, reported: []).map(\.window) == [184])
        #expect(store.counts.dormant == 1)
        // Without the spaces read, nothing changes.
        store.prune(windowNumbers: [1: [184, 700]], shown: nil, listed: [:])
        #expect(store.counts.dormant == 1)
        // Shown on another desktop again, or listed by AXWindows: awake.
        store.prune(windowNumbers: [1: [184, 700]], shown: [184, 700], listed: [:])
        #expect(store.counts.dormant == 0)
        store.prune(windowNumbers: [1: [184, 700]], shown: [184], listed: [1: [700]])
        #expect(store.counts.dormant == 0)
        // Kept again (AXWindows read it): awake too.
        store.prune(windowNumbers: [1: [184, 700]], shown: [184], listed: [:])
        store.keep(FakeElement(700).handle, pid: 1, launchDate: launched, window: 700)
        #expect(store.counts.dormant == 0)
    }

    @Test func aQuitAppAndAResetForgetEverything() {
        var store = kept([FakeElement(184)])
        store.keep(FakeElement(7).handle, pid: 2, launchDate: launched, window: 7)
        store.remove(pid: 1)
        #expect(store.windows(pid: 1, launchDate: launched).isEmpty)
        #expect(store.windows(pid: 2, launchDate: launched) == [7])
        store.reset()
        #expect(store.entries.isEmpty)
    }

    @Test func noWindowZeroIsKept() {
        var store = KeptElements()
        store.keep(FakeElement(0).handle, pid: 1, launchDate: launched, window: 0)
        #expect(store.entries.isEmpty)
    }
}

@Suite struct KeptElementsRereadTests {
    // The owner: Safari's titles change often. The store holds no title; each ⌘⇥ reads it live.
    @Test func aTitleChangedBetweenReadsShowsTheNewTitle() {
        let safari = FakeElement(184, title: "Apple")
        let store = kept([safari])
        #expect(reread(store).windows.map(\.title) == ["Apple"])
        safari.title = "Tabber - GitHub"
        #expect(reread(store).windows.map(\.title) == ["Tabber - GitHub"])
    }

    // The reviewer's must-fix: what AXWindows didn't list is remote, so rule 5 applies (a shown list)
    // and it never feeds `refine`, the veto or the AXMinimized check.
    @Test func rereadWindowsAreRemoteNotMinimizedAndUnframed() {
        let result = reread(kept([FakeElement(184, title: "Far")]))
        #expect(result.windows == [{
            var window = AccessibilityWindow(frame: .null, isMinimized: false, title: "Far", reportedWindowID: 184)
            window.isRemote = true
            return window
        }()])
        #expect(result.used == [184])
        #expect(result.valid == 1)
    }

    @Test func anInvalidElementIsDropped() {
        let gone = FakeElement(184)
        gone.answer = .invalid
        var store = kept([gone, FakeElement(185)])
        let result = reread(store)
        #expect(result.dropped == [184: .invalid])
        store.apply(result, pid: 1)
        #expect(store.windows(pid: 1, launchDate: launched) == [185])
    }

    // A window ID reused, or an element that's no window of the app any more: dropped.
    @Test func anElementReportingAnotherWindowIsDropped() {
        let reused = FakeElement(184)
        reused.window = 999
        let notAWindow = FakeElement(185)
        notAWindow.answer = .notAWindow
        var store = kept([FakeElement(184), FakeElement(185)])
        store.keep(reused.handle, pid: 1, launchDate: launched, window: 184)
        store.keep(notAWindow.handle, pid: 1, launchDate: launched, window: 185)
        let result = reread(store)
        #expect(result.dropped == [184: .mismatch, 185: .mismatch])
        #expect(result.windows.isEmpty)
        store.apply(result, pid: 1)
        #expect(store.entries.isEmpty)
    }

    @Test func anIDCallThatFailsOtherwiseLeavesItUnshownButKept() {
        let flaky = FakeElement(184)
        flaky.answer = .idFails
        var store = kept([flaky])
        let result = reread(store)
        #expect(result.windows.isEmpty)
        #expect(result.unverified == 1)
        store.apply(result, pid: 1)
        #expect(store.windows(pid: 1, launchDate: launched) == [184])
    }

    // A stall at ⌘⇥ (the 20 ms slice) or reading ahead: the read stands with what was re-read; the
    // pid's re-reads pause until the next read-ahead.
    @Test(arguments: [RemoteWindowScan.quickSlice, .milliseconds(150)])
    func aStallStopsTheRereadsKeepsWhatWasReadAndPauses(slice: Duration) {
        let clock = ContinuousClock()
        let end = clock.now + slice
        let slow = FakeElement(185)
        slow.answer = .stalls
        var store = kept([FakeElement(186, title: "Third"), slow, FakeElement(184, title: "First")])
        let result = KeptElements.reread(store.rereads(pid: 1, launchDate: launched, reported: []),
                                         isPast: { clock.now >= end }, read: FakeElement.read)
        #expect(result.stalled)
        #expect(result.windows.map(\.title) == ["First"])
        #expect(result.tried == 2)
        store.apply(result, pid: 1)
        #expect(store.rereads(pid: 1, launchDate: launched, reported: []).isEmpty)
        // The stall drops nothing.
        #expect(store.windows(pid: 1, launchDate: launched) == [184, 185, 186])
        store.resumeAll()
        #expect(store.rereads(pid: 1, launchDate: launched, reported: []).count == 3)
    }

    @Test func theSliceIsCheckedBeforeEachElement() {
        let store = kept([FakeElement(184), FakeElement(185), FakeElement(186)])
        var checks = 0
        let result = KeptElements.reread(store.rereads(pid: 1, launchDate: launched, reported: []), isPast: {
            checks += 1
            return checks > 2
        }, read: FakeElement.read)
        #expect(result.tried == 2)
        #expect(!result.stalled)
    }

    @Test func aLateAnswerStopsWithoutAStall() {
        var answers = 0
        let store = kept([FakeElement(184), FakeElement(185)])
        let result = KeptElements.reread(store.rereads(pid: 1, launchDate: launched, reported: []), isPast: { false }) { _, _ in
            answers += 1
            return answers == 1 ? .window(title: "A") : .late
        }
        #expect(!result.stalled)
        #expect(result.tried == 2)
        #expect(result.windows.count == 1)
    }

    @Test func theCountsAddUp() {
        let gone = FakeElement(184)
        gone.answer = .invalid
        let flaky = FakeElement(185)
        flaky.answer = .idFails
        let reused = FakeElement(1) // kept as window 186, now another window's ID
        var store = kept([gone, flaky, FakeElement(187)])
        store.keep(reused.handle, pid: 1, launchDate: launched, window: 186)
        var counts = KeptCounts()
        counts.add(reread(store))
        var other = KeptCounts()
        other.stalled = 1
        counts.add(other)
        #expect(counts == KeptCounts(read: 4, valid: 1, invalid: 1, mismatch: 1, unverified: 1, stalled: 1))
        #expect(counts.line == "Kept elements: 4 read, 1 valid; dropped 1 invalid, 1 mismatched; 1 unverified; 1 stalled")
    }
}

@Suite struct KeptElementsGateTests {
    @Test func eachGuardTurnsItOffInOrder() {
        #expect(KeptElementsGate.status(osMajor: 27, windowIDs: true) == .available)
        #expect(KeptElementsGate.status(osMajor: 28, windowIDs: false) == .untestedMacOS)
        #expect(KeptElementsGate.status(osMajor: 28, windowIDs: true) == .untestedMacOS)
        #expect(KeptElementsGate.status(osMajor: 27, windowIDs: false) == .noWindowIDs)
    }
}

/// Through the snapshot: a kept element re-read for a window shown on another desktop titles it; one
/// for a closed window an app keeps (in a full list only) doesn't, and is no veto.
@Suite struct KeptElementsSnapshotTests {
    private static let closedTags: UInt64 = 0x0200_0001_0048_0001

    @Test func keptElementsAreHeldToRuleFive() {
        let windows = [WindowInfo(ownerPID: 1, bounds: windowFrame(100), isOnscreen: true, number: 5),
                       WindowInfo(ownerPID: 1, bounds: windowFrame(600), isOnscreen: false, number: 184),
                       WindowInfo(ownerPID: 1, bounds: windowFrame(900), isOnscreen: false, number: 700)]
        var spaces = SpaceSnapshot(current: [1], shown: [1: [5], 3: [184]], all: [1: [5, 700], 3: [184]],
                                   fullScreen: [3])
        spaces.tags = [5: 0x0300_0001_0048_2001, 700: Self.closedTags]
        spaces.tagsReread = [700: Self.closedTags]
        spaces.tagsStatus = .usable
        spaces.tagsVerified = true
        let here = AccessibilityWindow(frame: windowFrame(100), isMinimized: false, title: "Here", reportedWindowID: 5)
        let rereads = reread(kept([FakeElement(184, title: "Full screen"), FakeElement(700, title: "Kept")]))
        let details = WindowDetailsSnapshot(windows: [1: [here] + rereads.windows], launchDates: [1: launched],
                                            windowNumbers: [1: [5, 184, 700]])
        let policy = VisibilityPolicy(showMinimized: true, showHidden: true, allDesktops: true, allWindows: true,
                                      fullScreen: true)
        let result = SwitcherSnapshot.take(windows: windows, apps: [AppInfo(pid: 1, launchDate: launched)],
                                           frontmost: nil, mru: MRUList(),
                                           screens: [CGRect(x: 0, y: 0, width: 1470, height: 923)], policy: policy,
                                           spaces: spaces, ownPID: 99, now: launched.addingTimeInterval(60),
                                           details: details, stageManager: .off)
        #expect(result.titles == [5: "Here", 184: "Full screen"])
        #expect(result.windows.map(\.window.number) == [5, 184])
        #expect(result.phantoms.vetoedByAX == 0)
        #expect(result.phantoms.leftOutByTags == 1)
    }
}

/// 1.1.2: a contradicted AXWindows element (rule 4: Safari's full-screen window with its sidebar open,
/// its frame matching another of Safari's windows) is never kept, and its window's element kept before
/// this ⌘⇥ stands in for it, re-verified, as a remote element.
@Suite struct KeptElementsStandInTests {
    private func element(_ id: CGWindowID?, title: String = "", frame: CGRect = windowFrame(100)) -> AccessibilityWindow {
        AccessibilityWindow(frame: frame, isMinimized: false, title: title, reportedWindowID: id)
    }

    @Test func aContradictedElementIsNeverKept() {
        var store = KeptElements()
        _ = store.beginRead()
        store.stage([184: FakeElement(184).handle, 185: FakeElement(185).handle], pid: 1, launchDate: launched)
        // The snapshot accepted 185 only: 184 was contradicted.
        #expect(store.commitPending(accepted: [1: [185]]) == 1)
        #expect(store.windows(pid: 1, launchDate: launched) == [185])
        #expect(store.pending.isEmpty)
    }

    @Test func whatNoSnapshotAcceptedIsDroppedByTheNextRead() {
        var store = KeptElements()
        _ = store.beginRead()
        store.stage([184: FakeElement(184).handle], pid: 1, launchDate: launched)
        _ = store.beginRead()
        #expect(store.pending.isEmpty)
        #expect(store.commitPending(accepted: [1: [184]]) == 0)
        #expect(store.entries.isEmpty)
    }

    // Only an element kept before this ⌘⇥ stands in, first, awake or not.
    @Test func onlyAnElementKeptBeforeThisReadStandsIn() {
        var store = KeptElements()
        _ = store.beginRead()
        store.keep(FakeElement(184).handle, pid: 1, launchDate: launched, window: 184)
        store.prune(windowNumbers: [1: [184, 186]], shown: [], listed: [:]) // asleep
        let now = store.beginRead()
        store.keep(FakeElement(186).handle, pid: 1, launchDate: launched, window: 186) // kept in this read
        store.keep(FakeElement(190).handle, pid: 1, launchDate: launched, window: 190)
        let rereads = store.rereads(pid: 1, launchDate: launched, reported: [], contradicted: [184, 186], before: now)
        #expect(rereads.first?.window == 184)
        #expect(!rereads.contains { $0.window == 186 })
        #expect(rereads.map(\.window) == [184, 190])
    }

    @Test func noElementKeptBeforeMeansNoStandIn() {
        var store = KeptElements()
        let now = store.beginRead()
        let rereads = store.rereads(pid: 1, launchDate: launched, reported: [5], contradicted: [184], before: now)
        #expect(rereads.isEmpty)
    }

    // A contradicted read never refreshes a kept entry: the stand-in, used, isn't touched.
    @Test func aStandInIsNotRefreshedByUse() {
        var store = kept([FakeElement(184), FakeElement(185)])
        let before = store.entries[KeptElements.Key(pid: 1, window: 184)]?.lastUse
        let result = KeptElements.RereadResult(used: [184, 185])
        store.apply(result, pid: 1, standIns: [184])
        #expect(store.entries[KeptElements.Key(pid: 1, window: 184)]?.lastUse == before)
        #expect(store.entries[KeptElements.Key(pid: 1, window: 185)]!.lastUse > before!)
    }

    @Test func aValidStandInReplacesTheContradictedElement() {
        let ax = [element(5, title: "Here"), element(184, title: "Stale frame")]
        let standIn = reread(kept([FakeElement(184, title: "Safari page")]))
        let merged = KeptElements.merge(ax, standIn, contradicted: [184])
        #expect(merged.map(\.reportedWindowID) == [5, nil, 184])
        #expect(merged.last?.isRemote == true)
        #expect(merged.last?.title == "Safari page")
        // Without a valid stand-in the contradicted element stays as it was.
        let failed = KeptElements.merge(ax, KeptElements.RereadResult(), contradicted: [184])
        #expect(failed == ax)
    }

    @Test func anActionUsesTheKeptElementNeverTheContradictedOne() {
        // The AXWindows read: 184's element contradicted (no accepted ID), 185's accepted.
        #expect(KeptElements.actionSource(accepted: [nil, 185], window: 184) == .kept)
        #expect(KeptElements.actionSource(accepted: [nil, 185], window: 185) == .axWindows(1))
    }

    @Test func aResetDropsWhatsPending() {
        var store = KeptElements()
        _ = store.beginRead()
        store.stage([184: FakeElement(184).handle], pid: 1, launchDate: launched)
        store.reset()
        #expect(store.pending.isEmpty)
    }
}

/// Through the snapshot: Safari full screen with its sidebar open
/// (window 3116, 1324×923 offset), its AXWindows element's frame matching another Safari window.
@Suite struct KeptElementsStandInSnapshotTests {
    private let windows = [WindowInfo(ownerPID: 1, bounds: CGRect(x: 68, y: 33, width: 1324, height: 923),
                                      isOnscreen: false, number: 3116),
                           WindowInfo(ownerPID: 1, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                      isOnscreen: false, number: 3200)]
    private var spaces: SpaceSnapshot {
        SpaceSnapshot(current: [1], shown: [1: [], 3: [3116, 3200]], all: [3: [3116, 3200]], fullScreen: [3])
    }

    private func take(_ elements: [AccessibilityWindow]) -> SwitcherSnapshot.Result {
        let details = WindowDetailsSnapshot(windows: [1: elements], launchDates: [1: launched],
                                            windowNumbers: [1: [3116, 3200]])
        return SwitcherSnapshot.take(windows: windows, apps: [AppInfo(pid: 1, launchDate: launched)], frontmost: nil,
                                     mru: MRUList(), screens: [CGRect(x: 0, y: 0, width: 1470, height: 956)],
                                     policy: VisibilityPolicy(showMinimized: true, showHidden: true, allDesktops: true,
                                                              allWindows: true, fullScreen: true),
                                     spaces: spaces, ownPID: 99, now: launched.addingTimeInterval(60), details: details)
    }

    /// AXWindows' element for 3116 reports the full display, 3200's frame.
    private var contradicted: AccessibilityWindow {
        AccessibilityWindow(frame: CGRect(x: 0, y: 0, width: 1470, height: 956), isMinimized: false, title: "Page",
                            reportedWindowID: 3116)
    }

    @Test func withoutAStandInTheWindowIsUntitledAndItsElementNotAccepted() {
        let result = take([contradicted])
        #expect(result.titles[3116] == nil)
        #expect(result.idContradictions == 1)
        #expect(result.acceptedAX[1]?.contains(3116) != true)
        #expect(result.contradictionNotes.map(\.line) == [
            "Window IDs: contradicted: element reports 3116 (frame 0,0 1470×956, minimized false); its frame matches "
                + "window 3200 (frame 0,0 1470×956); 3116 is on: full-screen space"])
    }

    @Test func withAValidStandInTheWindowIsTitled() {
        let standIn = reread(kept([FakeElement(3116, title: "Page")]))
        let merged = KeptElements.merge([contradicted], standIn, contradicted: [3116])
        let result = take(merged)
        #expect(result.titles[3116] == "Page")
        #expect(result.idContradictions == 0)
        // A kept element is remote: never accepted as AXWindows', so never kept again from this read.
        #expect(result.acceptedAX[1]?.contains(3116) != true)
    }
}
