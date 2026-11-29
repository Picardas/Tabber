import Darwin
import Foundation
import Testing
@testable import Tabber

private func helperURL(named name: String) -> URL? {
    let inApp = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)", isDirectory: false)
    if FileManager.default.isExecutableFile(atPath: inApp.path) {
        return inApp
    }
    if let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false),
       FileManager.default.isExecutableFile(atPath: sibling.path) {
        return sibling
    }
    return nil
}

private func fileSize(at url: URL) throws -> Int {
    let values = try url.resourceValues(forKeys: [.fileSizeKey])
    return values.fileSize ?? 0
}

private func readAllBytes(fd: Int32) -> [UInt8] {
    var result: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 64)
    while true {
        let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if count == -1, errno == EINTR { continue }
        guard count > 0 else { break }
        result.append(contentsOf: buffer[..<count])
    }
    return result
}

private func writeAllBytes(_ bytes: [UInt8], to fd: Int32) -> Bool {
    bytes.withUnsafeBytes { buffer in
        var offset = 0
        while offset < buffer.count {
            let count = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
            if count == -1, errno == EINTR { continue }
            guard count > 0 else { return false }
            offset += count
        }
        return true
    }
}

private func reap(_ process: HelperRun.ChildProcess) -> HelperRun.ExitStatus? {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(5)
    while clock.now < deadline {
        if let status = process.reapNow() { return status }
        usleep(2_000)
    }
    return nil
}

@Suite struct BundleSecurityAndHelpersTests {
    @Test func thisCopyVerifiesItselfAsARivalAndAMissingPidIsUnreadable() throws {
        let own = try #require(RivalSignature.ownIdentity())
        let bundleID = try #require(Bundle.main.bundleIdentifier)
        #expect(own.isValid)
        #expect(RivalSignature.check(pid: getpid(), bundleID: bundleID, own: own) == .verified)
        #expect(RivalSignature.check(pid: -1, bundleID: bundleID, own: own) == .unreadable)
        #expect(RivalSignature.check(pid: getpid(), bundleID: bundleID, own: nil) == .unreadable)

        // The other build's bundle ID: a team requirement names the identifier, an ad-hoc one only the CDHash.
        let otherBuild = bundleID == TabberIdentity.debugBundleID ? TabberIdentity.releaseBundleID : TabberIdentity.debugBundleID
        #expect(RivalSignature.check(pid: getpid(), bundleID: otherBuild, own: own) == (own.isAdHoc ? .verified : .mismatched))
    }

    @Test func bundledHelperExecutablesArePresentAndNonEmpty() throws {
        let isAppBundle = Bundle.main.bundleURL.pathExtension == "app"
        let helperNames = ["TabberGuard", "TabberCalendarIcon", "Tabber Settings"]

        for name in helperNames {
            if let url = helperURL(named: name) {
                #expect(FileManager.default.isExecutableFile(atPath: url.path), "Not executable: \(url.path)")
                #expect(try fileSize(at: url) > 0, "Empty helper binary: \(url.path)")
            } else if isAppBundle {
                Issue.record("Missing bundled helper '\(name)' in \(Bundle.main.bundleURL.path)")
            }
        }
    }

    @Test func calendarIconHelperValidatesUsageAndProducesProtocolOutputSafely() throws {
        guard let calendarURL = helperURL(named: "TabberCalendarIcon") else {
            #expect(Bundle.main.bundleURL.pathExtension != "app")
            return
        }

        // Missing arguments -> EX_USAGE (64).
        let usageOutcome = HelperRun.run(path: calendarURL.path, arguments: [], timeout: .seconds(5), limit: 1024)
        #expect(usageOutcome == .failed(status: 64))

        // Valid arguments -> either valid TCIF frames or EX_UNAVAILABLE (69) if host gate disables it.
        let sizes = [16, 32]
        let args = CalendarIconProtocol.arguments(secondsSince1970: 1_700_000_000, sizes: sizes)
        let outcome = HelperRun.run(
            path: calendarURL.path,
            arguments: args,
            timeout: CalendarIconProtocol.timeout,
            limit: CalendarIconProtocol.maxBytes
        )
        switch outcome {
        case let .succeeded(bytes):
            let frames = try #require(CalendarIconProtocol.decode(bytes, sizes: sizes))
            #expect(frames.count == 2)
            #expect(frames[0].width == 16 && frames[0].height == 16)
            #expect(frames[1].width == 32 && frames[1].height == 32)
        case .failed(status: 69):
            break
        default:
            Issue.record("Unexpected TabberCalendarIcon outcome: \(outcome)")
        }
    }

    #if DEBUG
    @Test func tabberGuardDryRunReportsDisarmedArmedAndCleanQuitWithoutMutatingHotKeys() throws {
        guard let guardURL = helperURL(named: "TabberGuard") else {
            #expect(Bundle.main.bundleURL.pathExtension != "app")
            return
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TabberGuardDryRun.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func runDryGuard(
            lockName: String,
            commands: [UInt8],
            verifyLockWhileRunning: Bool = false
        ) throws -> (bytes: [UInt8], status: HelperRun.ExitStatus?) {
            let lockURL = tempDir.appendingPathComponent(lockName)
            var env = HelperRun.environment
            env["TABBER_GUARD_DRY_RUN"] = "1"
            env["TABBER_GUARD_TEST_LOCK"] = lockURL.path

            let spawned = HelperRun.spawnPiped(path: guardURL.path, arguments: [], environment: env)
            guard case let .started(child) = spawned else {
                Issue.record("Failed to spawn TabberGuard dry-run: \(spawned)")
                return ([], nil)
            }
            let process = HelperRun.ChildProcess(pid: child.pid)
            var writeOpen = true
            var readOpen = true
            var reaped = false
            defer {
                if writeOpen { close(child.writeFD) }
                if readOpen { close(child.readFD) }
                if !reaped {
                    _ = process.kill(SIGKILL)
                    _ = reap(process)
                }
            }

            #expect(ShortcutGuardProtocol.readReady(fd: child.readFD, timeout: .seconds(5)))
            if verifyLockWhileRunning {
                #expect(GuardLock(path: lockURL.path).waitForRelease(timeout: .milliseconds(50)) == .timedOut)
            }

            if !commands.isEmpty {
                #expect(writeAllBytes(commands, to: child.writeFD))
            }
            close(child.writeFD)
            writeOpen = false

            let trailing = readAllBytes(fd: child.readFD)
            close(child.readFD)
            readOpen = false

            let status = reap(process)
            reaped = true
            return (trailing, status)
        }

        // 1. Disarmed EOF -> 'D' (only HK 1/2 would restore).
        let disarmed = try runDryGuard(lockName: "disarmed.lock", commands: [], verifyLockWhileRunning: true)
        #expect(disarmed.bytes == [UInt8(ascii: "D")])
        #expect(disarmed.status == .exited(0))

        // 2. Armed EOF -> 'A' (HK 1/2 + HK 27 would restore).
        let armed = try runDryGuard(
            lockName: "armed.lock",
            commands: [ShortcutGuardProtocol.armWindowCycle]
        )
        #expect(armed.bytes == [UInt8(ascii: "A")])
        #expect(armed.status == .exited(0))

        // 3. Armed -> Disarmed -> Clean Quit -> no dry-run restore byte written.
        let clean = try runDryGuard(
            lockName: "clean.lock",
            commands: [
                ShortcutGuardProtocol.armWindowCycle,
                ShortcutGuardProtocol.disarmWindowCycle,
                ShortcutGuardProtocol.cleanQuit,
            ]
        )
        #expect(clean.bytes.isEmpty)
        #expect(clean.status == .exited(0))
    }

    @Test func aDryRunTabberGuardWhoseLockIsHeldExitsWithoutSayingReady() throws {
        guard let guardURL = helperURL(named: "TabberGuard") else {
            #expect(Bundle.main.bundleURL.pathExtension != "app")
            return
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TabberGuardBusyLock.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let lockURL = tempDir.appendingPathComponent("busy.lock")
        guard case let .held(heldFD) = GuardLock(path: lockURL.path).hold(timeout: .zero) else {
            Issue.record("The test couldn't hold the lock")
            return
        }
        defer { close(heldFD) }

        var env = HelperRun.environment
        env["TABBER_GUARD_DRY_RUN"] = "1"
        env["TABBER_GUARD_TEST_LOCK"] = lockURL.path
        let spawned = HelperRun.spawnPiped(path: guardURL.path, arguments: [], environment: env)
        guard case let .started(child) = spawned else {
            Issue.record("Failed to spawn TabberGuard dry-run: \(spawned)")
            return
        }
        let process = HelperRun.ChildProcess(pid: child.pid)
        defer {
            close(child.writeFD)
            close(child.readFD)
            if process.reapNow() == nil {
                _ = process.kill(SIGKILL)
                _ = reap(process)
            }
        }
        // It gives up on the lock before Tabber's ready wait would, and never says ready.
        #expect(!ShortcutGuardProtocol.readReady(fd: child.readFD, timeout: .seconds(5)))
        #expect(reap(process) == .exited(3))
    }
    #endif
}
