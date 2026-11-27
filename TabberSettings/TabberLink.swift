import Foundation
import os

/// Settings' end of the pipe to Tabber (`SettingsProtocol`): Tabber's messages arrive on
/// stdin, Settings' go out on stdout. Both are moved to private descriptors at once and
/// replaced by `/dev/null`, so nothing else in the process (a framework's stray print) can
/// read from or write into the pipe.
final class TabberLink {
    private static let log = Logger(category: "TabberLink")
    /// How long quitting waits for messages still on their way to Tabber.
    private static let flushWait: Duration = .seconds(1)

    private typealias Pipe = MessagePipe<MessageToSettings, MessageToTabber>
    private let pipe: Pipe

    /// Connects, calling `onMessage` on the main thread for each of Tabber's messages and
    /// `onEnd` once when Tabber is gone (EOF) or the pipe can't be used. Nil if stdin and
    /// stdout can't be taken over (then there's no Tabber to talk to).
    init?(onMessage: @escaping @MainActor (MessageToSettings) -> Void, onEnd: @escaping @MainActor () -> Void) {
        guard let (input, output) = Self.takeOverStandardStreams() else { return nil }
        pipe = Pipe(readFD: input, writeFD: output, label: "com.picardas.Tabber.Settings.TabberLink") { event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch event {
                    case let .received(message):
                        onMessage(message)
                    case let .refused(reason):
                        Self.log.error("Refused a message from Tabber: \(reason, privacy: .public)")
                    case let .closed(ending):
                        if ending != .endOfFile { Self.log.error("The pipe to Tabber failed; quitting") }
                        onEnd()
                    }
                }
            }
        }
    }

    /// Sends `message` to Tabber.
    func send(_ message: MessageToTabber) {
        if !pipe.send(message) { Self.log.error("A message for Tabber doesn't fit in a line") }
    }

    /// Closes both ends when Settings quits, after what's queued for Tabber (a change made
    /// just before ⌘W) has gone, waiting at most `flushWait`.
    func close() {
        pipe.close(flushWithin: Self.flushWait)
    }

    /// Moves stdin and stdout to new descriptors (not inherited by anything Settings
    /// starts), puts `/dev/null` in their place, and returns the new ones. Writing to a
    /// Tabber that has gone mustn't raise SIGPIPE.
    private static func takeOverStandardStreams() -> (input: Int32, output: Int32)? {
        let input = fcntl(STDIN_FILENO, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
        let output = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
        let null = open("/dev/null", O_RDWR | O_CLOEXEC)
        defer { if null >= 0 { _ = Darwin.close(null) } }
        guard input >= 0, output >= 0, null >= 0,
              dup2(null, STDIN_FILENO) != -1, dup2(null, STDOUT_FILENO) != -1
        else {
            log.error("Couldn't take over stdin and stdout: errno \(errno, privacy: .public)")
            for fd in [input, output] where fd >= 0 { _ = Darwin.close(fd) }
            return nil
        }
        if fcntl(output, F_SETNOSIGPIPE, 1) == -1 {
            log.error("Couldn't turn off SIGPIPE for the pipe: errno \(errno, privacy: .public)")
        }
        return (input, output)
    }
}
