import Foundation
import Testing
@testable import Tabber

@Suite struct StageManagerStateTests {
    @Test func defaultsSuiteAndKeyMatchWindowManager() {
        #expect(StageManagerState.defaultsSuite == "com.apple.WindowManager")
        #expect(StageManagerState.globallyEnabledKey == "GloballyEnabled")
    }

    @Test func resolvesBooleansAndMissingKeyWhenSuiteIsReadable() {
        #expect(StageManagerState.resolve(suiteReadable: true, globallyEnabled: true) == .on)
        #expect(StageManagerState.resolve(suiteReadable: true, globallyEnabled: false) == .off)
        #expect(StageManagerState.resolve(suiteReadable: true, globallyEnabled: NSNumber(value: true)) == .on)
        #expect(StageManagerState.resolve(suiteReadable: true, globallyEnabled: NSNumber(value: false)) == .off)
        #expect(StageManagerState.resolve(suiteReadable: true, globallyEnabled: nil) == .off)
    }

    @Test func unreadableSuiteOrUnexpectedValueIsUnknown() {
        #expect(StageManagerState.resolve(suiteReadable: false, globallyEnabled: nil) == .unknown)
        #expect(StageManagerState.resolve(suiteReadable: false, globallyEnabled: false) == .unknown)
        #expect(StageManagerState.resolve(suiteReadable: true, globallyEnabled: "true") == .unknown)
        #expect(StageManagerState.resolve(suiteReadable: true, globallyEnabled: 42) == .unknown)
    }

    @Test func tagsMayDropOnlyWhenStageManagerIsOff() {
        #expect(StageManagerState.off.allowsTagDrops)
        #expect(!StageManagerState.on.allowsTagDrops)
        #expect(!StageManagerState.unknown.allowsTagDrops)
    }

    @Test func resolvesAppValueAndDomainFallbacks() {
        #expect(StageManagerState.resolve(appValue: true, persistentDomain: nil, hasKeyList: false) == .on)
        #expect(StageManagerState.resolve(appValue: false, persistentDomain: nil, hasKeyList: false) == .off)
        #expect(StageManagerState.resolve(appValue: "bad", persistentDomain: nil, hasKeyList: false) == .unknown)

        // Missing or unreadable domain yields .unknown.
        #expect(StageManagerState.resolve(appValue: nil, persistentDomain: nil, hasKeyList: false) == .unknown)

        // Readable domain with key unset yields .off.
        #expect(StageManagerState.resolve(appValue: nil, persistentDomain: [:], hasKeyList: false) == .off)
        #expect(StageManagerState.resolve(appValue: nil, persistentDomain: nil, hasKeyList: true) == .off)

        // Fallback domain value is resolved when appValue was nil.
        #expect(StageManagerState.resolve(appValue: nil, persistentDomain: [StageManagerState.globallyEnabledKey: true],
                                          hasKeyList: false) == .on)
        #expect(StageManagerState.resolve(appValue: nil, persistentDomain: [StageManagerState.globallyEnabledKey: false],
                                          hasKeyList: false) == .off)
    }
}
