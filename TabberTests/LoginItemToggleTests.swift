import Testing
@testable import Tabber

@Suite struct LoginItemToggleTests {
    @Test func aPendingRegistrationShowsAsOn() {
        #expect(LoginItemToggle.isOn(.enabled))
        #expect(LoginItemToggle.isOn(.requiresApproval))
        #expect(!LoginItemToggle.isOn(.notRegistered))
        #expect(!LoginItemToggle.isOn(.notFound))
    }

    @Test func outsideApplicationsItCanOnlyBeTurnedOff() {
        #expect(LoginItemToggle.isEnabled(.notRegistered, inApplicationsFolder: true))
        #expect(!LoginItemToggle.isEnabled(.notRegistered, inApplicationsFolder: false))
        #expect(LoginItemToggle.isEnabled(.enabled, inApplicationsFolder: false))
        #expect(LoginItemToggle.isEnabled(.requiresApproval, inApplicationsFolder: false))
        #expect(LoginItemToggle.action(turningOn: true, inApplicationsFolder: true) == .register)
        #expect(LoginItemToggle.action(turningOn: true, inApplicationsFolder: false) == .refuse)
        #expect(LoginItemToggle.action(turningOn: false, inApplicationsFolder: false) == .unregister)
        #expect(LoginItemToggle.action(turningOn: false, inApplicationsFolder: true) == .unregister)
    }

    @Test func theApplicationsFoldersAreTheSystemsAndTheAccountsOwn() {
        let home = "/Users/someone"
        #expect(LoginItemToggle.isInApplicationsFolder(path: "/Applications/Tabber.app", home: home))
        #expect(LoginItemToggle.isInApplicationsFolder(path: "/Users/someone/Applications/Tabber.app", home: home))
        #expect(LoginItemToggle.isInApplicationsFolder(path: "/Users/someone/Applications/Tabber.app", home: home + "/"))
        #expect(!LoginItemToggle.isInApplicationsFolder(path: "/Users/someone/Downloads/Tabber.app", home: home))
        #expect(!LoginItemToggle.isInApplicationsFolder(path: "/Users/someone/Applications/Tabber.app", home: nil))
        // A folder whose name only starts the same isn't one.
        #expect(!LoginItemToggle.isInApplicationsFolder(path: "/Applications Old/Tabber.app", home: home))
    }
}
