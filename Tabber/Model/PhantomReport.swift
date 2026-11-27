
/// How the windows in a full list only (rules 2 and 3, `WindowClassifier`) were decided in
/// one ⌘⇥, as counts for the log: never a window or an app.
nonisolated struct PhantomReport: Sendable, Equatable {
    /// How one window was decided.
    enum Note: Sendable, Equatable {
        /// Real: the tags confirmed it. Not counted.
        case confirmed
        case leftOutByTags
        /// The tags would have left it out, but a read made anyway (Windows mode's titles) maps it.
        case vetoedByAX
        /// The tags would have left it out, but the re-read disagreed (or was missing): kept.
        case keptByReread
        /// The tags couldn't decide (`tags` says why): the lists' verdict stands.
        case unconfirmed(tags: String)
        /// A full-screen app's title-bar strip (bit 7 on a full-screen space): left out.
        case fullScreenStrip
    }

    var leftOutByTags = 0
    var vetoedByAX = 0
    var keptByReread = 0
    var unconfirmed = 0
    var fullScreenStrips = 0
    /// Why the unconfirmed ones were, each counted.
    var tagsReasons: [String: Int] = [:]

    var isEmpty: Bool { leftOutByTags + vetoedByAX + keptByReread + unconfirmed + fullScreenStrips == 0 }

    mutating func record(_ note: Note) {
        switch note {
        case .confirmed: break
        case .leftOutByTags: leftOutByTags += 1
        case .vetoedByAX: vetoedByAX += 1
        case .keptByReread: keptByReread += 1
        case let .unconfirmed(tags):
            unconfirmed += 1
            tagsReasons[tags, default: 0] += 1
        case .fullScreenStrip: fullScreenStrips += 1
        }
    }

    /// "Phantoms: N left out by tags; kept by re-read R; vetoed V; unconfirmed U (tags: …)", and
    /// "; full-screen strips S" when there were any.
    var line: String {
        let reasons = tagsReasons.isEmpty ? "none"
            : tagsReasons.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        return """
            Phantoms: \(leftOutByTags) left out by tags; kept by re-read \(keptByReread); vetoed \(vetoedByAX); \
            unconfirmed \(unconfirmed) (tags: \(reasons))\(fullScreenStrips > 0 ? "; full-screen strips \(fullScreenStrips)" : "")
            """
    }
}
