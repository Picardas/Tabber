import Testing
@testable import Tabber

private typealias HotKey = (keyCode: UInt32, modifiers: UInt32)

private let cmdGrave: HotKey = (50, SessionKeys.cgsCommandMask)

/// `WindowCycleGate.decide` with every input passing unless given.
private func decide(_ reason: WindowCycleSuspensionReason = .recording, osMajor: Int = 27,
                    disabled: Bool = false, symbols: Bool = true, guarded: Bool = true,
                    bindings: [SessionKeys.Binding]? = nil, hotKey: HotKey? = cmdGrave) -> WindowCycleGate.Decision {
    WindowCycleGate.decide(for: reason, osMajor: osMajor, isDisabled: disabled, hasSymbols: symbols,
                           isGuarded: guarded, backwardBindings: bindings, windowCycleHotKey: hotKey)
}

@Suite struct WindowCycleGateTests {
    @Test func onlyCheckedMajorsSuspendTheWindowCycleHotKey() {
        #expect(WindowCycleGate.isSupported(osMajor: 27))
        #expect(!WindowCycleGate.isSupported(osMajor: 26))
        #expect(!WindowCycleGate.isSupported(osMajor: 28))
    }

    @Test func theKillSwitchThenTheVersionThenTheSymbolsThenTheGuard() {
        #expect(decide(osMajor: 28, disabled: true, symbols: false, guarded: false) == .blocked(.disabled))
        #expect(decide(osMajor: 28, symbols: false, guarded: false) == .blocked(.untestedMacOS))
        #expect(decide(symbols: false, guarded: false) == .blocked(.missingSymbol))
        #expect(decide(guarded: false) == .unguarded)
        #expect(decide() == .suspend)
    }

    @Test func pausingOrSafeModeLeavesTheWindowCycleHotKeyOnWhileRecording() {
        // Pause sets `switcher.disableTakeover`.
        #expect(decide(.recording, disabled: true) == .blocked(.disabled))
        // Safe mode (or Pause) leaves no TabberGuard running.
        #expect(decide(.recording, guarded: false) == .unguarded)
    }

    @Test func theSymbolsTheGuardAndTheBindingAreAskedOnlyPastTheEarlierChecks() {
        var symbolsAsked = 0
        var guardAsked = 0
        var hotKeyAsked = 0
        func symbols(_ found: Bool) -> Bool {
            symbolsAsked += 1
            return found
        }
        func guarded(_ ready: Bool) -> Bool {
            guardAsked += 1
            return ready
        }
        func hotKey() -> HotKey? {
            hotKeyAsked += 1
            return cmdGrave
        }
        func run(osMajor: Int = 27, disabled: Bool = false, found: Bool = true,
                 ready: Bool = true) -> WindowCycleGate.Decision {
            WindowCycleGate.decide(for: .recording, osMajor: osMajor, isDisabled: disabled,
                                   hasSymbols: symbols(found), isGuarded: guarded(ready),
                                   backwardBindings: nil, windowCycleHotKey: hotKey())
        }
        func counts() -> [Int] { [symbolsAsked, guardAsked, hotKeyAsked] }

        // Called outside `#expect`, which evaluates a call's arguments itself to show them.
        let disabled = run(disabled: true)
        #expect(disabled == .blocked(.disabled))
        #expect(counts() == [0, 0, 0])
        let untested = run(osMajor: 28)
        #expect(untested == .blocked(.untestedMacOS))
        #expect(counts() == [0, 0, 0])
        let missing = run(found: false)
        #expect(missing == .blocked(.missingSymbol))
        #expect(counts() == [1, 0, 0])
        let unguarded = run(ready: false)
        #expect(unguarded == .unguarded)
        #expect(counts() == [2, 1, 0])
        let suspend = run()
        #expect(suspend == .suspend)
        #expect(counts() == [3, 2, 1])
    }

    @Test func recordingSuspendsOnlyWhenTheRecorderCouldCaptureTheHotKey() {
        #expect(decide(.recording, hotKey: cmdGrave) == .suspend)
        #expect(decide(.recording, hotKey: (118, SessionKeys.cgsControlMask)) == .noOverlap)
        #expect(decide(.recording, hotKey: nil) == .suspend)
    }

    @Test func aSessionSuspendsOnlyWhenItsBackwardShortcutOverlaps() {
        let graveBindings = SessionKeys.backwardBindings(for: .default)
        #expect(decide(.session, bindings: graveBindings, hotKey: cmdGrave) == .suspend)
        #expect(decide(.session, bindings: graveBindings, hotKey: (10, SessionKeys.cgsCommandMask)) == .noOverlap)
        #expect(decide(.session, bindings: nil) == .suspend)

        var hotKeyAsked = 0
        func hotKey() -> HotKey? {
            hotKeyAsked += 1
            return cmdGrave
        }
        // Called outside `#expect`, which evaluates a call's arguments itself to show them.
        let empty = WindowCycleGate.decide(for: .session, osMajor: 27, isDisabled: false, hasSymbols: true,
                                           isGuarded: true, backwardBindings: [], windowCycleHotKey: hotKey())
        #expect(empty == .noOverlap)
        #expect(hotKeyAsked == 0)
    }

    @Test func readingTheBindingChecksTheKillSwitchThenTheVersionThenTheSymbol() {
        #expect(WindowCycleGate.readBlock(osMajor: 28, isDisabled: true, hasSymbol: false) == .disabled)
        #expect(WindowCycleGate.readBlock(osMajor: 28, isDisabled: false, hasSymbol: false) == .untestedMacOS)
        #expect(WindowCycleGate.readBlock(osMajor: 27, isDisabled: false, hasSymbol: false) == .missingSymbol)
        #expect(WindowCycleGate.readBlock(osMajor: 27, isDisabled: false, hasSymbol: true) == nil)

        var asked = 0
        func lookUp() -> Bool {
            asked += 1
            return true
        }
        // Called outside `#expect`, which evaluates a call's arguments itself to show them.
        let disabled = WindowCycleGate.readBlock(osMajor: 27, isDisabled: true, hasSymbol: lookUp())
        let untested = WindowCycleGate.readBlock(osMajor: 28, isDisabled: false, hasSymbol: lookUp())
        #expect(disabled == .disabled)
        #expect(untested == .untestedMacOS)
        #expect(asked == 0)
        let passed = WindowCycleGate.readBlock(osMajor: 27, isDisabled: false, hasSymbol: lookUp())
        #expect(passed == nil)
        #expect(asked == 1)
    }
}
