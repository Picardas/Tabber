import Foundation
import Testing
@testable import Tabber

private let previous: pid_t = 10
private let target: pid_t = 20
private let tabber: pid_t = 99
private let fallback = ActivationFallback(target: target, frontmostAtCommit: previous, ownPID: tabber)

@Suite struct ActivationFallbackTests {
    @Test func delayIs500Milliseconds() {
        #expect(ActivationFallback.delay == .milliseconds(500))
    }

    @Test func fallsBackAtOnceOnlyWhenTheRequestWasNotSent() {
        #expect(fallback.shouldFallBackNow(requestSent: false, targetAlive: true, hasOtherInstance: false))
        #expect(!fallback.shouldFallBackNow(requestSent: true, targetAlive: true, hasOtherInstance: false))
    }

    @Test func retriesActivateLaterOnlyWhenNothingCameForward() {
        #expect(fallback.laterAction(frontmostNow: previous, targetAlive: true) == .retryActivate)
        #expect(fallback.laterAction(frontmostNow: target, targetAlive: true) == .none)
        // The user moved on to a third app.
        #expect(fallback.laterAction(frontmostNow: 30, targetAlive: true) == .none)
    }

    @Test func noFrontmostAppAtCommitStillCountsAsNothingChanged() {
        let none = ActivationFallback(target: target, frontmostAtCommit: nil, ownPID: tabber)
        #expect(none.laterAction(frontmostNow: nil, targetAlive: true) == .retryActivate)
        #expect(none.laterAction(frontmostNow: 30, targetAlive: true) == .none)
    }

    @Test func alreadyFrontmostTargetNeverRetries() {
        let same = ActivationFallback(target: target, frontmostAtCommit: target, ownPID: tabber)
        #expect(same.laterAction(frontmostNow: target, targetAlive: true) == .none)
    }

    @Test(arguments: [(false, false), (true, true)])
    func deadTargetsAndSharedBundleIDsNeverFallBackToOpen(targetAlive: Bool, hasOtherInstance: Bool) {
        #expect(!fallback.shouldFallBackNow(requestSent: false, targetAlive: targetAlive,
                                            hasOtherInstance: hasOtherInstance))
    }

    @Test func deadTargetNeverRetriesLater() {
        #expect(fallback.laterAction(frontmostNow: previous, targetAlive: false) == .none)
    }

    @Test func neverActsOnTabberItself() {
        let own = ActivationFallback(target: tabber, frontmostAtCommit: previous, ownPID: tabber)
        #expect(!own.shouldFallBackNow(requestSent: false, targetAlive: true, hasOtherInstance: false))
        #expect(own.laterAction(frontmostNow: previous, targetAlive: true) == .none)
    }
}
