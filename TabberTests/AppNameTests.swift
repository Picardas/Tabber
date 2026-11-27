import Testing
@testable import Tabber

/// The name the native switcher shows: Finder's name for the bundle first.
@Suite struct AppNameTests {
    @Test func finderNameComesFirstWithoutTheExtension() {
        #expect(AppName.resolve(displayName: "Long20.app", localizedName: "Twenty Character App", fileName: "Long20.app")
            == "Long20")
        #expect(AppName.resolve(displayName: "Digital Colour Meter", localizedName: "Digital Color Meter",
                                fileName: "Digital Color Meter.app") == "Digital Colour Meter")
    }

    @Test func theAppsOwnNameIsNextThenTheFileName() {
        #expect(AppName.resolve(displayName: nil, localizedName: "Chess", fileName: "Chess.app") == "Chess")
        #expect(AppName.resolve(displayName: nil, localizedName: nil, fileName: "Chess.APP") == "Chess")
    }

    @Test func aNameThatCleansToNothingFallsThrough() {
        #expect(AppName.resolve(displayName: "\u{202E}\u{200B} ", localizedName: "  ", fileName: "Real.app") == "Real")
        #expect(AppName.resolve(displayName: nil, localizedName: nil, fileName: nil).isEmpty)
    }

    @Test func onlyATrailingAppExtensionIsDropped() {
        #expect(AppName.withoutExtension("Apps.application") == "Apps.application")
        #expect(AppName.withoutExtension("My.app.app") == "My.app")
    }
}
