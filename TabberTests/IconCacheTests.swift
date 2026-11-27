import Foundation
import Testing
@testable import Tabber

@Suite struct IconCacheTests {
    private final class Image {}
    private let launch = Date(timeIntervalSinceReferenceDate: 1_000)

    private func key(_ pid: pid_t, _ launch: Date? = nil) -> IconCache<String>.Key {
        IconCache.Key(pid: pid, launchDate: launch ?? self.launch)
    }

    private func cache(limit: Int = IconCache<String>.defaultCostLimit) -> IconCache<String> {
        var cache = IconCache<String>(costLimit: limit)
        cache.prepare(pointSize: 128, scale: 2)
        return cache
    }

    @Test func aDrawingIsKeptForTheSameLaunchAndImage() {
        var cache = cache()
        let image = Image()
        cache.store("drawn", for: key(1), image: image)
        #expect(cache.contents(for: key(1), image: image) == "drawn")
        #expect(cache.peek(key(1), image: image) == "drawn")
    }

    @Test func anotherImageIsDrawnAgain() {
        // Calendar's live icon is a new image each day.
        var cache = cache()
        cache.store("monday", for: key(1), image: Image())
        #expect(cache.contents(for: key(1), image: Image()) == nil)
    }

    @Test func aReusedPidIsAnotherLaunch() {
        var cache = cache()
        let image = Image()
        cache.store("old", for: key(1), image: image)
        #expect(cache.contents(for: key(1, launch.addingTimeInterval(5)), image: image) == nil)
        #expect(cache.contents(for: IconCache.Key(pid: 1, launchDate: nil), image: image) == nil)
    }

    @Test func aQuitAppIsForgottenWhicheverLaunch() {
        var cache = cache()
        let image = Image()
        cache.store("a", for: key(1), image: image)
        cache.store("b", for: key(1, launch.addingTimeInterval(9)), image: image)
        cache.store("c", for: key(2), image: image)
        cache.forget(pid: 1)
        #expect(cache.count == 1)
        #expect(cache.contents(for: key(2), image: image) == "c")
        #expect(cache.totalCost == IconCache<String>.cost(pointSize: 128, scale: 2))
    }

    @Test func anotherSizeOrScaleForgetsEveryDrawing() {
        var cache = cache()
        let image = Image()
        cache.store("a", for: key(1), image: image)
        cache.prepare(pointSize: 128, scale: 2)
        #expect(cache.count == 1)
        cache.prepare(pointSize: 96, scale: 2)
        #expect(cache.count == 0)
        cache.store("a", for: key(1), image: image)
        cache.prepare(pointSize: 96, scale: 1)
        #expect(cache.count == 0)
        #expect(cache.totalCost == 0)
    }

    @Test func removeAllEmptiesItForMemoryPressure() {
        var cache = cache()
        for pid in 1...5 { cache.store("x", for: key(pid_t(pid)), image: Image()) }
        cache.removeAll()
        #expect(cache.count == 0)
        #expect(cache.totalCost == 0)
    }

    @Test func theCostIsFourBytesAPixel() {
        #expect(IconCache<String>.cost(pointSize: 128, scale: 2) == 256 * 256 * 4)
        #expect(IconCache<String>.cost(pointSize: 16, scale: 1) == 16 * 16 * 4)
        // About 12 MB: 48 icons at full size at 2×.
        #expect(IconCache<String>.defaultCostLimit / IconCache<String>.cost(pointSize: 128, scale: 2) == 48)
    }

    @Test func itStaysWithinItsLimitDroppingTheLeastRecentlyUsed() {
        let one = IconCache<String>.cost(pointSize: 128, scale: 2)
        var cache = cache(limit: 3 * one)
        let images = (0..<5).map { _ in Image() }
        for pid in 0..<3 { cache.store("\(pid)", for: key(pid_t(pid)), image: images[pid]) }
        // Used again: 0 is now the most recent, 1 the least.
        _ = cache.contents(for: key(0), image: images[0])
        cache.store("3", for: key(3), image: images[3])
        #expect(cache.count == 3)
        #expect(cache.totalCost == 3 * one)
        #expect(cache.peek(key(1), image: images[1]) == nil)
        #expect(cache.peek(key(0), image: images[0]) == "0")
        #expect(cache.peek(key(2), image: images[2]) == "2")
        #expect(cache.peek(key(3), image: images[3]) == "3")
    }

    @Test func peekingDoesntCountAsUse() {
        let one = IconCache<String>.cost(pointSize: 128, scale: 2)
        var cache = cache(limit: 2 * one)
        let a = Image(), b = Image()
        cache.store("a", for: key(1), image: a)
        cache.store("b", for: key(2), image: b)
        _ = cache.peek(key(1), image: a)
        cache.store("c", for: key(3), image: Image())
        #expect(cache.peek(key(1), image: a) == nil)
        #expect(cache.peek(key(2), image: b) == "b")
    }

    @Test func replacingADrawingKeepsTheCostRight() {
        var cache = cache()
        cache.store("old", for: key(1), image: Image())
        let image = Image()
        cache.store("new", for: key(1), image: image)
        #expect(cache.count == 1)
        #expect(cache.totalCost == IconCache<String>.cost(pointSize: 128, scale: 2))
        #expect(cache.contents(for: key(1), image: image) == "new")
    }

    @Test func aDrawingLargerThanTheLimitIsStillKeptAlone() {
        var cache = IconCache<String>(costLimit: 10)
        cache.prepare(pointSize: 128, scale: 2)
        cache.store("a", for: key(1), image: Image())
        let image = Image()
        cache.store("b", for: key(2), image: image)
        #expect(cache.count == 1)
        #expect(cache.peek(key(2), image: image) == "b")
    }
}
