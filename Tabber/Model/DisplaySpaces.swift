
/// One display's desktops, as the window server lists them.
nonisolated struct DisplaySpaces: Sendable, Equatable {
    var display: String
    /// The space the display shows now.
    var current: UInt64
    /// All its spaces, in the window server's order (ordinary desktops first).
    var spaces: [UInt64]
    /// Those that are a full-screen app's own space (type 4).
    var fullScreen: Set<UInt64>
}
