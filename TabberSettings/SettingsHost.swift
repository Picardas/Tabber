import AppKit
import os
#if canImport(Tabber) && !SWIFT_PACKAGE
@testable import Tabber
#endif

/// The Tabber.app that holds this executable (`Contents/Helpers/Tabber Settings`). Settings has no bundle
/// of its own, so Launch Services never registers it; its strings (the `Settings` table) and its icon come
/// from Tabber's bundle, never from `Bundle.main` (which for a bare executable is its folder).
enum SettingsHost {
    private static let log = Logger(category: "SettingsHost")
    /// The strings table, `Tabber/Settings.xcstrings` in Tabber's target.
    static let table = "Settings"

    /// Tabber's bundle, checked; set by `resolve()` before anything shows.
    private(set) static var tabber: Bundle?

    /// Tabber's bundle for the strings. Settings quits before showing anything if it can't be found
    /// (`resolve()`), so this is only reached once it has been.
    static var bundle: Bundle {
        guard let tabber else { preconditionFailure("SettingsHost.resolve() must run first") }
        return tabber
    }

    #if DEBUG
    /// Overrides `tabber` for live tests running inside the test host bundle.
    static func setBundleForTesting(_ bundle: Bundle?) {
        tabber = bundle
    }
    #endif

    /// Finds Tabber.app from this executable's path, three levels up, and checks it's this build's:
    /// its bundle ID is this executable's (the embedded Info.plist's) without `.Settings`. Returns false,
    /// having logged why, when it isn't; Settings then quits cleanly.
    static func resolve() -> Bool {
        guard let own = Bundle.main.bundleIdentifier, own.hasSuffix(SettingsProtocol.bundleIdentifierSuffix) else {
            log.error("Tabber Settings has no bundle ID of its own (the embedded Info.plist); quitting")
            return false
        }
        let expected = String(own.dropLast(SettingsProtocol.bundleIdentifierSuffix.count))
        // Tabber starts it by its full path; argv[0] stands in should the bundle API give none.
        let path = Bundle.main.executableURL
            ?? CommandLine.arguments.first.flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
        guard let executable = path?.resolvingSymlinksInPath() else {
            log.error("Tabber Settings can't find its own path; quitting")
            return false
        }
        // …/Tabber.app/Contents/Helpers/Tabber Settings
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app", let bundle = Bundle(url: app), bundle.bundleIdentifier == expected else {
            log.error("Tabber Settings isn't inside its Tabber (expected \(expected, privacy: .public)); quitting")
            return false
        }
        tabber = bundle
        return true
    }

    /// The Dock and the app switcher name Settings by its process; its icon is Tabber's.
    static var icon: NSImage {
        NSWorkspace.shared.icon(forFile: bundle.bundlePath)
    }
}
