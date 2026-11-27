import CoreGraphics
import Foundation

/// Whether the window-server ID an Accessibility window reported (`_AXUIElementGetWindow`)
/// can be trusted, in one place, so the rule is a one-place change. An element maps to
/// window W when all of these hold (signed off 23 Nov 2026):
/// 1. the call was made and succeeded (`reportedWindowID` set) and the ID isn't 0;
/// 2. W is in this ⌘⇥'s raw window-server list (all layers) with the element's pid as its
///    owner, and the read was made for the session's app (the same launch date);
/// 3. no other element of the app reports the same ID: if two or more do, none is mapped;
/// 4. nothing contradicts it: the element's frame doesn't match a *different* window of the
///    app unambiguously, and a minimized element's window is in no shown list (and has the
///    minimized tag when the tags are usable).
///
/// 5. an element found through a remote token (`isRemote`) maps only to a window in a shown list
///    of some space: never without the spaces read, and never to a window an app closed but keeps
///    (in a full list only), which may still answer as a window.
///
/// A contradiction unmaps the element and is counted for the log. Under Stage Manager
/// Accessibility reports the full frame where the window server has the thumbnail, so the
/// frame isn't required to match, only not to point at another window. An element without an
/// accepted ID is matched to no window (`WindowMatcher`): its window shows its app's name and a
/// number, and nothing acts on it.
nonisolated enum AXWindowIDCheck {
    /// Frames from the two can differ by rounding (rule 4).
    static let tolerance: CGFloat = 1

    static func isSameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    /// What one app's IDs are checked against: this ⌘⇥'s window-server list.
    struct Context: Sendable {
        /// The raw list's window numbers (all layers), by owner pid.
        var numbers: [pid_t: Set<CGWindowID>]
        /// The user-layer windows (`WindowInfo.parse`), for the frame check.
        var windows: [WindowInfo]
        /// Windows in any space's shown list; nil when the lists weren't read.
        var shown: Set<CGWindowID>?
        /// Whether each window has the minimized tag (bit 60), when the tags are usable;
        /// nil otherwise.
        var minimizedTags: [CGWindowID: Bool]?

        init(numbers: [pid_t: Set<CGWindowID>], windows: [WindowInfo], shown: Set<CGWindowID>? = nil,
             minimizedTags: [CGWindowID: Bool]? = nil) {
            self.numbers = numbers
            self.windows = windows
            self.shown = shown
            self.minimizedTags = minimizedTags
        }
    }

    /// How one app's IDs fared.
    struct Outcome: Sendable, Equatable {
        /// Each element's accepted ID, in the elements' order; nil where none was.
        var ids: [CGWindowID?]
        /// The elements whose ID contradicted the rest.
        var contradictions: [Int] = []
        /// What each contradiction was, in the same order, for the debug log.
        var details: [Contradiction] = []

        var isConclusive: Bool { contradictions.isEmpty }
    }

    /// One element's contradiction (rule 4), as logged: window numbers and frames, never a title.
    struct Contradiction: Sendable, Equatable {
        var pid: pid_t
        /// The window the element reported, and the element's frame and minimized state.
        var reported: CGWindowID
        var frame: CGRect
        var isMinimized: Bool
        /// The other window its frame matches unambiguously; nil when it was the minimized half.
        var matched: CGWindowID?
        var matchedFrame: CGRect?

        /// "element reports W (frame x,y w×h, minimized M); its frame matches window X (frame …)", or
        /// "…; minimized while shown, or without the minimized tag".
        var description: String {
            let head = "element reports \(reported) (frame \(Self.text(frame)), minimized \(isMinimized))"
            guard let matched, let matchedFrame else { return head + "; minimized while shown, or without the minimized tag" }
            return head + "; its frame matches window \(matched) (frame \(Self.text(matchedFrame)))"
        }

        static func text(_ rect: CGRect) -> String {
            guard !rect.isNull else { return "none" }
            return "\(Int(rect.minX.rounded())),\(Int(rect.minY.rounded())) \(Int(rect.width.rounded()))×\(Int(rect.height.rounded()))"
        }
    }

    /// Checks the IDs `elements` (one app's, `pid`) reported. `sameLaunch` is whether the
    /// read was made for the session's app (rule 2's launch date).
    static func check(_ elements: [AccessibilityWindow], pid: pid_t, sameLaunch: Bool,
                      in context: Context) -> Outcome {
        let reported = elements.map { $0.reportedWindowID.flatMap { $0 == 0 ? nil : $0 } }
        var counts: [CGWindowID: Int] = [:]
        for id in reported.compactMap(\.self) { counts[id, default: 0] += 1 }
        let numbers = context.numbers[pid] ?? []
        let own = context.windows.filter { $0.ownerPID == pid && $0.number != 0 }
        var outcome = Outcome(ids: Array(repeating: nil, count: elements.count))
        for (index, element) in elements.enumerated() {
            guard sameLaunch, let id = reported[index], numbers.contains(id), counts[id] == 1 else { continue }
            // Rule 5.
            if element.isRemote, context.shown?.contains(id) != true { continue }
            if contradicts(element, id: id, own: own, context: context) {
                outcome.contradictions.append(index)
                let matched = frameMatch(element, id: id, own: own)
                outcome.details.append(Contradiction(pid: pid, reported: id, frame: element.frame,
                                                     isMinimized: element.isMinimized, matched: matched?.number,
                                                     matchedFrame: matched?.bounds))
            } else {
                outcome.ids[index] = id
            }
        }
        return outcome
    }

    /// Rule 4: the element's frame points unambiguously at another of the app's windows, or
    /// it's minimized while its window is shown somewhere (or lacks the minimized tag).
    static func contradicts(_ element: AccessibilityWindow, id: CGWindowID, own: [WindowInfo],
                            context: Context) -> Bool {
        if frameMatch(element, id: id, own: own) != nil { return true }
        guard element.isMinimized else { return false }
        if context.shown?.contains(id) == true { return true }
        return context.minimizedTags?[id] == false
    }

    /// Rule 4's first half: the one other window of the app whose frame the element's matches, if
    /// exactly one window has that frame and it isn't the reported one.
    static func frameMatch(_ element: AccessibilityWindow, id: CGWindowID, own: [WindowInfo]) -> WindowInfo? {
        let sameFrame = own.filter { isSameFrame($0.bounds, element.frame) }
        return sameFrame.count == 1 && sameFrame[0].number != id ? sameFrame[0] : nil
    }

    /// `details` with each window's `windowID` set to its accepted ID (and cleared where
    /// none was), how many contradicted, and what each was. `launchDates` are the session's apps'.
    static func validate(_ details: WindowDetailsSnapshot, launchDates: [pid_t: Date],
                         context: Context)
        -> (details: WindowDetailsSnapshot, contradictions: Int, notes: [Contradiction]) {
        var result = details
        var contradictions = 0
        var notes: [Contradiction] = []
        for (pid, windows) in details.windows {
            let read = details.launchDates[pid]
            let sameLaunch = read != nil && read == launchDates[pid]
            let outcome = check(windows, pid: pid, sameLaunch: sameLaunch, in: context)
            result.windows[pid] = zip(windows, outcome.ids).map { window, id in
                var checked = window
                checked.windowID = id
                return checked
            }
            contradictions += outcome.contradictions.count
            notes += outcome.details
        }
        return (result, contradictions, notes)
    }
}
