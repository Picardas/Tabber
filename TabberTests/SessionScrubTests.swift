import CoreGraphics
import Foundation
import Testing
@testable import Tabber

@Suite struct SessionScrubTests {
    private let frame = CGRect(x: 0, y: 0, width: 400, height: 300)

    private func inputs() -> SessionInputs {
        let apps = [AppInfo(pid: 812), AppInfo(pid: 455), AppInfo(pid: 9000)]
        let windows = [WindowInfo(ownerPID: 812, bounds: frame, number: 1), WindowInfo(ownerPID: 455, bounds: frame, number: 2),
                       WindowInfo(ownerPID: 77, bounds: frame, number: 3)]
        let entries = windows.map {
            SessionInputs.WindowEntry(number: $0.number, ownerPID: $0.ownerPID, layer: 0, bounds: frame, alpha: 1,
                                      isOnscreen: true)
        }
        let details = WindowDetailsSnapshot(
            windows: [812: [AccessibilityWindow(frame: frame, isMinimized: false, title: "Bank statement.pdf", windowID: 1),
                            AccessibilityWindow(frame: frame, isMinimized: true, title: "", windowID: nil)],
                      455: [AccessibilityWindow(frame: frame, isMinimized: false, title: "Windower A 1", windowID: 2)]],
            launchDates: [812: Date(timeIntervalSinceReferenceDate: 1)], windowNumbers: [812: [1], 455: [2], 77: [3]])
        return SessionInputs(windows: windows, windowEntries: entries, apps: apps, frontmost: apps[1], screens: [frame],
                             policy: VisibilityPolicy(), spaces: nil, details: details, stageManager: .off, ownPID: 4242)
    }

    @Test func everyTitleBecomesAPlaceholderExceptTheFixtures() {
        let (scrubbed, map) = SessionScrub.scrub(inputs(), keepingTitlesOf: [455])
        let titles = scrubbed.details!.windows.mapValues { $0.map(\.title) }
        #expect(titles[map[812]!] == ["title-1", "title-2"])
        #expect(titles[map[455]!] == ["Windower A 1"])
        #expect(SessionScrub.isPlaceholder("title-12"))
        #expect(!SessionScrub.isPlaceholder("title-x"))
        #expect(!SessionScrub.isPlaceholder("Bank statement.pdf"))
    }

    @Test func noRealPidIsLeft() {
        let original = inputs()
        let (scrubbed, map) = SessionScrub.scrub(original)
        // The apps in order, then the frontmost (already one), then the others met.
        #expect(map[812] == 1001 && map[455] == 1002 && map[9000] == 1003)
        let real: Set<pid_t> = [812, 455, 9000, 77, 4242]
        var seen = Set(scrubbed.apps.map(\.pid))
        seen.formUnion(scrubbed.windows.map(\.ownerPID))
        seen.formUnion(scrubbed.windowEntries!.compactMap(\.ownerPID))
        seen.formUnion(scrubbed.details!.windows.keys)
        seen.formUnion(scrubbed.details!.launchDates.keys)
        seen.formUnion(scrubbed.details!.windowNumbers.keys)
        seen.insert(scrubbed.ownPID)
        seen.insert(scrubbed.frontmost!.pid)
        #expect(seen.isDisjoint(with: real))
        #expect(seen.allSatisfy { $0 >= SessionScrub.firstPID })
    }

    @Test func theListIsTheSameUnderTheStandIns() {
        let original = inputs()
        let (scrubbed, map) = SessionScrub.scrub(original)
        let before = SwitcherSnapshot.take(original, mru: MRUList(), now: .distantFuture).items
        let after = SwitcherSnapshot.take(scrubbed, mru: MRUList(), now: .distantFuture).items
        #expect(after == before.map { map[$0]! })
        // And through the raw entries too.
        #expect(scrubbed.parsingEntries().windows == scrubbed.windows)
    }

    @Test func theSameSceneScrubsTheSameWay() {
        #expect(SessionScrub.scrub(inputs()).0 == SessionScrub.scrub(inputs()).0)
    }
}
