import Foundation
import Synchronization

/// Each running app's name as the switcher shows it (`AppName`), so the panel
/// doesn't ask Finder for every app's display name at every show and reload.
///
/// Keyed by pid. An entry serves only the app it was made for (the same bundle and
/// name the app gives), so a reused pid or an app that renames itself is resolved
/// again. `forget(_:)` when an app quits; `reset()` when the locale changes, since
/// display names are in the user's language. Each starts a new generation, so a
/// resolve already under way can't put back what was just dropped.
///
/// `warm(_:)` resolves ahead, off the main thread, during the switcher's hold-back;
/// `name(of:)` resolves a miss on the spot. Safe from any thread.
nonisolated final class AppNameCache: Sendable {
    /// What a name is made from, read from the running app on the main thread.
    struct App: Sendable, Equatable {
        var pid: pid_t
        var bundleURL: URL?
        var localizedName: String?
    }

    typealias Resolver = @Sendable (App) -> String

    /// A name with the app it was made for.
    private struct Entry {
        var app: App
        var name: String
    }

    private let resolver: Resolver
    private let state = Mutex<(entries: [pid_t: Entry], generation: Int)>(([:], 0))

    init(resolver: @escaping Resolver) {
        self.resolver = resolver
    }

    /// How many names are held.
    var count: Int { state.withLock { $0.entries.count } }

    /// The app's name: the cached one, else resolved now and kept.
    func name(of app: App) -> String {
        if let name = cached(app) { return name }
        return resolveAndStore(app)
    }

    /// The cached name, if it was made for this app.
    func cached(_ app: App) -> String? {
        state.withLock { state in
            guard let entry = state.entries[app.pid], entry.app == app else { return nil }
            return entry.name
        }
    }

    /// Resolves the apps not cached yet, in order. Blocks while it does, so call it
    /// off the main thread.
    func warm(_ apps: [App]) {
        for app in apps where cached(app) == nil {
            _ = resolveAndStore(app)
        }
    }

    func forget(_ pid: pid_t) {
        state.withLock { state in
            state.entries[pid] = nil
            state.generation += 1
        }
    }

    func reset() {
        state.withLock { state in
            state.entries = [:]
            state.generation += 1
        }
    }

    private func resolveAndStore(_ app: App) -> String {
        let generation = state.withLock { $0.generation }
        let name = resolver(app)
        state.withLock { state in
            guard state.generation == generation else { return }
            state.entries[app.pid] = Entry(app: app, name: name)
        }
        return name
    }
}
