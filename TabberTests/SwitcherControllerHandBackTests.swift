import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import Tabber

/// A `SwitcherController` on fakes only: Carbon hot keys, TabberGuard, the system switcher's hot keys,
/// the workspace and the retry timer, so giving ⌘⇥ back can be driven step by step.
@MainActor private final class HandBackRig {
    /// Each restore's result, in order; once they run out, the restore works.
    var restores: [NativeSwitcherRestore] = []
    var restoreCalls = 0
    var guardStarts = 0
    var guardStops: [Bool?] = []
    var guardReady = false
    var restartReady = false
    var lossesUsedUp = false
    /// Hot keys 1 (⌘⇥) and 2 (⌘⇧⇥) of the system switcher, as read.
    var systemSwitcherIsOn: Bool? = false
    var systemBackwardIsOn: Bool? = false
    /// Which shortcut each read was for: true for ⌘⇧⇥.
    var systemReads: [Bool] = []
    var lostHandler: (() -> Void)?
    /// Scheduled retries, by delay; `fireRetry` runs the latest.
    var scheduled: [Double] = []
    var pendingRetry: (@MainActor () -> Void)?
    var cancels = 0
    var gaveBack: [GuardLossPolicy.AfterGiveBack] = []
    var lost: [ShortcutStatus] = []
    let suiteName = "TabberTests.HandBack.\(UUID().uuidString)"
    let hotKeys: HotKeys
    private(set) var controller: SwitcherController!

    init() {
        hotKeys = HotKeys(store: MemoryStore(), hooks: HotKeys.Hooks(
            installEventHandler: { _ in },
            registerEventHotKey: { _, _, id, _ in (noErr, OpaquePointer(bitPattern: Int(id.id) + 100)!) },
            unregisterEventHotKey: { _ in },
            windowCycleHotKey: { nil },
            suspendWindowCycleHotKey: { _, _ in false },
            restoreWindowCycleHotKey: { _ in },
            layoutTranslators: { [] }))
        var dependencies = SwitcherController.Dependencies()
        dependencies.defaults = UserDefaults(suiteName: suiteName)!
        dependencies.hotKeys = hotKeys
        dependencies.workspaceCenter = NotificationCenter()
        dependencies.defaultCenter = NotificationCenter()
        dependencies.lockCenter = NotificationCenter()
        dependencies.sessionDictionary = { nil }
        dependencies.readWorkspace = { .init(apps: [], frontmost: nil) }
        dependencies.readWindowList = { _ in ([], [:]) }
        dependencies.setWindowCycleGuard = { _, _ in }
        dependencies.performReadAhead = false
        dependencies.guardIsReady = { [unowned self] in guardReady }
        dependencies.guardLossesUsedUp = { [unowned self] in lossesUsedUp }
        dependencies.guardStart = { [unowned self] completion in
            guardStarts += 1
            guardReady = true
            completion(true)
        }
        dependencies.guardRestartAfterLoss = { [unowned self] completion in
            guardReady = restartReady
            completion(restartReady)
        }
        dependencies.guardStop = { [unowned self] restored in
            guardStops.append(restored)
            guardReady = false
        }
        dependencies.guardSetOnLost = { [unowned self] handler in lostHandler = handler }
        dependencies.disableNativeSwitcher = { true }
        dependencies.reassertNativeSwitcher = { true }
        dependencies.restoreNativeSwitcher = { [unowned self] in
            restoreCalls += 1
            return restores.isEmpty ? NativeSwitcherRestore(shortcutBack: true, windowCycleBack: true)
                : restores.removeFirst()
        }
        dependencies.systemSwitcherIsOn = { [unowned self] backward in
            systemReads.append(backward)
            return backward ? systemBackwardIsOn : systemSwitcherIsOn
        }
        dependencies.scheduleHandBackRetry = { [unowned self] delay, retry in
            scheduled.append(delay)
            pendingRetry = retry
            return { [unowned self] in cancels += 1 }
        }
        controller = SwitcherController(dependencies: dependencies)
        controller.onGaveBack = { [unowned self] in gaveBack.append($0) }
        controller.onShortcutLost = { [unowned self] in lost.append($0) }
    }

    var status: ShortcutStatus { controller.shortcut.status }
    var holdsHotKey: Bool { hotKeys.hasSwitcherRegistration }

    func takeShortcut() {
        controller.start()
        #expect(status == .owned)
        #expect(holdsHotKey)
    }

    /// The running TabberGuard ends, and its restart isn't ready: ⌘⇥ is given back.
    func loseTheGuard() {
        guardReady = false
        lostHandler?()
    }

    func fireRetry() {
        let retry = pendingRetry
        pendingRetry = nil
        retry?()
    }

    func finish() {
        controller.tearDown()
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }
}

@MainActor @Suite(.serialized) struct SwitcherControllerHandBackTests {
    private let stuck = NativeSwitcherRestore(shortcutBack: false, windowCycleBack: true)

    @Test func aGiveBackThatWorksLetsGoAtOnce() {
        let rig = HandBackRig()
        defer { rig.finish() }
        rig.takeShortcut()
        rig.lossesUsedUp = true
        rig.loseTheGuard()
        #expect(!rig.holdsHotKey)
        #expect(rig.status == .unprotected)
        #expect(rig.gaveBack == [.tellUser])
        #expect(rig.guardStops == [true])
        #expect(rig.scheduled.isEmpty)
    }

    @Test func aGiveBackWhoseRestoreFailsKeepsTheHotKeyAndSaysSo() {
        let rig = HandBackRig()
        defer { rig.finish() }
        rig.takeShortcut()
        rig.restores = [stuck]
        rig.loseTheGuard()
        // ⌘⇥ is still answered: by Tabber, as the system switcher wouldn't turn back on.
        #expect(rig.holdsHotKey)
        #expect(rig.status == .restoreFailed)
        #expect(rig.lost == [.restoreFailed])
        #expect(rig.gaveBack.isEmpty)
        #expect(rig.guardStops == [false])
        #expect(rig.scheduled == [1])
    }

    @Test func aScheduledRetryThatWorksLetsGoAndReportsTheGiveBack() {
        let rig = HandBackRig()
        defer { rig.finish() }
        rig.takeShortcut()
        rig.lossesUsedUp = true
        rig.restores = [stuck, stuck]
        rig.loseTheGuard()
        rig.fireRetry()
        // Still failing: kept, with no second message.
        #expect(rig.holdsHotKey)
        #expect(rig.lost == [.restoreFailed])
        #expect(rig.scheduled == [1, 2])
        rig.fireRetry()
        #expect(!rig.holdsHotKey)
        #expect(rig.status == .unprotected)
        #expect(rig.gaveBack == [.tellUser])
        #expect(rig.restoreCalls == 3)
    }

    @Test func aPauseWhoseRestoreFailsKeepsTheHotKeyThenEndsPaused() {
        let rig = HandBackRig()
        defer { rig.finish() }
        rig.takeShortcut()
        rig.restores = [stuck]
        rig.controller.pause()
        // The ready guard is left to restore on EOF, as a second try.
        #expect(rig.guardStops == [false])
        #expect(rig.holdsHotKey)
        #expect(rig.status == .restoreFailed)
        #expect(rig.lost == [.restoreFailed])
        rig.fireRetry()
        #expect(!rig.holdsHotKey)
        #expect(rig.status == .switchedOff)
        #expect(rig.gaveBack.isEmpty)
    }

    @Test func pausingDuringAPendingGiveBackEndsPausedWithoutAGiveBackReport() {
        let rig = HandBackRig()
        defer { rig.finish() }
        rig.takeShortcut()
        rig.restores = [stuck, stuck]
        rig.loseTheGuard()
        rig.controller.pause()
        #expect(rig.status == .restoreFailed)
        #expect(rig.lost == [.restoreFailed])
        rig.fireRetry()
        #expect(rig.status == .switchedOff)
        #expect(!rig.holdsHotKey)
        #expect(rig.gaveBack.isEmpty)
    }

    @Test func tryAgainRetriesTheHandBackNow() {
        let rig = HandBackRig()
        defer { rig.finish() }
        rig.takeShortcut()
        rig.restores = [stuck, stuck, stuck]
        rig.loseTheGuard()
        rig.fireRetry()
        #expect(rig.scheduled == [1, 2])
        rig.controller.retryHandBack()
        // The scheduled retry gives way, and the schedule starts over.
        #expect(rig.cancels >= 1)
        #expect(rig.restoreCalls == 3)
        #expect(rig.scheduled == [1, 2, 1])
        rig.controller.retryHandBack()
        #expect(rig.status == .unprotected)
        #expect(!rig.holdsHotKey)
    }

    @Test func aStartDuringAPendingHandBackDoesntStartTheGuard() {
        let rig = HandBackRig()
        defer { rig.finish() }
        rig.takeShortcut()
        rig.restores = [stuck, stuck]
        rig.loseTheGuard()
        var answers: [ShortcutStatus] = []
        rig.controller.start { answers.append($0) }
        #expect(rig.guardStarts == 1)
        #expect(answers == [.restoreFailed])
        #expect(rig.holdsHotKey)
        #expect(rig.restoreCalls == 2)
    }

    @Test func aPressWhileHandingBackIsLeftToTheSystemSwitcherWhenItsOn() {
        let rig = HandBackRig()
        defer { rig.finish() }
        rig.takeShortcut()
        rig.restores = [stuck]
        rig.loseTheGuard()
        rig.systemSwitcherIsOn = true
        rig.hotKeys.onPress?(.next)
        #expect(!rig.controller.isSessionActive)
        #expect(rig.systemReads == [false])
    }

    /// A half-done restore: ⌘⇥ (hot key 1) back on, ⌘⇧⇥ (hot key 2) still off. Each press is decided
    /// by its own hot key, so ⌘⇧⇥ isn't left to a system switcher that won't answer it.
    @Test func aBackwardPressIsDecidedByTheSystemsBackwardHotKey() {
        let rig = HandBackRig()
        defer { rig.finish() }
        rig.takeShortcut()
        rig.restores = [stuck]
        rig.loseTheGuard()
        rig.systemSwitcherIsOn = true
        rig.systemBackwardIsOn = true
        rig.hotKeys.onPress?(.previous)
        #expect(rig.systemReads == [true])
        #expect(!rig.controller.isSessionActive)
    }
}
