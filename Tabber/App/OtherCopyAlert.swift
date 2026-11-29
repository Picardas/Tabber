import AppKit

/// Asks what to do when an earlier copy of Tabber owns ⌘⇥ but couldn't be verified as the same app:
/// keep it (this copy quits) or quit it and use this copy. This copy never takes ⌘⇥ while it runs.
enum OtherCopyAlert {
    enum Choice: Equatable {
        /// Quit this copy; the running one keeps ⌘⇥.
        case keepOther
        /// Quit the running copy, then take ⌘⇥ if nothing else is in the way.
        case useThis
    }

    /// Shows the alert modally, in front: Tabber is an agent app with no other window of its own.
    /// `check` is why the running copy wasn't verified.
    static func run(rivalName: String, rivalPath: String?, check: InstanceOwnership.RivalCheck) -> Choice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "\(rivalName) is already running",
                                   comment: "Alert title when another copy of Tabber that can't be verified is running; the name is that copy's, e.g. Tabber or Tabber Debug.")
        let location = rivalPath ?? String(localized: "another location",
                                           comment: "Other-copy alert: stands in for the running copy's path when it's unknown.")
        alert.informativeText = if check == .replacedOnDisk {
            String(localized: "The running copy was replaced on disk, for example by an update. Quit it to use this copy.",
                   comment: "Other-copy alert: the running copy's app was replaced while it ran, so it can't be verified.")
        } else {
            String(localized: "Tabber couldn’t confirm that the copy at \(location) is the same app as this one, so this copy won’t take over ⌘⇥. Quit the other copy to use this one.",
                   comment: "Other-copy alert: the running copy's signature doesn't match this one's; the placeholder is its path.")
        }
        // The first button is the default (Return), except after an update, which this copy is.
        alert.addButton(withTitle: String(localized: "Keep Other Copy",
                                          comment: "Other-copy alert button: quits this copy and leaves the running one as it is."))
        alert.addButton(withTitle: String(localized: "Use This Copy",
                                          comment: "Other-copy alert button: quits the running copy and uses this one."))
        if check == .replacedOnDisk, let keep = alert.buttons.first, let use = alert.buttons.last {
            keep.keyEquivalent = ""
            use.keyEquivalent = "\r"
        }
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn ? .useThis : .keepOther
    }
}
