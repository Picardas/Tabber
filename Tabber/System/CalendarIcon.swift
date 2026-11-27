import AppKit
import os

/// Calendar's live dated icon, rendered via `CalendarUIKit` in the short-lived helper
/// `Contents/Helpers/TabberCalendarIcon` so the private framework never loads into Tabber.
///
/// Guarded by `CalendarIconGate.supportedMajors`, `switcher.disableCalendarIcon` (via
/// `-switcher.disableCalendarIcon YES` or Tabber's preferences), helper-side ObjC signature
/// validation, and build-scoped crash/3-failure latch (`switcher.calendarIconPending`).
/// Built off-main once a day (at launch if running, after a session that needed it, or on
/// day change) into bitmaps, and dropped when Calendar quits or under memory pressure.
enum CalendarIcon {
    /// Calendar, matched by identifier and by its place in /System.
    private static let bundleIdentifier = "com.apple.iCal"
    private static let bundleURL = URL(fileURLWithPath: "/System/Applications/Calendar.app", isDirectory: true)
    private nonisolated static let log = Logger(category: "CalendarIcon")
    /// This macOS and Tabber build, for the latch.
    private static let build = [ProcessInfo.processInfo.operatingSystemVersionString,
                                Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"]
        .joined(separator: " ")
    /// Runs the helper and reads its frames back, one build at a time, off the main thread.
    private nonisolated static let queue = DispatchQueue(label: "com.picardas.Tabber.CalendarIcon", qos: .utility,
                                                         autoreleaseFrequency: .workItem)
    /// Today's icon, as bitmaps, and the day it shows.
    private static var cache: (day: CalendarIconDay, image: NSImage)?
    /// Off for the run: the gate said no, or the helper crashed or failed too often.
    private static var failed = false
    /// A session listed Calendar before today's icon was ready.
    private static var wanted = false
    /// Failures in a row this run, for the latch.
    private static var attempts = CalendarIconGate.Attempts()
    /// A build is running on `queue`.
    private static var building = false
    /// `prepare` was called during a build whose result was then dropped: it runs again after.
    private static var preparedWhileBuilding = false
    /// Moved on by a purge and by the day changing, so a build started before isn't installed.
    private static var generation = 0
    /// Tabber is quitting: a build that ends now records nothing.
    private static var quitting = false
    /// Kept for the run: the day-change and Calendar-quit observers, added once.
    private static var dayObserver: NotificationCenter.ObservationToken?
    private static var quitObserver: NotificationCenter.ObservationToken?

    // MARK: - Switcher

    /// The live icon for Calendar once it's built for today; the app's own icon
    /// otherwise, or for anything else. Never builds it here (this is the ⌘⇥ path).
    static func icon(for app: NSRunningApplication) -> NSImage? {
        guard app.bundleIdentifier == bundleIdentifier,
              app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == bundleURL
        else { return app.icon }
        if let cache, cache.day.isCurrent(at: Date(), in: .autoupdatingCurrent) { return cache.image }
        wanted = !failed
        return app.icon
    }

    // MARK: - Building

    /// At launch: builds today's icon if Calendar is running.
    static func prepareIfRunning() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
        guard !running.isEmpty else { return }
        prepare()
    }

    /// After a session: builds today's icon if that session wanted it.
    static func prepareIfWanted() {
        guard wanted else { return }
        prepare()
    }

    /// Starts building today's icon in the helper if it isn't cached yet; it's
    /// installed when the helper is done. Not for the ⌘⇥ path.
    static func prepare(now: Date = Date()) {
        wanted = false
        observeDayChanges()
        let day = CalendarIconDay(now, in: .autoupdatingCurrent)
        if let cache, cache.day == day { return }
        guard !failed, !quitting else { return }
        guard !building else {
            preparedWhileBuilding = true
            return
        }
        let defaults = UserDefaults.standard
        let decision = CalendarIconGate.decide(
            osMajor: MacOS.major,
            switchedOff: defaults.bool(forKey: PrefKey.disableCalendarIcon),
            latched: defaults.string(forKey: PrefKey.calendarIconPending), build: build
        )
        guard decision == .use else {
            log.notice("Live Calendar icon off: \(String(describing: decision), privacy: .public)")
            failed = true
            return
        }
        building = true
        let started = generation
        let path = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TabberCalendarIcon").path
        let arguments = CalendarIconProtocol.arguments(secondsSince1970: now.timeIntervalSince1970,
                                                       sizes: CalendarIconProtocol.pixelSizes)
        queue.async {
            let built = render(path: path, arguments: arguments)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { finish(built, day: day, generation: started) }
            }
        }
    }

    /// Drops today's icon (memory pressure, Calendar quitting): the switcher shows
    /// Calendar's standard icon until a session lists Calendar again, which builds
    /// it after that session. A build under way isn't installed, and a session that
    /// wanted it before now doesn't rebuild it straight away.
    @MainActor static func purgeCache() {
        cache = nil
        wanted = false
        generation += 1
        preparedWhileBuilding = false
    }

    /// A normal quit: a build still under way records nothing, so it can't leave the
    /// latch set. A latch set earlier in the run (the helper crashed, or failed too
    /// often) stays: that's a verdict on this build, not a build in progress.
    static func clearLatchOnQuit() {
        quitting = true
    }

    // MARK: - Private

    /// What a build came to, handed to the main thread.
    /// Unchecked: `NSImage` isn't `Sendable`; it's made on `queue` and only used on the main thread after.
    private struct Built: @unchecked Sendable {
        var image: NSImage?
        var result: CalendarIconGate.RunResult
        /// Why it failed, for the log.
        var reason: String
    }

    /// On `queue`: runs the helper and makes its frames into one image.
    private nonisolated static func render(path: String, arguments: [String]) -> Built {
        let timeout = CalendarIconProtocol.timeout
        switch HelperRun.run(path: path, arguments: arguments, timeout: timeout,
                             limit: CalendarIconProtocol.maxBytes) {
        case .succeeded(let bytes):
            guard let frames = CalendarIconProtocol.decode(bytes, sizes: CalendarIconProtocol.pixelSizes),
                  let image = image(frames)
            else { return Built(result: .failed, reason: "the helper's frames didn't check out") }
            return Built(image: image, result: .succeeded, reason: "")
        case .crashed(let signal):
            return Built(result: .crashed, reason: "the helper crashed (signal \(signal))")
        case .failed(let status):
            return Built(result: .failed, reason: "the helper exited with status \(status)")
        case .timedOut:
            return Built(result: .failed, reason: "the helper took more than \(timeout.wholeMilliseconds) ms")
        case .tooLarge:
            return Built(result: .failed, reason: "the helper wrote more than \(CalendarIconProtocol.maxBytes) bytes")
        case .notStarted(let code):
            return Built(result: .failed, reason: "the helper didn't start (errno \(code))")
        }
    }

    /// The frames as one image, sized in points like the original icon: the same
    /// bitmaps the helper drew (device RGB, 8 bits per sample, 4 with alpha), so
    /// the pixels are identical. Nil if any frame doesn't fit such a bitmap.
    private nonisolated static func image(_ frames: [CalendarIconProtocol.Frame]) -> NSImage? {
        let points = NSSize(width: CalendarIconProtocol.pointSize, height: CalendarIconProtocol.pointSize)
        let image = NSImage(size: points)
        for frame in frames {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: frame.width,
                                             pixelsHigh: frame.height,
                                             bitsPerSample: CalendarIconProtocol.bitsPerSample,
                                             samplesPerPixel: CalendarIconProtocol.samplesPerPixel,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0),
                  rep.bytesPerRow == frame.bytesPerRow, rep.bitsPerPixel == CalendarIconProtocol.bitsPerPixel,
                  rep.bytesPerRow * rep.pixelsHigh == frame.pixels.count,
                  let data = rep.bitmapData
            else { return nil }
            frame.pixels.withUnsafeBufferPointer { pixels in
                guard let source = pixels.baseAddress else { return }
                data.update(from: source, count: pixels.count)
            }
            rep.size = points
            image.addRepresentation(rep)
        }
        return image
    }

    /// On the main thread: installs the icon, unless a purge or a new day came first,
    /// or counts the failure.
    private static func finish(_ built: Built, day: CalendarIconDay, generation started: Int) {
        building = false
        guard !quitting else { return }
        switch attempts.record(built.result) {
        case .installed:
            guard started == generation, let image = built.image else {
                // Dropped: purged, Calendar quit, or the day changed during the build.
                if preparedWhileBuilding {
                    preparedWhileBuilding = false
                    prepare()
                }
                return
            }
            preparedWhileBuilding = false
            cache = (day, image)
        case .tryAgainLater:
            preparedWhileBuilding = false
            log.error("""
                Live Calendar icon unavailable: \(built.reason, privacy: .public); using the standard icon, \
                trying again next time (\(attempts.failuresInARow, privacy: .public) of \
                \(CalendarIconGate.failureLimit, privacy: .public))
                """)
        case .offForThisBuild:
            preparedWhileBuilding = false
            failed = true
            UserDefaults.standard.set(build, forKey: PrefKey.calendarIconPending)
            let why = built.result == .crashed ? built.reason
                : "\(built.reason), \(CalendarIconGate.failureLimit) failures in a row"
            log.error("Live Calendar icon off for this macOS and Tabber build: \(why, privacy: .public)")
        }
    }

    /// Midnight, or waking on a new day: rebuild once, if it was in use. A build
    /// under way made the old day's icon, so it's dropped and runs again.
    private static func observeDayChanges() {
        guard dayObserver == nil else { return }
        dayObserver = NotificationCenter.default.addObserver(of: Calendar.self, for: .calendarDayChanged) {
            @MainActor _ in
            guard cache != nil || building else { return }
            cache = nil
            generation += 1
            prepare()
        }
        observeCalendarQuitting()
    }

    /// Calendar quit: its icon isn't listed any more, so it's dropped, and midnight
    /// doesn't rebuild it. A session that lists Calendar again builds it after that session.
    private static func observeCalendarQuitting() {
        guard quitObserver == nil else { return }
        quitObserver = NSWorkspace.shared.notificationCenter.addObserver(
            of: NSWorkspace.self, for: .didTerminateApplication
        ) { message in
            if message.application.bundleIdentifier == bundleIdentifier { purgeCache() }
        }
    }
}
