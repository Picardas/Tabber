import Foundation
import Testing
@testable import Tabber

@Suite struct ActivationAllowanceTests {
    private let start = ContinuousClock.now

    @Test func hidingABackgroundAppAllowsNothing() {
        var allowance = ActivationAllowance()
        allowance.hid(5, frontmost: 1, at: start)
        #expect(allowance.grants(at: start).isEmpty)
        #expect(allowance.consume(7, at: start + .milliseconds(100)) == false)
    }

    @Test func hidingTheFrontmostAppAllowsOneActivationOfAnyApp() {
        var allowance = ActivationAllowance()
        allowance.hid(1, frontmost: 1, at: start)
        #expect(allowance.consume(7, at: start + .milliseconds(100)) == true)
        #expect(allowance.consume(8, at: start + .milliseconds(200)) == false)
    }

    @Test func quittingABackgroundAppAllowsOnlyItsOwnActivation() {
        var allowance = ActivationAllowance()
        allowance.quit(5, frontmost: 1, at: start)
        #expect(allowance.consume(7, at: start + .milliseconds(100)) == false)
        #expect(allowance.consume(5, at: start + .milliseconds(200)) == true)
        #expect(allowance.consume(5, at: start + .milliseconds(300)) == false)
    }

    @Test func quittingTheFrontmostAppAllowsItsPromptAndTheNextApp() {
        var allowance = ActivationAllowance()
        allowance.quit(1, frontmost: 1, at: start)
        // Its own prompt uses its own allowance, so the next app still comes through.
        #expect(allowance.consume(1, at: start + .milliseconds(100)) == true)
        #expect(allowance.consume(7, at: start + .milliseconds(200)) == true)
        #expect(allowance.consume(8, at: start + .milliseconds(300)) == false)
    }

    @Test func closingAWindowAllowsOnlyItsAppsActivation() {
        var allowance = ActivationAllowance()
        allowance.closing(5, at: start)
        #expect(allowance.consume(7, at: start + .milliseconds(100)) == false)
        #expect(allowance.consume(5, at: start + .milliseconds(100)) == true)
    }

    @Test func allowancesExpireAfterTwoSeconds() {
        var allowance = ActivationAllowance()
        allowance.quit(1, frontmost: 1, at: start)
        #expect(allowance.grants(at: start + .milliseconds(1_999)) == [.app(1), .any])
        #expect(allowance.grants(at: start + ActivationAllowance.duration).isEmpty)
        #expect(allowance.consume(1, at: start + ActivationAllowance.duration) == false)
    }
}
