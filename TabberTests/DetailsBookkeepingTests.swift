import Foundation
import Testing
@testable import Tabber

@Suite struct DetailsClaimsTests {
    private let start = ContinuousClock.now
    private func at(_ seconds: Int) -> ContinuousClock.Instant { start + .seconds(seconds) }

    @Test func anAppIsReadByOneReaderAtATime() {
        var claims = DetailsClaims()
        #expect(claims.claim([1, 2, 3], now: at(0)) == [1, 2, 3])
        // ⌘⇥ while those reads run: only the new app.
        #expect(claims.claim([3, 4, 1], now: at(0)) == [4])
        claims.release(1)
        claims.release([3, 4])
        #expect(claims.claim([1, 2, 3, 4], now: at(0)) == [1, 3, 4])
        #expect(claims.inFlight == [1, 2, 3, 4])
    }

    @Test func aClaimKeepsTheOrderAndDropsRepeats() {
        var claims = DetailsClaims()
        #expect(claims.claim([5, 1, 5, 3, 1], now: at(0)) == [5, 1, 3])
    }

    @Test func aSkippedAppIsLeftOutUntilItsTimeIsUp() {
        var claims = DetailsClaims()
        claims.skip(7, until: at(30))
        #expect(claims.isSkipped(7, now: at(0)))
        #expect(claims.claim([7, 8], now: at(29)) == [8])
        #expect(!claims.isSkipped(7, now: at(30)))
        #expect(claims.claim([7], now: at(30)) == [7])
        // The skip that ended is forgotten.
        #expect(claims.skipped.isEmpty)
    }

    @Test func forgettingAndClearingSkips() {
        var claims = DetailsClaims()
        claims.skip(1, until: at(30))
        claims.skip(2, until: at(30))
        #expect(claims.skippedCount(of: [1, 2, 3]) == 2)
        claims.forgetSkip(1)
        #expect(claims.claim([1], now: at(0)) == [1])
        claims.clearSkips()
        #expect(claims.claim([2], now: at(0)) == [2])
        // Clearing skips leaves reads under way alone.
        #expect(claims.inFlight == [1, 2])
    }
}

@Suite struct WarmPoolTests {
    private struct Request: WarmPoolRequest, Equatable {
        var pid: pid_t
        var isSweep = false
    }

    @Test func atMostTheMaximumWorkersStart() {
        var pool = WarmPool<Request>(maximumWorkers: 2)
        #expect(pool.enqueue([Request(pid: 1)]) == 1)
        #expect(pool.enqueue([Request(pid: 2), Request(pid: 3)]) == 1)
        #expect(pool.running == 2)
        #expect(pool.enqueue([Request(pid: 4)]) == 0)
    }

    @Test func oneReadAndOneSweepPerAppWaitAtMost() {
        var pool = WarmPool<Request>(maximumWorkers: 0)
        _ = pool.enqueue([Request(pid: 1), Request(pid: 1), Request(pid: 1, isSweep: true)])
        _ = pool.enqueue([Request(pid: 1), Request(pid: 1, isSweep: true), Request(pid: 2)])
        #expect(pool.pending == [Request(pid: 1), Request(pid: 1, isSweep: true), Request(pid: 2)])
    }

    @Test func workersTakeInOrderAndTheLastReportsTheRun() {
        var pool = WarmPool<Request>(maximumWorkers: 2)
        #expect(pool.enqueue([Request(pid: 1), Request(pid: 2), Request(pid: 3)]) == 2)
        guard case let .read(first) = pool.next(), case let .read(second) = pool.next(),
              case let .read(third) = pool.next()
        else { Issue.record("expected three reads"); return }
        #expect([first.pid, second.pid, third.pid] == [1, 2, 3])
        pool.pass.record(read: true, error: nil)
        guard case .done(nil) = pool.next() else { Issue.record("the first worker to stop doesn't report"); return }
        guard case let .done(pass?) = pool.next() else { Issue.record("the last worker reports"); return }
        #expect(pass.read == 1)
        #expect(pool.running == 0)
    }

    @Test func aNewRunCountsAfresh() {
        var pool = WarmPool<Request>(maximumWorkers: 1)
        _ = pool.enqueue([Request(pid: 1)])
        _ = pool.next()
        pool.pass.record(read: false, error: -25204)
        _ = pool.next()
        #expect(pool.enqueue([Request(pid: 2)]) == 1)
        #expect(pool.pass == AccessibilityHealth.Pass())
    }

    @Test func clearingLeavesRunningWorkersToStop() {
        var pool = WarmPool<Request>(maximumWorkers: 2)
        _ = pool.enqueue([Request(pid: 1), Request(pid: 2), Request(pid: 3)])
        pool.clearPending()
        guard case .done(nil) = pool.next(), case .done(_?) = pool.next() else {
            Issue.record("both workers stop")
            return
        }
        #expect(pool.running == 0)
    }
}

@Suite struct DetailsOutcomeTests {
    @Test func aReadIsStored() {
        for quick in [true, false] {
            #expect(DetailsOutcome.read.record(quick: quick) == .init(store: true))
        }
    }

    @Test func tooSlowForTheShortcutIsReadAgainAheadAndTooSlowForThatIsSkipped() {
        #expect(DetailsOutcome.timedOut.record(quick: true) == .init(retryRelaxed: true))
        #expect(DetailsOutcome.timedOut.record(quick: false) == .init(skip: true))
    }

    @Test func aFailureOrARefusalDropsTheCachedReadAndIsNeverSkipped() {
        for outcome in [DetailsOutcome.failed, .denied] {
            for quick in [true, false] {
                #expect(outcome.record(quick: quick) == .init(dropCached: true))
            }
        }
    }
}
