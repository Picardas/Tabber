import Darwin
import Synchronization
import Testing
@testable import Tabber

@Suite struct ShowWatchTests {
    private let start = ContinuousClock.now

    private func at(_ milliseconds: Int) -> ContinuousClock.Instant {
        start + .milliseconds(milliseconds)
    }

    @Test func withNoSettingsRunningAShowStartsOne() {
        var watch = ShowWatch()
        #expect(watch.decision(at: at(0), running: false) == .start)
        watch.sent(at: at(0))
        // Whatever is outstanding, a Settings that has gone is just started again.
        #expect(watch.decision(at: at(10_000), running: false) == .start)
    }

    @Test func anAnsweredShowIsFollowedByAResend() {
        var watch = ShowWatch()
        watch.sent(at: at(0))
        watch.answered()
        #expect(watch.decision(at: at(60_000), running: true) == .resend)
    }

    @Test func anUnansweredShowRestartsOnlyAfterTheTimeout() {
        var watch = ShowWatch()
        #expect(watch.timeout == .seconds(3))
        watch.sent(at: at(0))
        #expect(watch.decision(at: at(0), running: true) == .resend)
        #expect(watch.decision(at: at(2_999), running: true) == .resend)
        #expect(watch.decision(at: at(3_000), running: true) == .restart)
        #expect(watch.decision(at: at(60_000), running: true) == .restart)
    }

    @Test func showsInARowDontPutTheRestartOff() {
        var watch = ShowWatch()
        watch.sent(at: at(0))
        watch.sent(at: at(2_000))
        watch.sent(at: at(2_900))
        #expect(watch.unansweredSince == at(0))
        #expect(watch.decision(at: at(3_100), running: true) == .restart)
    }

    @Test func anAnswerClearsTheOldestShow() {
        var watch = ShowWatch()
        watch.sent(at: at(0))
        watch.answered()
        watch.sent(at: at(2_500))
        #expect(watch.decision(at: at(4_000), running: true) == .resend)
        #expect(watch.decision(at: at(5_500), running: true) == .restart)
    }

    @Test func aNewWatchHasNothingOutstanding() {
        #expect(ShowWatch().unansweredSince == nil)
        #expect(ShowWatch().decision(at: at(60_000), running: true) == .resend)
    }
}

/// How `SettingsProcess` wires Settings' pipe events and activation to the watch.
@Suite struct ShowWatchEventTests {
    private typealias Event = MessagePipe<MessageToTabber, MessageToSettings>.Event
    private let start = ContinuousClock.now

    /// A watch with a show outstanding since `start`, that would restart Settings by now.
    private func outstanding() -> ShowWatch {
        var watch = ShowWatch()
        watch.sent(at: start)
        return watch
    }

    private func isAnswered(_ watch: ShowWatch) -> Bool {
        watch.unansweredSince == nil && watch.decision(at: start + .seconds(60), running: true) == .resend
    }

    @Test func aReadLineAnswersTheShow() {
        var watch = outstanding()
        let shown = watch.note(Event.received(.shown))
        #expect(shown == .answered)
        #expect(isAnswered(watch))
        // Any line counts, not only `shown`.
        var other = outstanding()
        let retry = other.note(Event.received(.retry))
        #expect(retry == .answered)
        #expect(isAnswered(other))
    }

    @Test func aRefusedLineAnswersTheShowToo() {
        var watch = outstanding()
        let refused = watch.note(Event.refused(reason: "unknown key"))
        #expect(refused == .answered)
        #expect(isAnswered(watch))
    }

    @Test func settingsActivatingAnswersTheShow() {
        var watch = outstanding()
        let settings = watch.activated(42, settings: 42)
        #expect(settings)
        #expect(isAnswered(watch))
    }

    @Test func anotherAppActivatingAnswersNothing() {
        var watch = outstanding()
        let other = watch.activated(7, settings: 42)
        let unknown = watch.activated(nil, settings: 42)
        let noSettings = watch.activated(42, settings: nil)
        #expect(!other && !unknown && !noSettings)
        #expect(watch.unansweredSince == start)
        #expect(watch.decision(at: start + .seconds(3), running: true) == .restart)
    }

    @Test func aStuckWriteKillsSettings() {
        var watch = outstanding()
        let stuck = watch.note(Event.closed(.writeStuck))
        #expect(stuck == .kill)
        // Not an answer: the show stays outstanding.
        #expect(watch.unansweredSince == start)
    }

    @Test func anyOtherEndingDisconnects() {
        for ending in [Event.closed(.endOfFile), .closed(.lineTooLong), .closed(.readFailed(errno: EIO))] {
            var watch = outstanding()
            let response = watch.note(ending)
            #expect(response == .disconnect)
            #expect(watch.unansweredSince == start)
        }
    }
}

/// The watch against real children, connected as Settings is: pipes for stdin and stdout,
/// Tabber's ends in a `MessagePipe` with non-blocking writes.
@Suite struct ShowWatchChildTests {
    /// A child and Tabber's end of its pipes; counts the lines it sends (any line answers a show).
    private nonisolated final class Counter: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    private nonisolated final class StubChild: Sendable {
        let pid: pid_t
        let pipe: MessagePipe<MessageToTabber, MessageToSettings>
        private let heard = Counter()
        private let reaped = Mutex(false)

        var lines: Int { heard.value }

        init(_ script: String) throws {
            var input: [Int32] = [-1, -1], output: [Int32] = [-1, -1]
            try #require(Darwin.pipe(&input) == 0 && Darwin.pipe(&output) == 0)
            let spawned = HelperRun.spawn(path: "/bin/sh", arguments: ["-c", script], stdin: input[0], stdout: output[1])
            close(input[0])
            close(output[1])
            guard case let .started(started) = spawned else {
                close(input[1])
                close(output[0])
                throw SpawnFailed()
            }
            pid = started
            let heard = heard
            pipe = MessagePipe(readFD: output[0], writeFD: input[1], label: "test.showwatch", nonBlockingWrites: true) {
                event in
                switch event {
                case .received, .refused: heard.add()
                case .closed: break
                }
            }
        }

        /// Waits up to 5 s for `count` lines.
        func wait(forLines count: Int) -> Int {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            while lines < count, clock.now < deadline { usleep(2_000) }
            return lines
        }

        /// Kills and disconnects it, as `SettingsProcess` restarts one, and reaps it.
        func kill() -> HelperRun.ExitStatus? {
            if reaped.withLock({ $0 }) { return .gone }
            _ = Darwin.kill(pid, SIGKILL)
            pipe.close()
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            while clock.now < deadline {
                if let status = HelperRun.exitStatus(of: pid) {
                    reaped.withLock { $0 = true }
                    return status
                }
                usleep(2_000)
            }
            return nil
        }
    }

    private struct SpawnFailed: Error {}

    @Test func aChildThatNeverAnswersIsKilledAtTheNextShowAfterTheTimeout() throws {
        let clock = ContinuousClock()
        var watch = ShowWatch(timeout: .milliseconds(300))
        #expect(watch.decision(at: clock.now, running: false) == .start)
        // Like a Settings whose main thread hangs: never activates or writes, and ignores EOF.
        let child = try StubChild("exec /bin/sleep 30")
        defer { _ = child.kill() }
        #expect(child.pipe.send(.show(previousApp: nil)))
        watch.sent(at: clock.now)
        // Shown again within the timeout: just sent again.
        #expect(watch.decision(at: clock.now, running: true) == .resend)
        usleep(400_000)
        #expect(child.lines == 0)
        #expect(watch.decision(at: clock.now, running: true) == .restart)
        // The restart ends it, though it never reads its stdin and so never sees EOF.
        #expect(child.kill() == .signaled(SIGKILL))
    }

    @Test func aChildThatAnswersIsShownAgainNotRestarted() throws {
        let clock = ContinuousClock()
        var watch = ShowWatch(timeout: .milliseconds(300))
        // Reads the show and answers it, as Settings does.
        let child = try StubChild(#"read line; echo '{"version":1,"type":"shown"}'; exec /bin/sleep 30"#)
        defer { _ = child.kill() }
        #expect(child.pipe.send(.show(previousApp: nil)))
        watch.sent(at: clock.now)
        #expect(child.wait(forLines: 1) == 1)
        watch.answered()
        usleep(400_000)
        #expect(watch.decision(at: clock.now, running: true) == .resend)
    }
}
