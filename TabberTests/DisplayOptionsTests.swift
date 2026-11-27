import Testing
@testable import Tabber

@Suite struct DisplayOptionsTests {
    @Test func thereAreEightCombinationsAndEachHasAMaterial() {
        #expect(DisplayOptions.all.count == 8 && Set(DisplayOptions.all.map(\.description)).count == 8)
        for options in DisplayOptions.all {
            for isDark in [false, true] {
                #expect(SwitcherMaterial.forAppearance(isDark: isDark, options: options).isDark == isDark)
            }
        }
    }

    @Test func anyChangeIsADifferentPanelAndTheSameIsNot() {
        let base = DisplayOptions()
        #expect(base == DisplayOptions())
        #expect(base != DisplayOptions(increaseContrast: true))
        #expect(base != DisplayOptions(reduceTransparency: true))
        #expect(base != DisplayOptions(showBorders: true))
    }
}
