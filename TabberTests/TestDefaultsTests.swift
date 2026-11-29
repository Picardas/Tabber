import Foundation
import Testing

@Suite struct TestDefaultsTests {
    @Test func aSuiteIsStoredInItsOwnTemporaryFolderAndNotInPreferences() {
        let suite = TestDefaults()
        defer { suite.remove() }
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path
        #expect(suite.folder.standardizedFileURL.path.hasPrefix(temporary))
        #expect(suite.name == suite.folder.appending(path: "defaults").path)
        #expect(!suite.name.contains("/Library/Preferences/"))
    }

    @Test(.disabled(if: TestDefaults.keepsSuites, "KEEP_TEST_DEFAULTS keeps suites"))
    func removingASuiteDeletesItsFolderAndItsValues() {
        let suite = TestDefaults()
        suite.defaults.set(true, forKey: "flag")
        #expect(suite.defaults.bool(forKey: "flag"))
        suite.remove()
        #expect(!FileManager.default.fileExists(atPath: suite.folder.path))
        #expect(suite.defaults.object(forKey: "flag") == nil)
    }
}
