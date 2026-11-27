import CoreGraphics
import Testing
@testable import Tabber

/// Display sizes in points, including portrait and very small ones.
private nonisolated let displays: [CGSize] = [
    (800, 600), (1024, 640), (1024, 768), (1280, 800), (1470, 923), (1512, 982),
    (1728, 1117), (1920, 1080), (2560, 1440), (3008, 1692), (1080, 1920), (768, 1024),
].map { CGSize(width: $0.0, height: $0.1) }

private nonisolated let appCounts = Array(1...40) + [50, 60, 80, 100, 150, 200]

@Suite struct PanelPlacementTests {
    @Test func availableSizeLeavesTheMarginAndTheNotch() {
        let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        #expect(PanelPlacement.availableSize(screenFrame: frame, topInset: 0) == CGSize(width: 1452, height: 922))
        #expect(PanelPlacement.availableSize(screenFrame: frame, topInset: 32) == CGSize(width: 1452, height: 890))
        #expect(PanelPlacement.availableSize(screenFrame: CGRect(x: 0, y: 0, width: 50, height: 50), topInset: 0) == .zero)
    }

    @Test func availableSizeDoesntDependOnTheDisplaysPosition() {
        let size = CGSize(width: 1920, height: 1080)
        let main = PanelPlacement.availableSize(screenFrame: CGRect(origin: .zero, size: size), topInset: 0)
        let left = PanelPlacement.availableSize(screenFrame: CGRect(origin: CGPoint(x: -1920, y: 300), size: size),
                                                topInset: 0)
        #expect(main == left)
    }

    // Origins of the Dock's panels (bottom-left, like AppKit): half points round down, even at 2×.
    @Test(arguments: [
        (1470.0, 923.0, 310.0, 176.0, 580.0, 373.0), (1470, 923, 1406, 166, 32, 378), (1470, 923, 1407, 107, 31, 408),
        (1470, 923, 1362, 66, 54, 428), (800, 600, 717, 67, 41, 266), (1024, 665, 962, 65, 31, 300),
        (1470, 923, 1392, 92, 39, 415), (1470, 923, 1410, 51, 30, 436),
    ] as [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)])
    func originsMatchTheDocksLayers(width: CGFloat, height: CGFloat, panelWidth: CGFloat, panelHeight: CGFloat,
                                    x: CGFloat, y: CGFloat) {
        let frame = PanelPlacement.frame(for: CGSize(width: panelWidth, height: panelHeight),
                                         centeredIn: CGRect(x: 0, y: 0, width: width, height: height))
        #expect(frame.origin == CGPoint(x: x, y: y))
    }

    @Test func originsAreWholePoints() {
        let screens = [
            CGRect(x: 0, y: 0, width: 1920, height: 1080),
            CGRect(x: -1920, y: 0, width: 1920, height: 1080),
            CGRect(x: 1512, y: -1117, width: 1728, height: 1117),
            CGRect(x: 0.5, y: 0.25, width: 1511.5, height: 981.5),
        ]
        for screen in screens {
            for size in [CGSize(width: 712, height: 176), CGSize(width: 713, height: 177), CGSize(width: 176, height: 65)] {
                let frame = PanelPlacement.frame(for: size, centeredIn: screen)
                #expect(frame.minX == frame.minX.rounded() && frame.minY == frame.minY.rounded())
                #expect(frame.size == size)
                #expect(abs(frame.midX - screen.midX) <= 1 && abs(frame.midY - screen.midY) <= 1)
            }
        }
    }

    @Test func aSecondaryDisplayLeftOfAndBelowTheMain() {
        let screen = CGRect(x: -2560, y: -400, width: 2560, height: 1440)
        let frame = PanelPlacement.frame(for: CGSize(width: 712, height: 176), centeredIn: screen)
        #expect(frame == CGRect(x: -1636, y: 232, width: 712, height: 176))
        #expect(screen.contains(frame))
    }
}

@Suite struct DisplayMatrixTests {
    @Test(arguments: displays, [0, 32] as [CGFloat])
    func thePanelFitsEveryDisplay(display: CGSize, notch: CGFloat) {
        let screen = CGRect(origin: CGPoint(x: -display.width, y: 200), size: display)
        let available = PanelPlacement.availableSize(screenFrame: screen, topInset: notch)
        for count in appCounts {
            let layout = SwitcherLayout(count: count, available: available)
            #expect(layout.size.width <= available.width && layout.size.height <= available.height,
                    "\(count) apps: \(layout.size) in \(available)")
            let frame = PanelPlacement.frame(for: layout.size, centeredIn: screen)
            #expect(screen.insetBy(dx: PanelPlacement.screenMargin, dy: PanelPlacement.screenMargin).contains(frame))
        }
    }

    @Test(arguments: appCounts)
    func aWiderDisplayNeverGetsSmallerIcons(count: Int) {
        let sorted = displays.sorted { $0.width < $1.width }
        for (narrower, wider) in zip(sorted, sorted.dropFirst()) {
            let small = SwitcherLayout(count: count, available: PanelPlacement.availableSize(
                screenFrame: CGRect(origin: .zero, size: narrower), topInset: 0))
            let large = SwitcherLayout(count: count, available: PanelPlacement.availableSize(
                screenFrame: CGRect(origin: .zero, size: wider), topInset: 0))
            #expect(large.iconSize >= small.iconSize, "\(count) apps: \(narrower) vs \(wider)")
        }
    }

    @Test(arguments: [1, 5, 10, 18])
    func largeDisplaysDontScaleUp(count: Int) {
        let available = PanelPlacement.availableSize(screenFrame: CGRect(x: 0, y: 0, width: 3008, height: 1692),
                                                     topInset: 0)
        let layout = SwitcherLayout(count: count, available: available)
        #expect(layout.iconSize == 128)
        #expect(layout.size == CGSize(width: CGFloat(42 + 134 * count), height: 176))
    }

    @Test(arguments: [(CGSize(width: 800, height: 600), 5), (air, 10),
                      (CGSize(width: 2560, height: 1440), 18), (CGSize(width: 1080, height: 1920), 7)])
    func fullSizeAppsPerDisplay(display: CGSize, fullSize: Int) {
        let available = PanelPlacement.availableSize(screenFrame: CGRect(origin: .zero, size: display), topInset: 0)
        #expect(SwitcherLayout(count: fullSize, available: available).iconSize == 128)
        #expect(SwitcherLayout(count: fullSize + 1, available: available).iconSize < 128)
    }
}
