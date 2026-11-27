import Foundation
import Testing
@testable import Tabber

@Suite struct LiquidGlassTests {
    @Test func readsTheStoredAmount() {
        #expect(LiquidGlass(stored: NSNumber(value: 1)) == .amount(1))
        #expect(LiquidGlass(stored: NSNumber(value: 0)) == .amount(0))
        #expect(LiquidGlass(stored: NSNumber(value: 0.3333333)) == .amount(0.33))
        #expect(LiquidGlass(stored: "0.5") == .amount(0.5))
        #expect(LiquidGlass(stored: NSNumber(value: true)) == .amount(1))
    }

    @Test func clampsAndIgnoresNonsense() {
        #expect(LiquidGlass(stored: NSNumber(value: 7)) == .amount(1))
        #expect(LiquidGlass(stored: NSNumber(value: -2)) == .amount(0))
        #expect(LiquidGlass(stored: NSNumber(value: Double.nan)) == .systemDefault)
        #expect(LiquidGlass(stored: "clear") == .systemDefault)
        #expect(LiquidGlass(stored: nil) == .systemDefault)
        #expect(LiquidGlass(stored: [1]) == .systemDefault)
    }

    @Test func aChangeRebuildsThePanel() {
        var options = DisplayOptions()
        options.liquidGlass = .amount(0)
        #expect(options != DisplayOptions())
        #expect(DisplayOptions().liquidGlass == .amount(1))
    }
}
