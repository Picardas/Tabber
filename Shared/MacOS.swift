import Foundation

/// The running macOS, read once for every version gate and log line.
nonisolated enum MacOS {
    /// The major version, as each gate's `supportedMajors` takes it.
    static let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
}
