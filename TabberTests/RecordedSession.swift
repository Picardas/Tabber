import CoreGraphics
import Foundation
import Testing
@testable import Tabber

/// A ⌘⇥ recorded on macOS: `Tools/fixtures/recorded/sessions/<scene>-<macOS>.json`,
/// scrubbed (titles `title-N`, pids remapped, bundle IDs
/// only, no paths). Test-only: it reads the file and replays the inputs through the app's own code.
nonisolated struct RecordedSession: Codable {
    /// `SessionInputs.schemaVersion` when written; another is refused.
    var schema: Int
    /// The scene's name (`defaults`, `toggles-b`, `phantoms-a`…).
    var scene: String
    /// The macOS it was recorded on, such as "27.2".
    var macOS: String
    /// What Tabber read at that ⌘⇥.
    var inputs: SessionInputs
    /// The last-used order at that ⌘⇥, most recent first (remapped pids).
    var mru: [pid_t]
    /// Each app's bundle ID (remapped pids), for comparing with native's listing.
    var bundleIDs: [pid_t: String]
    /// Native's listing in the same scene (`tt ax Dock`), as bundle IDs in order; nil where native has
    /// none (Windows mode).
    var native: [String]?
    /// When it was recorded (seconds since 2001), the `now` it replays at.
    var recordedAt: TimeInterval

    enum Failure: Error, CustomStringConvertible {
        case unreadable(String)
        case schema(Int)

        var description: String {
            switch self {
            case let .unreadable(reason): "the recorded sessions can't be read: \(reason)"
            case let .schema(found): "recorded with schema \(found); this reader takes \(SessionInputs.schemaVersion)"
            }
        }
    }

    /// `Tools/fixtures/recorded/sessions`, found by walking up from this file: in the harness it's
    /// linked beside the tests (`Tools/harness/link.sh`). Nil where the source tree can't be read.
    static let folder: URL? = {
        var folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while folder.pathComponents.count > 1 {
            let candidate = folder.appending(path: "Tools/fixtures/recorded/sessions", directoryHint: .isDirectory)
            if FileManager.default.isReadableFile(atPath: candidate.path),
               (try? FileManager.default.contentsOfDirectory(atPath: candidate.path)) != nil {
                return candidate
            }
            folder.deleteLastPathComponent()
        }
        return nil
    }()

    /// Every recorded session's file name, sorted.
    static func names() throws -> [String] {
        guard let folder else { throw Failure.unreadable("no Tools/fixtures/recorded/sessions") }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".json") }.sorted()
    }

    /// The session in `name` (a file in `folder`).
    static func load(_ name: String) throws -> RecordedSession {
        guard let folder else { throw Failure.unreadable("no Tools/fixtures/recorded/sessions") }
        let session = try JSONDecoder().decode(RecordedSession.self, from: Data(contentsOf: folder.appending(path: name)))
        guard session.schema == SessionInputs.schemaVersion else { throw Failure.schema(session.schema) }
        return session
    }

    /// The list Tabber makes from it, its raw window entries (if recorded) through the app's parser.
    @MainActor func take() -> SwitcherSnapshot.Result {
        var order = MRUList()
        for pid in mru.reversed() { order.activated(pid) }
        return SwitcherSnapshot.take(inputs.parsingEntries(), mru: order,
                                     now: Date(timeIntervalSinceReferenceDate: recordedAt))
    }

    /// Tabber's app items as bundle IDs, for comparing with `native`.
    @MainActor func listedBundleIDs() -> [String] {
        take().items.map { bundleIDs[$0] ?? "pid \($0)" }
    }

    /// The session for `scene` recorded on the newest macOS there is one for (`<scene>-<macOS>.json`), so
    /// a re-record on a new macOS is what the tests replay.
    static func scene(_ scene: String) throws -> RecordedSession {
        let versions = try names().filter { $0.hasPrefix(scene + "-") && $0.hasSuffix(".json") }
            .map { $0.dropFirst(scene.count + 1).dropLast(".json".count) }
            .filter { $0.allSatisfy { $0.isNumber || $0 == "." } }
        let newest = versions.max { $0.split(separator: ".").map { Int($0) ?? 0 }
            .lexicographicallyPrecedes($1.split(separator: ".").map { Int($0) ?? 0 }) }
        guard let newest else { throw Failure.unreadable("no recorded session for \(scene)") }
        return try load("\(scene)-\(newest).json")
    }

    /// The (remapped) pid of the app with `bundleID` in this scene.
    func pid(_ bundleID: String) -> pid_t? {
        bundleIDs.first { $0.value == bundleID }?.key
    }

    /// The same ⌘⇥ at other settings: the reads stay as recorded.
    func with(_ change: (inout VisibilityPolicy) -> Void) -> RecordedSession {
        var copy = self
        change(&copy.inputs.policy)
        return copy
    }

    /// The same ⌘⇥ without the Accessibility grant: no read, so no titles and no veto.
    func withoutTheGrant() -> RecordedSession {
        var copy = self
        copy.inputs.details = nil
        return copy
    }

    /// The same ⌘⇥ with the window tags killed (the gate or `disableWindowTags`): the lists as
    /// read, no tags, as `SpacesReader` gives them then.
    func withTheTagsKilled() -> RecordedSession {
        var copy = self
        copy.inputs.spaces?.tags = [:]
        copy.inputs.spaces?.tagsReread = [:]
        copy.inputs.spaces?.tagsStatus = .gate
        copy.inputs.spaces?.tagsVerified = false
        return copy
    }

    /// The items the switcher opens on, as `SwitcherController.readSession` makes them: Windows
    /// mode's windows (`WindowItems.order`) or Apps mode's apps; and the leading app's item.
    @MainActor func items() -> (items: [SwitcherItemID], frontmost: SwitcherItemID?) {
        let result = take()
        let leader = AppFilter.effectiveFrontmost(inputs.frontmost, apps: inputs.apps, mru: result.mru,
                                                  ownPID: inputs.ownPID)
        let items = inputs.policy.allWindows
            ? WindowItems.order(windows: result.windows, mru: result.mru, leader: leader?.pid)
            : result.items.map(SwitcherItemID.app)
        return (items, items.first.flatMap { $0.pid == leader?.pid ? $0 : nil })
    }

    /// The labels the panel shows for `items`, in English, each app named by `name(_:)`.
    @MainActor func labels(_ items: [SwitcherItemID]) -> [String] {
        let names = Dictionary(uniqueKeysWithValues: Set(items.map(\.pid)).map { ($0, Self.name(bundleIDs[$0])) })
        return WindowItems.labels(for: items, appNames: names, titles: take().titles, numbered: { "\($0) \($1)" })
    }

    /// An app's name for the labels: a kit fixture's own ("Windower E"), else its bundle ID.
    static func name(_ bundleID: String?) -> String {
        guard let bundleID else { return "?" }
        let fixture = "com.picardas.windower."
        return bundleID.hasPrefix(fixture) ? "Windower " + bundleID.dropFirst(fixture.count).uppercased() : bundleID
    }

    /// The windows (all of them, as recorded) of the app with `bundleID`.
    func windows(of bundleID: String) -> [WindowInfo] {
        let windows = inputs.parsingEntries().windows
        return pid(bundleID).map { pid in windows.filter { $0.ownerPID == pid } } ?? []
    }

    /// Where the window server has an app's windows, straight from the recorded lists (never Tabber's
    /// verdicts): the best of its windows' places, for the rules' own statements.
    enum Place: Comparable {
        /// In a shown list of a desktop being shown.
        case current
        /// In a shown list of another ordinary desktop.
        case otherDesktop
        /// In a full-screen space's shown list (its title-bar strip, bit 7, not counted).
        case fullScreen
        /// In a full list only: minimized, a hidden app's, or put away.
        case fullListOnly
        /// In no list: no window at all, as the window server sees it.
        case none
    }

    func place(of bundleID: String) -> Place {
        guard let spaces = inputs.spaces else { return .none }
        func isStrip(_ window: CGWindowID) -> Bool {
            spaces.tags[window].map { WindowTags.isReadable($0) && WindowTags.has(WindowTags.ignoredByMissionControl, in: $0) }
                ?? false
        }
        return windows(of: bundleID).filter { $0.layer == 0 && !isStrip($0.number) }.map { window -> Place in
            let shownOn = spaces.shown.filter { $0.value.contains(window.number) }.map(\.key)
            if shownOn.contains(where: spaces.current.contains) { return .current }
            if shownOn.contains(where: { !spaces.fullScreen.contains($0) }) { return .otherDesktop }
            if !shownOn.isEmpty { return .fullScreen }
            return spaces.all.values.contains { $0.contains(window.number) } ? .fullListOnly : .none
        }.min() ?? .none
    }

    /// Whether the window server showed `window` on a desktop being shown (a current space's
    /// shown list), straight from the recorded lists.
    func isShownOnACurrentDesktop(_ window: CGWindowID) -> Bool {
        guard let spaces = inputs.spaces else { return false }
        return spaces.current.contains { spaces.shown[$0]?.contains(window) == true }
    }
}

extension Trait where Self == ConditionTrait {
    /// The recorded sessions run only where they can be read: `Tools/test-unit.sh`, not Xcode's test host.
    static var needsRecordedSessions: Self {
        .enabled(if: RecordedSession.folder != nil,
                 "SKIPPED: Tools/fixtures/recorded can't be read from this test host; these run with Tools/test-unit.sh")
    }
}

@Suite(.needsRecordedSessions) struct RecordedSessionReaderTests {
    @Test func everyRecordedSessionReadsWithTheCurrentSchema() throws {
        let names = try RecordedSession.names()
        #expect(!names.isEmpty)
        for name in names {
            let session = try RecordedSession.load(name)
            #expect(name.hasPrefix(session.scene + "-"), "\(name) holds scene \(session.scene)")
        }
    }
}
