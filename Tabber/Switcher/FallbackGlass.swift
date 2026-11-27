import AppKit

/// The public stand-in: clear glass, tinted to the native panel's levels.
final class FallbackGlass: NSGlassEffectView {
    /// The display options the panel was built for (it's rebuilt when they change).
    private let options: DisplayOptions

    init(options: DisplayOptions) {
        self.options = options
        super.init(frame: .zero)
        style = .clear
        updateTint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
    }

    private func updateTint() {
        let isDark = PanelDrawing.isDark(effectiveAppearance)
        tintColor = SwitcherMaterial.fallback(isDark: isDark, options: options).glassTint
            .flatMap { NSColor(cgColor: $0.cgColor(in: PanelDrawing.sRGB)) }
    }
}
