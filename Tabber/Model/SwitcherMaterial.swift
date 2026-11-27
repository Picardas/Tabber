import CoreGraphics

/// How the switcher panel looks in one appearance and set of accessibility
/// display options. `glass`, the rim and the selection blend are the native
/// panel's own values, read from the Dock's layer archive (its D key while the
/// switcher shows) for all sixteen looks on macOS 27.2; `DockGlass` rebuilds
/// them. `fallback` is the closest match with public API only.
nonisolated struct SwitcherMaterial: Sendable, Equatable {
    /// A color as four components, kept free of any color space until drawn.
    struct RGBA: Sendable, Equatable {
        var red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat
        /// A neutral gray: `white` in every channel.
        static func gray(_ white: CGFloat, alpha: CGFloat = 1) -> RGBA {
            RGBA(red: white, green: white, blue: white, alpha: alpha)
        }

        /// In an RGB color space (sRGB for drawing, extended sRGB for filters),
        /// where four components always make a color.
        func cgColor(in space: CGColorSpace) -> CGColor {
            CGColor(colorSpace: space, components: [red, green, blue, alpha])!
        }
    }

    /// The `glassBackground` filter's inputs, plus the specular layer's color matrix.
    struct Glass: Sendable, Equatable {
        var numbers: [String: Double]
        var colors: [String: RGBA]
        /// A row-major 4 × 5 `CAColorMatrix`.
        var specularMatrix: [Float]
    }

    /// The highlight on the panel's edge, drawn through the specular layer.
    enum Specular: Sendable, Equatable {
        /// `CASDFKeyFillHighlightEffect`, its key and fill white at this alpha.
        case keyFill(white: Double)
        /// Show borders: `CASDFGradientEffect`, clear inside to white at this
        /// alpha over the outermost point.
        case outline(white: Double)
    }

    /// The public stand-in for the selection's blend: a translucent square.
    struct Fallback: Sendable, Equatable {
        var glassTint: RGBA?
        var selection: RGBA
    }

    /// The appearance and display options this look is for.
    let isDark: Bool
    let options: DisplayOptions
    /// The Dock's filter values, which `DockGlass` applies.
    let glass: Glass
    let specular: Specular
    /// `CASDFOutputEffect.maximum`: how far out the rim the refraction reaches.
    let rimMaximum: Double
    /// Gray drawn with `selectionBlend` (plus-darker or plus-lighter) over the glass.
    let selectionGray: CGFloat
    /// The compositing filter's name: `plusD` in light mode, `plusL` in dark.
    let selectionBlend: String
    /// The app name's color.
    let label: RGBA
    /// The public glass's values, used when the Dock's can't be rebuilt.
    let fallback: Fallback

    /// The plain looks, with no accessibility display option on, made once.
    static let light = SwitcherMaterial(isDark: false, options: DisplayOptions())
    static let dark = SwitcherMaterial(isDark: true, options: DisplayOptions())

    /// The plain look for an appearance.
    static func forAppearance(isDark: Bool) -> SwitcherMaterial { isDark ? dark : light }

    /// The look for these accessibility display settings, as the Dock builds it:
    /// - Reduce Transparency or Increase Contrast: a 50-point blur at full
    ///   opacity, no refraction, and their own face tint. Increase Contrast's
    ///   wins when both are on.
    /// - Increase Contrast also dims the edge highlight to 75 % white.
    /// - Show borders: a white outline instead of the highlight, a narrower rim
    ///   and its own specular color matrix.
    static func forAppearance(isDark: Bool, options: DisplayOptions) -> SwitcherMaterial {
        options == DisplayOptions() ? forAppearance(isDark: isDark)
                                    : SwitcherMaterial(isDark: isDark, options: options)
    }

    private init(isDark: Bool, options: DisplayOptions) {
        self.isDark = isDark
        self.options = options
        var numbers = Self.sharedNumbers.merging(isDark ? Self.darkNumbers : Self.lightNumbers) { $1 }
        var faceFill: RGBA = isDark ? .gray(0, alpha: 0.02) : .gray(1, alpha: 0)
        if options.increaseContrast || options.reduceTransparency {
            numbers.merge(Self.solidNumbers) { $1 }
            let face = options.increaseContrast ? (isDark ? Self.darkContrast : Self.lightContrast)
                                                : (isDark ? Self.darkTransparency : Self.lightTransparency)
            numbers.merge(face.numbers) { $1 }
            faceFill = face.fill
        }
        var matrix = isDark ? Self.darkSpecular : Self.lightSpecular
        let highlightWhite = options.increaseContrast ? 0.75 : 1
        if options.showBorders {
            numbers["inputKeyFillHighlightHeight"] = 0
            matrix = isDark ? Self.darkOutlineSpecular : Self.lightOutlineSpecular
            specular = .outline(white: options.increaseContrast ? 0.75 : 0.9)
            rimMaximum = 1
        } else {
            specular = .keyFill(white: highlightWhite)
            rimMaximum = 1.5
        }
        numbers = Self.following(options.liquidGlass, numbers,
                                 solid: options.increaseContrast || options.reduceTransparency)
        glass = Glass(numbers: numbers,
                      colors: [
                          "inputFaceColorMatrixFillColor": faceFill,
                          "inputShadowColorMatrixFillColor": .gray(0, alpha: 0.1),
                      ],
                      specularMatrix: matrix)
        selectionGray = isDark ? 65.0 / 255 : 198.0 / 255
        selectionBlend = isDark ? "plusL" : "plusD"
        label = isDark ? .gray(1, alpha: 0.95) : .gray(0, alpha: 0.85)
        fallback = Self.fallback(isDark: isDark, options: options)
    }

    /// Public glass tint/selection fallbacks (Increase Contrast wins over Reduce Transparency).
    static func fallback(isDark: Bool, options: DisplayOptions) -> Fallback {
        switch (isDark, options.increaseContrast, options.reduceTransparency) {
        case (false, true, _):
            Fallback(glassTint: .gray(0.39, alpha: 0.47), selection: .gray(0, alpha: 0.32))
        case (false, false, true):
            Fallback(glassTint: .gray(0.82, alpha: 0.51), selection: .gray(0, alpha: 0.25))
        case (false, false, false):
            Fallback(glassTint: .gray(0, alpha: 0.08), selection: .gray(0, alpha: 0.22))
        case (true, true, _):
            Fallback(glassTint: .gray(0.17, alpha: 0.59), selection: .gray(1, alpha: 0.29))
        case (true, false, true):
            Fallback(glassTint: .gray(0.02, alpha: 0.97), selection: .gray(1, alpha: 0.26))
        case (true, false, false):
            Fallback(glassTint: .gray(0, alpha: 0.12), selection: .gray(1, alpha: 0.25))
        }
    }

    // MARK: - Liquid Glass

    /// Applies the Liquid Glass slider: 0–0.5 scales blur radius (zero opacity at 0 unless solid),
    /// 0.5–1 brings in the frosted fill; unset defaults to 0.5.
    static func following(_ liquidGlass: LiquidGlass, _ tinted: [String: Double],
                          solid: Bool) -> [String: Double] {
        let amount = switch liquidGlass {
        case .systemDefault: 0.5
        case let .amount(value): value
        }
        var numbers = tinted
        if !solid {
            numbers["inputBlurRadius"] = (tinted["inputBlurRadius"] ?? 0) * min(1, amount / 0.5)
            if amount == 0 {
                for index in 0...3 { numbers["inputBlurOpacity\(index)"] = 0 }
            }
        }
        let fill = max(0, (amount - 0.5) / 0.5)
        numbers["inputBlurFillBlurRadius"] = fill > 0 ? tinted["inputBlurFillBlurRadius"] : 0
        numbers["inputBlurFillNormalOpacity"] = (tinted["inputBlurFillNormalOpacity"] ?? 0) * fill
        return numbers
    }

    // MARK: - The Dock's values

    /// The filter's source: the SDF layer of that name under the backdrop.
    static let sourceSublayerName = "@0"
    /// The `glassBackground` filter's shadow offset, as the Dock sets it.
    static let shadowOffset = CGSize(width: 0, height: 8)
    /// The backdrop samples at half the display's scale, as the Dock's does.
    static let backdropScale = 0.5
    /// The most the backdrop reaches past the panel (with the blur fill on); the window
    /// keeps this margin whatever the look.
    static let maximumBackdropMargin: CGFloat = 16

    /// How far the backdrop reaches past the panel on every side, so the blur near the
    /// edges samples what's really there: the blur fill's reach (its radius at the
    /// backdrop's half scale: 8 → 16 pt), or half a point without it, as the Dock's.
    static func backdropMargin(blurFillRadius: Double) -> CGFloat {
        min(maximumBackdropMargin, max(0.5, blurFillRadius / backdropScale))
    }

    /// This look's backdrop margin, from its blur fill.
    var backdropMargin: CGFloat {
        Self.backdropMargin(blurFillRadius: glass.numbers["inputBlurFillBlurRadius"] ?? 0)
    }
    /// The SDF output band's inner end (its outer end is `rimMaximum`).
    static let rimMinimum = -10_000.0
    /// Show borders' outline: where its three colors sit, in points from the edge.
    static let outlineDistances: [Double] = [-0.5, 0, 0.5]

    /// `CASDFKeyFillHighlightEffect`, the same in both appearances, with white key and fill.
    static let highlight: [String: Double] = [
        "curvature": 0.75, "keyAngle": 0, "fillAngle": Double.pi,
        "keyAmount": 0.5, "fillAmount": 0.5, "keyHeight": 1, "fillHeight": 1,
        "keySpread": 1.523526992886717, "fillSpread": 1.523526992886717,
        "keyHeightScale": 1, "fillHeightScale": 1, "keySpreadScale": 1, "fillSpreadScale": 1,
        "keyHeightOffset": 0, "fillHeightOffset": 0, "keySpreadOffset": 0, "fillSpreadOffset": 0,
        "diffuseHeightScale": 8, "diffuseSpreadScale": 0.6499999761581421,
        "diffuseAmountScale": 0.1500000059604645,
    ]

    /// The face and blur that differ between the appearances.
    private static let lightNumbers: [String: Double] = [
        "inputBlurRadius": 2,
        "inputFaceColorMatrixWhite": 0.9, "inputFaceColorMatrixBlack": 0.15,
        "inputFaceColorMatrixMaxLuma": 1, "inputFaceColorMatrixMaxLumaSDR": 1,
    ]

    private static let darkNumbers: [String: Double] = [
        "inputBlurRadius": 3.5,
        "inputFaceColorMatrixWhite": 0.92, "inputFaceColorMatrixBlack": 0.05,
        "inputFaceColorMatrixMaxLuma": 0.75, "inputFaceColorMatrixMaxLumaSDR": 0.75,
    ]

    /// The rest of the filter's inputs, the same in both appearances.
    private static let sharedNumbers: [String: Double] = [
        "inputInnerRefractionAmount": -29.88, "inputInnerRefractionHeight": 13.28,
        "inputOuterRefractionAmount": 0, "inputOuterRefractionHeight": 0,
        "inputRefractionDistance0": -1, "inputRefractionDistance1": 0, "inputRefractionOpacity": 0.2,
        "inputBlurOpacity0": 1, "inputBlurOpacity1": 0.5, "inputBlurOpacity2": 0.5, "inputBlurOpacity3": 1,
        "inputBlurDistance0": -83, "inputBlurDistance1": -1, "inputBlurDistance2": 0, "inputBlurDistance3": 0,
        "inputFaceOpacity": 1, "inputFaceColorMatrixSaturation": 1.25,
        "inputBleedAmount": 0, "inputBleedHeight": 0, "inputBleedBlurRadius": 0,
        "inputBleedDistance0": 1, "inputBleedDistance1": 0, "inputBleedOpacity": 0,
        "inputBleedDarkenBlend": 1,
        "inputBleedColorMatrixWhite": 1, "inputBleedColorMatrixBlack": 0.75,
        "inputBleedColorMatrixSaturation": 1.2,
        "inputShadowAmount": 75, "inputShadowHeight": 66.4, "inputShadowOpacity": 0,
        "inputShadowColorMatrixWhite": 1, "inputShadowColorMatrixBlack": 0,
        "inputShadowColorMatrixSaturation": 1.2,
        "inputShadowDistanceOffset": 0, "inputShadowBlurRadius": 0, "inputShadowRadius": 0,
        "inputRingShadowOffset": 0, "inputRingShadowStrokeWidth": 0, "inputRingShadowBlurRadius": 0,
        "inputRingShadowOpacity": 0, "inputRingShadowMask": 0,
        "inputKeyFillHighlightHeight": 0.5, "inputKeyFillHighlightAngle": 1.570796326794897,
        "inputKeyFillHighlightSpread": 2.094395102393195, "inputKeyFillHighlightSpreadSDR": 1.308996938995747,
        "inputKeyFillHighlightAmount": 0.4, "inputKeyFillHighlightEffectOffset": -0.5,
        "inputKeyFillHighlightColorBias": -0.25,
        // The blur most of the glass shows: 8 backdrop pixels, 16 points at half scale.
        "inputBlurFillBlurRadius": 8, "inputBlurFillLightenOpacity": 0, "inputBlurFillDarkenOpacity": 0,
        "inputBlurFillNormalOpacity": 1,
        "inputSDRHoldingToneEnabled": 0, "inputSDRHoldingToneWhite": 1,
        "inputSDRGradientDistance0": 0, "inputSDRGradientDistance1": 0, "inputSDRShadowOpacity": 0,
        "inputMaxHeadroom": 9999, "inputShadowVibrancyContribution": 0, "inputClamp": 1,
        "inputClampPreserveHue": 0,
    ]

    /// Reduce Transparency and Increase Contrast: a full-strength wide blur, no refraction.
    private static let solidNumbers: [String: Double] = [
        "inputBlurRadius": 50, "inputBlurOpacity1": 1, "inputBlurOpacity2": 1,
        "inputInnerRefractionAmount": 0, "inputInnerRefractionHeight": 0, "inputRefractionOpacity": 0,
    ]

    /// The face tint of a solid look (Reduce Transparency or Increase Contrast).
    private struct Face {
        var numbers: [String: Double]
        var fill: RGBA
    }

    private static let lightTransparency = Face(
        numbers: ["inputFaceColorMatrixBlack": 0.4, "inputFaceColorMatrixWhite": 0.92,
                  "inputFaceColorMatrixSaturation": 0.9],
        fill: .gray(1, alpha: 0.1))
    private static let darkTransparency = Face(
        numbers: ["inputFaceColorMatrixBlack": 0.05, "inputFaceColorMatrixWhite": 0,
                  "inputFaceColorMatrixSaturation": 0.7],
        fill: .gray(0, alpha: 0.25))
    private static let lightContrast = Face(
        numbers: ["inputFaceColorMatrixBlack": 0.125, "inputFaceColorMatrixWhite": 0.7,
                  "inputFaceColorMatrixSaturation": 0.8],
        fill: .gray(1, alpha: 0.12))
    private static let darkContrast = Face(
        numbers: ["inputFaceColorMatrixBlack": 0.1, "inputFaceColorMatrixWhite": 0.65,
                  "inputFaceColorMatrixSaturation": 0.8],
        fill: .gray(0, alpha: 0.15))

    /// The specular layer's color matrices: with Show borders, then without.
    private static let lightOutlineSpecular: [Float] = [
        0.8087, -0.6438, -0.0649, 0, 0.9,
        -0.1913, 0.3563, -0.065, 0, 0.9,
        -0.1914, -0.6436, 0.935, 0, 0.9,
        0, 0, 0, 1, 0,
    ]

    private static let darkOutlineSpecular: [Float] = [
        0.9661, -0.7868, -0.0793, 0, 0.9,
        -0.2338, 0.4133, -0.0794, 0, 0.9,
        -0.2339, -0.7867, 1.1206, 0, 0.9,
        0, 0, 0, 1, 0,
    ]

    private static let lightSpecular: [Float] = [
        1.2625, -0.2385, -0.024, 0, 0.2,
        -0.0708, 1.0949, -0.0241, 0, 0.2,
        -0.0709, -0.2383, 1.3093, 0, 0.2,
        0, 0, 0, 1, 0,
    ]

    private static let darkSpecular: [Float] = [
        1.0937, -0.3577, -0.036, 0, 0.25,
        -0.1063, 0.8424, -0.0361, 0, 0.25,
        -0.1064, -0.3575, 1.1639, 0, 0.25,
        0, 0, 0, 1, 0,
    ]
}
