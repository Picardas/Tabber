import Foundation
import CoreGraphics
import Testing
@testable import Tabber

/// The values read from the Dock's layers on macOS 27.2, and what they predict
/// against recordings of the native switcher.
@Suite struct SwitcherMaterialTests {
    private let light = SwitcherMaterial.light
    private let dark = SwitcherMaterial.dark

    @Test func everyGlassInputTheDockSetsIsSet() {
        for material in [light, dark] {
            // DockGlass adds the two that aren't numbers or colors.
            let setByDockGlass: Set = ["inputSourceSublayerName", "inputShadowOffset"]
            #expect(setByDockGlass.isDisjoint(with: material.glass.numbers.keys))
            #expect(material.glass.numbers.count + material.glass.colors.count + setByDockGlass.count == 70)
            #expect((Array(material.glass.numbers.keys) + Array(material.glass.colors.keys)).allSatisfy { $0.hasPrefix("input") })
            #expect(material.glass.specularMatrix.count == 20)
        }
    }

    @Test func theDocksValuesArePinned() {
        let shared = ["inputInnerRefractionAmount": -29.88, "inputInnerRefractionHeight": 13.28,
                      "inputRefractionOpacity": 0.2, "inputFaceColorMatrixSaturation": 1.25,
                      "inputKeyFillHighlightAmount": 0.4, "inputBlurDistance0": -83]
        for material in [light, dark] {
            for (key, value) in shared { #expect(material.glass.numbers[key] == value, "\(key)") }
        }
        #expect(light.glass.numbers["inputFaceColorMatrixWhite"] == 0.9 && dark.glass.numbers["inputFaceColorMatrixWhite"] == 0.92)
        #expect(light.glass.numbers["inputFaceColorMatrixBlack"] == 0.15 && dark.glass.numbers["inputFaceColorMatrixBlack"] == 0.05)
        #expect(light.glass.colors["inputFaceColorMatrixFillColor"] == .gray(1, alpha: 0))
        #expect(dark.glass.colors["inputFaceColorMatrixFillColor"] == .gray(0, alpha: 0.02))
        #expect(light.glass.specularMatrix[4] == 0.2 && dark.glass.specularMatrix[4] == 0.25)
    }

    @Test func theAppearancesDifferWhereTheDocksDo() {
        let differing = Set(light.glass.numbers.keys.filter { light.glass.numbers[$0] != dark.glass.numbers[$0] })
        #expect(differing == ["inputBlurRadius", "inputFaceColorMatrixWhite", "inputFaceColorMatrixBlack",
                              "inputFaceColorMatrixMaxLuma", "inputFaceColorMatrixMaxLumaSDR"])
        #expect(light.glass.numbers["inputBlurRadius"] == 2 && dark.glass.numbers["inputBlurRadius"] == 3.5)
        #expect(light.selectionBlend == "plusD" && dark.selectionBlend == "plusL")
        #expect(light.label == .gray(0, alpha: 0.85) && dark.label == .gray(1, alpha: 0.95))
    }

    // Plus-darker adds and subtracts 1, plus-lighter adds; both clamp. Over the
    // native body (light 38 / 231 / 255,50,50 and dark 10 / 176 / 238,29,29 over
    // black, white and red) the native ring measured as below.
    @Test(arguments: [
        (false, 38.0, 0.0), (false, 231, 171), (false, 255, 197), (false, 50, 0),
        (true, 10, 76), (true, 176, 238), (true, 238, 255), (true, 29, 95),
    ])
    func theSelectionBlendPredictsTheNativeRing(isDark: Bool, body: Double, ring: Double) {
        let material = SwitcherMaterial.forAppearance(isDark: isDark)
        let gray = material.selectionGray * 255
        let predicted = isDark ? min(255, body + gray) : max(0, body + gray - 255)
        #expect(abs(predicted - ring) <= 4, "body \(body)")
    }

    @Test func theGlassShowsTheDocksBlurFill() {
        // 8 backdrop pixels at half scale: the 16-point blur measured on native.
        for material in [light, dark] {
            #expect(material.glass.numbers["inputBlurFillBlurRadius"] == 8)
            #expect(material.glass.numbers["inputBlurFillNormalOpacity"] == 1)
        }
        #expect(light.backdropMargin == 16 && dark.backdropMargin == 16)
        #expect(SwitcherMaterial.backdropMargin(blurFillRadius: 0) == 0.5)
    }

    // The face tint for each look, from the Dock's archive: black, white, saturation, fill.
    @Test(arguments: [
        (false, false, true, 0.4, 0.92, 0.9, SwitcherMaterial.RGBA.gray(1, alpha: 0.1)),
        (false, true, false, 0.125, 0.7, 0.8, .gray(1, alpha: 0.12)),
        (false, true, true, 0.125, 0.7, 0.8, .gray(1, alpha: 0.12)),
        (true, false, true, 0.05, 0, 0.7, .gray(0, alpha: 0.25)),
        (true, true, false, 0.1, 0.65, 0.8, .gray(0, alpha: 0.15)),
        (true, true, true, 0.1, 0.65, 0.8, .gray(0, alpha: 0.15)),
    ])
    func reduceTransparencyAndIncreaseContrastHaveTheirOwnFace(
        isDark: Bool, contrast: Bool, transparency: Bool,
        black: Double, white: Double, saturation: Double, fill: SwitcherMaterial.RGBA
    ) {
        for borders in [false, true] {
            let options = DisplayOptions(increaseContrast: contrast, reduceTransparency: transparency, showBorders: borders)
            let glass = SwitcherMaterial.forAppearance(isDark: isDark, options: options).glass
            #expect(glass.numbers["inputFaceColorMatrixBlack"] == black)
            #expect(glass.numbers["inputFaceColorMatrixWhite"] == white)
            #expect(glass.numbers["inputFaceColorMatrixSaturation"] == saturation)
            #expect(glass.colors["inputFaceColorMatrixFillColor"] == fill)
            // A full-strength wide blur and no refraction.
            #expect(glass.numbers["inputBlurRadius"] == 50)
            #expect(glass.numbers["inputBlurOpacity1"] == 1 && glass.numbers["inputBlurOpacity2"] == 1)
            #expect(glass.numbers["inputInnerRefractionAmount"] == 0 && glass.numbers["inputRefractionOpacity"] == 0)
            // Unchanged: the blur fill and the appearance's luma ceiling.
            #expect(glass.numbers["inputBlurFillBlurRadius"] == 8)
            #expect(glass.numbers["inputFaceColorMatrixMaxLuma"] == (isDark ? 0.75 : 1))
        }
    }

    @Test(arguments: DisplayOptions.all)
    func theRimAndHighlightFollowTheOptionsNotTheAppearance(options: DisplayOptions) {
        let lightLook = SwitcherMaterial.forAppearance(isDark: false, options: options)
        let darkLook = SwitcherMaterial.forAppearance(isDark: true, options: options)
        #expect(lightLook.specular == darkLook.specular && lightLook.rimMaximum == darkLook.rimMaximum)
        let white = options.increaseContrast ? 0.75 : (options.showBorders ? 0.9 : 1)
        #expect(lightLook.specular == (options.showBorders ? .outline(white: white) : .keyFill(white: white)))
        #expect(lightLook.rimMaximum == (options.showBorders ? 1 : 1.5))
        #expect(lightLook.glass.numbers["inputKeyFillHighlightHeight"] == (options.showBorders ? 0 : 0.5))
        // Show borders has its own specular matrix, whatever else is on.
        let plain = SwitcherMaterial.forAppearance(isDark: false, options: DisplayOptions(showBorders: options.showBorders))
        #expect(lightLook.glass.specularMatrix == plain.glass.specularMatrix)
        #expect((lightLook.glass.specularMatrix == light.glass.specularMatrix) == !options.showBorders)
        // The selection never changes.
        #expect(lightLook.selectionGray == light.selectionGray && darkLook.selectionBlend == dark.selectionBlend)
    }

    @Test func showBordersAloneKeepsTheDefaultGlass() {
        for isDark in [false, true] {
            let base = SwitcherMaterial.forAppearance(isDark: isDark)
            let bordered = SwitcherMaterial.forAppearance(isDark: isDark, options: DisplayOptions(showBorders: true))
            let changed = Set(base.glass.numbers.keys.filter { base.glass.numbers[$0] != bordered.glass.numbers[$0] })
            #expect(changed == ["inputKeyFillHighlightHeight"])
            #expect(bordered.glass.colors == base.glass.colors)
        }
        #expect(SwitcherMaterial.forAppearance(isDark: false, options: DisplayOptions(showBorders: true))
            .glass.specularMatrix[0] == 0.8087)
        #expect(SwitcherMaterial.forAppearance(isDark: true, options: DisplayOptions(showBorders: true))
            .glass.specularMatrix[0] == 0.9661)
    }

    @Test func everyLookSetsTheSameInputs() {
        let keys = Set(light.glass.numbers.keys)
        for options in DisplayOptions.all {
            for isDark in [false, true] {
                let look = SwitcherMaterial.forAppearance(isDark: isDark, options: options)
                #expect(Set(look.glass.numbers.keys) == keys)
                #expect(look.isDark == isDark && look.options == options)
            }
        }
    }

    @Test func theFallbackDarkensInLightModeAndLightensInDark() {
        for options in DisplayOptions.all {
            let light = SwitcherMaterial.fallback(isDark: false, options: options).selection
            let dark = SwitcherMaterial.fallback(isDark: true, options: options).selection
            #expect(light.red == 0 && light.green == 0 && light.blue == 0, "\(options)")
            #expect(dark.red == 1 && dark.green == 1 && dark.blue == 1, "\(options)")
            #expect(light.alpha > 0 && light.alpha < 1 && dark.alpha > 0 && dark.alpha < 1, "\(options)")
        }
    }

    @Test func theFallbackHasATintPerFace() {
        for isDark in [false, true] {
            let plain = SwitcherMaterial.fallback(isDark: isDark, options: DisplayOptions())
            let contrast = SwitcherMaterial.fallback(isDark: isDark, options: DisplayOptions(increaseContrast: true))
            let transparency = SwitcherMaterial.fallback(isDark: isDark, options: DisplayOptions(reduceTransparency: true))
            // Each face has its own tint; Increase Contrast wins over Reduce Transparency.
            #expect(contrast.glassTint != plain.glassTint && transparency.glassTint != plain.glassTint)
            #expect(SwitcherMaterial.fallback(isDark: isDark, options: DisplayOptions(increaseContrast: true,
                                                                                     reduceTransparency: true)) == contrast)
            // Show borders changes neither the tint nor the selection.
            for options in DisplayOptions.all where options.showBorders {
                var without = options
                without.showBorders = false
                #expect(SwitcherMaterial.fallback(isDark: isDark, options: options)
                    == SwitcherMaterial.fallback(isDark: isDark, options: without))
            }
            // The material carries the same fallback.
            #expect(SwitcherMaterial.forAppearance(isDark: isDark, options: DisplayOptions(increaseContrast: true)).fallback == contrast)
        }
    }
}

@Suite struct RGBATests {
    @Test func grayMakesAFourComponentColorInTheGivenSpace() {
        let space = CGColorSpace(name: CGColorSpace.extendedSRGB)!
        let color = SwitcherMaterial.RGBA.gray(0.5, alpha: 0.25).cgColor(in: space)
        #expect(color.components == [0.5, 0.5, 0.5, 0.25] && color.colorSpace == space)
    }
}

/// The Dock's glass across the Liquid Glass slider, from its dumps (22 Nov 2026): blur radius,
/// the second blur opacity, the fill's radius and opacity, and the backdrop margin.
@Suite struct LiquidGlassResponseTests {
    private struct Row {
        var glass: LiquidGlass
        var blur: Double, blurOpacity: Double, fillRadius: Double, fillOpacity: Double, margin: CGFloat
    }

    private func material(_ glass: LiquidGlass, dark: Bool = false, transparency: Bool = false) -> SwitcherMaterial {
        SwitcherMaterial.forAppearance(isDark: dark, options: DisplayOptions(reduceTransparency: transparency, liquidGlass: glass))
    }

    private func check(_ m: SwitcherMaterial, _ row: Row) {
        let n = m.glass.numbers
        func near(_ a: Double?, _ b: Double) -> Bool { abs((a ?? .nan) - b) < 1e-9 }
        #expect(near(n["inputBlurRadius"], row.blur), "\(row.glass) blur")
        #expect(near(n["inputBlurOpacity1"], row.blurOpacity), "\(row.glass) blur opacity")
        #expect(near(n["inputBlurFillBlurRadius"], row.fillRadius), "\(row.glass) fill radius")
        #expect(near(n["inputBlurFillNormalOpacity"], row.fillOpacity), "\(row.glass) fill opacity")
        #expect(m.backdropMargin == row.margin, "\(row.glass) margin")
    }

    @Test func lightFollowsTheDock() {
        for row in [Row(glass: .amount(0), blur: 0, blurOpacity: 0, fillRadius: 0, fillOpacity: 0, margin: 0.5),
                    Row(glass: .amount(0.1), blur: 0.4, blurOpacity: 0.5, fillRadius: 0, fillOpacity: 0, margin: 0.5),
                    Row(glass: .amount(0.25), blur: 1, blurOpacity: 0.5, fillRadius: 0, fillOpacity: 0, margin: 0.5),
                    Row(glass: .amount(0.4), blur: 1.6, blurOpacity: 0.5, fillRadius: 0, fillOpacity: 0, margin: 0.5),
                    Row(glass: .amount(0.5), blur: 2, blurOpacity: 0.5, fillRadius: 0, fillOpacity: 0, margin: 0.5),
                    Row(glass: .systemDefault, blur: 2, blurOpacity: 0.5, fillRadius: 0, fillOpacity: 0, margin: 0.5),
                    Row(glass: .amount(0.6), blur: 2, blurOpacity: 0.5, fillRadius: 8, fillOpacity: 0.2, margin: 16),
                    Row(glass: .amount(0.75), blur: 2, blurOpacity: 0.5, fillRadius: 8, fillOpacity: 0.5, margin: 16),
                    Row(glass: .amount(1), blur: 2, blurOpacity: 0.5, fillRadius: 8, fillOpacity: 1, margin: 16)] {
            check(material(row.glass), row)
        }
    }

    @Test func darkFollowsTheDock() {
        check(material(.amount(0.1), dark: true),
              Row(glass: .amount(0.1), blur: 0.7, blurOpacity: 0.5, fillRadius: 0, fillOpacity: 0, margin: 0.5))
        check(material(.amount(0.25), dark: true),
              Row(glass: .amount(0.25), blur: 1.75, blurOpacity: 0.5, fillRadius: 0, fillOpacity: 0, margin: 0.5))
        check(material(.amount(1), dark: true),
              Row(glass: .amount(1), blur: 3.5, blurOpacity: 0.5, fillRadius: 8, fillOpacity: 1, margin: 16))
    }

    // Reduce Transparency (and Increase Contrast) keep their solid blur; only the fill moves.
    @Test func aSolidLookKeepsItsBlur() {
        check(material(.amount(0), transparency: true),
              Row(glass: .amount(0), blur: 50, blurOpacity: 1, fillRadius: 0, fillOpacity: 0, margin: 0.5))
        check(material(.amount(0.75), transparency: true),
              Row(glass: .amount(0.75), blur: 50, blurOpacity: 1, fillRadius: 8, fillOpacity: 0.5, margin: 16))
    }

    // The rest of the glass never moves with the slider.
    @Test func onlyTheBlurAndFillMove() {
        let moving: Set = ["inputBlurRadius", "inputBlurOpacity0", "inputBlurOpacity1", "inputBlurOpacity2",
                           "inputBlurOpacity3", "inputBlurFillBlurRadius", "inputBlurFillNormalOpacity"]
        let clear = material(.amount(0)).glass.numbers, tinted = material(.amount(1)).glass.numbers
        #expect(Set(clear.keys) == Set(tinted.keys))
        #expect(clear.filter { !moving.contains($0.key) } == tinted.filter { !moving.contains($0.key) })
        #expect(material(.amount(0)).glass.colors == material(.amount(1)).glass.colors)
    }
}
