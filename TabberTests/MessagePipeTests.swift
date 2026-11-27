import Darwin
import Synchronization
import Testing
@testable import Tabber

/// What one end saw, in order.
private nonisolated enum Seen<Message: Equatable & Sendable>: Equatable, Sendable {
    case message(Message)
    case refused(String)
    case closed(String)
}

/// Collects one end's events from its input queue.
private nonisolated final class Recorder<Message: Equatable & Sendable>: Sendable {
    private let seen = Mutex<[Seen<Message>]>([])

    var events: [Seen<Message>] { seen.withLock { $0 } }

    func record(_ event: Seen<Message>) {
        seen.withLock { $0.append(event) }
    }

    /// Waits up to 5 s for `count` events.
    func wait(for count: Int) -> [Seen<Message>] {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while events.count < count, clock.now < deadline { usleep(2_000) }
        return events
    }
}

/// Tabber's end and Settings' end of a real pair of pipes, as the two processes hold them.
private struct Connection {
    let tabber: MessagePipe<MessageToTabber, MessageToSettings>
    let settings: MessagePipe<MessageToSettings, MessageToTabber>
    let atTabber = Recorder<MessageToTabber>()
    let atSettings = Recorder<MessageToSettings>()
    /// Raw access to the pipe Tabber reads, as Settings' side writes it.
    let intoTabber: Int32

    init() throws {
        var down: [Int32] = [-1, -1], up: [Int32] = [-1, -1]
        try #require(pipe(&down) == 0 && pipe(&up) == 0)
        let atTabber = atTabber, atSettings = atSettings
        tabber = MessagePipe(readFD: up[0], writeFD: down[1], label: "test.tabber") { event in
            switch event {
            case let .received(message): atTabber.record(.message(message))
            case let .refused(reason): atTabber.record(.refused(reason))
            case let .closed(ending): atTabber.record(.closed("\(ending)"))
            }
        }
        settings = MessagePipe(readFD: down[0], writeFD: up[1], label: "test.settings") { event in
            switch event {
            case let .received(message): atSettings.record(.message(message))
            case let .refused(reason): atSettings.record(.refused(reason))
            case let .closed(ending): atSettings.record(.closed("\(ending)"))
            }
        }
        intoTabber = up[1]
    }

    /// Writes raw bytes into Tabber's input, as a misbehaving Settings would.
    func writeRaw(_ text: String) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { write(intoTabber, $0.baseAddress, $0.count) }
    }
}

@Suite struct MessagePipeTests {
    @Test func messagesArriveInOrderBothWays() throws {
        let connection = try Connection()
        defer { connection.tabber.close(); connection.settings.close() }
        let toTabber: [MessageToTabber] = [.set(.allWindows, .bool(true)), .retry, .requestAccess, .setOpenAtLogin(true)]
        for message in toTabber { #expect(connection.settings.send(message)) }
        #expect(connection.tabber.send(.show(previousApp: nil)))
        #expect(connection.atTabber.wait(for: toTabber.count) == toTabber.map { .message($0) })
        #expect(connection.atSettings.wait(for: 1) == [.message(.show(previousApp: nil))])
    }

    @Test func aBadLineIsRefusedAndReadingGoesOn() throws {
        let connection = try Connection()
        defer { connection.tabber.close(); connection.settings.close() }
        connection.writeRaw("not json\n")
        connection.writeRaw(#"{"version":1,"type":"set","key":"switcher.disableTakeover","value":true}"# + "\n")
        connection.writeRaw(#"{"version":1,"type":"retry","extra":1}"# + "\n")
        connection.settings.send(.quitTabber)
        // Each with where it went wrong, and no value from the line.
        #expect(connection.atTabber.wait(for: 4) == [.refused("dataCorrupted"), .refused("dataCorrupted at key"),
                                                     .refused("dataCorrupted at extra"), .message(.quitTabber)])
    }

    @Test func aLineOverTheCapEndsTheConnection() throws {
        let connection = try Connection()
        defer { connection.tabber.close(); connection.settings.close() }
        connection.writeRaw(String(repeating: "x", count: SettingsProtocol.maxLineBytes + 1))
        #expect(connection.atTabber.wait(for: 1) == [.closed("lineTooLong")])
        // Nothing is read after the end.
        connection.settings.send(.retry)
        usleep(50_000)
        #expect(connection.atTabber.events == [.closed("lineTooLong")])
    }

    @Test func closingOneEndIsEndOfFileAtTheOther() throws {
        let connection = try Connection()
        defer { connection.tabber.close() }
        connection.settings.send(.retry)
        connection.settings.close(flushWithin: .seconds(1))
        #expect(connection.atTabber.wait(for: 2) == [.message(.retry), .closed("endOfFile")])
        // The side that closed hears nothing more about it.
        #expect(connection.atSettings.events.isEmpty)
    }

    @Test func sendingToAPeerThatHasGoneDoesNothing() throws {
        let connection = try Connection()
        connection.settings.close()
        #expect(connection.atTabber.wait(for: 1) == [.closed("endOfFile")])
        // No SIGPIPE: the write just fails.
        #expect(connection.tabber.send(.state(SettingsState(
            shortcut: .owned, isTrusted: false, accessibilityStale: false, accessRequested: false,
            openAtLogin: .notRegistered,
            preferences: .defaults, capabilities: SettingsCapabilities(canSeparateMinimized: true, privateSpacesDisabled: false),
            received: 0))))
        connection.tabber.close()
        connection.tabber.close()
    }

    @Test func aPeerThatStopsReadingEndsTheConnectionInsteadOfBlocking() throws {
        var down: [Int32] = [-1, -1], up: [Int32] = [-1, -1]
        try #require(pipe(&down) == 0 && pipe(&up) == 0)
        // The peer holds its ends open and never reads.
        defer { close(down[0]); close(up[1]) }
        let atTabber = Recorder<MessageToTabber>()
        let tabber = MessagePipe<MessageToTabber, MessageToSettings>(
            readFD: up[0], writeFD: down[1], label: "test.stuck", nonBlockingWrites: true) { event in
            if case let .closed(ending) = event { atTabber.record(.closed("\(ending)")) }
        }
        // A pipe holds at most 64 KB; far more than that is queued.
        let show = MessageToSettings.show(previousApp: PreviousApp(pid: 1, bundleIdentifier: String(repeating: "x", count: 4000)))
        for _ in 0..<64 { #expect(tabber.send(show)) }
        #expect(atTabber.wait(for: 1) == [.closed("writeStuck")])
        // Nothing waits behind the stuck write: the close is at once, and the peer sees EOF after what fitted.
        let clock = ContinuousClock()
        let start = clock.now
        tabber.close(flushWithin: .seconds(2))
        #expect(clock.now - start < .milliseconds(500))
        #expect(readsToEndOfFile(down[0]))
        // Nothing more is reported.
        usleep(50_000)
        #expect(atTabber.events == [.closed("writeStuck")])
    }

    @Test func aBlockingEndWaitsForAPeerThatReadsLate() throws {
        var down: [Int32] = [-1, -1], up: [Int32] = [-1, -1]
        try #require(pipe(&down) == 0 && pipe(&up) == 0)
        let atTabber = Recorder<MessageToTabber>(), atSettings = Recorder<MessageToSettings>()
        let tabber = MessagePipe<MessageToTabber, MessageToSettings>(readFD: up[0], writeFD: down[1],
                                                                     label: "test.late") { event in
            if case let .closed(ending) = event { atTabber.record(.closed("\(ending)")) }
        }
        defer { tabber.close() }
        let show = MessageToSettings.show(previousApp: PreviousApp(pid: 1, bundleIdentifier: String(repeating: "x", count: 4000)))
        for _ in 0..<64 { #expect(tabber.send(show)) }
        usleep(200_000)
        // Settings' end starts reading only now; every message still arrives.
        let settings = MessagePipe<MessageToSettings, MessageToTabber>(readFD: down[0], writeFD: up[1],
                                                                       label: "test.late.peer") { event in
            if case let .received(message) = event { atSettings.record(.message(message)) }
        }
        defer { settings.close() }
        #expect(atSettings.wait(for: 64).count == 64)
        #expect(atTabber.events.isEmpty)
    }

    /// Drains `fd` until EOF, waiting at most 2 s; false if EOF doesn't come.
    private func readsToEndOfFile(_ fd: Int32) -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while clock.now < deadline {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, 100) == 1 else { continue }
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count == 0 { return true }
            if count < 0 { return false }
        }
        return false
    }
}
