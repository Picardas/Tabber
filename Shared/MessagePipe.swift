import Dispatch
import Foundation
import Synchronization

/// One end of the Settings pipe (`SettingsProtocol`), used by both processes: reads
/// `Incoming` lines from `readFD` on one queue and writes `Outgoing` ones to `writeFD`
/// on another, so a slow or stuck peer never blocks the caller, and a write that has to
/// wait can't hold up the reads. Owns both descriptors and closes them: the read end
/// once reading ends, the write end at `close()`, after the writes before it.
///
/// With `nonBlockingWrites` (Tabber's end), a peer that stops reading can't hold up the
/// writes, or `close()` behind them: once the pipe is full, the connection ends (`.writeStuck`).
nonisolated final class MessagePipe<Incoming: Decodable & Sendable, Outgoing: Encodable & Sendable>: Sendable {
    /// What the reader saw, in order, delivered on the input queue.
    enum Event: Sendable {
        /// A line that decoded.
        case received(Incoming)
        /// A line that didn't: refused, and reading goes on. `reason` says why and where,
        /// with no value from the line (`SettingsProtocol.refusal`), so it can be logged publicly.
        case refused(reason: String)
        /// Reading has ended, and nothing follows. Not sent after `close()`.
        case closed(Ending)
    }

    /// Why reading ended.
    enum Ending: Equatable, Sendable {
        /// EOF: the peer closed its end, or ended.
        case endOfFile
        /// A line over `SettingsProtocol.maxLineBytes`.
        case lineTooLong
        /// `read` failed with this error.
        case readFailed(errno: Int32)
        /// The peer stopped reading: the pipe was full (`nonBlockingWrites`). Both ends are closed.
        case writeStuck
    }

    /// How much is read at a time.
    private static var chunk: Int { 16 * 1024 }

    private struct State {
        var reader = LineReader()
        /// Reading has ended (`.closed` sent, or `close()` called).
        var ended = false
        /// The write end is still open; only touched on the output queue.
        var writeOpen = true
    }

    private let readFD: Int32
    private let writeFD: Int32
    private let inputQueue: DispatchQueue
    private let outputQueue: DispatchQueue
    private let source: any DispatchSourceRead
    private let handler: @Sendable (Event) -> Void
    private let state = Mutex(State())

    /// Starts reading at once; `handler` gets every event on the input queue. The queues
    /// are named `label` + `.input` and `.output`. `nonBlockingWrites`: see the type.
    init(readFD: Int32, writeFD: Int32, label: String, nonBlockingWrites: Bool = false,
         handler: @escaping @Sendable (Event) -> Void) {
        self.readFD = readFD
        self.writeFD = writeFD
        self.handler = handler
        // Writing to a peer that has gone mustn't raise SIGPIPE: the write just fails.
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        if nonBlockingWrites {
            let flags = fcntl(writeFD, F_GETFL)
            if flags != -1 { _ = fcntl(writeFD, F_SETFL, flags | O_NONBLOCK) }
        }
        inputQueue = DispatchQueue(label: label + ".input", qos: .userInitiated, autoreleaseFrequency: .workItem)
        outputQueue = DispatchQueue(label: label + ".output", qos: .userInitiated, autoreleaseFrequency: .workItem)
        source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: inputQueue)
        source.setEventHandler { [self] in readAvailable() }
        source.setCancelHandler { _ = Darwin.close(readFD) }
        source.resume()
    }

    /// Queues `message` for the peer. Returns false, sending nothing, if it doesn't fit
    /// in a line (`SettingsProtocol.line`).
    @discardableResult
    func send(_ message: Outgoing) -> Bool {
        guard let line = SettingsProtocol.line(message) else { return false }
        outputQueue.async { [self] in write(line) }
        return true
    }

    /// Stops reading and closes both ends, the write end after what's already queued.
    /// The peer then sees EOF. With `flushWithin` (a process about to exit), waits up to
    /// that long for the queued writes to go out first. Safe to call more than once.
    func close(flushWithin timeout: Duration? = nil) {
        if state.withLock({ endReading(&$0) }) { source.cancel() }
        let closed = DispatchSemaphore(value: 0)
        outputQueue.async { [self] in
            let wasOpen = state.withLock { state in
                defer { state.writeOpen = false }
                return state.writeOpen
            }
            if wasOpen { _ = Darwin.close(writeFD) }
            closed.signal()
        }
        if let timeout { _ = closed.wait(timeout: .now() + timeout.dispatchInterval) }
    }

    // MARK: - Private

    /// Marks reading ended; returns whether it was still going.
    private func endReading(_ state: inout State) -> Bool {
        defer { state.ended = true }
        return !state.ended
    }

    private func readAvailable() {
        var buffer = [UInt8](repeating: 0, count: Self.chunk)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(readFD, $0.baseAddress, $0.count) }
        let code = errno
        if count < 0, code == EINTR || code == EAGAIN { return }
        guard count > 0 else { return end(count == 0 ? .endOfFile : .readFailed(errno: code)) }
        let lines: [[UInt8]]
        do {
            lines = try state.withLock { state -> [[UInt8]] in
                guard !state.ended else { return [] }
                return try state.reader.append(buffer[..<count])
            }
        } catch {
            return end(.lineTooLong)
        }
        for line in lines {
            guard !state.withLock(\.ended) else { return }
            do {
                handler(.received(try SettingsProtocol.decode(Incoming.self, line: line)))
            } catch {
                handler(.refused(reason: SettingsProtocol.refusal(error)))
            }
        }
    }

    /// On the input queue.
    private func end(_ ending: Ending) {
        guard state.withLock({ endReading(&$0) }) else { return }
        source.cancel()
        handler(.closed(ending))
    }

    /// All of `bytes`, unless the peer has gone (the reader then sees EOF) or, with
    /// `nonBlockingWrites`, has stopped reading: then the write end closes at once, part of
    /// a line being no use, and reading ends with `.writeStuck`.
    private func write(_ bytes: [UInt8]) {
        guard state.withLock(\.writeOpen) else { return }
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { Darwin.write(writeFD, $0.baseAddress, $0.count) }
            let code = errno
            if written > 0 {
                offset += written
            } else if written < 0, code == EINTR {
                continue
            } else {
                if written < 0, code == EAGAIN { stuck() }
                return
            }
        }
    }

    /// On the output queue: the peer has stopped reading.
    private func stuck() {
        state.withLock { $0.writeOpen = false }
        _ = Darwin.close(writeFD)
        inputQueue.async { [self] in end(.writeStuck) }
    }
}
