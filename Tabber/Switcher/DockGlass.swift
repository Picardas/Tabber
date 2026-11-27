import AppKit
import Dispatch
import Foundation
import QuartzCore
import os

/// The native ⌘⇥ panel's glass, rebuilt layer for layer from the Dock's own
/// tree (there's no public API for it; `NSGlassEffectView` can't select the
/// Dock's "appSwitcher" material):
///
///     root
///     ├─ CABackdropLayer, filter glassBackground
///     │  └─ CASDFLayer "@0", CASDFOutputEffect (the rim)
///     │     └─ elements └─ CASDFElementLayer (the panel's rounded rect)
///     └─ CASDFLayer, filter vibrantColorMatrix, CASDFKeyFillHighlightEffect
///        └─ CAPortalLayer → elements          (CASDFGradientEffect with Show borders)
///
/// Everything private is checked before use: the classes, each setter and
/// getter and the type it takes, every filter input, and the values read back.
/// Any miss returns nil and the caller uses public glass instead. A crash latch
/// (`DockGlassGate`) skips it if building it last time never reached a shown panel.
final class DockGlass {
    private static let log = Logger(category: "DockGlass")
    private static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB)!
    /// This macOS and Tabber build, for the crash latch.
    private static let build = [ProcessInfo.processInfo.operatingSystemVersionString,
                                Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"]
        .joined(separator: " ")
    /// Whether this launch set the crash latch, so a normal quit may clear it.
    private static var setLatchThisLaunch = false

    /// The glass's top layer, which the panel's render view hosts.
    let root = CALayer()
    /// The `CABackdropLayer` that samples and blurs what's behind the panel.
    private let backdrop: CALayer
    /// How far the backdrop reaches past the panel, for this look (`SwitcherMaterial.backdropMargin`).
    private let backdropMargin: CGFloat
    /// The rim's SDF layer, the filter's source, holding the panel's rounded rect.
    private let shape: CALayer
    private let elements = CALayer()
    private let element: CALayer
    /// The edge highlight's SDF layer, which draws the rounded rect through a portal.
    private let specular: CALayer
    private let portal: CALayer
    /// Built for both appearances up front, so switching only swaps them and can't fail.
    private let light: Filters
    private let dark: Filters
    private let defaults: UserDefaults
    private let clearDelay: TimeInterval
    /// Whether the panel has shown since the glass was built.
    private var hasShown = false
    /// The appearance last applied, and the one last drawn on screen.
    private var appliedDark: Bool?
    private var shownDark: Bool?
    /// Each latch's clear carries this, so an older clear can't remove a newer latch.
    private static var latchGeneration = 0

    var backdropLayer: CALayer { backdrop }
    var margin: CGFloat { backdropMargin }
    var shapeLayer: CALayer { shape }
    var elementsLayer: CALayer { elements }
    var elementLayer: CALayer { element }
    var specularLayer: CALayer { specular }
    var portalLayer: CALayer { portal }
    var appliedAppearanceIsDark: Bool? { appliedDark }
    var hasShownPanel: Bool { hasShown }
    static var currentBuild: String { build }

    /// The backdrop's `glassBackground` and the specular layer's `vibrantColorMatrix`, for one appearance.
    private typealias Filters = (background: NSObject, vibrant: NSObject)

    /// Nil when it's switched off, on an untested macOS, after a crash while
    /// trying it, or when any part is missing. Made with the panel (on the first
    /// ⌘⇥, or when the display options change), for those options, so the kill
    /// switch applies from then. Call `didShow()` once the panel has shown.
    static func make(options: DisplayOptions, defaults: UserDefaults = .standard,
                     clearDelay: TimeInterval = 1) -> DockGlass? {
        let decision = DockGlassGate.decide(
            osMajor: MacOS.major,
            switchedOff: defaults.bool(forKey: PrefKey.disableDockGlass),
            pending: defaults.string(forKey: PrefKey.dockGlassPending), build: build)
        guard decision == .use else {
            log.notice("Using public glass: \(String(describing: decision), privacy: .public)")
            return nil
        }
        // Cleared once a panel has shown; still set at the next launch only if this crashed.
        defaults.set(build, forKey: PrefKey.dockGlassPending)
        setLatchThisLaunch = true
        do {
            let glass = try DockGlass(options: options, defaults: defaults, clearDelay: clearDelay)
            log.notice("Using Dock glass")
            return glass
        } catch {
            defaults.removeObject(forKey: PrefKey.dockGlassPending)
            log.error("Using public glass: \(error.description, privacy: .public)")
            return nil
        }
    }

    /// Call on every show. Clears the crash latch a second after the panel first
    /// shows, by which time its first commit and draw are done. When an appearance
    /// is drawn for the first time later (the other filters), the latch is set again
    /// for that second, so a window-server crash there is caught too. Other shows
    /// write nothing.
    func didShow() {
        guard !hasShown || appliedDark != shownDark else { return }
        if hasShown {
            defaults.set(Self.build, forKey: PrefKey.dockGlassPending)
            Self.setLatchThisLaunch = true
        }
        hasShown = true
        shownDark = appliedDark
        Self.clearLatchSoon(defaults: defaults, delay: clearDelay)
    }

    private static func clearLatchSoon(defaults: UserDefaults, delay: TimeInterval) {
        latchGeneration += 1
        let generation = latchGeneration
        nonisolated(unsafe) let defaults = defaults
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay)) {
            MainActor.assumeIsolated {
                guard generation == latchGeneration else { return }
                defaults.removeObject(forKey: PrefKey.dockGlassPending)
            }
        }
    }

    /// A normal quit inside that second mustn't leave the latch set; a crash still does.
    static func clearLatchOnQuit(defaults: UserDefaults = .standard) {
        let stored = defaults.string(forKey: PrefKey.dockGlassPending)
        guard stored != nil,
              DockGlassGate.latchAfterQuit(stored: stored, build: build,
                                           setThisLaunch: setLatchThisLaunch) == nil
        else { return }
        defaults.removeObject(forKey: PrefKey.dockGlassPending)
    }

    private init(options: DisplayOptions, defaults: UserDefaults, clearDelay: TimeInterval) throws(Failure) {
        self.defaults = defaults
        self.clearDelay = clearDelay
        let backdropClass: CALayer.Type = try Self.privateClass("CABackdropLayer")
        let sdfClass: CALayer.Type = try Self.privateClass("CASDFLayer")
        let elementClass: CALayer.Type = try Self.privateClass("CASDFElementLayer")
        let portalClass: CALayer.Type = try Self.privateClass("CAPortalLayer")
        let outputClass: NSObject.Type = try Self.privateClass("CASDFOutputEffect")
        // The rim, highlight and backdrop margin depend only on the display options, not the appearance.
        let look = SwitcherMaterial.forAppearance(isDark: false, options: options)
        backdropMargin = look.backdropMargin
        let filterClass: NSObject.Type = try Self.privateClass("CAFilter")
        guard ObjCSignature.matchesClassMethod(filterClass, Self.filterWithType, returns: "@", arguments: ["@"]),
              ObjCSignature.matches(filterClass, NSSelectorFromString("inputKeys"), returns: "@", arguments: []),
              ObjCSignature.matches(filterClass, NSSelectorFromString("setName:"), returns: "v", arguments: ["@"])
        else { throw .missing("CAFilter's methods") }

        backdrop = backdropClass.init()
        try Self.set(backdrop, "scale", .number(SwitcherMaterial.backdropScale))
        try Self.set(backdrop, "groupName", .object("com.picardas.Tabber.switcher" as NSString))
        try Self.set(backdrop, "windowServerAware", .flag(true))

        shape = sdfClass.init()
        shape.name = SwitcherMaterial.sourceSublayerName
        let output = outputClass.init()
        try Self.set(output, "maximum", .number(look.rimMaximum))
        try Self.set(output, "minimum", .number(SwitcherMaterial.rimMinimum))
        try Self.set(shape, "effect", .object(output))

        element = elementClass.init()
        element.cornerCurve = .continuous
        elements.addSublayer(element)
        shape.addSublayer(elements)
        backdrop.addSublayer(shape)

        specular = sdfClass.init()
        try Self.set(specular, "effect", .object(try Self.highlight(look.specular)))
        portal = portalClass.init()
        try Self.set(portal, "sourceLayer", .object(elements))
        try Self.set(portal, "matchesTransform", .flag(true))
        try Self.set(portal, "matchesPosition", .flag(true))
        specular.addSublayer(portal)

        root.addSublayer(backdrop)
        root.addSublayer(specular)

        light = try Self.filters(isDark: false, options: options, filterClass: filterClass)
        dark = try Self.filters(isDark: true, options: options, filterClass: filterClass)
    }

    /// The edge highlight: key and fill light, or Show borders' outline.
    private static func highlight(_ specular: SwitcherMaterial.Specular) throws(Failure) -> NSObject {
        switch specular {
        case let .keyFill(alpha):
            let effectClass: NSObject.Type = try privateClass("CASDFKeyFillHighlightEffect")
            let effect = effectClass.init()
            for (key, value) in SwitcherMaterial.highlight { try set(effect, key, .number(value)) }
            try set(effect, "global", .flag(false))
            let white = SwitcherMaterial.RGBA.gray(1, alpha: alpha).cgColor(in: extendedSRGB)
            try set(effect, "keyColor", .color(white))
            try set(effect, "fillColor", .color(white))
            return effect
        case let .outline(alpha):
            let effectClass: NSObject.Type = try privateClass("CASDFGradientEffect")
            let effect = effectClass.init()
            let colors = [0, alpha, alpha].map {
                SwitcherMaterial.RGBA.gray(1, alpha: $0).cgColor(in: extendedSRGB)
            }
            let distances = SwitcherMaterial.outlineDistances.map(NSNumber.init)
            try set(effect, "colors", .array(colors as NSArray))
            try set(effect, "distances", .array(distances as NSArray))
            try set(effect, "premultiplied", .flag(false))
            return effect
        }
    }

    /// Sizes the glass to the panel, in the root's coordinates. The backdrop
    /// reaches `backdropMargin` past it, with the shape inset back to match.
    func layout(size: CGSize, cornerRadius: CGFloat) {
        let bounds = CGRect(origin: .zero, size: size)
        let margin = backdropMargin
        root.frame = bounds
        backdrop.frame = bounds.insetBy(dx: -margin, dy: -margin)
        shape.frame = bounds.offsetBy(dx: margin, dy: margin)
        elements.frame = bounds
        element.frame = bounds
        element.cornerRadius = cornerRadius
        specular.frame = bounds
        portal.frame = bounds
    }

    /// Shows the appearance's values.
    func apply(isDark: Bool) {
        appliedDark = isDark
        let filters = isDark ? dark : light
        backdrop.filters = [filters.background]
        specular.filters = [filters.vibrant]
    }

    private static func filters(isDark: Bool, options: DisplayOptions,
                                filterClass: NSObject.Type) throws(Failure) -> Filters {
        let material = SwitcherMaterial.forAppearance(isDark: isDark, options: options)
        var inputs = material.glass.numbers.mapValues(Value.number)
        for (key, color) in material.glass.colors { inputs[key] = .color(color.cgColor(in: extendedSRGB)) }
        inputs["inputSourceSublayerName"] = .object(SwitcherMaterial.sourceSublayerName as NSString)
        inputs["inputShadowOffset"] = .object(NSValue(size: SwitcherMaterial.shadowOffset))
        let matrix = material.glass.specularMatrix.withUnsafeBufferPointer {
            NSValue(bytes: $0.baseAddress!, objCType: "{CAColorMatrix=ffffffffffffffffffff}")
        }
        let vibrantInputs: [String: Value] = ["inputColorMatrix": .object(matrix), "inputClamp": .number(1)]
        return (try filter("glassBackground", inputs, filterClass: filterClass),
                try filter("vibrantColorMatrix", vibrantInputs, filterClass: filterClass))
    }

    // MARK: - Private API access

    /// Why the Dock glass couldn't be built, for the log.
    enum Failure: Error, CustomStringConvertible {
        case missing(String)
        case rejected(String)
        var description: String {
            switch self {
            case let .missing(what): "missing \(what)"
            case let .rejected(what): "didn't take \(what)"
            }
        }
    }

    /// `CAFilter`'s factory, checked for before any filter is made.
    private static let filterWithType = NSSelectorFromString("filterWithType:")

    private static func privateClass<T>(_ name: String) throws(Failure) -> T {
        guard let found = NSClassFromString(name) as? T else { throw .missing(name) }
        return found
    }

    /// A value for a private property or filter input, with the setter argument
    /// types it may go to and how its read-back is checked.
    private enum Value {
        case number(Double)
        case flag(Bool)
        case color(CGColor)
        case object(AnyObject)
        /// An array the renderer pairs with another, so its length is checked on read-back.
        case array(NSArray)

        /// Whether the value is safe to pass to Core Animation (rejects NaN and infinity).
        var isValid: Bool {
            switch self {
            case let .number(value): value.isFinite
            case .flag, .color, .object, .array: true
            }
        }

        /// The setter argument types (Objective-C encodings) the value may go to.
        var encodings: Set<String> {
            switch self {
            case .number: ["d", "f"]
            case .flag: ["B", "c"]
            case .color: ["^{CGColor=}"]
            case .object, .array: ["@"]
            }
        }

        /// The value as KVC takes it.
        var boxed: Any {
            switch self {
            case let .number(value): value
            case let .flag(value): value
            case let .color(value): value
            case let .object(value): value
            case let .array(value): value
            }
        }

        /// Whether what was read back after setting shows the value took.
        func matches(_ read: Any?) -> Bool {
            switch self {
            case let .number(value): (read as? NSNumber).map { abs($0.doubleValue - value) < 0.001 } ?? false
            case let .flag(value): (read as? NSNumber)?.boolValue == value
            case .color, .object: read != nil
            case let .array(value): (read as? NSArray)?.count == value.count
            }
        }
    }

    /// Whether `key` is a non-empty KVC key made only of ASCII letters, digits and underscores.
    private static func isValidKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.allSatisfy { byte in
            (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
                || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
                || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                || byte == UInt8(ascii: "_")
        }
    }

    private static func set(_ object: NSObject, _ key: String, _ value: Value) throws(Failure) {
        let what = "\(String(describing: type(of: object))).\(key)"
        guard isValidKey(key) else { throw .rejected("\(what) (invalid key)") }
        guard value.isValid else { throw .rejected("\(what) (invalid value)") }
        let cls: AnyClass = type(of: object)
        let name = key.prefix(1).uppercased() + key.dropFirst()
        let setter = NSSelectorFromString("set\(name):")
        let getterCandidates: [Selector] = [NSSelectorFromString(key), NSSelectorFromString("is\(name)")]
        let getterCandidate = getterCandidates.first { object.responds(to: $0) }
        // KVC raises on a key with no accessor or a value of the wrong type,
        // which Swift can't catch: both accessors and their types must match.
        guard object.responds(to: setter),
              let getter = getterCandidate,
              let setterMethod = class_getInstanceMethod(cls, setter),
              let getterMethod = class_getInstanceMethod(cls, getter)
        else { throw .missing(what) }
        guard method_getNumberOfArguments(setterMethod) == 3,
              ObjCSignature.returnType(of: setterMethod) == "v",
              let setterType = ObjCSignature.argumentType(of: setterMethod, at: 2)
        else { throw .rejected("\(what) (setter signature)") }
        guard value.encodings.contains(setterType) else { throw .rejected("\(what) (takes \(setterType))") }
        let getterType = ObjCSignature.returnType(of: getterMethod)
        guard method_getNumberOfArguments(getterMethod) == 2,
              value.encodings.contains(getterType)
        else { throw .rejected("\(what) (returns \(getterType))") }
        object.setValue(value.boxed, forKey: key)
        guard value.matches(object.value(forKey: key)) else { throw .rejected(what) }
    }

    /// A filter with exactly these inputs: every one must exist and be valid before any
    /// is set, and each must read back. Filters store any value, so there's no argument
    /// type to check.
    private static func filter(_ type: String, _ inputs: [String: Value],
                               filterClass: NSObject.Type) throws(Failure) -> NSObject {
        guard ObjCSignature.matchesClassMethod(filterClass, filterWithType, returns: "@", arguments: ["@"])
        else { throw .missing("CAFilter.filterWithType:") }
        let made = filterClass.perform(filterWithType, with: type)?.takeUnretainedValue()
        guard let filter = made as? NSObject,
              filter.isKind(of: filterClass),
              let keys = filter.value(forKey: "inputKeys") as? [String]
        else { throw .missing("filter \(type)") }
        let known = Set(keys)
        for (key, value) in inputs {
            guard isValidKey(key) else { throw .rejected("\(type).\(key) (invalid key)") }
            guard value.isValid else { throw .rejected("\(type).\(key) (invalid value)") }
            guard known.contains(key) else { throw .missing("\(type).\(key)") }
        }
        filter.setValue(type, forKey: "name")
        for (key, value) in inputs {
            filter.setValue(value.boxed, forKey: key)
            guard value.matches(filter.value(forKey: key)) else { throw .rejected("\(type).\(key)") }
        }
        return filter
    }
}
