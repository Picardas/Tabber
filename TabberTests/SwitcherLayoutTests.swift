import CoreGraphics
import Testing
@testable import Tabber

private func layout(_ count: Int, screen: CGSize) -> SwitcherLayout {
    SwitcherLayout(count: count, available: PanelPlacement.availableSize(screenFrame: CGRect(origin: .zero, size: screen),
                                                                        topInset: 0))
}

private func layout(_ count: Int, width: CGFloat = 1410, height: CGFloat = 863) -> SwitcherLayout {
    SwitcherLayout(count: count, available: CGSize(width: width, height: height))
}

/// Native panels read from the Dock's layers on macOS 27.2.
private nonisolated struct NativePanel: Sendable, CustomTestStringConvertible {
    var screen: CGSize, count: Int, icon: CGFloat, size: CGSize, cornerRadius: CGFloat, selection: CGFloat
    var testDescription: String { "\(count) apps on \(Int(screen.width)) pt" }
}

private nonisolated let nativePanels: [NativePanel] = [
    NativePanel(screen: air, count: 2, icon: 128, size: CGSize(width: 310, height: 176),
                cornerRadius: 58, selection: 120),
    NativePanel(screen: air, count: 11, icon: 118, size: CGSize(width: 1406, height: 166),
                cornerRadius: 53.46875, selection: 110),
    NativePanel(screen: air, count: 21, icon: 59, size: CGSize(width: 1407, height: 107),
                cornerRadius: 26.734375, selection: 55),
    NativePanel(screen: air, count: 27, icon: 44, size: CGSize(width: 1392, height: 92),
                cornerRadius: 19.9375, selection: 40),
    NativePanel(screen: air, count: 55, icon: 18, size: CGSize(width: 1362, height: 66),
                cornerRadius: 8.15625, selection: 16),
    NativePanel(screen: CGSize(width: 1280, height: 800), count: 32, icon: 30, size: CGSize(width: 1194, height: 78),
                cornerRadius: 13.59375, selection: 28),
    NativePanel(screen: CGSize(width: 1024, height: 665), count: 40, icon: 17, size: CGSize(width: 962, height: 65),
                cornerRadius: 7.703125, selection: 15),
    NativePanel(screen: CGSize(width: 800, height: 600), count: 23, icon: 24, size: CGSize(width: 732, height: 72),
                cornerRadius: 10.875, selection: 22),
    NativePanel(screen: CGSize(width: 800, height: 600), count: 27, icon: 19, size: CGSize(width: 717, height: 67),
                cornerRadius: 8.609375, selection: 17),
]

@Suite struct SwitcherLayoutNativeTests {
    @Test(arguments: nativePanels)
    fileprivate func matchesTheNativePanel(_ native: NativePanel) {
        let layout = layout(native.count, screen: native.screen)
        #expect(!layout.isScrolling && layout.visibleCount == native.count)
        #expect(layout.iconSize == native.icon)
        #expect(layout.size == native.size)
        #expect(layout.panelCornerRadius == native.cornerRadius)
        #expect(abs(layout.selectionCornerRadius - native.icon * 0.26) < 1e-9)
        for index in [0, native.count - 1] {
            let icon = layout.iconFrame(at: index)
            #expect(icon == CGRect(x: 24 + CGFloat(index) * (native.icon + 6), y: 24, width: native.icon, height: native.icon))
            let selection = layout.selectionFrame(at: index)
            #expect(selection.width == native.selection && selection.midX == icon.midX && selection.midY == icon.midY)
        }
    }

    // The Dock's name frames for the selected item: frame width (text rounded up
    // plus 1) and x. Centered ones are on whole points; the last four stop
    // 23/64 of an icon short of the panel's right edge.
    @Test(arguments: [
        (1470.0, 923.0, 2, 1, 53.0, 195.0), (1470, 923, 2, 1, 43, 200), (1470, 923, 21, 20, 60, 1323),
        (1470, 923, 55, 54, 47, 1305), (1470, 923, 11, 10, 53, 1296), (1470, 923, 27, 26, 76, 1300.1875),

        (800, 600, 23, 22, 71, 652.375), (800, 600, 27, 26, 60, 650.171875),
        (1280, 800, 32, 31, 111, 1072.21875), (1024, 665, 40, 39, 90, 865.890625),
    ] as [(CGFloat, CGFloat, Int, Int, CGFloat, CGFloat)])
    func labelsMatchTheDocksLayers(width: CGFloat, height: CGFloat, count: Int, index: Int, frameWidth: CGFloat,
                                   x: CGFloat) {
        let layout = layout(count, screen: CGSize(width: width, height: height))
        let label = layout.labelFrame(at: index, textWidth: frameWidth - 1.5)
        // The Dock's frames are bottom-left: y 8, 16 tall.
        #expect(label == CGRect(x: x, y: layout.size.height - 24, width: frameWidth, height: 16))
    }

}

@Suite struct SwitcherLayoutSizeTests {
    @Test(arguments: [400.0, 740, 1410, 2500] as [CGFloat])
    func iconsAreTheLargestWholeSizeThatFits(width: CGFloat) {
        for count in 1...120 {
            let layout = layout(count, width: width)
            let size = layout.iconSize
            #expect(size == size.rounded() && size <= SwitcherLayout.maximumIconSize)
            #expect(layout.size.width <= width || layout.visibleCount == 1)
            guard !layout.isScrolling, size < SwitcherLayout.maximumIconSize else { continue }
            let larger = size + 1
            #expect(48 + CGFloat(count) * larger + CGFloat(count - 1) * 6 > width, "\(count) apps")
        }
    }

    @Test func moreAppsNeverGetBiggerIcons() {
        var previous = CGFloat.infinity
        for count in 1...300 {
            let size = layout(count).iconSize
            #expect(size <= previous, "count \(count)")
            previous = size
        }
    }

    @Test(arguments: [(128.0, 58.0, 33.28), (64, 29, 16.64), (18, 8.15625, 4.68)] as [(CGFloat, CGFloat, CGFloat)])
    func radiiAreFractionsOfTheIcon(icon: CGFloat, panel: CGFloat, selection: CGFloat) {
        let width = 48 + icon
        let layout = layout(1, width: width)
        #expect(layout.iconSize == icon)
        #expect(layout.panelCornerRadius == panel)
        #expect(abs(layout.selectionCornerRadius - selection) < 1e-9)
    }

    @Test func aNegativeCountIsNoItems() {
        #expect(layout(-3).count == 0)
    }

    @Test func noItemsMakeAnEmptyIconSizedPanel() {
        let layout = layout(0)
        #expect(layout.count == 0 && layout.visibleCount == 1 && !layout.isScrolling)
        #expect(layout.size == CGSize(width: 176, height: 176))
        #expect(layout.index(at: CGPoint(x: 88, y: 88)) == nil)
    }
}

/// Natively the icons keep shrinking until the switcher breaks (13 pt with 72
/// apps, 3 pt with 152, nothing at all from 196 on a 1470 pt display). Tabber
/// stops at 16 pt and scrolls one row instead.
@Suite struct SwitcherLayoutScrollTests {
    @Test func sixtyTwoAppsAreTheMostWithoutScrollingAt1470Points() {
        let fits = layout(62, screen: air), scrolls = layout(63, screen: air)
        #expect(fits.iconSize == 16 && !fits.isScrolling)
        #expect(scrolls.iconSize == 16 && scrolls.isScrolling && scrolls.visibleCount == 62)
    }

    @Test(arguments: [72, 152, 196, 250])
    func manyAppsScrollAtSixteenPointsWithinTheScreen(count: Int) {
        let layout = layout(count, screen: air)
        #expect(layout.iconSize == 16 && layout.visibleCount == 62)
        #expect(layout.size == CGSize(width: 48 + 62 * 16 + 61 * 6, height: 64))
        #expect(layout.visibleRange == 0..<62)
        #expect(!layout.canScrollBackward && layout.canScrollForward)
    }

    @Test func scrollingMovesAsLittleAsPossible() {
        var layout = layout(100, screen: air)
        layout.scroll(toShow: 61)
        #expect(layout.firstVisible == 0)
        layout.scroll(toShow: 62)
        #expect(layout.visibleRange == 1..<63 && layout.canScrollBackward && layout.canScrollForward)
        layout.scroll(toShow: 99)
        #expect(layout.visibleRange == 38..<100 && !layout.canScrollForward)
        layout.scroll(toShow: 40)
        #expect(layout.firstVisible == 38)
        layout.scroll(toShow: 0)
        #expect(layout.firstVisible == 0 && !layout.canScrollBackward)
    }

    @Test func theArrowsSitInTheSideInsetsCenteredOnTheIcons() {
        let layout = layout(100, screen: air)
        let back = layout.arrowFrame(forward: false), forward = layout.arrowFrame(forward: true)
        #expect(back == CGRect(x: 7, y: 25, width: 10, height: 14))
        #expect(forward == CGRect(x: layout.size.width - 17, y: 25, width: 10, height: 14))
        #expect(back.maxX <= 24 && forward.minX >= layout.size.width - 24)
    }

    @Test(arguments: [63, 100, 300])
    func scrollingShowsAsManyIconsAsFit(count: Int) {
        for width in stride(from: CGFloat(40), through: 3000, by: 0.5) {
            let layout = layout(count, width: width)
            guard layout.isScrolling, layout.visibleCount > 1 else { continue }
            let k = CGFloat(layout.visibleCount)
            #expect(layout.size.width <= width, "\(count) apps at \(width)")
            #expect(48 + (k + 1) * 16 + k * 6 > width, "\(count) apps at \(width)")
        }
    }

    @Test func showingItemsAreInPlaceAndTheRestAreNeverHit() {
        var layout = layout(100, screen: air)
        layout.scroll(toShow: 80)
        let first = layout.visibleRange.lowerBound
        #expect(layout.iconFrame(at: first) == CGRect(x: 24, y: 24, width: 16, height: 16))
        #expect(layout.index(at: CGPoint(x: 32, y: 32)) == first)
        #expect(layout.index(at: CGPoint(x: layout.size.width - 32, y: 32)) == 80)
        // Items scrolled out of view lie outside the strip the showing icons fill.
        let strip = CGRect(x: 24, y: 24, width: layout.size.width - 48, height: 16)
        #expect((0..<100).filter { !layout.visibleRange.contains($0) }
            .allSatisfy { !strip.intersects(layout.iconFrame(at: $0)) })
        let width = layout.size.width
        for x in stride(from: CGFloat(0), to: 21, by: 0.5) {
            #expect(layout.index(at: CGPoint(x: x, y: 32)) == nil, "x \(x)")
            #expect(layout.index(at: CGPoint(x: width - x, y: 32)) == nil, "x \(width - x)")
        }
        for forward in [false, true] {
            let arrow = layout.arrowFrame(forward: forward)
            #expect(layout.index(at: CGPoint(x: arrow.midX, y: arrow.midY)) == nil)
        }
        #expect(layout.index(at: CGPoint(x: 21, y: 32)) == layout.firstVisible)
    }

    @Test func theScrollThresholdFollowsTheWidth() {
        let wider = CGSize(width: 1491, height: 923)
        #expect(!layout(63, screen: wider).isScrolling)
        #expect(layout(64, screen: wider).isScrolling)
    }

    @Test(arguments: [0.0, 10, 30] as [CGFloat])
    func aScreenTooNarrowForOneItemStillShowsOne(width: CGFloat) {
        let layout = layout(3, width: width)
        #expect(layout.visibleCount == 1 && layout.isScrolling)
    }
}

@Suite struct SwitcherLayoutFrameTests {
    @Test(arguments: [1, 5, 11, 23, 55, 120], [400.0, 1410] as [CGFloat])
    func framesAreWholePointsAndInsideThePanel(count: Int, width: CGFloat) {
        let layout = layout(count, width: width)
        let panel = CGRect(origin: .zero, size: layout.size)
        #expect(panel == panel.integral)
        let icons = layout.visibleRange.map(layout.iconFrame(at:))
        for (index, icon) in zip(layout.visibleRange, icons) {
            let selection = layout.selectionFrame(at: index)
            #expect(icon == icon.integral && selection == selection.integral)
            #expect(icon.contains(selection) && panel.insetBy(dx: 24, dy: 24).contains(icon))
            for other in icons[(index - layout.firstVisible + 1)...] {
                #expect(!icon.intersects(other))
            }
        }
    }

    @Test func hitAreasArePitchWideAndIncludeTheNameStrip() {
        let layout = layout(5)
        for index in 0..<5 {
            let icon = layout.iconFrame(at: index)
            #expect(layout.index(at: CGPoint(x: icon.midX, y: icon.midY)) == index)
            #expect(layout.index(at: CGPoint(x: icon.maxX + 2.9, y: icon.midY)) == index)
            #expect(layout.index(at: CGPoint(x: icon.midX, y: icon.maxY + 23.5)) == index)
        }
        #expect(layout.index(at: CGPoint(x: 10, y: 88)) == nil)
        #expect(layout.index(at: CGPoint(x: 88, y: 10)) == nil)
    }
}

@Suite struct SwitcherLayoutLabelTests {
    // Unscrolled with up to 55 apps, then 100 apps scrolled to show each target.
    @Test(arguments: [(1, nil), (2, nil), (5, nil), (11, nil), (23, nil), (55, nil),
                      (100, 0), (100, 40), (100, 61), (100, 62), (100, 80), (100, 99)] as [(Int, Int?)])
    func labelsStayInsideThePanelAndUnderTheirIcon(count: Int, scrolledTo target: Int?) {
        var layout = layout(count)
        if let target { layout.scroll(toShow: target) }
        let edge = layout.iconSize * 23 / 64
        for index in layout.visibleRange {
            for textWidth in [0, 13.7, 41.13, 300, 5000] as [CGFloat] {
                let label = layout.labelFrame(at: index, textWidth: textWidth)
                #expect(label.minX >= edge - 1e-9 && label.maxX <= layout.size.width - edge + 1e-9)
                #expect(label.minY == layout.iconFrame(at: index).maxY && label.maxY <= layout.size.height - 8)
            }
        }
    }

    @Test func aLabelNearTheStartStopsShortOfTheLeftEdge() {
        let label = layout(21, screen: air).labelFrame(at: 0, textWidth: 120)
        #expect(label.minX == 21.203125)
        var scrolled = layout(100, screen: air)
        scrolled.scroll(toShow: 70)
        let first = scrolled.labelFrame(at: scrolled.firstVisible, textWidth: 120)
        #expect(first.minX == 5.75 && first.minY >= scrolled.arrowFrame(forward: false).maxY)
    }

    @Test func aCenteredLabelIsOnAWholePointAndAPointWiderThanItsText() {
        let label = layout(5).labelFrame(at: 2, textWidth: 103.2)
        #expect(label.width == 105 && label.minX == label.minX.rounded())
        #expect(abs(label.midX - layout(5).iconFrame(at: 2).midX) <= 0.5)
    }

    /// Native's 80-character name on the last of 9 apps (run-20261121-214723,
    /// long-eighty): the text's ink spans 643–1200 pt of the 1248 pt panel,
    /// 48 pt short of its right edge. The frame is 46 pt (23/64 of the icon)
    /// short, as the Dock's layers say: a frame stopping 48 pt short would end
    /// on the ink, with no room for the frame's extra point or the glyph's side bearing.
    @Test func aLongNameAtTheEndStopsTwentyThreeSixtyFourthsShortOfTheRightEdge() {
        let layout = layout(9, screen: air)
        #expect(layout.size.width == 1248)
        let label = layout.labelFrame(at: 8, textWidth: 558.5)
        #expect(label.maxX == 1248 - 46 && label.minX == 642)
        #expect(label.minX < 643 && label.maxX >= 1200 + 1)
    }

    @Test func aNameWiderThanThePanelIsTruncatedToIt() {
        let single = layout(1)
        let label = single.labelFrame(at: 0, textWidth: 2000)
        #expect(label.minX == 46 && label.width == 176 - 92)
    }
}

/// Where the row starts on the first show and after a reload (an app launching
/// or quitting mid-session), which keeps the row where it was.
@Suite struct SwitcherLayoutReloadTests {
    private let old = Array(0..<100)

    private func reload(from first: Int, removing gone: Int, selection: Int = 60) -> SwitcherLayout {
        var previous = layout(100, screen: air)
        previous.scroll(toFirst: first)
        var layout = layout(99, screen: air)
        layout.place(after: (previous, old), ids: old.filter { $0 != gone }, selection: selection)
        return layout
    }

    @Test func theFirstShowStartsAsFarLeftAsKeepsTheSelectionInView() {
        var far = layout(100, screen: air)
        far.place(after: nil, ids: old, selection: 80)
        #expect(far.visibleRange == 19..<81)
        var near = layout(100, screen: air)
        near.place(after: nil, ids: old, selection: 1)
        #expect(near.firstVisible == 0)
    }

    @Test func anAppQuittingLeftOfTheRowKeepsTheSelectionsSlot() {
        let layout = reload(from: 20, removing: 5, selection: 69)
        // The app that was 70th, the 50th showing, is now 69th and still 50th showing.
        #expect(layout.firstVisible == 19 && 69 - layout.firstVisible == 70 - 20)
    }

    @Test func whenTheFirstShowingAppQuitsTheNextTakesItsPlace() {
        #expect(reload(from: 20, removing: 20).firstVisible == 20)
    }

    @Test func nearTheEndTheRowStopsAtTheEnd() {
        let layout = reload(from: 38, removing: 50, selection: 90)
        #expect(layout.firstVisible == 37 && layout.visibleRange.upperBound == 99)
    }

    @Test func theSelectionStaysInView() {
        let layout = reload(from: 20, removing: 5, selection: 95)
        #expect(layout.visibleRange.contains(95))
    }

    @Test func aReloadFrom63To62StopsScrolling() {
        var before = layout(63, screen: air)
        before.scroll(toShow: 62)
        #expect(before.firstVisible == 1)
        var after = layout(62, screen: air)
        after.place(after: (before, Array(0..<63)), ids: Array(0..<62), selection: 10)
        #expect(after.firstVisible == 0 && !after.isScrolling && after.size.width == before.size.width)
    }

    @Test func scrollingToFirstClampsToTheCount() {
        var layout = layout(70, screen: air)
        layout.scroll(toFirst: 50)
        #expect(layout.visibleRange == 8..<70)
        layout.scroll(toFirst: -3)
        #expect(layout.firstVisible == 0)
    }

    @Test(arguments: [-1, 100, 500])
    func aFirstIndexOutOfRangeFallsBackToTheClampedIndex(first: Int) {
        var layout = layout(99, screen: air)
        layout.keepFirst(of: old, from: first, in: Array(0..<99))
        #expect(layout.firstVisible == max(0, min(first, 99 - 62)))
    }

    @Test func noOldIDsFallsBackToTheClampedIndex() {
        var layout = layout(99, screen: air)
        layout.keepFirst(of: [Int](), from: 50, in: Array(0..<99))
        #expect(layout.firstVisible == 37)
    }
}

@Suite struct SwitcherLayoutListAndChevronTests {
    private func listLayout(_ count: Int, width: CGFloat = 1410, height: CGFloat = 863) -> SwitcherLayout {
        SwitcherLayout(count: count, available: CGSize(width: width, height: height), style: .list)
    }

    @Test func listFramesAreWholePointsInsideThePanelAndNonOverlapping() {
        let layout = listLayout(6)
        let panel = CGRect(origin: .zero, size: layout.size)
        #expect(layout.style == .list)
        #expect(panel == panel.integral)
        #expect(layout.visibleCount == 6)
        #expect(!layout.isScrolling)
        let rows = layout.visibleRange.map(layout.rowFrame(at:))
        for (index, row) in zip(layout.visibleRange, rows) {
            let icon = layout.iconFrame(at: index)
            let badge = layout.badgeFrame(at: index)
            let title = layout.rowTitleFrame(at: index)
            let titled = layout.rowTitleFrame(at: index, hasSubtitle: true)
            let subtitle = layout.rowSubtitleFrame(at: index)
            #expect(row == row.integral && icon == icon.integral && badge == badge.integral)
            #expect(title == title.integral && titled == titled.integral && subtitle == subtitle.integral)
            #expect(panel.contains(row))
            #expect(row.contains(icon) && row.contains(badge))
            #expect(row.contains(title) && row.contains(titled) && row.contains(subtitle))
            #expect(icon.maxX < title.minX && title.maxX < badge.minX)
            #expect(titled.maxY < subtitle.minY)
            #expect(layout.selectionFrame(at: index) == row)
            for other in rows[(index + 1)...] {
                #expect(!row.intersects(other))
            }
        }
    }

    @Test func listScrollsVerticallyWithTopAndBottomArrowsInInsets() {
        var layout = listLayout(30, height: 300)
        #expect(layout.isScrolling)
        #expect(layout.visibleCount < 30)
        #expect(layout.size.height <= 300)
        #expect(!layout.canScrollBackward && layout.canScrollForward)
        layout.scroll(toShow: 15)
        #expect(layout.canScrollBackward && layout.canScrollForward)
        let top = layout.arrowFrame(forward: false)
        let bottom = layout.arrowFrame(forward: true)
        #expect(top.maxY <= SwitcherLayout.inset)
        #expect(bottom.minY >= layout.size.height - SwitcherLayout.inset)
        #expect(layout.chevronHit(at: CGPoint(x: top.midX, y: top.midY)) == .left)
        #expect(layout.chevronHit(at: CGPoint(x: bottom.midX, y: bottom.midY)) == .right)
    }

    @Test func chevronHitsAreDisjointFromItemHitsInBothStyles() {
        for style in [WindowsLayoutStyle.icons, .list] {
            var layout = SwitcherLayout(count: 100, available: CGSize(width: 600, height: 300), style: style)
            // When at start, backward chevron isn't shown and must not hit.
            let back = layout.arrowFrame(forward: false)
            let forward = layout.arrowFrame(forward: true)
            #expect(layout.chevronHit(at: CGPoint(x: back.midX, y: back.midY)) == nil)
            #expect(layout.chevronHit(at: CGPoint(x: forward.midX, y: forward.midY)) == .right)

            // Scrolled to middle: both chevrons active.
            layout.scroll(toShow: 50)
            #expect(layout.canScrollBackward && layout.canScrollForward)
            for x in stride(from: CGFloat(0), through: layout.size.width, by: 7) {
                for y in stride(from: CGFloat(0), through: layout.size.height, by: 7) {
                    let point = CGPoint(x: x, y: y)
                    let item = layout.index(at: point)
                    let chevron = layout.chevronHit(at: point)
                    #expect(!(item != nil && chevron != nil), "overlap at \(point) in \(style)")
                }
            }
            for index in layout.visibleRange {
                let frame = style == .list ? layout.rowFrame(at: index) : layout.iconFrame(at: index)
                let center = CGPoint(x: frame.midX, y: frame.midY)
                #expect(layout.index(at: center) == index)
                #expect(layout.chevronHit(at: center) == nil)
            }
        }
    }

    @Test func iconsCornerBadgesStayInsideIconFrames() {
        for count in [1, 10, 80] {
            let layout = SwitcherLayout(count: count, available: CGSize(width: 1410, height: 863), style: .icons)
            for index in layout.visibleRange {
                let icon = layout.iconFrame(at: index)
                let badge = layout.badgeFrame(at: index)
                #expect(icon.contains(badge))
                #expect(badge.width == badge.height && badge.width >= 8)
            }
        }
    }

    @Test func windowsLayoutPreferenceDefaultsToIconsWhenMissingOrUnknown() {
        #expect(WindowsLayoutStyle(preference: nil) == .icons)
        #expect(WindowsLayoutStyle(preference: "") == .icons)
        #expect(WindowsLayoutStyle(preference: "grid") == .icons)
        #expect(WindowsLayoutStyle(preference: "icons") == .icons)
        #expect(WindowsLayoutStyle(preference: "list") == .list)
    }

    @Test func emptyListLayoutHasNoVisibleItemsOrHits() {
        let layout = listLayout(0)
        #expect(layout.style == .list)
        #expect(layout.count == 0 && layout.visibleCount == 1 && layout.visibleRange.isEmpty && !layout.isScrolling)
        #expect(!layout.canScrollBackward && !layout.canScrollForward)
        #expect(layout.size == CGSize(width: SwitcherLayout.listPanelWidth,
                                      height: 2 * SwitcherLayout.inset + SwitcherLayout.listRowHeight))
        #expect(layout.index(at: CGPoint(x: layout.size.width / 2, y: layout.size.height / 2)) == nil)
        #expect(layout.chevronHit(at: CGPoint(x: layout.size.width / 2, y: 8)) == nil)
    }
}

extension SwitcherLayout {
    /// The row holds more items than fit, so it scrolls (only the tests ask).
    var isScrolling: Bool { visibleCount < count }
}
