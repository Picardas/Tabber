import Foundation

/// System Settings → Appearance → Liquid Glass, the slider from clear to tinted. The
/// Dock and AppKit read it from the global default `NSGlassTintAmount`; there's no API
/// over it. The Dock's glass differs when the key is missing (never set) from any amount.
nonisolated enum LiquidGlass: Sendable, Equatable, CustomStringConvertible {
    case systemDefault
    /// 0 (clear) … 1 (tinted).
    case amount(Double)

    /// The global default the Dock and AppKit read.
    static let defaultsKey = "NSGlassTintAmount"

    /// From the stored value: a number (or, from launch arguments, a numeric string),
    /// clamped to 0…1 and rounded to hundredths so float noise can't force a rebuild.
    /// Anything else, or nothing, is the system default.
    init(stored value: Any?) {
        let number: Double? = switch value {
        case let number as NSNumber: number.doubleValue
        case let text as String: Double(text.trimmingCharacters(in: .whitespaces))
        default: nil
        }
        guard let number, number.isFinite else {
            self = .systemDefault
            return
        }
        self = .amount((min(max(number, 0), 1) * 100).rounded() / 100)
    }

    /// "default", or the amount to two places, for the log.
    var description: String {
        switch self {
        case .systemDefault: "default"
        case let .amount(value): String(format: "%.2f", value)
        }
    }
}
