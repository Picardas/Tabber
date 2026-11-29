import CoreGraphics
import Foundation
import Testing
@testable import Tabber

// The listing rules against what macOS really returned. Each recorded ⌘⇥
// (`Tools/fixtures/recorded/sessions`, `RecordedSession`) goes through `SwitcherSnapshot.take`, the
// app's own code. Expected values: in Apps mode, native's listing recorded
// in the same scene; in Windows mode, where native has none, the rule's own statement. Run with
// `Tools/test-unit.sh`; Xcode's sandboxed test host can't read the fixtures and skips them.

/// What the recorded-scene tests share.
nonisolated enum Scenes {
    /// The shipped defaults, from the one place they're declared.
    static let shippedDefaults = VisibilityPolicy(
        showMinimized: PrefDefault.showMinimized, showHidden: PrefDefault.showHidden, allDesktops: PrefDefault.allDesktops,
        allWindows: PrefDefault.allWindows, fullScreen: PrefDefault.showFullScreen,
        hideAppsWithoutWindows: PrefDefault.hideAppsWithoutWindows)

    /// The scenes recorded at the shipped defaults in Apps mode, each with native's listing beside it.
    nonisolated static let apps = ["defaults-apps", "toggles-apps", "phantoms-apps", "everyapp-apps", "restore-apps"]
    /// Every recorded scene, both modes.
    nonisolated static let all = apps + ["toggles-windows", "windows", "phantoms-windows", "everyapp-windows"]

    static let finder = "com.apple.finder"
    static let backdrop = "com.picardas.tabber.backdrop"

    /// A Windower test fixture's bundle ID.
    static func windower(_ letter: Character) -> String { "com.picardas.windower.\(letter.lowercased())" }
}

@Suite(.needsRecordedSessions) struct RecordedDefaultsTests {
    /// The shipped defaults list every app as natively: the same apps in the same order, an app
    /// with only a phantom window (closed, kept) and a hidden, a minimized-only and a full-screen
    /// app included, Backdrop (an accessory app with a screen-sized window) never.
    @Test(arguments: Scenes.apps)
    func atTheDefaultsEveryAppIsListedAsNativelyInTheSameOrder(scene: String) throws {
        let session = try RecordedSession.scene(scene)
        #expect(session.inputs.policy == Scenes.shippedDefaults)
        let native = try #require(session.native)
        #expect(session.listedBundleIDs() == native)
        #expect(!session.listedBundleIDs().contains(Scenes.backdrop))
    }

    /// Out of the box (nothing stored), minimized, hidden, other-desktop and full-screen apps are
    /// listed: the toggles scene's minimized-only (B), hidden (C), desktop-2 (D) and full-screen (F)
    /// fixtures are in the list, each in the state the window server has it in.
    @Test func outOfTheBoxMinimizedHiddenOtherDesktopAndFullScreenAppsAreListed() throws {
        let defaults = Scenes.shippedDefaults
        #expect(defaults.showMinimized && defaults.showHidden && defaults.allDesktops && defaults.fullScreen
            && !defaults.allWindows && !defaults.hideAppsWithoutWindows)
        let session = try RecordedSession.scene("toggles-apps")
        #expect(session.place(of: Scenes.windower("D")) == .otherDesktop)
        #expect(session.place(of: Scenes.windower("F")) == .fullScreen)
        let listed = session.listedBundleIDs()
        let states = Dictionary(session.take().windows.map { (session.bundleIDs[$0.window.ownerPID] ?? "", $0.state) },
                                uniquingKeysWith: { first, _ in first })
        for (letter, state) in [("B", WindowState.minimized), ("C", .hidden), ("D", .otherDesktop), ("F", .fullScreen)] {
            let app = Scenes.windower(Character(letter))
            #expect(listed.contains(app), "\(app) isn't listed: \(listed)")
            #expect(states[app] == state, "\(app)")
        }
    }
}

/// The toggles scene: Windower A visible, B with its
/// only window minimized, C hidden, D on desktop 2 and F in full screen; in Apps mode (with native's
/// listing) and Windows mode.
@Suite(.needsRecordedSessions) struct RecordedTogglesTests {
    nonisolated static let scenes = ["toggles-apps", "toggles-windows"]

    /// The four Show toggles from a number's bits: minimized 1, hidden 2, all desktops 4, full screen 8.
    static func toggles(_ bits: Int) -> (inout VisibilityPolicy) -> Void {
        { policy in
            policy.showMinimized = bits & 1 != 0
            policy.showHidden = bits & 2 != 0
            policy.allDesktops = bits & 4 != 0
            policy.fullScreen = bits & 8 != 0
        }
    }

    /// Whether `policy` lists an app whose windows the window server has at `place` (the rule's own
    /// statement): here always, another desktop with *Apps on all desktops*, full screen with
    /// *Full-screen apps*, a hidden app with *Hidden apps*, minimized with *Minimized
    /// windows*, and an app with no window always (as natively).
    static func lists(_ policy: VisibilityPolicy, place: RecordedSession.Place, hidden: Bool) -> Bool {
        if hidden { return policy.showHidden }
        switch place {
        case .current, .none: return true
        case .otherDesktop: return policy.allDesktops
        case .fullScreen: return policy.fullScreen
        case .fullListOnly: return policy.showMinimized
        }
    }

    /// Each combination of the Show toggles lists exactly the fixtures its rule says: A (visible)
    /// always, B (minimized only) with *Minimized windows*, C (hidden) with *Hidden apps*, D (desktop
    /// 2) with *Apps on all desktops*, F (full screen) with *Full-screen apps*. Apps
    /// mode keeps native's order, less what the toggles leave out; Windows mode lists the same apps,
    /// one item per listed window, each a window (never an app or a strip), the leader's first.
    @Test(arguments: scenes, 0..<16)
    func eachToggleCombinationListsExactlyTheExpectedFixtures(scene: String, bits: Int) throws {
        let session = try RecordedSession.scene(scene).with(Self.toggles(bits))
        let policy = session.inputs.policy
        let places: [Character: RecordedSession.Place] = ["A": .current, "B": .fullListOnly, "C": .fullListOnly,
                                                          "D": .otherDesktop, "F": .fullScreen]
        var expected: Set<String> = []
        for (letter, place) in places {
            #expect(session.place(of: Scenes.windower(letter)) == place, "Windower \(letter) was recorded elsewhere")
            if Self.lists(policy, place: place, hidden: letter == "C") { expected.insert(Scenes.windower(letter)) }
        }
        let (items, frontmost) = session.items()
        let listed = items.map { session.bundleIDs[$0.pid] ?? "pid \($0.pid)" }
        func isFixture(_ app: String) -> Bool { app.hasPrefix("com.picardas.windower.") }
        #expect(Set(listed.filter(isFixture)) == expected)
        if let native = session.native {
            // Apps mode: native's order at the defaults, less the fixtures these toggles leave out.
            #expect(listed.filter(isFixture) == native.filter { isFixture($0) && expected.contains($0) })
        } else {
            #expect(items.allSatisfy { $0.windowID != nil })
            #expect(Set(items).count == items.count)
            #expect(items.first == frontmost && frontmost != nil)
            let strips = RecordedStripTests.strips(in: session)
            #expect(items.compactMap(\.windowID).allSatisfy { !strips.contains($0) })
        }
    }

    /// *Apps with no open windows* unchecked leaves out only apps with no window: minimized,
    /// hidden, other-desktop and full-screen windows count as windows, so B, C, D and F stay.
    @Test func plan2bKeepsAppsWhoseWindowsAreOffScreen() throws {
        let listed = try RecordedSession.scene("toggles-apps").with { $0.hideAppsWithoutWindows = true }.listedBundleIDs()
        for letter: Character in ["A", "B", "C", "D", "F"] {
            #expect(listed.contains(Scenes.windower(letter)), "Windower \(letter)")
        }
        // The minimized-only app goes by *Minimized windows*, as it would with *Apps with no open windows* off.
        let noMinimized = try RecordedSession.scene("toggles-apps").with {
            $0.hideAppsWithoutWindows = true
            $0.showMinimized = false
        }.listedBundleIDs()
        #expect(!noMinimized.contains(Scenes.windower("B")))
        for letter: Character in ["A", "C", "D", "F"] { #expect(noMinimized.contains(Scenes.windower(letter))) }
    }

    /// The snapshot gives each fixture's window its state as the window server and the tags say it is,
    /// and a large window in no list (never shown, such as a 500×500 one an app keeps) is no window.
    @Test(arguments: scenes)
    func eachFixturesWindowHasItsState(scene: String) throws {
        let session = try RecordedSession.scene(scene)
        let result = session.take()
        let states = Dictionary(result.windows.map { (session.bundleIDs[$0.window.ownerPID] ?? "", $0.state) },
                                uniquingKeysWith: { first, _ in first })
        let expected: [Character: WindowState] = ["A": .visible, "B": .minimized, "C": .hidden, "D": .otherDesktop,
                                                  "F": .fullScreen]
        for (letter, state) in expected { #expect(states[Scenes.windower(letter)] == state, "Windower \(letter)") }
        let spaces = try #require(session.inputs.spaces)
        let inALists = spaces.all.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
            .union(spaces.shown.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) })
        let neverShown = session.inputs.parsingEntries().windows.filter {
            $0.layer == 0 && !$0.isOnscreen && !inALists.contains($0.number) && $0.bounds.width >= 100 && $0.bounds.height >= 100
        }
        #expect(!neverShown.isEmpty)
        let listed = Set(result.windows.map(\.window.number))
        #expect(neverShown.allSatisfy { !listed.contains($0.number) })
    }
}

/// The windows scene: Windower E with three windows
/// titled Alpha, Beta and Gamma (opened in that order, so Gamma is in front), and F with three, two
/// titled Same and one untitled; recorded in Windows mode with the Accessibility grant.
@Suite(.needsRecordedSessions) struct RecordedWindowsTests {
    private static func session(grant: Bool = true) throws -> RecordedSession {
        let session = try RecordedSession.scene("windows")
        return grant ? session : session.withoutTheGrant()
    }

    /// The items of the app with `bundleID`, in list order, with their labels.
    private static func items(of bundleID: String, in session: RecordedSession) -> [(item: SwitcherItemID, label: String)] {
        let items = session.items().items
        return Array(zip(items, session.labels(items))).filter { session.bundleIDs[$0.0.pid] == bundleID }
            .map { (item: $0.0, label: $0.1) }
    }

    @Test func threeWindowsGiveThreeItems() throws {
        let session = try Self.session()
        let e = Self.items(of: Scenes.windower("E"), in: session)
        #expect(e.count == 3)
        #expect(Set(e.compactMap(\.item.windowID)) == Set(session.windows(of: Scenes.windower("E")).map(\.number)))
    }

    @Test func withTheGrantItemsAreTheWindowTitlesFrontToBack() throws {
        let session = try Self.session()
        let e = Self.items(of: Scenes.windower("E"), in: session)
        #expect(e.map(\.label) == ["Gamma", "Beta", "Alpha"])
        // Front to back is the window list's order.
        #expect(e.compactMap(\.item.windowID) == session.windows(of: Scenes.windower("E")).map(\.number))
    }

    @Test func twoWindowsWithTheSameTitleStayTwoItems() throws {
        let f = Self.items(of: Scenes.windower("F"), in: try Self.session())
        let same = f.filter { $0.label == "Same" }
        #expect(same.count == 2)
        #expect(Set(same.compactMap(\.item.windowID)).count == 2)
    }

    /// An empty title falls back to "<app name> <n>", n its place among the app's items.
    @Test func anUntitledWindowIsNamedByItsAppAndNumber() throws {
        let f = Self.items(of: Scenes.windower("F"), in: try Self.session())
        #expect(f.count == 3)
        let untitled = f.enumerated().filter { $0.element.label != "Same" }
        #expect(untitled.map(\.element.label) == untitled.map { "Windower F \($0.offset + 1)" })
        #expect(untitled.count == 1)
    }

    @Test func withoutTheGrantItemsAreTheAppAndANumber() throws {
        let session = try Self.session(grant: false)
        #expect(session.take().titles.isEmpty)
        for letter: Character in ["E", "F"] {
            let items = Self.items(of: Scenes.windower(letter), in: session)
            #expect(items.map(\.label) == (1...3).map { "Windower \(letter) \($0)" })
        }
    }

    @Test func withoutTheGrantAnAppWithOneWindowIsNamedAlone() throws {
        let session = try Self.session(grant: false)
        let items = session.items().items
        let counts = Dictionary(grouping: items, by: \.pid).mapValues(\.count)
        let alone = zip(items, session.labels(items)).filter { counts[$0.0.pid] == 1 }
        #expect(alone.count >= 5)  // Ghostty, Calculator, System Settings, TextEdit, Dictionary, Finder
        for (item, label) in alone {
            #expect(label == RecordedSession.name(session.bundleIDs[item.pid]))
        }
    }

    /// The leading app's item (its front window in Windows mode) comes first, so one ⌘⇥ selects
    /// the second item: "the previous app" or "the previous window".
    @Test(arguments: Scenes.all)
    func theFirstCommandTabSelectsTheSecondItem(scene: String) throws {
        let session = try RecordedSession.scene(scene)
        let (items, frontmost) = session.items()
        #expect(frontmost != nil)
        #expect(items.first == frontmost)
        #expect(items.first?.pid == session.inputs.frontmost?.pid)
        var state = SwitcherState(timing: .test)
        _ = state.handle(.open(items: items, frontmost: frontmost, backward: false), at: 0)
        #expect(state.selection == 1)
        #expect(state.handle(.tick(commandDown: false), at: 0.05) == [.activate(items[1]), .end])
    }
}

/// The phantoms scene: Windower A with its only window
/// closed but kept, B with one real window and one ordered out, C minimized, D hidden with one real
/// window and one closed, E visible, and Activity Monitor with its window closed by its close
/// button. A window kept in a full list only with bits 60 and 39 clear is no window.
@Suite(.needsRecordedSessions) struct RecordedPhantomsTests {
    /// Each fixture's real windows, by title.
    static let real: [Character: [String]] = ["A": [], "B": ["B real"], "C": ["C minimized"], "D": ["D real"],
                                              "E": ["E visible"]]
    static let activityMonitor = "com.apple.ActivityMonitor"

    private static func labels(of bundleID: String, in session: RecordedSession) -> [String] {
        let items = session.items().items
        return zip(items, session.labels(items)).filter { session.bundleIDs[$0.0.pid] == bundleID }.map(\.1)
    }

    /// Windows mode at the defaults: the closed-kept, ordered-out and hidden app's closed windows
    /// aren't listed; the minimized window and the hidden app's real one are.
    @Test func closedKeptOrderedOutAndAHiddenAppsClosedWindowArentListed() throws {
        let session = try RecordedSession.scene("phantoms-windows")
        #expect(session.inputs.policy == { var p = Scenes.shippedDefaults; p.allWindows = true; return p }())
        for (letter, titles) in Self.real {
            #expect(Self.labels(of: Scenes.windower(letter), in: session).sorted() == titles.sorted(), "Windower \(letter)")
        }
    }

    /// Its window closed by its close button (⌘W's effect), Activity Monitor keeps it: no item in
    /// Windows mode, and listed with no windows in Apps mode, as natively.
    @Test func activityMonitorsClosedWindowIsntListed() throws {
        #expect(Self.labels(of: Self.activityMonitor, in: try RecordedSession.scene("phantoms-windows")).isEmpty)
        let apps = try RecordedSession.scene("phantoms-apps")
        #expect(apps.listedBundleIDs().contains(Self.activityMonitor))
        #expect(!apps.take().windows.contains { $0.window.ownerPID == apps.pid(Self.activityMonitor) })
    }

    /// Apps mode with *Minimized windows* off: the app whose only window is closed-kept has no
    /// windows to leave out, so it's still listed, as natively; the minimized-only app goes.
    @Test func appsModeMinimizedOffStillListsTheClosedKeptOnlyApp() throws {
        let listed = try RecordedSession.scene("phantoms-apps").with { $0.showMinimized = false }.listedBundleIDs()
        #expect(listed.contains(Scenes.windower("A")))
        #expect(!listed.contains(Scenes.windower("C")))
    }

    @Test func allFourShowTogglesOffStillListIt() throws {
        let session = try RecordedSession.scene("phantoms-apps").with {
            $0.showMinimized = false
            $0.showHidden = false
            $0.allDesktops = false
            $0.fullScreen = false
        }
        let listed = session.listedBundleIDs()
        #expect(listed.contains(Scenes.windower("A")))
        #expect(listed.contains(Self.activityMonitor))
        for gone in [Scenes.windower("C"), Scenes.windower("D")] { #expect(!listed.contains(gone)) }
    }

    /// *Apps with no open windows* unchecked leaves out the closed-kept-only app (and
    /// Activity Monitor), and keeps the minimized-only one.
    @Test func plan2bLeavesOutTheClosedKeptOnlyAppAndKeepsTheMinimizedOne() throws {
        let listed = try RecordedSession.scene("phantoms-apps").with { $0.hideAppsWithoutWindows = true }.listedBundleIDs()
        #expect(!listed.contains(Scenes.windower("A")))
        #expect(!listed.contains(Self.activityMonitor))
        #expect(listed.contains(Scenes.windower("C")))
    }

    /// With the tags killed the list-only verdicts come back, phantoms included, and the
    /// Phantoms line says why (the gate).
    @Test func withTheTagsKilledThePhantomsAreListedAgainAndTheLineSaysGate() throws {
        let session = try RecordedSession.scene("phantoms-windows").withTheTagsKilled()
        let counts = ["A": 1, "B": 2, "D": 2]
        for (letter, count) in counts {
            #expect(Self.labels(of: Scenes.windower(Character(letter)), in: session).count == count, "Windower \(letter)")
        }
        let phantoms = session.take().phantoms
        #expect(phantoms.leftOutByTags == 0)
        #expect(phantoms.unconfirmed > 0 && phantoms.tagsReasons.keys.sorted() == ["gate"])
        #expect(phantoms.line.contains("(tags: gate "))
    }

    /// The Phantoms line counts the scene's put-away windows (A's, B's, D's and Activity
    /// Monitor's), left out by tags, and Finder's full-screen strip, in both modes.
    @Test(arguments: ["phantoms-apps", "phantoms-windows"])
    func thePhantomsLineCountsMatchTheScene(scene: String) throws {
        let session = try RecordedSession.scene(scene)
        let result = session.take()
        #expect(result.tagsChecked && result.tagsFailure == nil)
        let strips = RecordedStripTests.strips(in: session).count
        #expect(result.phantoms.line == "Phantoms: 4 left out by tags; kept by re-read 0; vetoed 0; unconfirmed 0 "
            + "(tags: none)" + (strips > 0 ? "; full-screen strips \(strips)" : ""))
    }

    /// Two TextEdit documents merged into one window's tabs are one item: the background tab's window
    /// is in no space's list, so it's no window.
    @Test func textEditTabsAreOneItem() throws {
        let session = try RecordedSession.scene("phantoms-windows")
        let textEdit = "com.apple.TextEdit"
        let items = session.items().items.filter { session.bundleIDs[$0.pid] == textEdit }
        #expect(items.count == 1)
        let spaces = try #require(session.inputs.spaces)
        let inAList = spaces.all.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        let tabs = session.windows(of: textEdit).filter { $0.layer == 0 && $0.bounds.height >= 100 && !inAList.contains($0.number) }
        // The background tab: TextEdit's document window in no list, the size of the one shown.
        let shown = try #require(session.windows(of: textEdit).first { items.first?.windowID == $0.number })
        #expect(tabs.contains { $0.bounds.size == shown.bounds.size })
    }
}

/// A full-screen app's title-bar strip (rule 6, v1.1): Finder or Windower F is in full screen in most scenes.
@Suite(.needsRecordedSessions) struct RecordedStripTests {
    /// The windows read with bit 7 (`WindowTags.ignoredByMissionControl`).
    static func strips(in session: RecordedSession) -> Set<CGWindowID> {
        Set((session.inputs.spaces?.tags ?? [:]).filter { WindowTags.isReadable($0.value)
            && WindowTags.has(WindowTags.ignoredByMissionControl, in: $0.value) }.map(\.key))
    }

    /// Every window with bit 7 is a full-screen space's strip (shown there, 40 to 52 pt high) and
    /// isn't listed, and the strips are counted; each full-screen space's real window, bit 7 clear,
    /// stays listed in full screen, and nothing else there is (no strip of any kind: an app without a
    /// toolbar, as the Windower fixtures, has a clear 32-pt strip above the screen, never a candidate).
    @Test(arguments: Scenes.all)
    func fullScreenStripsAreHelpersOnlyWithBit7(scene: String) throws {
        let session = try RecordedSession.scene(scene)
        let spaces = try #require(session.inputs.spaces)
        let windows = session.inputs.parsingEntries().windows
        let result = session.take()
        let bit7 = Self.strips(in: session)
        for number in bit7 {
            let window = try #require(windows.first { $0.number == number })
            #expect(spaces.fullScreen.contains { spaces.shown[$0]?.contains(number) == true })
            #expect((40...52).contains(window.bounds.height))
        }
        let listed = Set(result.windows.map(\.window.number))
        #expect(listed.isDisjoint(with: bit7))
        #expect(result.phantoms.fullScreenStrips == bit7.count)
        // Every full-screen space lists exactly one window: its app's real one, in full screen.
        for space in spaces.fullScreen {
            let shown = spaces.shown[space] ?? []
            let there = result.windows.filter { shown.contains($0.window.number) }
            #expect(there.count == 1, "full-screen space \(space) lists \(there.map(\.window.number))")
            #expect(there.allSatisfy { $0.state == .fullScreen && $0.window.bounds.height > 52 })
        }
    }
}

/// The every-app scene: Finder, Preview
/// and Activity Monitor with no windows, Windower E hidden with none (its only window closed but kept),
/// and Dummy006 opened in the background a quarter of a second before the ⌘⇥, still launching.
@Suite(.needsRecordedSessions) struct RecordedEveryAppTests {
    static let windowless = [Scenes.finder, "com.apple.Preview", "com.apple.ActivityMonitor"]
    static let launching = "com.picardas.dummy.006"

    /// Finder, Preview and Activity Monitor with no windows are listed, as natively, with no window
    /// of theirs counted; the defaults' listing is native's (`atTheDefaultsEveryAppIsListedAsNatively…`).
    @Test func windowlessAppsAreListedAsNatively() throws {
        let session = try RecordedSession.scene("everyapp-apps")
        let listed = session.listedBundleIDs()
        let result = session.take()
        for app in Self.windowless + [Scenes.windower("E")] {
            #expect(listed.contains(app), "\(app) isn't listed")
            #expect(!result.windows.contains { session.bundleIDs[$0.window.ownerPID] == app }, "\(app) has a window")
        }
    }

    /// An app opened in the background a moment ago is listed at the end, as natively: Tabber puts a
    /// newly seen app after the known ones by its launch date, whatever native's order said.
    @Test func aLaunchingAppIsListedLast() throws {
        var session = try RecordedSession.scene("everyapp-apps")
        let dummy = try #require(session.pid(Self.launching))
        #expect(session.native?.last == Self.launching)
        session.mru.removeAll { $0 == dummy }
        #expect(session.listedBundleIDs().last == Self.launching)
        #expect(session.listedBundleIDs() == session.native)
    }

    /// Each combination of the Show toggles still lists the windowless apps (they have no windows to
    /// leave out) and leaves out the hidden windowless one unless *Hidden apps* is on.
    @Test(arguments: 0..<16)
    func aWindowlessAppIsListedWhateverTheTogglesUnlessItsHidden(bits: Int) throws {
        let session = try RecordedSession.scene("everyapp-apps").with(RecordedTogglesTests.toggles(bits))
        let listed = session.listedBundleIDs()
        for app in Self.windowless { #expect(listed.contains(app), "\(app)") }
        #expect(listed.contains(Scenes.windower("E")) == session.inputs.policy.showHidden)
    }

    /// *Apps with no open windows* unchecked: the windowless apps go, the hidden windowless one too.
    @Test func plan2bLeavesOutEveryWindowlessApp() throws {
        let listed = try RecordedSession.scene("everyapp-apps").with { $0.hideAppsWithoutWindows = true }.listedBundleIDs()
        for app in Self.windowless + [Scenes.windower("E")] { #expect(!listed.contains(app), "\(app)") }
    }

    /// Windows mode lists windows only: an app with no window has no item.
    @Test func windowsModeHasNoItemForAWindowlessApp() throws {
        let session = try RecordedSession.scene("everyapp-windows")
        let apps = Set(session.items().items.compactMap { session.bundleIDs[$0.pid] })
        for app in Self.windowless + [Scenes.windower("E")] { #expect(!apps.contains(app), "\(app)") }
        #expect(session.items().items.allSatisfy { $0.windowID != nil })
    }
}

/// Q in each recorded Apps-mode scene: Finder, which native lists, is listed and refused; every
/// other listed app is asked to quit.
@Suite(.needsRecordedSessions) struct RecordedQuitTests {
    @Test(arguments: Scenes.apps)
    func qIsRefusedOnlyForFinderWhichStaysListed(scene: String) throws {
        let session = try RecordedSession.scene(scene)
        let finder = try #require(session.pid(Scenes.finder))
        #expect(session.native?.contains(Scenes.finder) == true)
        #expect(session.listedBundleIDs().contains(Scenes.finder))
        let apps = Dictionary(session.inputs.apps.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        for pid in session.take().items {
            let app = try #require(apps[pid])
            var actions = SessionActions()
            let decision = actions.quit(pid, hasQuit: false,
                                        isSwitchable: AppFilter.isSwitchable(app, ownPID: session.inputs.ownPID),
                                        bundleID: session.bundleIDs[pid])
            #expect(decision == (pid == finder ? SessionActions.Decision.refuse(.quitNotAllowed) : .press),
                    "\(session.bundleIDs[pid] ?? "?")")
        }
    }
}
