import Testing
@testable import Tabber

@Suite struct DockGlassGateTests {
    private func decide(major: Int = 27, off: Bool = false, pending: String? = nil) -> DockGlassGate.Decision {
        DockGlassGate.decide(osMajor: major, switchedOff: off, pending: pending, build: "27C5 1")
    }

    @Test func usedOnTheCheckedMajor() {
        #expect(decide(major: 27) == .use)
    }

    @Test(arguments: [15, 25, 26, 28, 30])
    func publicGlassOnUncheckedMajors(major: Int) {
        #expect(decide(major: major) == .untested(major: major))
    }

    @Test func theKillSwitchWinsOverEverything() {
        #expect(decide(major: 28, off: true, pending: "27C5 1") == .switchedOff)
    }

    @Test func aLatchFromThisBuildSkipsTheDockGlass() {
        #expect(decide(pending: "27C5 1") == .crashedBefore(build: "27C5 1"))
    }

    @Test(arguments: ["27C10 1", "27C5 2"])
    func aLatchFromAnotherMacOSOrTabberBuildIsRetried(pending: String) {
        #expect(decide(pending: pending) == .use)
    }
}

@Suite struct CrashLatchTests {
    @Test func aNormalQuitClearsTheLatchThisLaunchSet() {
        #expect(DockGlassGate.latchAfterQuit(stored: "b", build: "b", setThisLaunch: true) == nil)
    }

    @Test func aQuitLeavesALatchFromAnEarlierLaunch() {
        #expect(DockGlassGate.latchAfterQuit(stored: "b", build: "b", setThisLaunch: false) == "b")
    }

    @Test func aQuitLeavesALatchForAnotherBuild() {
        #expect(DockGlassGate.latchAfterQuit(stored: "a", build: "b", setThisLaunch: true) == "a")
        #expect(DockGlassGate.latchAfterQuit(stored: nil, build: "b", setThisLaunch: true) == nil)
    }
}
