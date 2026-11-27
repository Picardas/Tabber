import Foundation

/// The name shown for an app, as the native switcher shows it: Finder's
/// display name for the app's bundle (its file name, in the user's language),
/// else the name the app gives, else the bundle's file name. The first that's
/// not empty once cleaned; ".app" is dropped where Finder would show it.
nonisolated enum AppName {
    /// The first usable candidate, in the order above; empty if none is.
    static func resolve(displayName: String?, localizedName: String?, fileName: String?) -> String {
        for candidate in [displayName.map(withoutExtension), localizedName, fileName.map(withoutExtension)] {
            let name = TextSanitizer.line(candidate ?? "")
            if !name.isEmpty { return name }
        }
        return ""
    }

    /// The name without a trailing ".app", matched in any case as Finder does.
    static func withoutExtension(_ name: String) -> String {
        name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
