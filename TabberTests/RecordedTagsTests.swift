import CoreGraphics
import Foundation
import Testing
@testable import Tabber

/// The window tags as macOS 27.2 really returned them, against what Tabber assumes of them.
/// Re-checking a new macOS means re-recording the scenes and running `Tools/test-unit.sh`.
@Suite(.needsRecordedSessions) struct RecordedTagsTests {
    /// The sanity checks (`WindowTagsCheck`, structural and per ⌘⇥) pass on every recorded ⌘⇥.
    @Test(arguments: Scenes.all)
    func windowTagsCheckPassesOnEveryRecordedScene(scene: String) throws {
        let session = try RecordedSession.scene(scene)
        #expect(session.inputs.spaces?.tagsStatus == .usable)
        let result = session.take()
        #expect(result.tagsChecked)
        #expect(result.tagsFailure == nil)
    }

    /// The expected bit invariants on the recorded values. For every switchable app's window read with bit
    /// 32: shown somewhere → bit 13, never 60 or 39; in a full list only → bit 13 clear, and 60
    /// (minimized) or 39 (a hidden app's) or neither (closed or ordered out, kept), never both;
    /// 39 only on a hidden app's window.
    @Test(arguments: Scenes.all)
    func theBitsTableHoldsOnTheRecordedValues(scene: String) throws {
        let session = try RecordedSession.scene(scene)
        let spaces = try #require(session.inputs.spaces)
        let owners = Dictionary(session.inputs.parsingEntries().windows.map { ($0.number, $0.ownerPID) },
                                uniquingKeysWith: { first, _ in first })
        let apps = Dictionary(session.inputs.apps.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let shown = spaces.shown.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        let listed = spaces.all.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        var seen = (shown: 0, minimized: 0, hidden: 0, kept: 0)
        for (window, tags) in spaces.tags where WindowTags.isReadable(tags) {
            guard let pid = owners[window], let app = apps[pid],
                  AppFilter.isSwitchable(app, ownPID: session.inputs.ownPID) else { continue }
            let (orderedIn, minimized, hidden) = (WindowTags.has(WindowTags.orderedIn, in: tags),
                                                  WindowTags.has(WindowTags.minimized, in: tags),
                                                  WindowTags.has(WindowTags.hiddenApp, in: tags))
            let what = "window \(window), tags 0x\(String(tags, radix: 16))"
            if shown.contains(window) {
                #expect(orderedIn && !minimized && !hidden, "shown: \(what)")
                seen.shown += 1
            } else if listed.contains(window) {
                #expect(!orderedIn && !(minimized && hidden), "in a full list only: \(what)")
                #expect(!hidden || app.isHidden, "bit 39 on a shown app's window: \(what)")
                if minimized { seen.minimized += 1 } else if hidden { seen.hidden += 1 } else { seen.kept += 1 }
            }
        }
        #expect(seen.shown > 0)
        // The kit's fixtures, where the scene has them: B minimized and C hidden (toggles), A's,
        // B's, D's and Activity Monitor's windows put away (phantoms).
        if scene.hasPrefix("toggles") { #expect(seen.minimized >= 1 && seen.hidden >= 1) }
        if scene.hasPrefix("phantoms") { #expect(seen.minimized >= 1 && seen.hidden >= 1 && seen.kept == 4) }
    }

    /// The tags aren't filtered: a shown window of another app reads bits 32 and 13, which is what
    /// verifies them for the run.
    @Test(arguments: Scenes.all)
    func aShownWindowOfAnotherAppReadsBits32And13(scene: String) throws {
        let session = try RecordedSession.scene(scene)
        let spaces = try #require(session.inputs.spaces)
        #expect(spaces.tagsVerified)
        let shown = spaces.shown.values.reduce(into: Set<CGWindowID>()) { $0.formUnion($1) }
        let others = Set(session.inputs.parsingEntries().windows.filter { $0.ownerPID != session.inputs.ownPID }.map(\.number))
        #expect(spaces.tags.contains { shown.contains($0.key) && others.contains($0.key) && WindowTags.readsOrderedIn($0.value) })
    }
}
