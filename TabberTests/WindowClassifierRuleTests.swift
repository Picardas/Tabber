import CoreGraphics
import Foundation
import Testing
@testable import Tabber

// Window-tag classification rules: the tags decide windows in a full list only, and without
// usable tags the lists' verdict stands. For each kind of window, across the tags' cases.

private nonisolated let shownTags: UInt64 = 0x0300_0001_0048_2001
private nonisolated let minimizedTags: UInt64 = 0x1300_0001_0048_0001
private nonisolated let closedTags: UInt64 = 0x0300_0001_0048_0001
private nonisolated let hiddenTags: UInt64 = 0x0300_0081_0048_0001

private let screen = CGRect(x: 0, y: 0, width: 1470, height: 923)

/// The scene: desktop 1 (current) and 2, and a full-screen space 3.
private enum Scene {
    // App 1, not hidden.
    static let here: CGWindowID = 10        // shown on this desktop, on screen
    static let elsewhere: CGWindowID = 11   // shown on desktop 2
    static let minimized: CGWindowID = 12   // minimized: full list only, bit 60
    static let closed: CGWindowID = 13      // closed (kept): full list only, no bits
    static let backgroundTab: CGWindowID = 18 // in no list
    // App 2, hidden.
    static let hidden: CGWindowID = 14       // full list only, bit 39
    static let hiddenClosed: CGWindowID = 15 // full list only, no bits (720 in the spike)
    // App 3, hidden and full screen.
    static let hiddenFullScreen: CGWindowID = 16 // in the full-screen space's full list only, bit 39
    // App 4, full screen.
    static let fullScreen: CGWindowID = 17   // shown in space 3

    static let frames: [CGWindowID: CGFloat] = [here: 0, elsewhere: 100, minimized: 200, closed: 300, hidden: 400,
                                                hiddenClosed: 500, hiddenFullScreen: 600, fullScreen: 700,
                                                backgroundTab: 800]
    static let owners: [CGWindowID: pid_t] = [here: 1, elsewhere: 1, minimized: 1, closed: 1, backgroundTab: 1,
                                              hidden: 2, hiddenClosed: 2, hiddenFullScreen: 3, fullScreen: 4]

    static func window(_ id: CGWindowID) -> WindowInfo {
        WindowInfo(ownerPID: owners[id]!, bounds: windowFrame(frames[id]!), isOnscreen: id == here, number: id)
    }

    static var windows: [WindowInfo] { owners.keys.sorted().map(window) }

    static func spaces(tags: RuleTagsCase) -> SpaceSnapshot {
        var spaces = SpaceSnapshot(current: [1], shown: [1: [here], 2: [elsewhere], 3: [fullScreen]],
                                   all: [1: [here, minimized, closed, hidden, hiddenClosed], 2: [elsewhere],
                                         3: [fullScreen, hiddenFullScreen]],
                                   fullScreen: [3])
        spaces.tags = [here: shownTags, minimized: minimizedTags, closed: closedTags, hidden: hiddenTags,
                       hiddenClosed: closedTags, hiddenFullScreen: hiddenTags]
        spaces.tagsReread = [closed: tags == .rereadDisagrees ? minimizedTags : closedTags, hiddenClosed: closedTags]
        spaces.tagsStatus = .usable
        spaces.tagsVerified = true
        return spaces
    }
}

/// The tags' cases: usable and allowed to drop; usable but not (Stage Manager on or unknown, the
/// re-read disagreeing); not usable (for any reason: gate, kill switch, sanity, late, cap, stale lists).
enum RuleTagsCase: CaseIterable {
    case mayDrop, stageManagerOn, stageManagerUnknown, rereadDisagrees, notUsable

    var usable: Bool { self != .notUsable }
    var stageManager: StageManagerState {
        switch self {
        case .stageManagerOn: .on
        case .stageManagerUnknown: .unknown
        default: .off
        }
    }

    var mayDrop: Bool { self == .mayDrop }
}

private func classifier(tags: RuleTagsCase, mappedByAX: Set<CGWindowID> = [], staleLists: Bool = false,
                        tagsReason: String = "late") -> WindowClassifier {
    var spaces = Scene.spaces(tags: tags)
    spaces.isStale = staleLists
    let evidence = WindowClassifier.Evidence(tagsUsable: tags.usable, tagsReason: tagsReason,
                                             stageManager: tags.stageManager, mappedByAX: mappedByAX)
    return WindowClassifier(spaces: spaces, screens: [screen], evidence: evidence)
}

private func hidden(_ window: CGWindowID) -> Bool { Scene.owners[window]! == 2 || Scene.owners[window]! == 3 }

private func verdict(of window: CGWindowID, tags: RuleTagsCase, mappedByAX: Set<CGWindowID> = [],
                     staleLists: Bool = false) -> WindowClassifier.Verdict {
    classifier(tags: tags, mappedByAX: mappedByAX, staleLists: staleLists)
        .verdict(of: Scene.window(window), appIsHidden: hidden(window))
}

private func state(of window: CGWindowID, tags: RuleTagsCase, mappedByAX: Set<CGWindowID> = [],
                   staleLists: Bool = false) -> WindowState {
    verdict(of: window, tags: tags, mappedByAX: mappedByAX, staleLists: staleLists).state
}

@Suite struct WindowClassifierRuleTests {
    @Test(arguments: RuleTagsCase.allCases)
    func shownWindowsDontAskTheTags(tags: RuleTagsCase) {
        #expect(state(of: Scene.here, tags: tags) == .visible)
        #expect(state(of: Scene.elsewhere, tags: tags) == .otherDesktop)
        #expect(state(of: Scene.fullScreen, tags: tags) == .fullScreen)
    }

    @Test(arguments: RuleTagsCase.allCases)
    func aMinimizedWindowStaysMinimized(tags: RuleTagsCase) {
        #expect(state(of: Scene.minimized, tags: tags) == .minimized)
    }

    // Left out only by tags that may drop; otherwise the lists' verdict, minimized, stands.
    @Test(arguments: RuleTagsCase.allCases)
    func aClosedWindowIsLeftOutOnlyByTagsThatMayDrop(tags: RuleTagsCase) {
        #expect(state(of: Scene.closed, tags: tags) == (tags.mayDrop ? .helper : .minimized))
    }

    @Test(arguments: RuleTagsCase.allCases)
    func aHiddenAppsWindowStaysHidden(tags: RuleTagsCase) {
        #expect(state(of: Scene.hidden, tags: tags) == .hidden)
    }

    // Its re-read agrees in every case here, so only Stage Manager or unusable tags keep it.
    @Test(arguments: RuleTagsCase.allCases)
    func aHiddenAppsClosedWindowIsLeftOutOnlyByTagsThatMayDrop(tags: RuleTagsCase) {
        let mayDrop = tags.usable && tags.stageManager == .off
        #expect(state(of: Scene.hiddenClosed, tags: tags) == (mayDrop ? .helper : .hidden))
    }

    // A hidden full-screen app's window is in the full-screen space's list, not an ordinary one: today's rule.
    @Test(arguments: RuleTagsCase.allCases)
    func aHiddenFullScreenAppKeepsTodaysRule(tags: RuleTagsCase) {
        #expect(state(of: Scene.hiddenFullScreen, tags: tags) == .hidden)
    }

    @Test(arguments: RuleTagsCase.allCases)
    func aBackgroundTabInNoListStaysOut(tags: RuleTagsCase) {
        #expect(state(of: Scene.backgroundTab, tags: tags) == .helper)
    }

    // A stale read has no tags: today's verdicts.
    @Test(arguments: RuleTagsCase.allCases)
    func staleListsKeepTodaysVerdict(tags: RuleTagsCase) {
        #expect(state(of: Scene.closed, tags: tags, staleLists: true) == .minimized)
        #expect(state(of: Scene.hiddenClosed, tags: tags, staleLists: true) == .hidden)
        #expect(state(of: Scene.backgroundTab, tags: tags, staleLists: true) == .offscreenUnknown)
    }

    // Each reason tags aren't usable gives today's verdict, noted with that reason.
    @Test(arguments: ["gate", "disabled", "sanity", "late", "stuck", "capped", "filtered", "unreadable", "stale lists"])
    func unusableTagsGiveTodaysVerdictWithTheirReason(reason: String) {
        let classifier = WindowClassifier(spaces: Scene.spaces(tags: .notUsable), screens: [screen],
                                          evidence: WindowClassifier.Evidence(tagsReason: reason, stageManager: .off))
        let verdict = classifier.verdict(of: Scene.window(Scene.closed), appIsHidden: false)
        #expect(verdict == WindowClassifier.Verdict(state: .minimized, note: .unconfirmed(tags: reason)))
    }

    // Tags without bit 32 (0 included) are unreadable: they never drop the window, noted as such.
    @Test(arguments: [UInt64(0), 0x0300_0000_0048_0001])
    func aWindowWithUnreadableTagsKeepsTodaysVerdict(tags: UInt64) {
        var spaces = Scene.spaces(tags: .mayDrop)
        spaces.tags[Scene.closed] = tags
        spaces.tagsReread[Scene.closed] = tags
        let classifier = WindowClassifier(spaces: spaces, screens: [screen],
                                          evidence: WindowClassifier.Evidence(tagsUsable: true, stageManager: .off))
        #expect(classifier.verdict(of: Scene.window(Scene.closed), appIsHidden: false)
            == WindowClassifier.Verdict(state: .minimized, note: .unconfirmed(tags: "unreadable")))
    }

    // Tags not yet verified for the run (no shown window of another app has read bits 32 and 13) can
    // confirm a window but never drop one.
    @Test func unverifiedTagsConfirmButNeverDrop() {
        var spaces = Scene.spaces(tags: .mayDrop)
        spaces.tagsVerified = false
        let classifier = WindowClassifier(spaces: spaces, screens: [screen],
                                          evidence: WindowClassifier.Evidence(tagsUsable: true, stageManager: .off))
        #expect(classifier.verdict(of: Scene.window(Scene.closed), appIsHidden: false)
            == WindowClassifier.Verdict(state: .minimized, note: .unconfirmed(tags: "unverified")))
        #expect(classifier.verdict(of: Scene.window(Scene.hiddenClosed), appIsHidden: true)
            == WindowClassifier.Verdict(state: .hidden, note: .unconfirmed(tags: "unverified")))
        #expect(classifier.verdict(of: Scene.window(Scene.minimized), appIsHidden: false)
            == WindowClassifier.Verdict(state: .minimized, note: .confirmed))
    }

    // A window the read didn't give at all keeps today's verdict, noted as missing.
    @Test func aWindowTheReadDidntGiveKeepsTodaysVerdict() {
        var spaces = Scene.spaces(tags: .mayDrop)
        spaces.tags[Scene.closed] = nil
        spaces.tagsReread[Scene.closed] = nil
        let classifier = WindowClassifier(spaces: spaces, screens: [screen],
                                          evidence: WindowClassifier.Evidence(tagsUsable: true, stageManager: .off))
        #expect(classifier.verdict(of: Scene.window(Scene.closed), appIsHidden: false)
            == WindowClassifier.Verdict(state: .minimized, note: .unconfirmed(tags: "missing")))
    }

    // A read made anyway (Windows mode's titles) that maps the window vetoes a drop by the tags.
    @Test func aWindowMappedByAReadMadeAnywayIsntDropped() {
        #expect(verdict(of: Scene.closed, tags: .mayDrop, mappedByAX: [Scene.closed])
            == WindowClassifier.Verdict(state: .minimized, note: .vetoedByAX))
        #expect(verdict(of: Scene.hiddenClosed, tags: .mayDrop, mappedByAX: [Scene.hiddenClosed])
            == WindowClassifier.Verdict(state: .hidden, note: .vetoedByAX))
        // Mapping never makes a window real on its own: without tags that may drop, the verdict is the lists'.
        #expect(state(of: Scene.closed, tags: .notUsable, mappedByAX: [Scene.closed]) == .minimized)
    }

    // From inside a full-screen app, the desktop behind counts as current: its windows are visible,
    // and its closed window still goes through rule 2.
    @Test func fullScreenFromInsideAndTheDesktopBehind() {
        var spaces = Scene.spaces(tags: .mayDrop)
        spaces.current = [3, 1]
        let classifier = WindowClassifier(spaces: spaces, screens: [screen],
                                          evidence: WindowClassifier.Evidence(tagsUsable: true, stageManager: .off))
        var behind = Scene.window(Scene.here)
        behind.isOnscreen = false
        #expect(classifier.state(of: behind, appIsHidden: false) == .visible)
        var inside = Scene.window(Scene.fullScreen)
        inside.isOnscreen = true
        #expect(classifier.state(of: inside, appIsHidden: false) == .visible)
        #expect(classifier.state(of: Scene.window(Scene.closed), appIsHidden: false) == .helper)
    }

    // AppKit's full-screen strip (a full-width bar 30 pt tall) isn't a candidate, whatever the signals.
    @Test func theFullScreenStripStaysOut() {
        let strip = WindowInfo(ownerPID: 1, bounds: CGRect(x: 0, y: 0, width: 1470, height: 30), isOnscreen: false,
                               number: Scene.closed)
        #expect(!classifier(tags: .mayDrop).isCandidate(strip))
        #expect(classifier(tags: .mayDrop).state(of: strip, appIsHidden: false) == .helper)
    }

    // Stage Manager's strip: a thumbnail in the shown list, with bit 13 set and 60 and 39
    // clear, small and near or past the screen's edge. Rule 1: visible, and the tags aren't consulted.
    @Test(arguments: [CGRect(x: 12, y: 300, width: 66, height: 82), CGRect(x: -137, y: 367, width: 121, height: 99),
                      CGRect(x: 1400, y: 300, width: 134, height: 97)])
    func aStageManagerStripThumbnailStaysVisible(frame: CGRect) {
        let thumbnail: CGWindowID = 30
        var spaces = SpaceSnapshot(current: [1], shown: [1: [thumbnail]], all: [1: [thumbnail]])
        spaces.tags = [thumbnail: shownTags]
        spaces.tagsReread = [thumbnail: shownTags]
        spaces.tagsStatus = .usable
        spaces.tagsVerified = true
        let window = WindowInfo(ownerPID: 1, bounds: frame, isOnscreen: false, number: thumbnail)
        let classifier = WindowClassifier(spaces: spaces, screens: [screen],
                                          evidence: WindowClassifier.Evidence(tagsUsable: true, stageManager: .off))
        #expect(classifier.verdict(of: window, appIsHidden: false) == WindowClassifier.Verdict(state: .visible))
    }

    @Test func eachDecisionIsNotedForTheLog() {
        #expect(verdict(of: Scene.minimized, tags: .mayDrop).note == .confirmed)
        #expect(verdict(of: Scene.closed, tags: .mayDrop).note == .leftOutByTags)
        #expect(verdict(of: Scene.closed, tags: .rereadDisagrees).note == .keptByReread)
        #expect(verdict(of: Scene.closed, tags: .stageManagerUnknown).note == .unconfirmed(tags: "Stage Manager"))
        #expect(verdict(of: Scene.closed, tags: .notUsable).note == .unconfirmed(tags: "late"))
        #expect(verdict(of: Scene.here, tags: .mayDrop).note == nil)
    }
}

@Suite struct PhantomReportTests {
    @Test func theLineCountsEachDecision() {
        var report = PhantomReport()
        #expect(report.isEmpty)
        for note: PhantomReport.Note in [.leftOutByTags, .leftOutByTags, .vetoedByAX, .keptByReread, .confirmed,
                                         .unconfirmed(tags: "Stage Manager"), .unconfirmed(tags: "late"),
                                         .unconfirmed(tags: "late")] {
            report.record(note)
        }
        #expect(report.line == """
            Phantoms: 2 left out by tags; kept by re-read 1; vetoed 1; unconfirmed 3 (tags: Stage Manager 1, late 2)
            """)
    }
}

// A full-screen app's title-bar strip (Finder, Safari, Preview, PowerPoint
// and UTM in full screen each have a 40 to 52 pt bar across the top of the full-screen space,
// in that space's shown list, with bit 7 set so Mission Control ignores it). A real
// full-screen window, a slideshow's included, has bit 7 clear.
private nonisolated let stripTags: UInt64 = 0x0804_0401_400c_2080        // UTM's strip, window 184
private nonisolated let fullScreenTags: UInt64 = 0x0300_0401_0008_2401   // a real full-screen window
/// The strip's value without bit 32: unreadable.
private nonisolated let unreadableStripTags: UInt64 = 0x0804_0400_400c_2080

private enum StripScene {
    static let strip: CGWindowID = 184
    static let real: CGWindowID = 185
    static let slideshow: CGWindowID = 749
    static let ordinary: CGWindowID = 300 // bit 7 on a window shown on desktop 2

    static func window(_ id: CGWindowID, onscreen: Bool = false) -> WindowInfo {
        let bounds = switch id {
        case strip: CGRect(x: 0, y: -7, width: 1470, height: 40)
        case slideshow: CGRect(x: 0, y: 0, width: 1470, height: 956)
        case real: CGRect(x: 0, y: 0, width: 1470, height: 923)
        default: windowFrame(100)
        }
        return WindowInfo(ownerPID: id == ordinary ? 2 : 1, bounds: bounds, isOnscreen: onscreen, number: id)
    }

    /// Desktop 1 and 2, and the full-screen space 3 (current or not).
    static func spaces(fullScreenCurrent: Bool = false, tags: [CGWindowID: UInt64]? = nil) -> SpaceSnapshot {
        var spaces = SpaceSnapshot(current: fullScreenCurrent ? [3] : [1],
                                   shown: [1: [], 2: [ordinary], 3: [strip, real, slideshow]],
                                   all: [2: [ordinary], 3: [strip, real, slideshow]], fullScreen: [3])
        spaces.tags = tags ?? [strip: stripTags, real: fullScreenTags, slideshow: fullScreenTags, ordinary: stripTags]
        spaces.tagsStatus = .usable
        spaces.tagsVerified = true
        return spaces
    }

    static func verdict(_ id: CGWindowID, spaces: SpaceSnapshot = spaces(), usable: Bool = true, onscreen: Bool = false,
                        hidden: Bool = false) -> WindowClassifier.Verdict {
        let evidence = WindowClassifier.Evidence(tagsUsable: usable, stageManager: .off)
        return WindowClassifier(spaces: spaces, screens: [screen], evidence: evidence)
            .verdict(of: window(id, onscreen: onscreen), appIsHidden: hidden)
    }
}

@Suite struct WindowClassifierFullScreenStripTests {
    // On its own full-screen desktop the strip is on screen: it's still no window, not `.visible`.
    @Test func aStripOnTheCurrentFullScreenSpaceIsNoWindowThoughOnScreen() {
        let verdict = StripScene.verdict(StripScene.strip, spaces: StripScene.spaces(fullScreenCurrent: true),
                                         onscreen: true)
        #expect(verdict == WindowClassifier.Verdict(state: .helper, note: .fullScreenStrip))
    }

    @Test func theRealFullScreenWindowStays() {
        #expect(StripScene.verdict(StripScene.real).state == .fullScreen)
        #expect(StripScene.verdict(StripScene.real, spaces: StripScene.spaces(fullScreenCurrent: true), onscreen: true)
            .state == .visible)
    }

    // PowerPoint's slideshow window 749 (0,0 1470×956), bit 7 clear: real, listed.
    @Test func aSlideshowCoveringTheDisplayStays() {
        #expect(StripScene.verdict(StripScene.slideshow).state == .fullScreen)
    }

    @Test func bit7OnAnOrdinaryDesktopChangesNothing() {
        #expect(StripScene.verdict(StripScene.ordinary) == WindowClassifier.Verdict(state: .otherDesktop))
    }

    // Without usable tags, or with the strip's value unreadable, the verdict from before stands.
    @Test func withoutUsableTagsTheStripIsListedAsBefore() {
        #expect(StripScene.verdict(StripScene.strip, usable: false).state == .fullScreen)
        let unreadable = StripScene.spaces(tags: [StripScene.strip: unreadableStripTags])
        #expect(StripScene.verdict(StripScene.strip, spaces: unreadable).state == .fullScreen)
        let missing = StripScene.spaces(tags: [StripScene.real: fullScreenTags])
        #expect(StripScene.verdict(StripScene.strip, spaces: missing).state == .fullScreen)
        var stale = StripScene.spaces()
        stale.isStale = true
        #expect(StripScene.verdict(StripScene.strip, spaces: stale).state != .helper)
    }

    // As for every drop by tags: not before the run's tags are verified.
    @Test func beforeTheTagsAreVerifiedTheStripIsListedAsBefore() {
        var unverified = StripScene.spaces()
        unverified.tagsVerified = false
        #expect(StripScene.verdict(StripScene.strip, spaces: unverified).state == .fullScreen)
    }

    @Test func aHiddenAppsStripIsNoWindow() {
        #expect(StripScene.verdict(StripScene.strip, hidden: true) == WindowClassifier.Verdict(state: .helper,
                                                                                              note: .fullScreenStrip))
    }

    @Test func stripsAreCountedInThePhantomsLine() {
        var report = PhantomReport()
        report.record(.fullScreenStrip)
        report.record(.leftOutByTags)
        #expect(!report.isEmpty)
        #expect(report.line == "Phantoms: 1 left out by tags; kept by re-read 0; vetoed 0; unconfirmed 0 (tags: none); "
            + "full-screen strips 1")
        var strips = PhantomReport()
        strips.record(.fullScreenStrip)
        #expect(!strips.isEmpty)
        // None: the line is as before.
        #expect(!PhantomReport().line.contains("full-screen"))
    }
}

@Suite struct WindowClassifierIgnoredSmallWindowTests {
    private let statusBarID: CGWindowID = 11203
    private let statusBarTags: UInt64 = 0x0000_0001_400c_2281

    private func spaces(tags: [CGWindowID: UInt64], verified: Bool = true) -> SpaceSnapshot {
        var snapshot = SpaceSnapshot(current: [1], shown: [1: [statusBarID]], all: [1: [statusBarID]])
        snapshot.tags = tags
        snapshot.tagsStatus = .usable
        snapshot.tagsVerified = verified
        return snapshot
    }

    @Test(arguments: [StageManagerState.on, .unknown], [true, false])
    func aSmallShownWindowWithBit7IsHelperUnderStageManager(stageManager: StageManagerState, onscreen: Bool) {
        let statusBar = WindowInfo(ownerPID: 1, bounds: CGRect(x: 80, y: 898, width: 308, height: 20),
                                   isOnscreen: onscreen, number: statusBarID)
        let classifier = WindowClassifier(spaces: spaces(tags: [statusBarID: statusBarTags]), screens: [screen],
                                          evidence: WindowClassifier.Evidence(tagsUsable: true,
                                                                              stageManager: stageManager))
        #expect(classifier.verdict(of: statusBar, appIsHidden: false) == WindowClassifier.Verdict(state: .helper))
    }

    @Test func aThumbnailWithoutBit7OrWithoutVerifiedTagsStaysVisible() {
        let thumbnail = WindowInfo(ownerPID: 1, bounds: CGRect(x: 12, y: 300, width: 38, height: 98),
                                   isOnscreen: true, number: statusBarID)
        let clear = WindowClassifier(spaces: spaces(tags: [statusBarID: shownTags]), screens: [screen],
                                     evidence: WindowClassifier.Evidence(tagsUsable: true, stageManager: .on))
        #expect(clear.verdict(of: thumbnail, appIsHidden: false) == WindowClassifier.Verdict(state: .visible))

        let unverified = WindowClassifier(spaces: spaces(tags: [statusBarID: statusBarTags], verified: false),
                                          screens: [screen],
                                          evidence: WindowClassifier.Evidence(tagsUsable: true, stageManager: .on))
        #expect(unverified.verdict(of: thumbnail, appIsHidden: false) == WindowClassifier.Verdict(state: .visible))

        let unusable = WindowClassifier(spaces: spaces(tags: [statusBarID: statusBarTags]), screens: [screen],
                                        evidence: WindowClassifier.Evidence(tagsUsable: false, stageManager: .on))
        #expect(unusable.verdict(of: thumbnail, appIsHidden: false) == WindowClassifier.Verdict(state: .visible))
    }
}
