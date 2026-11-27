import ApplicationServices
import Testing
@testable import Tabber

/// A pass where `failed` apps finished with `error` (refused when `denied`) and `read` apps answered.
private func pass(failed: Int, read: Int = 0, error: Int32? = -25204, denied: Bool = false) -> AccessibilityHealth.Pass {
    var pass = AccessibilityHealth.Pass()
    for _ in 0..<failed { pass.record(read: false, error: error, denied: denied) }
    for _ in 0..<read { pass.record(read: true, error: nil) }
    return pass
}

/// Every app refused, as with a stale grant.
private let refusedPass = pass(failed: 3, error: AXError.apiDisabled.rawValue, denied: true)
private let start = ContinuousClock.now
private let refusedDock = AccessibilityHealth.Probe.failed(.denied)

@Suite struct AccessibilityHealthTests {
    /// Outside `#expect`, which can't call a mutating method.
    private func report(_ health: inout AccessibilityHealth, _ pass: AccessibilityHealth.Pass, trusted: Bool) -> Bool {
        health.shouldReport(pass, trusted: trusted)
    }

    @Test func everyAppFailingIsReportedOnceALaunch() {
        var health = AccessibilityHealth()
        #expect(report(&health, pass(failed: 2), trusted: true))
        #expect(health.hasReported)
        #expect(!report(&health, pass(failed: 5), trusted: true))
    }

    @Test func oneAppFailingAloneIsntReported() {
        var health = AccessibilityHealth()
        #expect(!report(&health, pass(failed: 1), trusted: true))
        #expect(!report(&health, pass(failed: 0), trusted: true))
        #expect(!health.hasReported)
    }

    @Test func anyAppReadMeansAccessibilityWorks() {
        var health = AccessibilityHealth()
        #expect(!report(&health, pass(failed: 6, read: 1), trusted: true))
        #expect(!health.hasReported)
    }

    @Test func withoutThePermissionFailuresAreExpected() {
        var health = AccessibilityHealth()
        #expect(!report(&health, pass(failed: 4), trusted: false))
        #expect(!health.hasReported)
    }

    @Test func aPassCountsWhatFinishedAndKeepsTheLastError() {
        var pass = AccessibilityHealth.Pass()
        pass.record(read: false, error: -25204)
        pass.record(read: true, error: nil)
        pass.record(read: false, error: -25211, denied: true)
        #expect(pass == AccessibilityHealth.Pass(finished: 3, read: 1, denied: 1, lastError: -25211))
    }
}

/// Telling macOS refusing Tabber from an app that's hung or odd (`AccessibilityHealth.failure`).
@Suite struct AccessibilityFailureTests {
    @Test func apiDisabledIsARefusal() {
        #expect(AccessibilityHealth.failure(.apiDisabled, elapsed: .zero) == .denied)
        #expect(AccessibilityHealth.failure(.apiDisabled, elapsed: .milliseconds(500)) == .denied)
    }

    /// A sandboxed app gets `kAXErrorCannotComplete` at once when it's refused, though it's
    /// trusted; a hung app gives the same error, but only after the timeout.
    @Test func cannotCompleteAtOnceIsARefusalAndAfterWaitingAHang() {
        #expect(AccessibilityHealth.failure(.cannotComplete, elapsed: .zero) == .denied)
        #expect(AccessibilityHealth.failure(.cannotComplete, elapsed: .microseconds(4900)) == .denied)
        #expect(AccessibilityHealth.failure(.cannotComplete, elapsed: AccessibilityHealth.fastLimit) == .noAnswer)
        #expect(AccessibilityHealth.failure(.cannotComplete, elapsed: .milliseconds(50)) == .noAnswer)
        #expect(AccessibilityHealth.failure(.cannotComplete, elapsed: .milliseconds(500)) == .noAnswer)
    }

    /// Not implemented is one app's answer, not the permission.
    @Test func notImplementedIsTheApps() {
        #expect(AccessibilityHealth.failure(.notImplemented, elapsed: .zero) == .other)
    }

    @Test func otherErrorsAreTheApps() {
        for error in [AXError.failure, .illegalArgument, .invalidUIElement, .attributeUnsupported, .noValue,
                      .actionUnsupported, .notEnoughPrecision] {
            #expect(AccessibilityHealth.failure(error, elapsed: .zero) == .other, "\(error)")
        }
    }

    @Test func aPassLooksRefusedOnlyWhenEveryAppWas() {
        #expect(AccessibilityHealth.looksRefused(refusedPass, trusted: true))
        #expect(AccessibilityHealth.looksRefused(pass(failed: 1, denied: true), trusted: true))
        #expect(!AccessibilityHealth.looksRefused(refusedPass, trusted: false))
        #expect(!AccessibilityHealth.looksRefused(pass(failed: 0), trusted: true))
        // Hung apps, or apps that don't implement Accessibility: not the permission.
        #expect(!AccessibilityHealth.looksRefused(pass(failed: 3), trusted: true))
        #expect(!AccessibilityHealth.looksRefused(pass(failed: 3, error: AXError.notImplemented.rawValue), trusted: true))
        // Mixed: one refused, one hung.
        var mixed = pass(failed: 1, error: AXError.apiDisabled.rawValue, denied: true)
        mixed.record(read: false, error: AXError.cannotComplete.rawValue)
        #expect(!AccessibilityHealth.looksRefused(mixed, trusted: true))
        // One refused, one read.
        #expect(!AccessibilityHealth.looksRefused(pass(failed: 2, read: 1, denied: true), trusted: true))
    }
}

/// The grant looking stale, from reading ahead (`AccessibilityHealth.warmPassEnded`).
@Suite struct AccessibilityStaleTests {
    private func end(_ health: inout AccessibilityHealth, _ pass: AccessibilityHealth.Pass = refusedPass,
                     dock: AccessibilityHealth.Probe? = refusedDock, trusted: Bool = true,
                     after seconds: Int) -> AccessibilityHealth.Effects {
        health.warmPassEnded(pass, dock: dock, trusted: trusted, at: start + .seconds(seconds))
    }

    /// Two refused passes at least `confirmGap` apart.
    private func stale() -> AccessibilityHealth {
        var health = AccessibilityHealth()
        _ = end(&health, after: 0)
        _ = end(&health, after: 10)
        return health
    }

    @Test func oneRefusedPassIsntEnough() {
        var health = AccessibilityHealth()
        #expect(end(&health, after: 0) == AccessibilityHealth.Effects())
        #expect(!health.isStale)
    }

    @Test func twoRefusedPassesApartMakeItStaleAndAreLoggedOnce() {
        var health = AccessibilityHealth()
        _ = end(&health, after: 0)
        let effects = end(&health, after: 6)
        #expect(effects == AccessibilityHealth.Effects(report: true, staleChanged: true, clearFailures: true))
        #expect(health.isStale)
        // Still refused: no news.
        #expect(end(&health, after: 20) == AccessibilityHealth.Effects())
    }

    @Test func twoRefusedPassesTooCloseTogetherArentEnough() {
        var health = AccessibilityHealth()
        _ = end(&health, after: 0)
        #expect(end(&health, after: 2) == AccessibilityHealth.Effects())
        #expect(!health.isStale)
        // Measured from the first.
        #expect(end(&health, after: 5).staleChanged)
        #expect(health.isStale)
    }

    /// The Dock always answers: when it does, the refusals were the apps'.
    @Test func theDockAnsweringMeansItWorks() {
        var health = AccessibilityHealth()
        _ = end(&health, after: 0)
        #expect(end(&health, dock: .answered, after: 10) == AccessibilityHealth.Effects())
        #expect(!health.isStale)
        #expect(health.firstRefusal == nil)
    }

    @Test func theDockMustBeRefusedToo() {
        for dock: AccessibilityHealth.Probe? in [nil, .failed(.noAnswer), .failed(.other)] {
            var health = AccessibilityHealth()
            _ = end(&health, dock: dock, after: 0)
            _ = end(&health, dock: dock, after: 10)
            #expect(!health.isStale, "\(String(describing: dock))")
        }
    }

    @Test func passesThatArentAllRefusedDontCount() {
        var health = AccessibilityHealth()
        _ = end(&health, pass(failed: 3), after: 0)
        _ = end(&health, pass(failed: 3), after: 10)
        _ = end(&health, pass(failed: 3, error: AXError.notImplemented.rawValue), after: 20)
        #expect(!health.isStale)
        #expect(health.firstRefusal == nil)
    }

    /// A hung pass between two refused ones says nothing either way.
    @Test func anInconclusivePassInBetweenKeepsTheFirst() {
        var health = AccessibilityHealth()
        _ = end(&health, after: 0)
        _ = end(&health, pass(failed: 2), after: 3)
        #expect(end(&health, after: 6).staleChanged)
    }

    @Test func notWhileUntrusted() {
        var health = AccessibilityHealth()
        _ = end(&health, trusted: false, after: 0)
        _ = end(&health, trusted: false, after: 10)
        #expect(!health.isStale)
    }

    /// No latch: any read clears it, and two more refused passes bring it back.
    @Test func anyReadClearsItAndTheSkips() {
        var health = stale()
        #expect(health.answered() == AccessibilityHealth.Effects(staleChanged: true, clearFailures: true))
        #expect(!health.isStale)
        #expect(health.answered() == AccessibilityHealth.Effects())
        _ = end(&health, after: 30)
        let again = end(&health, after: 40)
        // Back again, without a second log line.
        #expect(again == AccessibilityHealth.Effects(report: false, staleChanged: true, clearFailures: true))
        #expect(health.isStale)
    }

    @Test func aPassWithAReadClearsIt() {
        var health = stale()
        let effects = end(&health, pass(failed: 2, read: 1, denied: true), after: 30)
        #expect(effects == AccessibilityHealth.Effects(staleChanged: true, clearFailures: true))
        #expect(!health.isStale)
    }

    /// A read between two refused passes starts the count again.
    @Test func aReadInBetweenStartsAgain() {
        var health = AccessibilityHealth()
        _ = end(&health, after: 0)
        _ = health.answered()
        #expect(end(&health, after: 10) == AccessibilityHealth.Effects())
        #expect(!health.isStale)
    }

    @Test func theTrustFlippingClearsItAndTheSkipsEitherWay() {
        var health = stale()
        #expect(health.noteTrust(false) == AccessibilityHealth.Effects(staleChanged: true, clearFailures: true))
        #expect(!health.isStale)
        #expect(health.noteTrust(false) == AccessibilityHealth.Effects())
        #expect(health.noteTrust(true) == AccessibilityHealth.Effects(clearFailures: true))
        #expect(health.firstRefusal == nil)
    }

    @Test func theFirstLookAtTheTrustIsntAFlip() {
        var health = AccessibilityHealth()
        #expect(health.noteTrust(true) == AccessibilityHealth.Effects())
    }
}
