import CoreGraphics

/// Geometry of the switcher panel, in points with the origin at the top left,
/// matching the native ⌘⇥ switcher. Read from the Dock's layers on macOS 27.2,
/// with 2 to 252 apps on 800 to 1470 pt displays:
/// - one row of icons, 6 pt apart, 24 pt in from the panel's edges;
/// - each icon the largest whole size, up to 128 pt, that fits the available width;
/// - the name in the bottom 24 pt.
///
/// Every other size is a fixed fraction of the icon's. Natively the icons
/// keep shrinking until the Dock's arithmetic overflows (196 apps on a
/// 1470 pt display) and the switcher doesn't appear at all. Tabber stops at
/// 16 pt, the smallest standard icon size, and scrolls the row instead, with
/// an arrow in the side inset at each end that has more.
nonisolated struct SwitcherLayout: Sendable, Equatable {
    static let maximumIconSize: CGFloat = 128
    static let minimumIconSize: CGFloat = 16
    static let inset: CGFloat = 24
    static let gap: CGFloat = 6
    static let labelHeight: CGFloat = 16
    static let arrowSize = CGSize(width: 10, height: 14)

    static let listPanelWidth: CGFloat = 520
    static let listMinimumWidth: CGFloat = 200
    static let listRowInset: CGFloat = 14
    static let listRowHeight: CGFloat = 44
    static let listRowGap: CGFloat = 4
    static let listIconSize: CGFloat = 32
    static let listIconLeading: CGFloat = 10
    static let listTextLeading: CGFloat = 10
    static let listTextTrailing: CGFloat = 8
    static let listSubtitleHeight: CGFloat = 14
    static let listBadgeSize: CGFloat = 16
    static let listBadgeTrailing: CGFloat = 10
    static let listSelectionCornerRadius: CGFloat = 10
    static let listPanelCornerRadius: CGFloat = 20
    static let listArrowSize = CGSize(width: 14, height: 10)

    enum ChevronHit: Sendable, Equatable {
        case left
        case right
    }

    let style: WindowsLayoutStyle
    let count: Int
    let iconSize: CGFloat
    /// How many items show at once: fewer than `count` when the strip or list scrolls.
    let visibleCount: Int
    /// The first item showing.
    private(set) var firstVisible = 0
    private let listWidth: CGFloat

    init(count: Int, available: CGSize, style: WindowsLayoutStyle = .icons) {
        self.style = style
        self.count = max(count, 0)
        let items = max(self.count, 1)
        switch style {
        case .icons:
            listWidth = 0
            let fitting = ((available.width - 2 * Self.inset - CGFloat(items - 1) * Self.gap) / CGFloat(items))
                .rounded(.down)
            if fitting >= Self.minimumIconSize {
                iconSize = min(fitting, Self.maximumIconSize)
                visibleCount = items
            } else {
                iconSize = Self.minimumIconSize
                let fits = ((available.width - 2 * Self.inset + Self.gap) / (iconSize + Self.gap)).rounded(.down)
                visibleCount = max(1, min(items, Int(max(fits, 1))))
            }
        case .list:
            iconSize = Self.listIconSize
            listWidth = min(Self.listPanelWidth, max(available.width, Self.listMinimumWidth)).rounded(.down)
            let rowPitch = Self.listRowHeight + Self.listRowGap
            let fits = ((available.height - 2 * Self.inset + Self.listRowGap) / rowPitch).rounded(.down)
            visibleCount = max(1, min(items, Int(max(fits, 1))))
        }
    }

    var pitch: CGFloat {
        switch style {
        case .icons: iconSize + Self.gap
        case .list: Self.listRowHeight + Self.listRowGap
        }
    }

    /// 0.26 of the icon in icons mode; fixed row corner radius in list mode.
    var selectionCornerRadius: CGFloat {
        switch style {
        case .icons: iconSize * 0.26
        case .list: Self.listSelectionCornerRadius
        }
    }

    /// 29/64 of the icon in icons mode; fixed panel corner radius in list mode.
    var panelCornerRadius: CGFloat {
        switch style {
        case .icons: iconSize * 29 / 64
        case .list: Self.listPanelCornerRadius
        }
    }

    var size: CGSize {
        switch style {
        case .icons:
            CGSize(width: 2 * Self.inset + CGFloat(visibleCount) * iconSize + CGFloat(visibleCount - 1) * Self.gap,
                   height: iconSize + 2 * Self.inset)
        case .list:
            CGSize(width: listWidth,
                   height: 2 * Self.inset + CGFloat(visibleCount) * Self.listRowHeight
                       + CGFloat(visibleCount - 1) * Self.listRowGap)
        }
    }

    // MARK: - Scrolling

    var visibleRange: Range<Int> { firstVisible..<min(firstVisible + visibleCount, count) }
    var canScrollBackward: Bool { firstVisible > 0 }
    var canScrollForward: Bool { firstVisible + visibleCount < count }

    /// Starts the visible run at item `index`, or as near as the count allows.
    mutating func scroll(toFirst index: Int) {
        firstVisible = max(0, min(index, count - visibleCount))
    }

    /// Where the row starts: on the first show, as far left as keeps `selection`
    /// in view; on a reload (`previous` set), the same item first in view as
    /// before, as far as the new count allows, then `selection` brought into view.
    mutating func place<ID: Equatable>(after previous: (layout: SwitcherLayout, ids: [ID])?, ids: [ID],
                                       selection: Int) {
        if let previous { keepFirst(of: previous.ids, from: previous.layout.firstVisible, in: ids) }
        scroll(toShow: selection)
    }

    /// After a reload, keeps the item that was first in view first, found by
    /// `id`. If it's gone, the run starts at the same index instead, so the
    /// next item takes its place. Either way as far as the new count allows.
    mutating func keepFirst<ID: Equatable>(of oldIDs: [ID], from oldFirst: Int, in newIDs: [ID]) {
        guard oldIDs.indices.contains(oldFirst), let index = newIDs.firstIndex(of: oldIDs[oldFirst]) else {
            scroll(toFirst: oldFirst)
            return
        }
        scroll(toFirst: index)
    }

    /// Scrolls as little as possible to bring item `index` into view.
    mutating func scroll(toShow index: Int) {
        guard count > 0 else { return }
        let index = min(max(index, 0), count - 1)
        if index < firstVisible {
            firstVisible = index
        } else if index >= firstVisible + visibleCount {
            firstVisible = index - visibleCount + 1
        }
    }

    /// The scroll arrow in the inset at the start (`forward` false) or end.
    func arrowFrame(forward: Bool) -> CGRect {
        switch style {
        case .icons:
            let size = Self.arrowSize
            let x = ((Self.inset - size.width) / 2).rounded(.down)
            return CGRect(x: forward ? self.size.width - x - size.width : x,
                          y: Self.inset + ((iconSize - size.height) / 2).rounded(.down),
                          width: size.width, height: size.height)
        case .list:
            let size = Self.listArrowSize
            let x = ((self.size.width - size.width) / 2).rounded(.down)
            let y = ((Self.inset - size.height) / 2).rounded(.down)
            return CGRect(x: x,
                          y: forward ? self.size.height - y - size.height : y,
                          width: size.width, height: size.height)
        }
    }

    // MARK: - Frames

    /// The row of item `index` in list mode (or the selection frame in icons mode).
    func rowFrame(at index: Int) -> CGRect {
        switch style {
        case .icons:
            return selectionFrame(at: index)
        case .list:
            return CGRect(x: Self.listRowInset,
                          y: Self.inset + CGFloat(index - firstVisible) * pitch,
                          width: size.width - 2 * Self.listRowInset,
                          height: Self.listRowHeight)
        }
    }

    /// The icon of item `index`; off the panel when it's scrolled out of view.
    func iconFrame(at index: Int) -> CGRect {
        switch style {
        case .icons:
            return CGRect(x: Self.inset + CGFloat(index - firstVisible) * pitch, y: Self.inset,
                          width: iconSize, height: iconSize)
        case .list:
            let row = rowFrame(at: index)
            return CGRect(x: row.minX + Self.listIconLeading,
                          y: row.minY + ((row.height - iconSize) / 2).rounded(.down),
                          width: iconSize, height: iconSize)
        }
    }

    /// The selection's highlight: a rounded square inside the icon in icons mode, or the row in list mode.
    func selectionFrame(at index: Int) -> CGRect {
        switch style {
        case .icons:
            let inset = (iconSize / 32).rounded(.up)
            return iconFrame(at: index).insetBy(dx: inset, dy: inset)
        case .list:
            return rowFrame(at: index)
        }
    }

    /// The state badge frame: bottom-right corner of the icon in icons mode, trailing in list mode.
    func badgeFrame(at index: Int) -> CGRect {
        switch style {
        case .icons:
            let icon = iconFrame(at: index)
            let side = min(iconSize, max(8, min(22, (iconSize * 0.25).rounded())))
            return CGRect(x: icon.maxX - side, y: icon.maxY - side, width: side, height: side)
        case .list:
            let row = rowFrame(at: index)
            let side = Self.listBadgeSize
            return CGRect(x: row.maxX - Self.listBadgeTrailing - side,
                          y: row.minY + ((row.height - side) / 2).rounded(.down),
                          width: side, height: side)
        }
    }

    /// The primary title frame in a list row, beside the icon and before the badge slot.
    func rowTitleFrame(at index: Int, hasSubtitle: Bool = false) -> CGRect {
        guard style == .list else { return .zero }
        let row = rowFrame(at: index)
        let icon = iconFrame(at: index)
        let badge = badgeFrame(at: index)
        let x = icon.maxX + Self.listTextLeading
        let width = max(0, badge.minX - Self.listTextTrailing - x)
        let y = hasSubtitle ? row.minY + 6 : row.minY + ((row.height - Self.labelHeight) / 2).rounded(.down)
        return CGRect(x: x, y: y, width: width, height: Self.labelHeight)
    }

    /// The secondary subtitle frame below the title in a list row.
    func rowSubtitleFrame(at index: Int) -> CGRect {
        guard style == .list else { return .zero }
        let row = rowFrame(at: index)
        let icon = iconFrame(at: index)
        let badge = badgeFrame(at: index)
        let x = icon.maxX + Self.listTextLeading
        let width = max(0, badge.minX - Self.listTextTrailing - x)
        return CGRect(x: x, y: row.minY + 24, width: width, height: Self.listSubtitleHeight)
    }

    /// The name under item `index`, for left-aligned text `textWidth` wide.
    /// As natively, the frame is a point wider than the text rounded up, at a
    /// whole point centered under the icon. Near an end it stops 23/64 of an
    /// icon short of the panel's edge instead; wider text is truncated there.
    func labelFrame(at index: Int, textWidth: CGFloat) -> CGRect {
        let icon = iconFrame(at: index)
        let edge = iconSize * 23 / 64
        let width = min(textWidth.rounded(.up) + 1, size.width - 2 * edge)
        let x = min(max((icon.midX - width / 2).rounded(.down), edge), size.width - edge - width)
        return CGRect(x: x, y: icon.maxY, width: width, height: Self.labelHeight)
    }

    /// The showing item under `point`. Hit areas are pitch-wide so moving between items never passes over a gap,
    /// and are disjoint from `chevronHit(at:)`.
    func index(at point: CGPoint) -> Int? {
        switch style {
        case .icons:
            return visibleRange.first { index in
                let icon = iconFrame(at: index)
                return CGRect(x: icon.minX - Self.gap / 2, y: icon.minY, width: pitch, height: icon.height + Self.inset)
                    .contains(point)
            }
        case .list:
            return visibleRange.first { index in
                let row = rowFrame(at: index)
                return CGRect(x: row.minX, y: row.minY - Self.listRowGap / 2, width: row.width, height: pitch)
                    .contains(point)
            }
        }
    }

    /// The visible scroll chevron under `point` (`.left` = backward, `.right` = forward), disjoint from `index(at:)`.
    func chevronHit(at point: CGPoint) -> ChevronHit? {
        switch style {
        case .icons:
            let side = Self.inset - Self.gap / 2
            if canScrollBackward, CGRect(x: 0, y: 0, width: side, height: size.height).contains(point) {
                return .left
            }
            if canScrollForward, CGRect(x: size.width - side, y: 0, width: side, height: size.height).contains(point) {
                return .right
            }
            return nil
        case .list:
            let band = Self.inset - Self.listRowGap / 2
            if canScrollBackward, CGRect(x: 0, y: 0, width: size.width, height: band).contains(point) {
                return .left
            }
            if canScrollForward, CGRect(x: 0, y: size.height - band, width: size.width, height: band).contains(point) {
                return .right
            }
            return nil
        }
    }
}
