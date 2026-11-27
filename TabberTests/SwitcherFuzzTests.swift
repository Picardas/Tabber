import CoreGraphics
import Foundation
import Testing
@testable import Tabber

@Suite struct SwitcherFuzzTests {
    @Test(arguments: 0..<200)
    func invariantsHoldForRandomSequences(seed: Int) {
        var random = Generator(state: UInt64(seed) &+ 1)
        let timing = SwitcherState.Timing(showDelay: 0.12, repeatDelay: 0.3, repeatInterval: 0.05)
        var state = SwitcherState(timing: timing)
        var now = 0.0
        var sessions = 0
        for _ in 0..<400 {
            now += Double(random.next(random.next(20) == 0 ? 8000 : 60)) / 1000
            let before = state.items
            let selectionBefore = state.selection
            let wasActive = state.isActive
            let event: SwitcherState.Event = switch random.next(14) {
            case 0: .open(items: (0..<random.next(5)).map { index -> SwitcherItemID in
                              // Per app, or per window (two windows to an app).
                              random.next(2) == 0 ? .app(pid_t(index + 1)) : .window(pid_t(index / 2 + 1), CGWindowID(index + 1))
                          },
                          frontmost: random.next(2) == 0 ? 1 : nil, backward: random.next(2) == 0)
            case 1: .tabDown(backward: random.next(2) == 0)
            case 2: .tabUp
            case 3: random.next(2) == 0 ? .move(by: random.next(5) - 2) : .arrowDown(by: random.next(2) == 0 ? -1 : 1)
            case 4, 5, 6: .tick(commandDown: random.next(8) != 0)
            case 7: random.next(2) == 0 ? .hover(random.next(6) - 1)
                : .scroll(steps: random.next(9) - 4, firstWraps: random.next(2) == 0)
            case 8: .click(random.next(6) - 1)
            case 9: random.next(2) == 0 ? .quitSelected : .hideSelected
            case 10: .appTerminated(pid_t(random.next(6)))
            case 11: .closeSelected
            case 12: .windowClosed(CGWindowID(random.next(8)))
            default: .cancel
            }
            let effects = state.handle(event, at: now)
            for effect in effects {
                switch effect {
                case .begin: sessions += 1
                case .end: sessions -= 1
                case let .activate(item):
                    #expect(before.contains(item), "\(event) switched to \(item), not in \(before)")
                case let .close(item):
                    #expect(before.contains(item) && item.windowID != nil, "\(event) closed \(item), not a listed window")
                case let .quit(pid), let .hide(pid):
                    #expect(before.contains { $0.pid == pid }, "\(event) acted on \(pid), not in \(before)")
                case let .show(items, selection), let .reload(items, selection):
                    #expect(items.indices.contains(selection))
                    #expect(state.phase == .shown)
                case let .select(index):
                    #expect(state.phase == .shown && state.items.indices.contains(index))
                    // Holding ⇥ steps by one and stops at the ends; it never wraps round.
                    if case .tick = event { #expect(abs(index - selectionBefore) == 1, "\(event) wrapped") }
                }
            }
            #expect(sessions == (state.isActive ? 1 : 0), "begin and end unbalanced after \(event)")
            if state.isActive {
                #expect(state.items.indices.contains(state.selection))
            } else {
                #expect(state.items.isEmpty)
            }
            if effects.contains(.end) { #expect(effects.last == .end) }
            if case .open = event, wasActive { #expect(effects.isEmpty) }
            // No idle timeout: a tick with ⌘ held never ends a session, however long since any input.
            if case .tick(true) = event { #expect(!effects.contains(.end), "a held ⌘ ended the session") }
        }
    }
}
