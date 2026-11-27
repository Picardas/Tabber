import CoreGraphics
import Darwin
import Dispatch
import Foundation
import os
import Synchronization

/// The desktops and the windows on each, from the window server's private
/// SkyLight calls, so minimized and other-desktop windows can be told apart
/// without Accessibility (read-only, guarded).
///
/// Guards: the `switcher.disablePrivateSpaces` kill switch, then macOS majors outside
/// `PrivateSpacesGate`, then the symbols, looked up at run time (`PrivateAPIGate.order`);
/// every result's Core Foundation type is checked before it's bridged (a changed call could
/// return anything); any failure or a read slower than its budget gives nil, and the caller falls back to treating the
/// two as one. It never moves, orders or raises a window.
nonisolated enum WindowSpaces {
    /// How long `snapshot` may hold its caller; a read normally takes a few milliseconds.
    static let defaultBudget: Duration = .milliseconds(30)
    /// More spaces than anyone uses; a larger count is taken as a bad read.
    static let maximumSpaces = 64

    private static let log = Logger(category: "WindowSpaces")
    /// The reads, one at a time, on their own queue, with the last good one standing in for a late one.
    /// The second stage reads the candidate windows' tags (`WindowTags`) on its own queue, in one query.
    private static let reader = SpacesReader(
        queue: DispatchQueue(label: "com.picardas.Tabber.WindowSpaces", qos: .userInteractive,
                             autoreleaseFrequency: .workItem),
        lastGoodLifetime: lastGoodLifetime,
        readLists: { Symbols.shared.flatMap(read) },
        tags: SpacesReader.TagsReading(
            gate: { WindowTags.gateStatus },
            read: { WindowTags.read($0, deadline: $1, connection: Symbols.shared?.mainConnectionID() ?? 0) },
            queue: DispatchQueue(label: "com.picardas.Tabber.WindowSpaces.tags", qos: .userInteractive,
                                 autoreleaseFrequency: .workItem)),
        measure: { stage, body in
            switch stage {
            case .lists:
                let interval = signposter.beginInterval("WindowSpaces.lists")
                body()
                signposter.endInterval("WindowSpaces.lists", interval)
            case .tags:
                let interval = signposter.beginInterval("WindowSpaces.tags")
                body()
                signposter.endInterval("WindowSpaces.tags", interval)
            }
        })
    /// Intervals for Instruments: each stage of the read.
    private static let signposter = OSSignposter(logger: log)
    /// The status last logged, so a change is logged once.
    private static let lastStatus = Mutex<Status?>(nil)
    /// The tags' status last logged, so a change is logged once.
    private static let lastTagsStatus = Mutex<WindowTags.Status?>(nil)
    /// The tags read's last problem logged, likewise.
    private static let lastTagsNote = Mutex<String?>(nil)

    /// How the last snapshot went, as logged.
    enum Status: String, Sendable {
        case available, disabled, untestedMacOS, missingSymbols, failedRead, overBudget
        /// A read never came back; nothing more is tried until it does.
        case stuck
    }

    /// Whether a snapshot can be tried: the kill switch off, a checked macOS and the symbols
    /// there, in that order (`PrivateSpacesGate.block`).
    static func isAvailable(store: any KeyValueStore = UserDefaults.standard) -> Bool {
        PrivateSpacesGate.isAvailable(osMajor: MacOS.major, isDisabled: isDisabled(in: store),
                                      hasSymbol: Symbols.shared != nil)
    }

    static var isAvailable: Bool {
        isAvailable()
    }

    /// A read that missed its budget stands in for this long, so one slow read
    /// (after wake, say) doesn't change what's listed from one ⌘⇥ to the next.
    static let lastGoodLifetime: Duration = .seconds(10)
    /// Each display's last ordinary (not full-screen) space, for `SpaceLayout.current`.
    private static let lastOrdinary = Mutex<[String: UInt64]>([:])

    /// Call when the active desktop changes: the last read no longer says which is current.
    static func forgetLastGood() {
        reader.forgetLastGood()
    }

    /// How long ago the last good spaces read came back; nil with none, or after a desktop change
    /// (`forgetLastGood`). The read-ahead after a session skips the spaces read while it's fresh.
    static var lastGoodAge: Duration? { reader.lastGoodAge }

    /// The spaces now, read on a background queue; the caller waits at most
    /// `budget`. If the read is late, the last good one (up to `lastGoodLifetime`
    /// old) is used, and the late read is kept for next time when it comes back.
    /// With `tagCandidates` (user windows, front to back), the tags of those the lists
    /// show in a full list only, and of some shown ones, are read too (`SpacesReader`).
    /// Nil means "use the fallback". Call from any thread.
    static func snapshot(budget: Duration = defaultBudget, tagCandidates: [CGWindowID]? = nil,
                         smallShownCandidates: [CGWindowID] = [],
                         store: any KeyValueStore = UserDefaults.standard) -> SpaceSnapshot? {
        timedSnapshot(budget: budget, tagCandidates: tagCandidates, smallShownCandidates: smallShownCandidates,
                      store: store).snapshot
    }

    /// `snapshot`, with how long its stages took (`SpacesReader.StageTimes`), for ⌘⇥'s "Show stages:" line.
    static func timedSnapshot(budget: Duration = defaultBudget, tagCandidates: [CGWindowID]? = nil,
                              smallShownCandidates: [CGWindowID] = [],
                              store: any KeyValueStore = UserDefaults.standard)
        -> (snapshot: SpaceSnapshot?, times: SpacesReader.StageTimes) {
        switch PrivateSpacesGate.block(osMajor: MacOS.major, isDisabled: isDisabled(in: store),
                                       hasSymbol: Symbols.shared != nil) {
        case nil: break
        case .disabled: return (report(.disabled), .init())
        case .untestedMacOS: return (report(.untestedMacOS), .init())
        case .missingSymbol: return (report(.missingSymbols), .init())
        }
        let result = reader.snapshot(budget: budget, tagCandidates: tagCandidates,
                                     smallShownCandidates: smallShownCandidates)
        let snapshot = result.snapshot
        // Once a ⌘⇥ whose tags came back in time: counts only, so logs can tell real tags from filtered ones.
        if let counts = result.tagsCounts { log.info("\(counts.line, privacy: .public)") }
        // What went wrong with the read itself (a result of an unexpected type, by the name seen), once per change.
        if let note = result.tagsNote, lastTagsNote.withLock({ last in
            defer { last = note }
            return last != note
        }) { log.error("Window tags: \(note, privacy: .public)") }
        if tagCandidates != nil, let snapshot, !snapshot.isStale { reportTags(snapshot.tagsStatus) }
        switch result.status {
        case .available: report(.available)
        case .failedRead: report(.failedRead)
        case .overBudget: report(.overBudget)
        case .stuck: report(.stuck)
        }
        return (snapshot, result.times)
    }

    /// Turns the tags off for the rest of the run: a sanity check failed (`WindowTagsCheck`).
    /// `detail` names the window, its tags and the reason, never a title.
    static func turnTagsOff(_ reason: WindowTags.Status, detail: String) {
        guard reader.tagsOffReason == nil else { return }
        reader.turnTagsOff(reason)
        if reason == .filtered {
            log.notice("Window tags filtered: no shown window of another app reads as ordered in; off for this run")
        } else {
            log.error("Window tags off for this run: \(detail, privacy: .public)")
        }
    }

    /// Logs the tags' status when it changes. Late and stuck come and go under load, so like
    /// the lists' they stay in memory; the states that last a run are written to disk.
    private static func reportTags(_ status: WindowTags.Status) {
        let changed = lastTagsStatus.withLock { last in
            defer { last = status }
            return last != status
        }
        let level: OSLogType = [.usable, .late, .stuck, .notRead, .unreadable].contains(status) ? .info : .default
        if changed { log.log(level: level, "Window tags: \(status.rawValue, privacy: .public)") }
    }

    /// The kill switch, `switcher.disablePrivateSpaces`.
    private static func isDisabled(in store: any KeyValueStore) -> Bool {
        store.storedBool(forKey: PrefKey.disablePrivateSpaces)
    }

    /// Logs the status when it changes (so once per run while it holds).
    @discardableResult
    private static func report(_ status: Status) -> SpaceSnapshot? {
        let changed = lastStatus.withLock { last in
            defer { last = status }
            return last != status
        }
        // Available, over budget and stuck come and go under load (the ⌘⇥ read and the read-ahead
        // share this), so they aren't written to disk; the states that last a run are.
        let level: OSLogType = [.available, .overBudget, .stuck].contains(status) ? .info : .default
        if changed { log.log(level: level, "Window spaces: \(status.rawValue, privacy: .public)") }
        return nil
    }

    // MARK: - Reading

    /// Options of `SLSCopyWindowsWithOptionsAndTags`: the windows a space shows,
    /// and those plus its minimized ones.
    private static let shownOptions: UInt32 = 0x2
    private static let allOptions: UInt32 = 0x7

    /// One read of every display's spaces and each space's windows; nil if anything
    /// isn't as expected.
    private static func read(_ symbols: Symbols) -> SpaceSnapshot? {
        let connection = symbols.mainConnectionID()
        guard connection != 0,
              let displays = array(symbols.copyManagedDisplaySpaces(connection)?.takeRetainedValue(),
                                   of: CFDictionaryGetTypeID()) as? [NSDictionary],
              !displays.isEmpty
        else { return nil }

        var spaces: [UInt64] = []
        var shownNow = Set<UInt64>()
        var layouts: [DisplaySpaces] = []
        for (index, display) in displays.enumerated() {
            guard let list = array(display["Spaces"].map { $0 as CFTypeRef }, of: CFDictionaryGetTypeID())
                    as? [NSDictionary]
            else { return nil }
            var ids: [UInt64] = []
            var fullScreen = Set<UInt64>()
            for space in list {
                guard let id = spaceID(space) else { return nil }
                ids.append(id)
                if SpaceLayout.isFullScreen(type: space["type"]) { fullScreen.insert(id) }
            }
            spaces += ids
            guard let shown = display["Current Space"].map({ $0 as CFTypeRef }),
                  CFGetTypeID(shown) == CFDictionaryGetTypeID(),
                  let id = spaceID(shown as! NSDictionary)
            else { return nil }
            shownNow.insert(id)
            let name = display["Display Identifier"] as? String ?? "display \(index)"
            layouts.append(DisplaySpaces(display: name, current: id, spaces: ids, fullScreen: fullScreen))
        }
        let known = Set(spaces)
        guard !known.isEmpty, known.count <= maximumSpaces, shownNow.isSubset(of: known) else { return nil }
        // Cross-check: the active space is one being shown.
        guard shownNow.contains(symbols.getActiveSpace(connection)) else { return nil }
        // Inside a full-screen app, the desktop behind it counts as current too.
        let current = lastOrdinary.withLock { last in
            let layout = SpaceLayout.current(displays: layouts, lastOrdinary: last)
            last = layout.lastOrdinary
            return layout.current
        }
        let fullScreen = layouts.reduce(into: Set<UInt64>()) { $0.formUnion($1.fullScreen) }

        var shown: [UInt64: Set<CGWindowID>] = [:]
        var all: [UInt64: Set<CGWindowID>] = [:]
        for space in known {
            guard let visible = windows(in: space, options: shownOptions, symbols, connection),
                  let every = windows(in: space, options: allOptions, symbols, connection)
            else { return nil }
            shown[space] = visible
            all[space] = every
        }
        return SpaceSnapshot(current: current, shown: shown, all: all, fullScreen: fullScreen)
    }

    /// The space's non-zero `ManagedSpaceID`, if it's a number.
    private static func spaceID(_ space: NSDictionary) -> UInt64? {
        guard let value = space["ManagedSpaceID"].map({ $0 as CFTypeRef }), CFGetTypeID(value) == CFNumberGetTypeID(),
              let id = (value as? NSNumber)?.uint64Value, id != 0
        else { return nil }
        return id
    }

    /// `value` if it's a CFArray whose every element has the type `elementType`; checked
    /// before bridging, which would trap on something else.
    private static func array(_ value: CFTypeRef?, of elementType: CFTypeID) -> NSArray? {
        guard let value, CFGetTypeID(value) == CFArrayGetTypeID() else { return nil }
        let array = value as! CFArray
        for index in 0..<CFArrayGetCount(array) {
            guard let element = CFArrayGetValueAtIndex(array, index) else { return nil }
            let object = Unmanaged<CFTypeRef>.fromOpaque(element).takeUnretainedValue()
            guard CFGetTypeID(object) == elementType else { return nil }
        }
        return array as NSArray
    }

    /// The window IDs `SLSCopyWindowsWithOptionsAndTags` lists for one space.
    private static func windows(in space: UInt64, options: UInt32, _ symbols: Symbols,
                                _ connection: Int32) -> Set<CGWindowID>? {
        var setTags: UInt64 = 0
        var clearTags: UInt64 = 0
        let spaces = [NSNumber(value: space)] as CFArray
        guard let ids = array(symbols.copyWindowsWithOptionsAndTags(connection, 0, spaces, options, &setTags,
                                                                   &clearTags)?.takeRetainedValue(),
                              of: CFNumberGetTypeID()) as? [NSNumber]
        else { return nil }
        return Set(ids.map(\.uint32Value))
    }

    // MARK: - Symbols

    /// The private calls, looked up once; nil if any is missing.
    private struct Symbols: Sendable {
        typealias MainConnectionID = @convention(c) () -> Int32
        typealias GetActiveSpace = @convention(c) (Int32) -> UInt64
        // Results are taken as any CF type and checked: `dlsym` finding a symbol doesn't prove its signature.
        typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
        typealias CopyWindowsWithOptionsAndTags = @convention(c) (
            Int32, UInt32, CFArray, UInt32, UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt64>
        ) -> Unmanaged<CFTypeRef>?

        let mainConnectionID: MainConnectionID
        let getActiveSpace: GetActiveSpace
        let copyManagedDisplaySpaces: CopyManagedDisplaySpaces
        let copyWindowsWithOptionsAndTags: CopyWindowsWithOptionsAndTags

        static let shared: Symbols? = resolve()

        private static func resolve() -> Symbols? {
            // Already loaded by CoreGraphics; opened by path so the lookup doesn't depend on that.
            let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
                ?? UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
            func symbol<T>(_ name: String, as type: T.Type) -> T? {
                dlsym(handle, name).map { unsafeBitCast($0, to: type) }
            }
            guard let main = symbol("SLSMainConnectionID", as: MainConnectionID.self),
                  let active = symbol("SLSGetActiveSpace", as: GetActiveSpace.self),
                  let displays = symbol("SLSCopyManagedDisplaySpaces", as: CopyManagedDisplaySpaces.self),
                  let windows = symbol("SLSCopyWindowsWithOptionsAndTags", as: CopyWindowsWithOptionsAndTags.self)
            else { return nil }
            return Symbols(mainConnectionID: main, getActiveSpace: active, copyManagedDisplaySpaces: displays,
                           copyWindowsWithOptionsAndTags: windows)
        }
    }
}

extension KeyValueStore {
    /// Reads a boolean preference, matching `UserDefaults.bool(forKey:)` when backed by `UserDefaults`.
    nonisolated func storedBool(forKey key: String) -> Bool {
        if let defaults = self as? UserDefaults {
            return defaults.bool(forKey: key)
        }
        return (object(forKey: key) as? Bool) ?? false
    }

    /// Reads a string preference, matching `UserDefaults.string(forKey:)` when backed by `UserDefaults`.
    nonisolated func storedString(forKey key: String) -> String? {
        if let defaults = self as? UserDefaults {
            return defaults.string(forKey: key)
        }
        return object(forKey: key) as? String
    }
}
