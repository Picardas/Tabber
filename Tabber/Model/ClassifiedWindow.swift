
/// A window with where it is (`WindowClassifier`).
nonisolated struct ClassifiedWindow: Sendable, Equatable {
    var window: WindowInfo
    var state: WindowState
}
