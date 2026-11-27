// APP_ONLY: requires full Tabber app host

import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import Testing
@testable import Tabber

@Suite(.serialized) struct DockGlassTests {
    private func makeDefaults() -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "com.picardas.TabberTests.DockGlass.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (suiteName, defaults)
    }

    @Test func caTreeStructureAndFiltersOnMacOS27() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(MacOS.major == 27)
        let glass = try #require(DockGlass.make(options: DisplayOptions(), defaults: defaults, clearDelay: 0.05))
        defer { DockGlass.clearLatchOnQuit(defaults: defaults) }

        // Root sublayer hierarchy: backdrop + specular.
        #expect(glass.root.sublayers?.count == 2)
        #expect(glass.root.sublayers?[0] === glass.backdropLayer)
        #expect(glass.root.sublayers?[1] === glass.specularLayer)

        #expect(String(describing: type(of: glass.backdropLayer)) == "CABackdropLayer")
        #expect(glass.backdropLayer.sublayers?.contains(where: { $0 === glass.shapeLayer }) == true)
        #expect(String(describing: type(of: glass.shapeLayer)) == "CASDFLayer")
        #expect(glass.shapeLayer.name == SwitcherMaterial.sourceSublayerName)

        #expect(glass.shapeLayer.sublayers?.contains(where: { $0 === glass.elementsLayer }) == true)
        #expect(glass.elementsLayer.sublayers?.contains(where: { $0 === glass.elementLayer }) == true)
        #expect(String(describing: type(of: glass.elementLayer)) == "CASDFElementLayer")
        #expect(glass.elementLayer.cornerCurve == .continuous)

        #expect(String(describing: type(of: glass.specularLayer)) == "CASDFLayer")
        #expect(glass.specularLayer.sublayers?.contains(where: { $0 === glass.portalLayer }) == true)
        #expect(String(describing: type(of: glass.portalLayer)) == "CAPortalLayer")

        // Layout propagation.
        let panelSize = CGSize(width: 480, height: 140)
        let cornerRadius: CGFloat = 29
        glass.layout(size: panelSize, cornerRadius: cornerRadius)

        let expectedBounds = CGRect(origin: .zero, size: panelSize)
        #expect(glass.root.frame == expectedBounds)
        #expect(glass.backdropLayer.frame == expectedBounds.insetBy(dx: -glass.margin, dy: -glass.margin))
        #expect(glass.shapeLayer.frame == expectedBounds.offsetBy(dx: glass.margin, dy: glass.margin))
        #expect(glass.elementsLayer.frame == expectedBounds)
        #expect(glass.elementLayer.frame == expectedBounds)
        #expect(glass.elementLayer.cornerRadius == cornerRadius)
        #expect(glass.specularLayer.frame == expectedBounds)
        #expect(glass.portalLayer.frame == expectedBounds)

        // Filters per appearance.
        glass.apply(isDark: false)
        #expect(glass.appliedAppearanceIsDark == false)
        let lightBG = try #require(glass.backdropLayer.filters?.first as? NSObject)
        let lightVibrant = try #require(glass.specularLayer.filters?.first as? NSObject)
        #expect(lightBG.value(forKey: "name") as? String == "glassBackground")
        #expect(lightVibrant.value(forKey: "name") as? String == "vibrantColorMatrix")

        glass.apply(isDark: true)
        #expect(glass.appliedAppearanceIsDark == true)
        let darkBG = try #require(glass.backdropLayer.filters?.first as? NSObject)
        let darkVibrant = try #require(glass.specularLayer.filters?.first as? NSObject)
        #expect(darkBG.value(forKey: "name") as? String == "glassBackground")
        #expect(darkVibrant.value(forKey: "name") as? String == "vibrantColorMatrix")
        #expect(lightBG !== darkBG)
        #expect(lightVibrant !== darkVibrant)
    }

    @Test func allEightDisplayOptionsCombinationsBuildAndLayout() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(DisplayOptions.all.count == 8)
        for options in DisplayOptions.all {
            let glass = try #require(
                DockGlass.make(options: options, defaults: defaults, clearDelay: 0.05),
                "Failed to build DockGlass for \(options)"
            )
            defer { DockGlass.clearLatchOnQuit(defaults: defaults) }

            let expectedMaterial = SwitcherMaterial.forAppearance(isDark: false, options: options)
            #expect(glass.margin == expectedMaterial.backdropMargin)

            let effect = glass.specularLayer.value(forKey: "effect") as? NSObject
            let effectType = effect.map { String(describing: type(of: $0)) }
            if options.showBorders {
                #expect(effectType == "CASDFGradientEffect")
            } else {
                #expect(effectType == "CASDFKeyFillHighlightEffect")
            }

            glass.layout(size: CGSize(width: 300, height: 100), cornerRadius: 20)
            glass.apply(isDark: false)
            glass.apply(isDark: true)
            #expect(glass.backdropLayer.filters?.count == 1)
            #expect(glass.specularLayer.filters?.count == 1)
        }
    }

    @Test func liquidGlassSliderValuesFromEphemeralDefaults() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Missing key -> falls back to whatever global domain stores (systemDefault when unset).
        #expect(LiquidGlass(stored: nil) == .systemDefault)
        defaults.removeObject(forKey: LiquidGlass.defaultsKey)
        let defaultOptions = DisplayOptions.current(defaults: defaults)
        #expect(defaultOptions.liquidGlass == LiquidGlass(stored: UserDefaults.standard.object(forKey: LiquidGlass.defaultsKey)))
        let expectedDefaultMargin: CGFloat = switch defaultOptions.liquidGlass {
        case .systemDefault:
            0.5
        case .amount(let amount) where amount <= 0.5:
            0.5
        case .amount:
            SwitcherMaterial.maximumBackdropMargin
        }
        let defaultGlass = try #require(DockGlass.make(options: defaultOptions, defaults: defaults, clearDelay: 0.05))
        #expect(defaultGlass.margin == expectedDefaultMargin)
        DockGlass.clearLatchOnQuit(defaults: defaults)

        let sliderCases: [(stored: Any, expected: LiquidGlass, expectedMargin: CGFloat)] = [
            (0.0, .amount(0), 0.5),
            (0.5, .amount(0.5), 0.5),
            ("0.75", .amount(0.75), SwitcherMaterial.maximumBackdropMargin),
            (1.0, .amount(1), SwitcherMaterial.maximumBackdropMargin),
        ]

        for entry in sliderCases {
            defaults.set(entry.stored, forKey: LiquidGlass.defaultsKey)
            let options = DisplayOptions.current(defaults: defaults)
            #expect(options.liquidGlass == entry.expected)
            let glass = try #require(DockGlass.make(options: options, defaults: defaults, clearDelay: 0.05))
            #expect(glass.margin == entry.expectedMargin)
            DockGlass.clearLatchOnQuit(defaults: defaults)
        }
    }

    @Test func killSwitchAndCrashLatchWithClearLatchOnQuit() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Kill switch disables DockGlass without writing crash latch.
        defaults.set(true, forKey: PrefKey.disableDockGlass)
        #expect(DockGlass.make(options: DisplayOptions(), defaults: defaults) == nil)
        #expect(defaults.string(forKey: PrefKey.dockGlassPending) == nil)
        defaults.removeObject(forKey: PrefKey.disableDockGlass)

        // Making DockGlass sets crash latch; a second make before clear sees the latch and returns nil.
        let glass = try #require(DockGlass.make(options: DisplayOptions(), defaults: defaults, clearDelay: 10))
        _ = glass
        #expect(defaults.string(forKey: PrefKey.dockGlassPending) == DockGlass.currentBuild)
        #expect(DockGlass.make(options: DisplayOptions(), defaults: defaults) == nil)

        // Normal quit clears the latch set during this launch.
        DockGlass.clearLatchOnQuit(defaults: defaults)
        #expect(defaults.string(forKey: PrefKey.dockGlassPending) == nil)

        // A latch left by another build is preserved by clearLatchOnQuit and retried by make.
        defaults.set("other-os-build 999", forKey: PrefKey.dockGlassPending)
        DockGlass.clearLatchOnQuit(defaults: defaults)
        #expect(defaults.string(forKey: PrefKey.dockGlassPending) == "other-os-build 999")
        let retried = try #require(DockGlass.make(options: DisplayOptions(), defaults: defaults, clearDelay: 10))
        _ = retried
        #expect(defaults.string(forKey: PrefKey.dockGlassPending) == DockGlass.currentBuild)
        DockGlass.clearLatchOnQuit(defaults: defaults)
        #expect(defaults.string(forKey: PrefKey.dockGlassPending) == nil)
    }

    @Test func didShowClearsLatchAndReArmsOnAppearanceSwitch() async throws {
        let (suiteName, defaults) = makeDefaults()
        defer {
            DockGlass.clearLatchOnQuit(defaults: defaults)
            defaults.removePersistentDomain(forName: suiteName)
        }

        let glass = try #require(DockGlass.make(options: DisplayOptions(), defaults: defaults, clearDelay: 0.03))
        #expect(defaults.string(forKey: PrefKey.dockGlassPending) == DockGlass.currentBuild)

        glass.apply(isDark: false)
        glass.didShow()
        #expect(glass.hasShownPanel)
        try await Task.sleep(for: .milliseconds(120))
        #expect(defaults.string(forKey: PrefKey.dockGlassPending) == nil)

        // Switching to the dark filter set re-arms the latch on the next didShow, then clears again.
        glass.apply(isDark: true)
        glass.didShow()
        #expect(defaults.string(forKey: PrefKey.dockGlassPending) == DockGlass.currentBuild)
        try await Task.sleep(for: .milliseconds(120))
        #expect(defaults.string(forKey: PrefKey.dockGlassPending) == nil)
    }

    @Test func fallbackGlassUpdatesTintAcrossAppearancesAndOptions() {
        let _ = NSApplication.shared
        let optionsList = [
            DisplayOptions(),
            DisplayOptions(increaseContrast: true),
            DisplayOptions(reduceTransparency: true),
        ]

        for options in optionsList {
            let panel = SwitcherPanel(
                displayOptions: options,
                useDockGlass: false,
                displayProvider: { _ in
                    DisplayTarget(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
                }
            )
            defer { panel.close() }

            guard let fallback = panel.fallbackGlass else {
                Issue.record("Expected FallbackGlass when useDockGlass is false")
                continue
            }
            #expect(fallback.style == .clear)
            #expect(fallback.hitTest(.zero) == nil)

            for (appearanceName, isDark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true)] {
                panel.appearance = NSAppearance(named: appearanceName)
                panel.displayIfNeeded()
                let expected = SwitcherMaterial.fallback(isDark: isDark, options: options).glassTint
                    .flatMap { NSColor(cgColor: $0.cgColor(in: PanelDrawing.sRGB)) }
                #expect(fallback.tintColor == expected)
            }
        }
    }
}
