import Testing
@testable import Tabber

/// Core Animation's ease-in-ease-out: a symmetric curve, so its midpoint is known (the fade's own
/// curve, `SwitcherPanel.fadeCurve`, is fitted to native's and isn't in the harness).
private let easeInEaseOut = TimingCurve(x1: 0.42, y1: 0, x2: 0.58, y2: 1)
private let linear = TimingCurve(x1: 0, y1: 0, x2: 1, y2: 1)

@Suite struct DismissFadeEndingTests {
    @Test func aCommitFades() {
        #expect(DismissFade.fades(.commit))
        #expect(DismissFade.fades(.commit, fadesOnCancel: false))
    }

    @Test func escHidesAtOnceUnlessCancelFadesToo() {
        #expect(!DismissFade.fades(.cancel, fadesOnCancel: false))
        #expect(DismissFade.fades(.cancel, fadesOnCancel: true))
    }
}

@Suite struct DismissFadeGenerationTests {
    @Test func aFadeThatRunsItsCourseHidesThePanelOnce() {
        var fade = DismissFade()
        let token = fade.start()
        #expect(fade.isRunning)
        let first = fade.finish(token)
        let again = fade.finish(token)
        #expect(first)
        #expect(!fade.isRunning)
        #expect(!again)
    }

    @Test func aNewShowCutsTheFadeShort() {
        var fade = DismissFade()
        _ = fade.start()
        let cut = fade.cut()
        #expect(cut)
        #expect(!fade.isRunning)
    }

    @Test func aCutFadesCompletionNeverActs() {
        var fade = DismissFade()
        let token = fade.start()
        _ = fade.cut()
        let finished = fade.finish(token)
        #expect(!finished)
    }

    @Test func aCutFadesCompletionLeavesTheNextFadeAlone() {
        var fade = DismissFade()
        let first = fade.start()
        _ = fade.cut()
        let second = fade.start()
        #expect(first != second)
        let stale = fade.finish(first)
        #expect(!stale)
        #expect(fade.isRunning)
        let current = fade.finish(second)
        #expect(current)
    }

    @Test func cuttingWithNoFadeDoesNothing() {
        var fade = DismissFade()
        let before = fade.cut()
        #expect(!before)
        let token = fade.start()
        _ = fade.finish(token)
        let after = fade.cut()
        #expect(!after)
        #expect(fade.generation == token)
    }
}

@Suite struct DismissFadeAlphaTests {
    @Test func thePanelStaysOpaqueUntilTheDelayThenEndsClear() {
        #expect(DismissFade.alpha(after: .zero, curve: linear) == 1)
        #expect(DismissFade.alpha(after: DismissFade.delay, curve: linear) == 1)
        #expect(abs(DismissFade.alpha(after: DismissFade.total, curve: linear)) < 1e-6)
        #expect(abs(DismissFade.alpha(after: .seconds(1), curve: linear)) < 1e-6)
    }

    @Test func theFadeFallsLinearlyAfterTheDelay() {
        let half = DismissFade.alpha(after: .milliseconds(150), delay: .milliseconds(50),
                                     duration: .milliseconds(200), curve: linear)
        let quarter = DismissFade.alpha(after: .milliseconds(100), delay: .milliseconds(50),
                                        duration: .milliseconds(200), curve: linear)
        #expect(abs(half - 0.5) < 1e-6)
        #expect(abs(quarter - 0.75) < 1e-6)
    }

    @Test func anEaseInOutCurveIsHalfwayAtItsMiddle() {
        let half = DismissFade.alpha(after: .milliseconds(75), delay: .zero, duration: .milliseconds(150),
                                     curve: easeInEaseOut)
        let early = DismissFade.alpha(after: .milliseconds(15), delay: .zero, duration: .milliseconds(150),
                                      curve: easeInEaseOut)
        #expect(abs(half - 0.5) < 1e-6)
        #expect(early > 0.9)
    }

    @Test func aZeroLengthFadeIsClearOnceTheDelayHasPassed() {
        #expect(DismissFade.alpha(after: .zero, delay: .zero, duration: .zero, curve: linear) == 0)
        #expect(DismissFade.alpha(after: .milliseconds(10), delay: .milliseconds(50), duration: .zero, curve: linear) == 1)
    }
}
