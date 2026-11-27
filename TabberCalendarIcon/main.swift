import AppKit
import ObjectiveC
import os

// TabberCalendarIcon: started by Tabber as a short-lived helper process to draw
// Calendar's dated icon, so the private CalendarUIKit framework is loaded here, for
// a moment, and never into Tabber. `TabberCalendarIcon <seconds since 1970> <pixel sizes…>`
// writes the icon for that date at each size as raw frames (`CalendarIconProtocol`) and
// exits 0; any failure exits non-zero with nothing on stdout. It keeps no state and
// makes no connection.

// MARK: - Exit codes

/// Following sysexits: what Tabber logs when the helper fails.
private enum ExitCode {
    static let usage: Int32 = 64
    /// The version gate or the kill switch.
    static let unavailable: Int32 = 69
    /// CalendarUIKit, a checked signature or the drawing failed.
    static let software: Int32 = 70
    /// stdout couldn't take the frames.
    static let ioError: Int32 = 74
}

/// The helper's log, under Tabber's subsystem. A static, so it's made only if something is logged.
private enum HelperLog {
    static let log = Logger(category: "TabberCalendarIcon")
}

// MARK: - Gate

/// Tabber's preferences domain: this tool's bundle ID without its last part
/// (`com.picardas.Tabber`, or `com.picardas.Tabber.debug` for Debug).
private func tabberDefaults() -> UserDefaults? {
    let identifier = Bundle.main.bundleIdentifier ?? "com.picardas.Tabber.TabberCalendarIcon"
    let domain = identifier.split(separator: ".").dropLast().joined(separator: ".")
    return UserDefaults(suiteName: domain)
}

// MARK: - Icon

/// There's no public API for the dated icon; Calendar's own Dock tile plug-in
/// makes it with these CalendarUIKit and AppKit calls. Each method's signature
/// is checked against what the calls below pass.
private func makeIcon(date: Date, calendar: Calendar) -> NSImage? {
    typealias InitWithDate = @convention(c) (AnyObject, Selector, NSDate, NSCalendar, Int)
        -> Unmanaged<AnyObject>?
    typealias InitWithISIcon = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<NSImage>?
    let dateSelector = NSSelectorFromString("initWithDate:calendar:format:")
    let imageSelector = NSSelectorFromString("initWithISIcon:")
    // The format is an NSInteger ("q" in the type encoding, checked on 27.2).
    let weekdayAndDay = 0

    let framework = "/System/Library/PrivateFrameworks/CalendarUIKit.framework/CalendarUIKit"
    guard dlopen(framework, RTLD_LAZY) != nil else {
        HelperLog.log.error("CalendarUIKit didn't load")
        return nil
    }
    guard let iconClass = NSClassFromString("CUIKIcon") as? NSObject.Type,
          ObjCSignature.matches(iconClass, dateSelector, returns: "@", arguments: ["@", "@", "q"]),
          ObjCSignature.matches(NSImage.self, imageSelector, returns: "@", arguments: ["@"])
    else {
        HelperLog.log.error("CUIKIcon or initWithISIcon: is missing or has a different signature")
        return nil
    }
    guard let send = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend"),
          // init consumes the allocated object and returns a retained one.
          let iconAllocation = (iconClass as AnyObject).perform(NSSelectorFromString("alloc")),
          let icon = unsafeBitCast(send, to: InitWithDate.self)(
              iconAllocation.takeUnretainedValue(), dateSelector, date as NSDate, calendar as NSCalendar,
              weekdayAndDay
          )?.takeRetainedValue(),
          icon.isKind(of: iconClass),
          let imageAllocation = (NSImage.self as AnyObject).perform(NSSelectorFromString("alloc"))
    else {
        HelperLog.log.error("CUIKIcon didn't make an icon")
        return nil
    }
    let initWithISIcon = unsafeBitCast(send, to: InitWithISIcon.self)
    let image = initWithISIcon(imageAllocation.takeUnretainedValue(), imageSelector, icon)?.takeRetainedValue()
    guard let image, image.isKind(of: NSImage.self), image.size.width > 0, image.size.height > 0 else {
        HelperLog.log.error("initWithISIcon: didn't make an image")
        return nil
    }
    return image
}

/// The icon drawn into a bitmap at each pixel size, as Tabber drew it before the helper:
/// device RGB, 8 bits per sample, 4 samples with alpha, meshed.
private func frames(_ icon: NSImage, sizes: [Int]) -> [CalendarIconProtocol.Frame]? {
    var frames: [CalendarIconProtocol.Frame] = []
    for pixels in sizes {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: CalendarIconProtocol.bitsPerSample,
                                         samplesPerPixel: CalendarIconProtocol.samplesPerPixel,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard rep.bitsPerPixel == CalendarIconProtocol.bitsPerPixel, !rep.isPlanar,
              rep.pixelsWide == pixels, rep.pixelsHigh == pixels,
              let data = rep.bitmapData
        else { return nil }
        let length = rep.bytesPerRow * rep.pixelsHigh
        frames.append(CalendarIconProtocol.Frame(width: pixels, height: pixels, bytesPerRow: rep.bytesPerRow,
                                                 pixels: Array(UnsafeBufferPointer(start: data, count: length))))
    }
    return frames
}

/// Writes all of `bytes` to stdout.
private func writeAll(_ bytes: [UInt8]) -> Bool {
    bytes.withUnsafeBytes { buffer in
        var offset = 0
        while offset < buffer.count {
            let count = write(STDOUT_FILENO, buffer.baseAddress! + offset, buffer.count - offset)
            if count == -1, errno == EINTR { continue }
            guard count > 0 else { return false }
            offset += count
        }
        return true
    }
}

// MARK: - Main

// Tabber stopping reading (it timed out, or quit) is a failed write, not a signal.
signal(SIGPIPE, SIG_IGN)
// Never outlives a Tabber that quit while waiting: SIGALRM ends it after `lifetime`.
alarm(UInt32(CalendarIconProtocol.lifetime.components.seconds))

guard let request = CalendarIconProtocol.parse(arguments: Array(CommandLine.arguments.dropFirst())) else {
    HelperLog.log.error("Usage: TabberCalendarIcon <seconds since 1970> <pixel sizes…>")
    exit(ExitCode.usage)
}
let decision = CalendarIconGate.decide(
    osMajor: MacOS.major,
    switchedOff: tabberDefaults()?.bool(forKey: CalendarIconGate.killSwitchKey) ?? false,
    latched: nil, build: ""
)
guard decision == .use else {
    HelperLog.log.notice("Not drawing Calendar's icon: \(String(describing: decision), privacy: .public)")
    exit(ExitCode.unavailable)
}
let date = Date(timeIntervalSince1970: request.secondsSince1970)
guard let icon = makeIcon(date: date, calendar: Calendar.autoupdatingCurrent),
      let drawn = frames(icon, sizes: request.sizes),
      let output = CalendarIconProtocol.encode(drawn)
else { exit(ExitCode.software) }
guard writeAll(output) else {
    HelperLog.log.error("Writing the frames failed: errno \(errno, privacy: .public)")
    exit(ExitCode.ioError)
}
exit(0)
