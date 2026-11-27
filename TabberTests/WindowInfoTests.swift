import CoreGraphics
import Foundation
import Testing
@testable import Tabber

private func windowEntry(
    pid: Any? = 42, layer: Any? = 0, alpha: Any? = nil, onscreen: Any? = nil,
    bounds: Any? = ["X": 1, "Y": 2, "Width": 300, "Height": 200]
) -> NSDictionary {
    let entry = NSMutableDictionary()
    entry[kCGWindowOwnerPID] = pid
    entry[kCGWindowLayer] = layer
    entry[kCGWindowAlpha] = alpha
    entry[kCGWindowIsOnscreen] = onscreen
    entry[kCGWindowBounds] = bounds
    return entry
}

@Suite struct WindowInfoParsingTests {
    @Test func parsesAFullEntry() {
        let parsed = WindowInfo(windowEntry(pid: 42, layer: 3, alpha: 0.5, onscreen: true))
        #expect(parsed == WindowInfo(ownerPID: 42, layer: 3, alpha: 0.5,
                                     bounds: CGRect(x: 1, y: 2, width: 300, height: 200), isOnscreen: true))
    }

    @Test func missingAlphaIsOpaqueAndMissingOnscreenIsOffscreen() {
        let parsed = WindowInfo(windowEntry())
        #expect(parsed?.alpha == 1)
        #expect(parsed?.isOnscreen == false)
    }

    @Test func boundsMayBeNegativeOnAScreenAboveOrLeft() {
        let parsed = WindowInfo(windowEntry(bounds: ["X": -1920, "Y": -1080.5, "Width": 800, "Height": 600]))
        #expect(parsed?.bounds == CGRect(x: -1920, y: -1080.5, width: 800, height: 600))
    }

    enum Malformed: CaseIterable {
        case noPID, noLayer, noBounds, textPID, textLayer, textBounds, partialBounds, textInBounds

        var entry: NSDictionary {
            switch self {
            case .noPID: windowEntry(pid: nil)
            case .noLayer: windowEntry(layer: nil)
            case .noBounds: windowEntry(bounds: nil)
            case .textPID: windowEntry(pid: "42")
            case .textLayer: windowEntry(layer: "0")
            case .textBounds: windowEntry(bounds: "{{0, 0}, {300, 200}}")
            case .partialBounds: windowEntry(bounds: ["X": 1, "Y": 2, "Width": 300])
            case .textInBounds: windowEntry(bounds: ["X": "1", "Y": 2, "Width": 300, "Height": 200] as [String: Any])
            }
        }
    }

    @Test(arguments: Malformed.allCases)
    func malformedEntriesAreSkipped(_ malformed: Malformed) {
        #expect(WindowInfo(malformed.entry) == nil)
    }

    @Test func parseKeepsOrderAndSkipsMalformedEntries() {
        let list: NSArray = [windowEntry(pid: 3), windowEntry(pid: nil), windowEntry(pid: 1), NSDictionary(),
                             "not a dictionary", windowEntry(pid: 2)]
        #expect(WindowInfo.parse(list).map(\.ownerPID) == [3, 1, 2])
        #expect(WindowInfo.parse(NSArray()).isEmpty)
    }

    @Test func parseSkipsOtherLayersWithoutReadingThem() {
        let list: NSArray = [windowEntry(pid: 1, layer: 25, bounds: "unread"), windowEntry(pid: 2, layer: -1),
                             windowEntry(pid: 3, layer: 0), windowEntry(pid: 4, layer: 9, bounds: "unread")]
        #expect(WindowInfo.parse(list).map(\.ownerPID) == [3])
    }

    /// User layers are normal through modal panel (0...8): those are parsed, panels (3, 8) kept
    /// with their layer, and every other layer skipped.
    @Test(arguments: -20...120)
    func parseAndIsUserWindowAgreeOnLayers(layer: Int) {
        let parsed = WindowInfo.parse([windowEntry(pid: 1, layer: layer)] as NSArray)
        let window = WindowInfo(ownerPID: 1, layer: layer, bounds: CGRect(x: 1, y: 2, width: 300, height: 200))
        #expect(parsed.map(\.layer) == (window.isUserWindow ? [layer] : []))
        #expect(window.isUserWindow == (0...8).contains(layer))
        #expect(WindowInfo.userLayers.contains(layer) == window.isUserWindow)
    }
}

@Suite struct UserWindowTests {
    @Test(arguments: [
        (0, 1.0, 800.0, 600.0, true),
        (0, 0.01, 800, 600, true),
        (0, 1, 40, 40, true),
        (0, 0, 800, 600, false),
        (0, 1, 39.9, 600, false),
        (0, 1, 600, 39.9, false),
        (0, 1, 0, 0, false),
        (3, 1, 800, 600, true),
        (8, 1, 800, 600, true),
        (8, 0, 800, 600, false),
        (8, 1, 30, 600, false),
        (9, 1, 800, 600, false),
        (19, 1, 800, 600, false),
        (20, 1, 800, 600, false),
        (23, 1, 800, 600, false),
        (24, 1, 800, 600, false),
        (25, 1, 800, 600, false),
        (101, 1, 800, 600, false),
        (-1, 1, 800, 600, false),
    ] as [(Int, Double, CGFloat, CGFloat, Bool)])
    func aUserWindowDependsOnLayerAlphaAndSize(layer: Int, alpha: Double, width: CGFloat, height: CGFloat, expected: Bool) {
        let window = WindowInfo(ownerPID: 1, layer: layer, alpha: alpha,
                                bounds: CGRect(x: 0, y: 0, width: width, height: height))
        #expect(window.isUserWindow == expected)
    }
}

@Suite struct WindowNumberParsingTests {
    @Test func readsTheWindowNumber() {
        let entry: NSDictionary = [kCGWindowOwnerPID: 3, kCGWindowLayer: 0, kCGWindowNumber: 5686,
                                   kCGWindowBounds: ["X": 0, "Y": 0, "Width": 260, "Height": 122]]
        #expect(WindowInfo(entry)?.number == 5686)
    }

    @Test func aMissingOrMalformedNumberIsZero() {
        let bounds: NSDictionary = ["X": 0, "Y": 0, "Width": 260, "Height": 122]
        #expect(WindowInfo([kCGWindowOwnerPID: 3, kCGWindowLayer: 0, kCGWindowBounds: bounds] as NSDictionary)?.number == 0)
        #expect(WindowInfo([kCGWindowOwnerPID: 3, kCGWindowLayer: 0, kCGWindowBounds: bounds,
                            kCGWindowNumber: "5686"] as NSDictionary)?.number == 0)
    }

    // Every layer counts: an Accessibility window can be one of the app's windows outside the user layers.
    @Test func theRawNumbersCoverEveryLayerByOwner() {
        let bounds: NSDictionary = ["X": 0, "Y": 0, "Width": 260, "Height": 122]
        let list: NSArray = [
            [kCGWindowOwnerPID: 3, kCGWindowLayer: 0, kCGWindowNumber: 5, kCGWindowBounds: bounds] as NSDictionary,
            [kCGWindowOwnerPID: 3, kCGWindowLayer: 25, kCGWindowNumber: 6] as NSDictionary,
            [kCGWindowOwnerPID: 4, kCGWindowLayer: 0, kCGWindowNumber: 7] as NSDictionary,
            [kCGWindowOwnerPID: 4, kCGWindowLayer: 0, kCGWindowNumber: 0] as NSDictionary,
            [kCGWindowLayer: 0, kCGWindowNumber: 8] as NSDictionary,
            "not an entry",
        ]
        #expect(WindowInfo.numbersByOwner(list) == [3: [5, 6], 4: [7]])
    }
}

