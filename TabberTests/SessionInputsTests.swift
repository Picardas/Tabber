import CoreGraphics
import Foundation
import Testing
@testable import Tabber

@Suite struct SessionInputsTests {
    /// A hand-written ⌘⇥: three apps, one minimized window known by its tags, a title read.
    private func sample() -> SessionInputs {
        let frame = CGRect(x: 100, y: 100, width: 400, height: 300)
        let windows = [WindowInfo(ownerPID: 11, bounds: frame, number: 101),
                       WindowInfo(ownerPID: 12, bounds: frame, isOnscreen: false, number: 102),
                       WindowInfo(ownerPID: 13, layer: 3, bounds: frame, number: 103)]
        let launch = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let apps = [AppInfo(pid: 11, launchDate: launch), AppInfo(pid: 12, launchDate: launch),
                    AppInfo(pid: 13, isHidden: true, launchDate: launch)]
        var spaces = SpaceSnapshot(current: [1], shown: [1: [101, 103]], all: [1: [101, 102, 103]])
        spaces.tags = [102: 0x1300_0001_0048_0001, 101: 0x0300_0001_0048_2001]
        spaces.tagsStatus = .usable
        spaces.tagsVerified = true
        let details = WindowDetailsSnapshot(
            windows: [11: [AccessibilityWindow(frame: frame, isMinimized: false, title: "title-1", windowID: 101)]],
            launchDates: [11: launch], windowNumbers: [11: [101], 12: [102], 13: [103]])
        return SessionInputs(windows: windows, apps: apps, frontmost: apps[0], screens: [CGRect(x: 0, y: 0, width: 1470, height: 923)],
                             policy: VisibilityPolicy(showMinimized: true, showHidden: true, allDesktops: true,
                                                      allWindows: true, fullScreen: true),
                             spaces: spaces, details: details, stageManager: .off, ownPID: 99)
    }

    @Test func takeOnTheInputsIsTheSameAsTakeOnTheirParts() {
        let inputs = sample()
        let now = Date(timeIntervalSinceReferenceDate: 800_000_100)
        let whole = SwitcherSnapshot.take(inputs, mru: MRUList(), now: now)
        let parts = SwitcherSnapshot.take(windows: inputs.windows, apps: inputs.apps, frontmost: inputs.frontmost,
                                          mru: MRUList(), screens: inputs.screens, policy: inputs.policy,
                                          spaces: inputs.spaces, ownPID: inputs.ownPID, now: now,
                                          details: inputs.details, stageManager: inputs.stageManager)
        #expect(whole.items == parts.items)
        #expect(whole.windows == parts.windows)
        #expect(whole.titles == parts.titles)
        #expect(whole.mru == parts.mru)
    }

    @Test func itSurvivesJSON() throws {
        let inputs = sample()
        let data = try JSONEncoder().encode(inputs)
        #expect(try JSONDecoder().decode(SessionInputs.self, from: data) == inputs)
        #expect(inputs.schema == SessionInputs.schemaVersion)
    }

    @Test func rawEntriesGoThroughTheAppsParser() {
        let frame = CGRect(x: 10, y: 20, width: 300, height: 200)
        let entries = [
            SessionInputs.WindowEntry(number: 7, ownerPID: 11, layer: 0, bounds: frame, alpha: 1, isOnscreen: true),
            // Not ordered in: the key is absent, as in the window server's list.
            SessionInputs.WindowEntry(number: 8, ownerPID: 11, layer: 0, bounds: frame, alpha: 0.5, isOnscreen: nil),
            // A menu's layer: skipped, as the app's parser skips it.
            SessionInputs.WindowEntry(number: 9, ownerPID: 11, layer: 101, bounds: frame, alpha: 1, isOnscreen: true),
            // No bounds: refused.
            SessionInputs.WindowEntry(number: 10, ownerPID: 11, layer: 0, bounds: nil, alpha: 1, isOnscreen: true),
        ]
        var inputs = sample()
        inputs.windowEntries = entries
        let parsed = inputs.parsingEntries().windows
        #expect(parsed == [WindowInfo(ownerPID: 11, bounds: frame, number: 7),
                           WindowInfo(ownerPID: 11, alpha: 0.5, bounds: frame, isOnscreen: false, number: 8)])
        // An entry made from a raw dictionary keeps just these keys.
        let raw = entries[0].dictionary
        #expect(SessionInputs.WindowEntry(raw) == entries[0])
    }

    @Test func withoutEntriesTheWindowsStand() {
        let inputs = sample()
        #expect(inputs.parsingEntries() == inputs)
    }
}
