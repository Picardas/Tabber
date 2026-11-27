import ApplicationServices
import Testing
@testable import Tabber

@Suite struct AXPressOutcomeTests {
    @Test func aPressThatSucceedsOrGetsNoReplyCountsAsSent() {
        #expect(AXPressOutcome.outcome(.success) == .pressed)
        // An app-modal alert opened by the press holds its reply past the timeout.
        #expect(AXPressOutcome.outcome(.cannotComplete) == .pressedNoReply)
        #expect(AXPressOutcome.outcome(.success).wasSent)
        #expect(AXPressOutcome.outcome(.cannotComplete).wasSent)
    }

    @Test func anyOtherErrorFails() {
        let errors: [AXError] = [.failure, .illegalArgument, .invalidUIElement, .actionUnsupported, .notImplemented,
                                 .apiDisabled, .noValue]
        for error in errors {
            #expect(AXPressOutcome.outcome(error) == .failed)
            #expect(!AXPressOutcome.outcome(error).wasSent)
        }
    }

    @Test func descriptionsMatchLogText() {
        #expect(AXPressOutcome.pressed.description == "pressed")
        #expect(AXPressOutcome.pressedNoReply.description == "pressed, no reply")
        #expect(AXPressOutcome.failed.description == "failed")
    }
}
