import Foundation
import Testing
@testable import Tabber

// A layout as a key code → output table (US positions: 12 is Q, 4 is H, 0 is A).
private func layout(_ table: [UInt32: String]) -> (UInt32) -> String? {
    { table[$0] }
}

@Suite struct SessionKeysTests {
    private func modifiers(_ bindings: [SessionKeys.Binding], _ action: SessionKeys.Action) -> Set<[Bool]> {
        Set(bindings.filter { $0.action == action }.map { [$0.shift, $0.option] })
    }

    @Test func keysAreTakenWithShiftAndOptionToo() {
        let bindings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4)
        #expect(Set(bindings).count == bindings.count)
        let all: Set<[Bool]> = [[false, false], [true, false], [false, true], [true, true]]
        for action in [SessionKeys.Action.left, .right, .quit, .hide] {
            #expect(modifiers(bindings, action) == all)
        }
    }

    @Test func escapeIsNeverTakenWithOptionSoForceQuitStillWorks() {
        let bindings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4)
        #expect(modifiers(bindings, .escape) == [[false, false], [true, false]])
        #expect(!bindings.contains { $0.keyCode == 53 && $0.option })
    }

    @Test func tabWithOptionStepsBothWays() {
        let bindings = SessionKeys.bindings(quitKeyCode: nil, hideKeyCode: nil)
        #expect(bindings.filter { $0.action == .next } == [SessionKeys.Binding(action: .next, keyCode: 48, shift: false, option: true)])
        #expect(bindings.filter { $0.action == .previous } == [SessionKeys.Binding(action: .previous, keyCode: 48, shift: true, option: true)])
        // Plain ⌘⇥ and ⌘⇧⇥ are the switcher's own shortcut, never a session key.
        #expect(!bindings.contains { $0.keyCode == 48 && !$0.option })
    }

    @Test func defaultBackwardShortcutStepsBackwardOnGraveKeyCodeOnly() {
        let bindings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4, closeKeyCode: 13,
                                            backwardShortcut: .default)
        let graveBindings = bindings.filter { $0.keyCode == SessionKeys.ansiGraveKeyCode }
        #expect(Set(graveBindings.map(\.action)) == [.previous])
        #expect(Set(graveBindings.map { [$0.shift, $0.option, $0.control] })
                == [[false, false, false], [true, false, false], [false, true, false], [true, true, false]])
        #expect(!bindings.contains { $0.keyCode == SessionKeys.isoSectionKeyCode })
        #expect(Set(bindings).count == bindings.count)
        #expect(bindings.filter { $0.keyCode == 48 }.count == 2)
    }

    @Test func reboundBackwardShortcutUsesConfiguredKeyAndModifiers() {
        let sectionBindings = SessionKeys.backwardBindings(for: .key(.init(keyCode: SessionKeys.isoSectionKeyCode)))
        #expect(sectionBindings.count == 4)
        #expect(sectionBindings.allSatisfy { $0.action == .previous && $0.keyCode == 10 && !$0.control })

        let shiftSection = SessionKeys.backwardBindings(for: .key(.init(keyCode: 10, shift: true)))
        #expect(Set(shiftSection) == [
            SessionKeys.Binding(action: .previous, keyCode: 10, shift: true, option: false),
            SessionKeys.Binding(action: .previous, keyCode: 10, shift: true, option: true),
        ])

        let optionGrave = SessionKeys.backwardBindings(for: .key(.init(keyCode: 50, option: true)))
        #expect(Set(optionGrave) == [
            SessionKeys.Binding(action: .previous, keyCode: 50, shift: false, option: true),
            SessionKeys.Binding(action: .previous, keyCode: 50, shift: true, option: true),
        ])

        let controlGrave = SessionKeys.backwardBindings(for: .key(.init(keyCode: 50, control: true)))
        #expect(controlGrave.count == 4)
        #expect(controlGrave.allSatisfy { $0.control && $0.keyCode == 50 && $0.action == .previous })

        let allMods = SessionKeys.backwardBindings(for: .key(.init(keyCode: 50, shift: true, option: true, control: true)))
        #expect(allMods == [SessionKeys.Binding(action: .previous, keyCode: 50, shift: true, option: true, control: true)])
    }

    @Test func disabledBackwardShortcutLeavesOutExtraPreviousBindings() {
        let bindings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4, backwardShortcut: .disabled)
        #expect(!bindings.contains { $0.action == .previous && $0.keyCode != 48 })
    }

    @Test func noTwoBindingsShareAKeyAndModifiersWithBackwardOrSettingsKeys() {
        // A layout putting a swallowed letter on a backward or settings key: the real action wins.
        let bindings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4, closeKeyCode: 13, settingsKeyCode: 43,
                                            backwardShortcut: .default, swallowKeyCodes: [43, 50, 46])
        let keys = bindings.map { [$0.keyCode, $0.shift ? 1 : 0, $0.option ? 1 : 0, $0.control ? 1 : 0] }
        #expect(Set(keys).count == keys.count)
        #expect(bindings.filter { $0.keyCode == 50 }.allSatisfy { $0.action == .previous })
        #expect(bindings.filter { $0.keyCode == 43 }.allSatisfy { $0.action == .settings })
    }

    @Test func symbolicHotKeyMatchingMatchesKeyAndModifiersIncludingShiftSibling() {
        let cmdGrave = SessionKeys.Binding(action: .previous, keyCode: 50, shift: false, option: false)
        let cmdShiftGrave = SessionKeys.Binding(action: .previous, keyCode: 50, shift: true, option: false)
        let cmdOptionGrave = SessionKeys.Binding(action: .previous, keyCode: 50, shift: false, option: true)
        let cmdControlGrave = SessionKeys.Binding(action: .previous, keyCode: 50, shift: false, control: true)
        let cmdSection = SessionKeys.Binding(action: .previous, keyCode: 10, shift: false, option: false)

        let hkCmdMask = SessionKeys.cgsCommandMask
        #expect(SessionKeys.binding(cmdGrave, matchesSymbolicHotKey: 50, modifiers: hkCmdMask))
        #expect(SessionKeys.binding(cmdShiftGrave, matchesSymbolicHotKey: 50, modifiers: hkCmdMask))
        #expect(!SessionKeys.binding(cmdOptionGrave, matchesSymbolicHotKey: 50, modifiers: hkCmdMask))
        #expect(!SessionKeys.binding(cmdControlGrave, matchesSymbolicHotKey: 50, modifiers: hkCmdMask))
        #expect(!SessionKeys.binding(cmdSection, matchesSymbolicHotKey: 50, modifiers: hkCmdMask))

        // Shift-explicit symbolic hot key does not match an unshifted binding.
        let hkCmdShiftMask = SessionKeys.cgsCommandMask | SessionKeys.cgsShiftMask
        #expect(!SessionKeys.binding(cmdGrave, matchesSymbolicHotKey: 50, modifiers: hkCmdShiftMask))
        #expect(SessionKeys.binding(cmdShiftGrave, matchesSymbolicHotKey: 50, modifiers: hkCmdShiftMask))

        // Extra unknown/Fn modifier bits or missing Command never match.
        #expect(!SessionKeys.binding(cmdGrave, matchesSymbolicHotKey: 50, modifiers: hkCmdMask | (1 << 23)))
        #expect(!SessionKeys.binding(cmdGrave, matchesSymbolicHotKey: 50, modifiers: SessionKeys.cgsOptionMask))
    }

    @Test func settingsKeyResolvesOnLayoutAndRegistersWithEveryModifier() {
        #expect(SessionKeys.settingsCharacter == ",")
        #expect(SessionKeys.keyCode(for: SessionKeys.settingsCharacter, translate: layout([43: ",", 12: "q"])) == 43)
        #expect(SessionKeys.keyCode(for: SessionKeys.settingsCharacter, translate: layout([12: "q"])) == nil)

        let withSettings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4, settingsKeyCode: 43)
        #expect(modifiers(withSettings, .settings) == [[false, false], [true, false], [false, true], [true, true]])
        #expect(Set(withSettings.filter { $0.action == .settings }.map(\.keyCode)) == [43])

        let withoutSettings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4, settingsKeyCode: nil)
        #expect(!withoutSettings.contains { $0.action == .settings })
    }

    @Test func wClosesWithEveryModifierAndWinsOverASwallowedKey() {
        let bindings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4, closeKeyCode: 13, swallowKeyCodes: [13, 46])
        #expect(modifiers(bindings, .close) == [[false, false], [true, false], [false, true], [true, true]])
        #expect(bindings.filter { $0.keyCode == 13 }.allSatisfy { $0.action == .close })
        #expect(SessionKeys.swallowedCharacters == ["m"])
    }

    @Test func upDownAndTheLayoutsCloseAndMinimizeKeysAreSwallowedInIconsMode() {
        let bindings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4, layoutStyle: .icons,
                                            swallowKeyCodes: [13, 46])
        #expect(Set(bindings.filter { $0.action == .swallow }.map(\.keyCode)) == [126, 125, 13, 46])
        #expect(modifiers(bindings, .swallow).count == 4)
        #expect(!bindings.contains { $0.action == .up || $0.action == .down })
    }

    @Test func upAndDownNavigateInWindowsListModeAcrossAllModifiers() {
        let all: Set<[Bool]> = [[false, false], [true, false], [false, true], [true, true]]
        let bindings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4, layoutStyle: .list,
                                            swallowKeyCodes: [13, 46, 125, 126])
        #expect(Set(bindings.filter { $0.action == .up }.map(\.keyCode)) == [126])
        #expect(Set(bindings.filter { $0.action == .down }.map(\.keyCode)) == [125])
        #expect(modifiers(bindings, .up) == all)
        #expect(modifiers(bindings, .down) == all)
        #expect(Set(bindings.filter { $0.action == .swallow }.map(\.keyCode)) == [13, 46])
    }

    @Test func shouldSuspendWindowCycleAndAllowsSharedRegistrationHandleAlreadyDisabledHotKey() {
        let graveBindings = SessionKeys.backwardBindings(for: .default)
        let cmdGraveHotKey: (keyCode: UInt32, modifiers: UInt32) = (50, SessionKeys.cgsCommandMask)
        let otherHotKey: (keyCode: UInt32, modifiers: UInt32) = (10, SessionKeys.cgsCommandMask)

        #expect(!SessionKeys.shouldSuspendWindowCycle(backwardBindings: [], windowCycleHotKey: cmdGraveHotKey))
        #expect(SessionKeys.shouldSuspendWindowCycle(backwardBindings: graveBindings, windowCycleHotKey: cmdGraveHotKey))
        #expect(!SessionKeys.shouldSuspendWindowCycle(backwardBindings: graveBindings, windowCycleHotKey: otherHotKey))
        #expect(SessionKeys.shouldSuspendWindowCycle(backwardBindings: graveBindings, windowCycleHotKey: nil))

        let cmdGrave = SessionKeys.Binding(action: .previous, keyCode: 50, shift: false, option: false)
        let cmdShiftGrave = SessionKeys.Binding(action: .previous, keyCode: 50, shift: true, option: false)
        let cmdOptionShiftTab = SessionKeys.Binding(action: .previous, keyCode: 48, shift: true, option: true)
        let cmdQuit = SessionKeys.Binding(action: .quit, keyCode: 12, shift: false, option: false)

        // Matching HK 27 allows shared registration even when suspendedWindowCycle == false (already disabled).
        #expect(SessionKeys.allowsSharedRegistration(for: cmdGrave, windowCycleHotKey: cmdGraveHotKey,
                                                   suspendedWindowCycle: false))
        #expect(SessionKeys.allowsSharedRegistration(for: cmdShiftGrave, windowCycleHotKey: cmdGraveHotKey,
                                                   suspendedWindowCycle: false))
        #expect(SessionKeys.allowsSharedRegistration(for: cmdGrave, windowCycleHotKey: cmdGraveHotKey,
                                                   suspendedWindowCycle: true))

        // Non-matching HK 27 does not allow shared registration.
        #expect(!SessionKeys.allowsSharedRegistration(for: cmdGrave, windowCycleHotKey: otherHotKey,
                                                    suspendedWindowCycle: false))
        #expect(!SessionKeys.allowsSharedRegistration(for: cmdGrave, windowCycleHotKey: otherHotKey,
                                                    suspendedWindowCycle: true))

        // Unknown HK 27 falls back to suspendedWindowCycle.
        #expect(SessionKeys.allowsSharedRegistration(for: cmdGrave, windowCycleHotKey: nil,
                                                   suspendedWindowCycle: true))
        #expect(!SessionKeys.allowsSharedRegistration(for: cmdGrave, windowCycleHotKey: nil,
                                                    suspendedWindowCycle: false))

        // Tab and non-.previous actions never allow shared registration.
        #expect(!SessionKeys.allowsSharedRegistration(for: cmdOptionShiftTab, windowCycleHotKey: cmdGraveHotKey,
                                                    suspendedWindowCycle: true))
        #expect(!SessionKeys.allowsSharedRegistration(for: cmdQuit, windowCycleHotKey: cmdGraveHotKey,
                                                    suspendedWindowCycle: true))
    }

    @Test func recorderMayCaptureOnlyCommandShortcutsOrAnUnknownHotKey() {
        let command = SessionKeys.cgsCommandMask
        #expect(SessionKeys.recorderMayCapture(windowCycleHotKey: (50, command)))
        #expect(SessionKeys.recorderMayCapture(windowCycleHotKey: (50, command | SessionKeys.cgsShiftMask)))
        // ⌃F4: no ⌘, so never a backward shortcut.
        #expect(!SessionKeys.recorderMayCapture(windowCycleHotKey: (118, SessionKeys.cgsControlMask)))
        // A modifier the recorder can't produce.
        #expect(!SessionKeys.recorderMayCapture(windowCycleHotKey: (50, command | 1 << 23)))
        #expect(SessionKeys.recorderMayCapture(windowCycleHotKey: nil))
    }

    @Test func aRealActionWinsOverASwallowedKeyOnTheSameCode() {
        let bindings = SessionKeys.bindings(quitKeyCode: 12, hideKeyCode: 4, swallowKeyCodes: [12])
        #expect(!bindings.contains { $0.action == .swallow && $0.keyCode == 12 })
        #expect(bindings.filter { $0.keyCode == 12 }.allSatisfy { $0.action == .quit })
    }

    @Test func quitAndHideUseTheResolvedKeyCodes() {
        let bindings = SessionKeys.bindings(quitKeyCode: 0, hideKeyCode: 4)
        #expect(Set(bindings.filter { $0.action == .quit }.map(\.keyCode)) == [0])
        #expect(Set(bindings.filter { $0.action == .hide }.map(\.keyCode)) == [4])
    }

    @Test func unresolvedKeysAreLeftOutRatherThanGuessed() {
        let bindings = SessionKeys.bindings(quitKeyCode: nil, hideKeyCode: nil)
        #expect(!bindings.contains { $0.action == .quit || $0.action == .hide })
    }

    @Test func fixedKeysKeepTheirVirtualKeyCodes() {
        let bindings = SessionKeys.bindings(quitKeyCode: nil, hideKeyCode: nil)
        #expect(Set(bindings.filter { $0.action == .left }.map(\.keyCode)) == [123])
        #expect(Set(bindings.filter { $0.action == .right }.map(\.keyCode)) == [124])
        #expect(Set(bindings.filter { $0.action == .escape }.map(\.keyCode)) == [53])
    }

    @Test func findsTheKeyThatTypesTheCharacterOnTheLayout() {
        let us = layout([0: "a", 4: "h", 12: "q"])
        let azerty = layout([0: "q", 4: "h", 12: "a"])
        #expect(SessionKeys.keyCode(for: "q", translate: us) == 12)
        #expect(SessionKeys.keyCode(for: "q", translate: azerty) == 0)
        #expect(SessionKeys.keyCode(for: "h", translate: azerty) == 4)
    }

    @Test func ignoresCaseAndPicksTheLowestCode() {
        #expect(SessionKeys.keyCode(for: "q", translate: layout([40: "q", 7: "Q"])) == 7)
    }

    @Test func missingCharacterResolvesToNil() {
        #expect(SessionKeys.keyCode(for: "q", translate: layout([0: "ф", 12: "й"])) == nil)
        #expect(SessionKeys.keyCode(for: "q", translate: { _ in nil }) == nil)
    }

    @Test func disabledBackwardShortcutProducesNoBackwardBindingsAndNeverSuspendsWindowCycle() {
        #expect(SessionKeys.backwardBindings(for: .disabled).isEmpty)
        let cmdGraveHotKey: (keyCode: UInt32, modifiers: UInt32) = (50, SessionKeys.cgsCommandMask)
        #expect(!SessionKeys.shouldSuspendWindowCycle(backwardBindings: [], windowCycleHotKey: cmdGraveHotKey))
        #expect(!SessionKeys.shouldSuspendWindowCycle(backwardBindings: [], windowCycleHotKey: nil))
    }

    @Test func backwardShortcutDeduplicatesAgainstTabWithOptionBindings() {
        let bindings = SessionKeys.bindings(quitKeyCode: nil, hideKeyCode: nil,
                                            backwardShortcut: .key(.init(keyCode: SessionKeys.tabKeyCode)))
        let tabWithOptionForward = bindings.filter { $0.keyCode == SessionKeys.tabKeyCode && !$0.shift && $0.option }
        let tabWithOptionBackward = bindings.filter { $0.keyCode == SessionKeys.tabKeyCode && $0.shift && $0.option }
        #expect(tabWithOptionForward == [SessionKeys.Binding(action: .next, keyCode: SessionKeys.tabKeyCode,
                                                             shift: false, option: true)])
        #expect(tabWithOptionBackward == [SessionKeys.Binding(action: .previous, keyCode: SessionKeys.tabKeyCode,
                                                              shift: true, option: true)])
    }
}

@Suite struct SessionKeyRouterTests {
    @Test func pressWhenInactiveOpensOnTabAndIgnoresAllSessionActions() {
        #expect(SessionKeyRouter.press(.next, isSessionActive: false) == .open(backward: false))
        #expect(SessionKeyRouter.press(.previous, isSessionActive: false) == .open(backward: true))
        for action in SessionKeys.Action.allCases {
            #expect(SessionKeyRouter.press(.session(action), isSessionActive: false) == .ignore)
        }
    }

    @Test func pressWhenActiveRoutesEveryAction() {
        let expected: [(SessionKeyRouter.Key, SessionKeyRouter.PressEffect)] = [
            (.next, .send(.tabDown(backward: false))),
            (.previous, .send(.tabDown(backward: true))),
            (.session(.next), .send(.tabDown(backward: false))),
            (.session(.previous), .send(.tabDown(backward: true))),
            (.session(.left), .send(.arrowDown(by: -1))),
            (.session(.up), .send(.arrowDown(by: -1))),
            (.session(.right), .send(.arrowDown(by: 1))),
            (.session(.down), .send(.arrowDown(by: 1))),
            (.session(.escape), .send(.cancel)),
            (.session(.quit), .send(.quitSelected)),
            (.session(.hide), .send(.hideSelected)),
            (.session(.close), .send(.closeSelected)),
            (.session(.settings), .cancelAndOpenSettings),
            (.session(.swallow), .ignore),
        ]
        for (key, effect) in expected {
            #expect(SessionKeyRouter.press(key, isSessionActive: true) == effect, "key: \(key)")
        }
        // Verify every SessionKeys.Action case is covered above.
        let coveredActions = Set(expected.compactMap { pair -> SessionKeys.Action? in
            if case let .session(action) = pair.0 { return action }
            return nil
        })
        #expect(coveredActions == Set(SessionKeys.Action.allCases))
    }

    @Test func settingsOnlyCancelsAndOpensWhenSessionIsActive() {
        #expect(SessionKeyRouter.press(.session(.settings), isSessionActive: true) == .cancelAndOpenSettings)
        #expect(SessionKeyRouter.press(.session(.settings), isSessionActive: false) == .ignore)
    }

    @Test func releaseRoutesStepKeysToTabUpAndIgnoresOthers() {
        let stopsRepeat: [SessionKeyRouter.Key] = [
            .next, .previous,
            .session(.next), .session(.previous),
            .session(.left), .session(.right), .session(.up), .session(.down),
        ]
        for key in stopsRepeat {
            #expect(SessionKeyRouter.release(key) == .tabUp, "key: \(key)")
        }
        let ignored: [SessionKeyRouter.Key] = [
            .session(.escape), .session(.quit), .session(.hide),
            .session(.close), .session(.settings), .session(.swallow),
        ]
        for key in ignored {
            #expect(SessionKeyRouter.release(key) == nil, "key: \(key)")
        }
    }
}
