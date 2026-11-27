import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// Changes that happen in a single frame, as natively. Nested calls share the outer transaction.
private func withoutActions<T>(_ body: () throws -> T) rethrows -> T {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    return try body()
}

/// Draws the panel like the Dock's `BezelIconListLayer`: the glass, the
/// selection, the icons and the name as sibling layers in one tree, so the
/// selection's plus-darker / plus-lighter blend sees the glass beneath it.
/// Hosts its own layer, in Core Animation's coordinates (origin bottom left).
final class SwitcherRenderView: NSView {
    /// The name's font: bold 13 pt, as the Dock's.
    private static let font = NSFont.systemFont(ofSize: 13, weight: .bold)
    /// The list row subtitle's font: regular 11 pt.
    private static let subtitleFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    /// The scroll chevrons' symbol size.
    private static let arrowPointSize: CGFloat = 12
    private static let measuring: [NSAttributedString.Key: Any] = [.font: font]
    /// Natively everything changes in a single frame. Disabling actions per
    /// transaction isn't enough: a text layer redraws its text on the next
    /// display pass, after the transaction, and would cross-fade the old name.
    private static let still: [String: any CAAction] = [
        "contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull(),
        "backgroundColor": NSNull(), "foregroundColor": NSNull(), "cornerRadius": NSNull(),
        "opacity": NSNull(),
    ]

    private struct SymbolKey: Hashable {
        var name: String
        var pointSize: Int
    }

    private let host = CALayer()
    private let glass: DockGlass?
    /// The display options the panel was built for (it's rebuilt when they change).
    private let options: DisplayOptions
    private let selectionLayer = CALayer()
    private let label = CATextLayer()
    /// At the start and the end, each shown when the strip or list scrolls and there's more that way.
    private let arrows = [SwitcherRenderView.arrow("chevron.left"), SwitcherRenderView.arrow("chevron.right")]
    private var arrowStyle: WindowsLayoutStyle = .icons
    private var iconLayers: [CALayer] = []
    private var badgeLayers: [CALayer] = []
    private var rowTitleLayers: [CATextLayer] = []
    private var rowSubtitleLayers: [CATextLayer] = []
    private var names: [String] = []
    private var subtitles: [String?] = []
    private var states: [WindowState?] = []
    /// Kept for the session; an icon is drawn only once it scrolls into view, then kept.
    private var images: [NSImage?] = []
    /// Each item's app launch, which its drawing is cached under.
    private var iconKeys: [IconCache<Any>.Key?] = []
    private var drawn = IndexSet()
    /// The icons drawn, per app launch and image, for one icon size and scale, kept across
    /// sessions: a ⌘⇥ draws only icons it hasn't drawn before, a reload keeps the icons it
    /// already drew, and an app's windows (Windows mode) share one drawing. Bounded; an app
    /// that quits is forgotten (`forgetIcons`), and memory pressure empties it (`dropIconCache`).
    private var iconCache = IconCache<Any>()
    private var symbolCache: [SymbolKey: NSImage] = [:]
    private var labelColor: CGColor?
    private var secondaryColor: CGColor?
    private var badgeBackingColor: CGColor?
    private var badgeGlyphColor: CGColor?
    private var scale: CGFloat = 2
    private var layout = SwitcherLayout(count: 0, available: .zero)
    private var selection = -1

    var hostLayer: CALayer { host }
    var dockGlass: DockGlass? { glass }
    var highlightLayer: CALayer { selectionLayer }
    var titleLabelLayer: CATextLayer { label }
    var arrowLayers: [CALayer] { arrows }
    var itemIconLayers: [CALayer] { iconLayers }
    var itemBadgeLayers: [CALayer] { badgeLayers }
    var itemRowTitleLayers: [CATextLayer] { rowTitleLayers }
    var itemRowSubtitleLayers: [CATextLayer] { rowSubtitleLayers }
    var iconCacheCount: Int { iconCache.count }
    var currentScale: CGFloat { scale }
    var currentLabelColor: CGColor? { labelColor }
    var currentSecondaryColor: CGColor? { secondaryColor }
    var currentBadgeBackingColor: CGColor? { badgeBackingColor }
    var currentBadgeGlyphColor: CGColor? { badgeGlyphColor }

    /// After the panel shows: lets the Dock glass clear its crash latch.
    func didShow() {
        glass?.didShow()
    }

    init(glass: DockGlass?, options: DisplayOptions) {
        self.glass = glass
        self.options = options
        super.init(frame: .zero)
        layer = host
        wantsLayer = true
        if let glass { host.addSublayer(glass.root) }
        selectionLayer.cornerCurve = .continuous
        selectionLayer.actions = Self.still
        label.actions = Self.still
        host.addSublayer(selectionLayer)
        label.font = Self.font
        label.fontSize = Self.font.pointSize
        label.alignmentMode = .left
        label.truncationMode = .middle
        host.addSublayer(label)
        arrows.forEach(host.addSublayer)
        updateAppearance()
    }

    /// An SF Symbols chevron, used as a mask so it takes the layer's color.
    private static func arrow(_ symbol: String) -> CALayer {
        let arrow = CALayer()
        let mask = CALayer()
        arrow.actions = still
        mask.actions = still
        mask.contentsGravity = .resizeAspect
        let configuration = NSImage.SymbolConfiguration(pointSize: arrowPointSize, weight: .semibold)
        mask.contents = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        arrow.mask = mask
        arrow.isHidden = true
        return arrow
    }

    private static func makeBadgeLayer() -> CALayer {
        let badge = CALayer()
        badge.actions = still
        let glyph = CALayer()
        glyph.actions = still
        let mask = CALayer()
        mask.actions = still
        mask.contentsGravity = .resizeAspect
        glyph.mask = mask
        badge.addSublayer(glyph)
        badge.isHidden = true
        return badge
    }

    private static func makeTextLayer(font: NSFont) -> CATextLayer {
        let text = CATextLayer()
        text.actions = still
        text.font = font
        text.fontSize = font.pointSize
        text.alignmentMode = .left
        text.truncationMode = .end
        text.isHidden = true
        return text
    }

    private func symbolImage(named symbol: String, pointSize: CGFloat, weight: NSFont.Weight = .semibold) -> NSImage? {
        let rounded = max(6, Int(pointSize.rounded()))
        let key = SymbolKey(name: symbol, pointSize: rounded)
        if let cached = symbolCache[key] { return cached }
        let configuration = NSImage.SymbolConfiguration(pointSize: CGFloat(rounded), weight: weight)
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return nil }
        symbolCache[key] = image
        return image
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    /// Shows these items at this layout and scale, in a single frame.
    func configure(_ items: [SwitcherItem], selection: Int, layout: SwitcherLayout, scale: CGFloat) {
        withoutActions { configureNow(items, selection: selection, layout: layout, scale: scale) }
    }

    private func configureNow(_ items: [SwitcherItem], selection: Int, layout: SwitcherLayout,
                              scale: CGFloat) {
        // The cache holds drawings for one size; a new size or scale draws every icon again.
        iconCache.prepare(pointSize: layout.iconSize, scale: scale)
        self.layout = layout
        names = items.map(\.name)
        subtitles = items.map(\.subtitle)
        states = items.map(\.state)
        glass?.layout(size: layout.size, cornerRadius: layout.panelCornerRadius)
        while iconLayers.count < items.count {
            let icon = CALayer()
            icon.actions = Self.still
            icon.contentsGravity = .resizeAspect
            // Under the name, as natively; the icon's frame reaches half a point into the label's.
            host.insertSublayer(icon, below: label)
            iconLayers.append(icon)

            let badge = Self.makeBadgeLayer()
            host.insertSublayer(badge, below: label)
            badgeLayers.append(badge)

            let titleLayer = Self.makeTextLayer(font: Self.font)
            titleLayer.foregroundColor = labelColor
            host.insertSublayer(titleLayer, above: label)
            rowTitleLayers.append(titleLayer)

            let subtitleLayer = Self.makeTextLayer(font: Self.subtitleFont)
            subtitleLayer.foregroundColor = secondaryColor
            host.insertSublayer(subtitleLayer, above: label)
            rowSubtitleLayers.append(subtitleLayer)
        }
        // A reload can move apps between layers: a layer keeps its drawing only if it
        // still shows the same image at the same size; the others are drawn as needed.
        images = items.map(\.icon)
        iconKeys = items.map(\.iconKey)
        drawn = []
        self.scale = scale
        for (index, icon) in iconLayers.enumerated() {
            icon.contentsScale = scale
            badgeLayers[index].contentsScale = scale
            badgeLayers[index].sublayers?.first?.contentsScale = scale
            badgeLayers[index].sublayers?.first?.mask?.contentsScale = scale
            rowTitleLayers[index].contentsScale = scale
            rowSubtitleLayers[index].contentsScale = scale
            if index < images.count, let image = images[index], let key = iconKeys[index],
               let contents = icon.contents, let cached = iconCache.peek(key, image: image),
               (contents as AnyObject) === (cached as AnyObject) {
                drawn.insert(index)
            } else {
                icon.contents = nil
            }
        }
        selectionLayer.cornerRadius = layout.selectionCornerRadius
        label.contentsScale = scale
        if arrowStyle != layout.style {
            arrowStyle = layout.style
            let symbols = layout.style == .list ? ["chevron.up", "chevron.down"] : ["chevron.left", "chevron.right"]
            for (arrow, symbol) in zip(arrows, symbols) {
                arrow.mask?.contents = symbolImage(named: symbol, pointSize: Self.arrowPointSize)
            }
        }
        for arrow in arrows {
            arrow.contentsScale = scale
            arrow.mask?.contentsScale = scale
        }
        placeItems()
        self.selection = -1
        selectionLayer.isHidden = !names.indices.contains(selection)
        select(selection)
        if layout.style == .list || !names.indices.contains(selection) {
            label.isHidden = true
            label.string = nil
            label.contents = nil
            label.bounds = .zero
        }
    }

    /// Moves the icons and arrows after the row scrolls, then selects `index`.
    func scroll(to layout: SwitcherLayout, selecting index: Int) {
        withoutActions {
            self.layout = layout
            placeItems()
            selection = -1
            select(index)
        }
    }

    private func placeItems() {
        let visible = layout.visibleRange
        let iconSize = CGSize(width: layout.iconSize, height: layout.iconSize)
        for (index, icon) in iconLayers.enumerated() {
            let isVisible = index < names.count && visible.contains(index)
            icon.isHidden = !isVisible
            let badge = badgeLayers[index]
            let titleLayer = rowTitleLayers[index]
            let subtitleLayer = rowSubtitleLayers[index]
            guard isVisible else {
                badge.isHidden = true
                titleLayer.isHidden = true
                subtitleLayer.isHidden = true
                continue
            }
            icon.frame = flip(layout.iconFrame(at: index))
            icon.opacity = PanelDrawing.iconOpacity(for: states[index])
            if !drawn.contains(index) {
                drawn.insert(index)
                icon.contents = images[index].map { contents(for: $0, key: iconKeys[index], size: iconSize) }
            }
            placeBadge(badge, at: index, state: states[index])
            if layout.style == .list {
                let subtitle = subtitles[index]
                let hasSubtitle = subtitle.map { !$0.isEmpty } ?? false
                titleLayer.isHidden = false
                titleLayer.string = names[index]
                titleLayer.frame = backingAlignedRect(
                    flip(layout.rowTitleFrame(at: index, hasSubtitle: hasSubtitle)),
                    options: .alignAllEdgesNearest)
                if hasSubtitle {
                    subtitleLayer.isHidden = false
                    subtitleLayer.string = subtitle
                    subtitleLayer.frame = backingAlignedRect(
                        flip(layout.rowSubtitleFrame(at: index)),
                        options: .alignAllEdgesNearest)
                } else {
                    subtitleLayer.isHidden = true
                    subtitleLayer.string = nil
                }
            } else {
                titleLayer.isHidden = true
                subtitleLayer.isHidden = true
            }
        }
        for (forward, arrow) in zip([false, true], arrows) {
            arrow.isHidden = forward ? !layout.canScrollForward : !layout.canScrollBackward
            arrow.frame = flip(layout.arrowFrame(forward: forward))
            arrow.mask?.frame = arrow.bounds
        }
    }

    private func placeBadge(_ badge: CALayer, at index: Int, state: WindowState?) {
        guard let symbol = PanelDrawing.badgeSymbol(for: state) else {
            badge.isHidden = true
            return
        }
        badge.isHidden = false
        let frame = flip(layout.badgeFrame(at: index))
        badge.frame = frame
        let glyph = badge.sublayers?.first
        switch layout.style {
        case .icons:
            badge.cornerRadius = frame.height / 2
            badge.backgroundColor = badgeBackingColor
            let inset = max(1, (frame.width * 0.2).rounded(.down))
            let glyphBounds = badge.bounds.insetBy(dx: inset, dy: inset)
            glyph?.frame = glyphBounds
            glyph?.backgroundColor = badgeGlyphColor
            glyph?.mask?.frame = glyph?.bounds ?? .zero
            glyph?.mask?.contents = symbolImage(named: symbol, pointSize: glyphBounds.height)
        case .list:
            badge.cornerRadius = 0
            badge.backgroundColor = nil
            glyph?.frame = badge.bounds
            glyph?.backgroundColor = secondaryColor
            glyph?.mask?.frame = glyph?.bounds ?? .zero
            glyph?.mask?.contents = symbolImage(named: symbol, pointSize: frame.height * 0.8)
        }
    }

    /// The layer contents for an icon at this session's size, drawn once per app launch and image.
    private func contents(for image: NSImage, key: IconCache<Any>.Key?, size: CGSize) -> Any {
        if let key, let cached = iconCache.contents(for: key, image: image) { return cached }
        let sized: NSImage
        if let rep = singleBitmap(of: image, size: size) {
            // Bitmaps only (Calendar's live icon): just the one AppKit would draw at this
            // size, rather than all five.
            sized = NSImage(size: size)
            sized.addRepresentation(rep)
        } else {
            // Sized to the frame, so the image picks a representation that's sharp at it.
            sized = image.copy() as? NSImage ?? image
            sized.size = size
        }
        let contents = sized.layerContents(forContentsScale: scale)
        if let key { iconCache.store(contents, for: key, image: image) }
        return contents
    }

    /// For an image made only of bitmaps, the representation AppKit picks for `size`
    /// at this scale. Nil for anything else (app icons render from Icon Services,
    /// left as they were so the look can't change).
    private func singleBitmap(of image: NSImage, size: CGSize) -> NSImageRep? {
        let reps = image.representations
        guard reps.count > 1, reps.allSatisfy({ $0 is NSBitmapImageRep }) else { return nil }
        let transform = NSAffineTransform()
        transform.scale(by: scale)
        return image.bestRepresentation(for: NSRect(origin: .zero, size: size), context: nil,
                                        hints: [.ctm: transform])
    }

    /// Moves the selection highlight and (in icons mode) the name to the item at `index`.
    func select(_ index: Int) {
        guard names.indices.contains(index), index != selection else { return }
        withoutActions {
            selection = index
            selectionLayer.isHidden = false
            selectionLayer.frame = flip(layout.selectionFrame(at: index))
            switch layout.style {
            case .icons:
                label.isHidden = false
                let name = names[index]
                let width = (name as NSString).size(withAttributes: Self.measuring).width
                label.string = name
                // In the Dock's own frame, with no nudge: a half-point nudge up leaves the name 1 px high
                // at 2× in every look (the name-position check, 22 Nov 2026).
                let frame = flip(layout.labelFrame(at: index, textWidth: width))
                label.frame = backingAlignedRect(frame, options: .alignAllEdgesNearest)
            case .list:
                label.isHidden = true
                label.string = nil
                label.contents = nil
                label.bounds = .zero
            }
        }
    }

    /// Drops the session's icons and names once the panel is hidden. The drawings stay cached
    /// for the next session (`iconCache`).
    func clear() {
        iconLayers.forEach {
            $0.contents = nil
            $0.opacity = 1
            $0.isHidden = true
        }
        badgeLayers.forEach { $0.isHidden = true }
        rowTitleLayers.forEach {
            $0.string = nil
            $0.contents = nil
            $0.bounds = .zero
            $0.isHidden = true
        }
        rowSubtitleLayers.forEach {
            $0.string = nil
            $0.contents = nil
            $0.bounds = .zero
            $0.isHidden = true
        }
        names = []
        subtitles = []
        states = []
        images = []
        iconKeys = []
        drawn = []
        arrows.forEach { $0.isHidden = true }
        label.isHidden = true
        label.string = nil
        // The text layer keeps its last drawing (and backing) until told otherwise.
        label.contents = nil
        label.bounds = .zero
        selectionLayer.isHidden = true
        selection = -1
    }

    /// Keeps at most `count` item layers; a later session adds more as it needs them.
    func trim(to count: Int) {
        guard iconLayers.count > count else { return }
        withoutActions {
            iconLayers[count...].forEach { $0.removeFromSuperlayer() }
            iconLayers.removeSubrange(count...)
            badgeLayers[count...].forEach { $0.removeFromSuperlayer() }
            badgeLayers.removeSubrange(count...)
            rowTitleLayers[count...].forEach { $0.removeFromSuperlayer() }
            rowTitleLayers.removeSubrange(count...)
            rowSubtitleLayers[count...].forEach { $0.removeFromSuperlayer() }
            rowSubtitleLayers.removeSubrange(count...)
        }
        drawn = drawn.filteredIndexSet { $0 < count }
    }

    /// Forgets every drawn icon (the layers showing them keep theirs): memory pressure.
    func dropIconCache() {
        iconCache.removeAll()
    }

    /// An app quit: its drawings go.
    func forgetIcons(pid: pid_t) {
        iconCache.forget(pid: pid)
    }

    private func updateAppearance() {
        withoutActions { applyAppearance() }
    }

    private func applyAppearance() {
        let dark = PanelDrawing.isDark(effectiveAppearance)
        let material = SwitcherMaterial.forAppearance(isDark: dark, options: options)
        if let glass {
            glass.apply(isDark: dark)
            selectionLayer.backgroundColor = SwitcherMaterial.RGBA.gray(material.selectionGray)
                .cgColor(in: PanelDrawing.sRGB)
            selectionLayer.compositingFilter = material.selectionBlend
        } else {
            selectionLayer.backgroundColor = material.fallback.selection.cgColor(in: PanelDrawing.sRGB)
            selectionLayer.compositingFilter = nil
        }
        let textColor = material.label.cgColor(in: PanelDrawing.sRGB)
        labelColor = textColor
        label.foregroundColor = textColor
        rowTitleLayers.forEach { $0.foregroundColor = textColor }
        var arrowColor: CGColor?
        var glyphColor: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            arrowColor = NSColor.secondaryLabelColor.cgColor
            glyphColor = NSColor.labelColor.cgColor
        }
        secondaryColor = arrowColor
        badgeGlyphColor = glyphColor
        badgeBackingColor = (dark
            ? SwitcherMaterial.RGBA.gray(0.15, alpha: 0.85)
            : SwitcherMaterial.RGBA.gray(0.95, alpha: 0.9)).cgColor(in: PanelDrawing.sRGB)
        arrows.forEach { $0.backgroundColor = arrowColor }
        rowSubtitleLayers.forEach { $0.foregroundColor = arrowColor }
        if layout.style == .list {
            badgeLayers.forEach { $0.sublayers?.first?.backgroundColor = arrowColor }
        } else {
            badgeLayers.forEach {
                $0.backgroundColor = badgeBackingColor
                $0.sublayers?.first?.backgroundColor = glyphColor
            }
        }
    }

    // SwitcherLayout's top-left frames in this layer's bottom-left coordinates.
    private func flip(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: layout.size.height - rect.maxY, width: rect.width, height: rect.height)
    }
}
