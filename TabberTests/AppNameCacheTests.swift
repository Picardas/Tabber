import Foundation
import Synchronization
import Testing
@testable import Tabber

/// Counts the resolver's calls; it names an app after its bundle's file.
private final class Resolves: Sendable {
    let calls = Atomic<Int>(0)
    /// Run inside the resolver, between reading the generation and storing: what
    /// happens to the cache while a resolve is under way.
    let during = Mutex<(@Sendable () -> Void)?>(nil)

    var count: Int { calls.load(ordering: .relaxed) }

    func cache() -> AppNameCache {
        AppNameCache { [self] app in
            calls.add(1, ordering: .relaxed)
            during.withLock { $0 }?()
            return app.bundleURL?.deletingPathExtension().lastPathComponent ?? app.localizedName ?? ""
        }
    }
}

@Suite struct AppNameCacheTests {
    private let notes = AppNameCache.App(pid: 10, bundleURL: URL(filePath: "/Applications/Notes.app"),
                                         localizedName: "Notes")
    private let chess = AppNameCache.App(pid: 11, bundleURL: URL(filePath: "/Applications/Chess.app"),
                                         localizedName: "Chess")

    @Test func aNameIsResolvedOnceAndThenServedFromTheCache() {
        let resolves = Resolves()
        let cache = resolves.cache()
        #expect(cache.cached(notes) == nil)
        #expect(cache.name(of: notes) == "Notes")
        #expect(cache.name(of: notes) == "Notes")
        #expect(resolves.count == 1)
        #expect(cache.cached(notes) == "Notes")
    }

    @Test func warmingResolvesOnlyWhatsMissing() {
        let resolves = Resolves()
        let cache = resolves.cache()
        _ = cache.name(of: notes)
        cache.warm([notes, chess, chess])
        #expect(resolves.count == 2)
        #expect(cache.name(of: chess) == "Chess")
        #expect(resolves.count == 2)
        #expect(cache.count == 2)
    }

    @Test func aReusedPidForAnotherAppIsResolvedAgain() {
        let resolves = Resolves()
        let cache = resolves.cache()
        _ = cache.name(of: notes)
        let other = AppNameCache.App(pid: notes.pid, bundleURL: chess.bundleURL, localizedName: chess.localizedName)
        #expect(cache.cached(other) == nil)
        #expect(cache.name(of: other) == "Chess")
        // An app that renames itself is resolved again too.
        var renamed = notes
        renamed.localizedName = "Notizen"
        #expect(cache.cached(renamed) == nil)
    }

    @Test func forgettingAnAppDropsOnlyIt() {
        let resolves = Resolves()
        let cache = resolves.cache()
        cache.warm([notes, chess])
        cache.forget(notes.pid)
        #expect(cache.cached(notes) == nil)
        #expect(cache.cached(chess) == "Chess")
    }

    @Test func aResetDropsEveryName() {
        let resolves = Resolves()
        let cache = resolves.cache()
        cache.warm([notes, chess])
        cache.reset()
        #expect(cache.count == 0)
        _ = cache.name(of: notes)
        #expect(resolves.count == 3)
    }

    @Test func aResolveUnderWayDuringAResetOrQuitIsntKept() {
        let resolves = Resolves()
        let cache = resolves.cache()
        resolves.during.withLock { $0 = { cache.reset() } }
        // The caller still gets the name; the cache doesn't keep it.
        #expect(cache.name(of: notes) == "Notes")
        #expect(cache.count == 0)
        resolves.during.withLock { $0 = { cache.forget(11) } }
        cache.warm([chess])
        #expect(cache.count == 0)
        resolves.during.withLock { $0 = nil }
        cache.warm([chess])
        #expect(cache.count == 1)
    }
}
