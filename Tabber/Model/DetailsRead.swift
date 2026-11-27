
/// What a session needs from Accessibility.
nonisolated enum DetailsRead: Sendable, Equatable {
    case none
    /// Minimized told from other desktops (`WindowMatcher.refine`), without titles.
    case states
    /// Windows mode: titles too.
    case titles
}
