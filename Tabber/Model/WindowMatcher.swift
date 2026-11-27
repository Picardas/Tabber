import CoreGraphics

/// Pairs window-server windows with Accessibility's by the window ID `AXWindowIDCheck`
/// accepted, and only by it. A window
/// whose element has no accepted ID gets no title, and nothing acts on it: it shows its
/// app's name and a number, and choosing it activates the app.
nonisolated enum WindowMatcher {
    /// For each of `windows` (one app's) with an element whose accepted ID is that window,
    /// the element's index in `accessibility`. `includeRemote` false leaves out the elements
    /// found through a remote token: for what decides a window's state rather than its title.
    static func match(_ windows: [WindowInfo], _ accessibility: [AccessibilityWindow],
                      includeRemote: Bool = true) -> [CGWindowID: Int] {
        let numbers = Set(windows.map(\.number).filter { $0 != 0 })
        var pairs: [CGWindowID: Int] = [:]
        for (index, element) in accessibility.enumerated() where includeRemote || !element.isRemote {
            guard let id = element.windowID, numbers.contains(id) else { continue }
            // `AXWindowIDCheck` accepts an ID for one element at most; the first stands if not.
            if pairs[id] == nil { pairs[id] = index }
        }
        return pairs
    }

    /// Each matched window's title, where it has one.
    static func titles(for windows: [ClassifiedWindow], details: WindowDetailsSnapshot) -> [CGWindowID: String] {
        var titles: [CGWindowID: String] = [:]
        for (pid, accessibility) in details.windows {
            let own = windows.map(\.window).filter { $0.ownerPID == pid }
            for (number, index) in match(own, accessibility) where !accessibility[index].title.isEmpty {
                titles[number] = accessibility[index].title
            }
        }
        return titles
    }

    /// Without the window server's spaces, Accessibility tells the off-screen windows apart:
    /// one whose element it reports minimized is minimized; one it doesn't report at all (it
    /// reports only this desktop's and minimized windows) is on another desktop. Only when
    /// every element of the app has an accepted ID: an element without one could be any of
    /// the app's windows, so then all of them keep `offscreenUnknown`, as do the windows of
    /// apps it couldn't read. AXWindows' elements only: one found through a remote token can
    /// be on another desktop, so it says nothing here.
    static func refine(_ windows: [ClassifiedWindow], details: WindowDetailsSnapshot) -> [ClassifiedWindow] {
        var listed: [pid_t: (elements: [AccessibilityWindow], pairs: [CGWindowID: Int])] = [:]
        for (pid, all) in details.windows {
            let accessibility = all.filter { !$0.isRemote }
            guard accessibility.allSatisfy({ $0.windowID != nil }) else { continue }
            listed[pid] = (accessibility, match(windows.map(\.window).filter { $0.ownerPID == pid }, accessibility))
        }
        return windows.map { classified in
            let pid = classified.window.ownerPID
            guard classified.state == .offscreenUnknown, let read = listed[pid] else { return classified }
            var refined = classified
            if let index = read.pairs[classified.window.number] {
                if read.elements[index].isMinimized { refined.state = .minimized }
            } else {
                refined.state = .otherDesktop
            }
            return refined
        }
    }
}
