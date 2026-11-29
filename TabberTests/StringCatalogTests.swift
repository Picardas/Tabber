import Foundation
import Testing
@testable import Tabber

/// The string catalogs, Tabber's and Tabber Settings' (the `Settings` table, in Tabber's target since
/// Settings became a bare executable), read from the source tree: Xcode only
/// reports a missing or stale string when someone opens the catalog, and the Swift package
/// harness doesn't build either. Skipped where the source tree can't be read (e.g. an isolated
/// test host); a file that's there but doesn't decode fails.
@Suite(.enabled(if: StringCatalog.isReadable, "the source tree's string catalogs aren't readable here"))
struct StringCatalogTests {
    /// Strings the code builds at run time, which no literal search can find, by catalog.
    private static func required(in source: StringCatalog.Source) -> [String] {
        switch source {
        case .tabber:
            ["process switcher list", "%@ %lld", "%@ is already running",
             "Tabber couldn’t confirm that the copy at %@ is the same app as this one, so this copy won’t take over ⌘⇥. Quit the other copy to use this one."]
        case .settings:
            ["Warning: %@",
             "Tabber doesn’t support macOS %lld yet, so ⌘⇥ uses the macOS app switcher.",
             StringCatalog.crashesKey,
             "Key %lld",
             "Tabber Settings",
             "Quit Tabber",
             "Quit Tabber Settings",
             "Window",
             "Close"]
        }
    }

    @Test(arguments: StringCatalog.Source.allCases)
    func decodesWithEnglishAsTheSource(_ source: StringCatalog.Source) throws {
        let catalog = try StringCatalog.load(source)
        #expect(catalog.sourceLanguage == "en")
        #expect(!catalog.strings.isEmpty)
    }

    @Test(arguments: StringCatalog.Source.allCases)
    func hasTheStringsTheCodeBuilds(_ source: StringCatalog.Source) throws {
        let catalog = try StringCatalog.load(source)
        for key in Self.required(in: source) {
            #expect(catalog.strings[key] != nil, "missing \(key) in \(source)")
        }
    }

    @Test func theSwitcherListsRoleDescriptionIsTabbers() throws {
        let catalog = try StringCatalog.load(.tabber)
        #expect(catalog.strings[SwitcherAccessibility.roleDescription] != nil)
    }

    /// Settings' strings moved out with it: Tabber keeps only its own, and no string is in both.
    @Test func eachStringIsInOneCatalog() throws {
        let tabber = Set(try StringCatalog.load(.tabber).strings.keys)
        let settings = Set(try StringCatalog.load(.settings).strings.keys)
        #expect(tabber.isDisjoint(with: settings), "in both: \(tabber.intersection(settings).sorted())")
    }

    @Test func crashesHaveOneAndOtherPlurals() throws {
        let catalog = try StringCatalog.load(.settings)
        let plural = try #require(catalog.strings[StringCatalog.crashesKey]?.localizations?["en"]?.variations?.plural)
        #expect(plural["one"]?.stringUnit?.value.contains("%lld time ") == true)
        #expect(plural["other"]?.stringUnit?.value == StringCatalog.crashesKey)
    }

    /// en-GB spells it "minimised" (System Settings does too). Only Settings says it.
    @Test(arguments: StringCatalog.Source.allCases)
    func everyMinimizedHasBritishSpelling(_ source: StringCatalog.Source) throws {
        let catalog = try StringCatalog.load(source)
        let keys = catalog.strings.keys.filter { $0.lowercased().contains("minimiz") }
        #expect(keys.isEmpty == (source == .tabber))
        for key in keys {
            let value = catalog.strings[key]?.localizations?["en-GB"]?.stringUnit?.value
            #expect(value?.lowercased().contains("minimis") == true, "no en-GB for \(key)")
            #expect(value?.lowercased().contains("minimiz") == false, "en-GB for \(key) still says minimiz")
        }
    }

    /// Translators see the comment; every string the code passes one with has it.
    @Test(arguments: StringCatalog.Source.allCases)
    func everyStringHasAComment(_ source: StringCatalog.Source) throws {
        let catalog = try StringCatalog.load(source)
        for (key, entry) in catalog.strings {
            #expect(entry.comment?.isEmpty == false, "no comment for \(key) in \(source)")
        }
    }

    /// A key no longer in its target's code: Xcode would mark it stale. Keys with format
    /// specifiers are skipped (their source is an interpolation, not the literal).
    @Test(arguments: StringCatalog.Source.allCases)
    func everyPlainKeyIsStillInTheCode(_ source: StringCatalog.Source) throws {
        let catalog = try StringCatalog.load(source)
        let code = StringCatalog.swiftSource(source)
        #expect(!code.isEmpty)
        for key in catalog.strings.keys where !key.contains("%") {
            #expect(code.contains("\"\(key)\""), "stale: \(key) in \(source)")
        }
    }

    /// The other way round: a literal the code shows that the catalog lacks. Xcode adds it at the
    /// next build, without its en-GB variant. Literals with an interpolation are left out.
    @Test(arguments: StringCatalog.Source.allCases)
    func everyPlainLiteralIsInTheCatalog(_ source: StringCatalog.Source) throws {
        let catalog = try StringCatalog.load(source)
        let code = StringCatalog.swiftSource(source)
        let literal = /(?:String\(localized:|Text\()\s*"([^"\\]+)"/
        let keys = code.matches(of: literal).map { String($0.output.1) }
        #expect(!keys.isEmpty)
        for key in keys {
            #expect(catalog.strings[key] != nil, "not in the catalog: \(key) in \(source)")
        }
    }

    /// Settings has no bundle of its own: every string it shows is looked up in the `Settings` table of
    /// Tabber's bundle, never the default table of `Bundle.main` (which would give the bare key).
    @Test func everySettingsLookupNamesTheSettingsTableInTabbersBundle() {
        let code = StringCatalog.swiftSource(.settings)
        let lookups = code.matches(of: /String\(localized:|Text\(\s*"/).count
        let routed = code.matches(of: /(?:table|tableName): SettingsHost\.table, bundle: SettingsHost\.bundle,/).count
        #expect(lookups > 0)
        #expect(routed == lookups, "\(lookups - routed) lookups without the Settings table and Tabber's bundle")
        // The table those lookups name (SettingsHost, in Settings' target, which the harness doesn't build).
        #expect(code.contains(#"static let table = "Settings""#))
    }

    /// Tabber's target builds the Settings table, but Settings' code is in another target, so Xcode can't
    /// extract its strings: each entry is "manual", or a build of Tabber marks it stale and drops the ones
    /// without a translation (it did, 23 Nov 2026).
    @Test func everySettingsStringIsManual() throws {
        let catalog = try StringCatalog.load(.settings)
        let automatic = catalog.strings.filter { $0.value.extractionState != "manual" }.keys.sorted()
        #expect(automatic.isEmpty, "not manual: \(automatic)")
    }

    /// The table is a file in Tabber's target: Tabber/Settings.xcstrings (built into Tabber's Resources).
    @Test func theSettingsTableIsInTabbersTarget() {
        #expect(StringCatalog.Source.settings.file.path.hasSuffix("/Tabber/Settings.xcstrings"))
        #expect(!FileManager.default.fileExists(atPath: StringCatalog.repository
            .appendingPathComponent("TabberSettings/Localizable.xcstrings").path))
    }
}

/// The Localizable.xcstrings files in the source tree, found from this file's own path. The
/// harness links TabberTests in through a symlink, so the path is resolved first.
nonisolated enum StringCatalog {
    static let crashesKey =
        "Tabber quit unexpectedly %lld times in 10 minutes, so ⌘⇥ uses the macOS app switcher until you click Try Again or 10 minutes pass."

    struct Catalog: Decodable {
        var sourceLanguage: String
        var strings: [String: Entry]
    }

    struct Entry: Decodable {
        var comment: String?
        var extractionState: String?
        var localizations: [String: Localization]?
    }

    struct Localization: Decodable {
        var stringUnit: StringUnit?
        var variations: Variations?
    }

    struct Variations: Decodable {
        var plural: [String: Localization]?
    }

    struct StringUnit: Decodable {
        var state: String
        var value: String
    }

    /// A target with its own catalog: its source folder beside `TabberTests`.
    enum Source: String, CaseIterable, Sendable, CustomStringConvertible {
        /// Tabber itself.
        case tabber = "Tabber"
        /// Tabber Settings, the Settings app.
        case settings = "TabberSettings"

        /// Its Swift sources.
        var folder: URL { repository.appendingPathComponent(rawValue, isDirectory: true) }
        /// Its catalog: Tabber's `Localizable`, and Settings' table `Settings`, both in Tabber's target.
        var file: URL {
            switch self {
            case .tabber: repository.appendingPathComponent("Tabber/Localizable.xcstrings")
            case .settings: repository.appendingPathComponent("Tabber/Settings.xcstrings")
            }
        }
        var description: String { rawValue }
    }

    /// The repository, above `TabberTests`.
    static let repository = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent()

    static var isReadable: Bool {
        Source.allCases.allSatisfy { FileManager.default.isReadableFile(atPath: $0.file.path) }
    }

    static func load(_ source: Source) throws -> Catalog {
        try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: source.file))
    }

    /// Every Swift file of the target, joined.
    static func swiftSource(_ source: Source) -> String {
        let files = FileManager.default.enumerator(at: source.folder, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
    }
}
