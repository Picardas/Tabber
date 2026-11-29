import AppKit
import ServiceManagement
import SwiftUI
import os
#if canImport(Tabber) && !SWIFT_PACKAGE
@testable import Tabber
#endif

/// Tabber's only window: which apps the switcher lists and how, Accessibility access,
/// opening at login, and a warning with a way to retry while ⌘⇥ isn't Tabber's.
/// Everything it shows comes from Tabber, and every change goes back to it (`SettingsModel`).
struct SettingsView: View {
    /// Observed: the controls, the warning, Try Again and VoiceOver's announcements follow it.
    let model: SettingsModel

    /// Shown for a moment after the button didn't change anything.
    @State private var stillUnavailable = false
    /// The status before Try Again, while the retry waits for TabberGuard (starting is asynchronous).
    @State private var retriedFrom: ShortcutStatus?
    /// Shown below the Cycle backward shortcut row when recording a disallowed key.
    @State private var shortcutError: ShortcutValidationError?

    private nonisolated static let log = Logger(category: "SettingsView")
    /// System Settings' Accessibility list, by the current Privacy & Security identifier,
    /// not the legacy `com.apple.preference.security`.
    private static let accessibilityPane =
        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility")!
    /// The window's width, as fixed as the native Settings panes'.
    private static let width: CGFloat = 440
    /// How long "Still unavailable." stays after a retry that changed nothing.
    private static let stillUnavailableDuration = Duration.seconds(3)

    var body: some View {
        Form {
            if displayedShortcut.hasMessage {
                Section {
                    HStack {
                        Label(shortcutMessage, systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(String(localized: "Warning: \(shortcutMessage)",
                                                       table: SettingsHost.table, bundle: SettingsHost.bundle,
                                                       comment: "VoiceOver label for the warning about ⌘⇥; the argument is the warning's text."))
                        if displayedShortcut.canRetry {
                            Spacer()
                            Button(displayedShortcut == .switchedOff
                                   ? String(localized: "Turn On", table: SettingsHost.table, bundle: SettingsHost.bundle,
                                            comment: "Button: lets Tabber take ⌘⇥ again after it was switched off.")
                                   : String(localized: "Try Again", table: SettingsHost.table, bundle: SettingsHost.bundle,
                                            comment: "Button: tries again to take ⌘⇥ for Tabber.")) { retry() }
                                .disabled(shortcut == .starting)
                        }
                    }
                    if stillUnavailable {
                        Text("Still unavailable.", tableName: SettingsHost.table, bundle: SettingsHost.bundle,
                             comment: "Shown and spoken after Try Again or Turn On didn't get ⌘⇥ for Tabber.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Picker(String(localized: "Switch between", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "Picker: whether the switcher lists apps or windows."),
                       selection: binding(.allWindows)) {
                    Text("Apps", tableName: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Switch between option: one item per app.").tag(false)
                    Text("Windows", tableName: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Switch between option: one item per window.").tag(true)
                }
                Picker(String(localized: "Windows layout", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "Picker: how Windows mode lays out items."),
                       selection: windowsLayoutBinding) {
                    Text("Icons", tableName: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Windows layout option: horizontal row of icons.").tag(WindowsLayoutStyle.icons)
                    Text("List", tableName: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Windows layout option: vertical list with window titles.").tag(WindowsLayoutStyle.list)
                }
                .disabled(!preferences.isAvailable(.windowsLayout))
            }
            // A footer only when there's something to say.
            if let footer = showFooter {
                Section { showToggles } header: { showHeader } footer: { footnote(footer) }
            } else {
                Section { showToggles } header: { showHeader }
            }
            Section {
                Picker(String(localized: "Restore windows", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "Picker: when switching to an app brings back its minimized window."),
                       selection: restoreOnSwitchBinding) {
                    Text("Always", tableName: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Restore windows option.").tag(RestoreMode.always)
                    Text("Only when ⌥ is held", tableName: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Restore windows option: only while the Option key is held.")
                        .tag(RestoreMode.withOption)
                }
                .disabled(!preferences.isAvailable(.restoreOnSwitch))
            } footer: {
                footnote(restoreFooter)
            }
            Section {
                LabeledContent {
                    ShortcutRecorder(
                        shortcut: preferences.backwardShortcut,
                        onChange: { model.set(.backwardShortcut($0), for: .backwardShortcut) },
                        onRecordingChange: { model.setRecordingShortcut($0) },
                        onValidationError: { error in
                            shortcutError = error
                            if let error { announce(validationMessage(for: error)) }
                        }
                    )
                } label: {
                    Text("Cycle backward", tableName: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Row label in Settings: shortcut to step backward while the switcher is open.")
                }
            } footer: {
                footnote(backwardShortcutFooter)
            }
            // Offered whenever access is off: titles, restoring a window, global scrolling, and W need it in any mode.
            if !isTrusted {
                Section {
                    accessibilityRow
                }
            } else if accessibilityStale {
                Section {
                    staleAccessibilityRow
                }
            }
            Section {
                Toggle(String(localized: "Open at login", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "Toggle: open Tabber when you log in."),
                       isOn: Binding(get: { LoginItemToggle.isOn(loginStatus) }, set: { model.setOpenAtLogin($0) }))
                    .disabled(!LoginItemToggle.isEnabled(loginStatus,
                                                         inApplicationsFolder: capabilities.isInApplicationsFolder))
                if !LoginItemToggle.isOn(loginStatus), !capabilities.isInApplicationsFolder {
                    footnote(String(localized: "Move Tabber to the Applications folder to open it at login.",
                                    table: SettingsHost.table, bundle: SettingsHost.bundle,
                                    comment: "Shown under Open at login when Tabber isn't in an Applications folder."))
                }
                if loginStatus == .requiresApproval {
                    HStack {
                        Text("Allow Tabber in Login Items to open it at login.",
                             tableName: SettingsHost.table, bundle: SettingsHost.bundle,
                             comment: "Shown when opening at login waits for the user's approval in System Settings.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(String(localized: "Open Login Items", table: SettingsHost.table, bundle: SettingsHost.bundle,
                                      comment: "Button: opens System Settings' Login Items.")) {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    }
                }
                Toggle(String(localized: "Show menu bar icon", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "Toggle: show Tabber's optional menu bar icon."),
                       isOn: binding(.showMenuBarIcon))
                Toggle(String(localized: "Pause switching", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "Toggle: pause Tabber and return ⌘⇥ to macOS."),
                       isOn: Binding(get: { shortcut.isPaused }, set: { model.setPaused($0) }))
                    .disabled(shortcut == .starting)
            }
            Section {
                Button(String(localized: "Quit Tabber", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "Button in Settings: quits Tabber, and Settings with it.")) { model.quitTabber() }
            } footer: {
                footnote(String(localized: "Open Tabber again to show these settings.",
                                table: SettingsHost.table, bundle: SettingsHost.bundle,
                                comment: "Footer under Quit Tabber: Tabber has no Dock icon, and its menu bar icon is optional."))
            }
        }
        .formStyle(.grouped)
        .frame(width: Self.width)
        .fixedSize()
        // VoiceOver hears when ⌘⇥ becomes Tabber's, or stops being.
        .onChange(of: shortcut) { _, status in
            guard status != .starting else { return }
            let message = status == .owned
                ? String(localized: "Tabber is using ⌘⇥.", table: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Spoken by VoiceOver when Tabber takes ⌘⇥ while Settings is open.")
                : message(for: status)
            if !message.isEmpty { announce(message) }
            if let before = retriedFrom {
                retriedFrom = nil
                finishRetry(from: before)
            }
        }
    }

    /// Why ⌘⇥ isn't Tabber's for the currently displayed status, or empty while it is.
    private var shortcutMessage: String {
        message(for: displayedShortcut)
    }

    /// Why ⌘⇥ isn't Tabber's, or empty while it is (or before the first attempt has a result).
    private func message(for status: ShortcutStatus) -> String {
        switch status {
        case .starting, .owned: ""
        case .takenElsewhere:
            String(localized: "Another app or macOS is using ⌘⇥.",
                   table: SettingsHost.table, bundle: SettingsHost.bundle,
                   comment: "Warning in Settings: ⌘⇥ is registered by something else.")
        case .switchedOff:
            String(localized: "Tabber is turned off, so ⌘⇥ uses the macOS app switcher.",
                   table: SettingsHost.table, bundle: SettingsHost.bundle,
                   comment: "Warning in Settings: Tabber's kill switch for taking ⌘⇥ is on.")
        case .restoreFailed:
            String(localized: "The macOS app switcher couldn’t be turned back on, so Tabber keeps handling ⌘⇥ for now, without its crash protection.",
                   table: SettingsHost.table, bundle: SettingsHost.bundle,
                   comment: "Warning in Settings: Tabber tried to give ⌘⇥ back to macOS (its crash protection kept failing, or Pause) but turning the macOS switcher back on failed. Tabber keeps answering ⌘⇥ and retries by itself; Try Again retries now after a Pause, or restarts the crash protection after a give-back.")
        case .unprotected:
            String(localized: "Tabber couldn’t start its crash protection, so ⌘⇥ uses the macOS app switcher for now.",
                   table: SettingsHost.table, bundle: SettingsHost.bundle,
                   comment: "Warning in Settings: Tabber's safeguard that gives ⌘⇥ back after a crash couldn't start or keep running, so Tabber left ⌘⇥ to macOS. Tabber retries by itself for about a minute after launch; Try Again retries now.")
        case let .untested(major):
            String(localized: "Tabber doesn’t support macOS \(major) yet, so ⌘⇥ uses the macOS app switcher.",
                   table: SettingsHost.table, bundle: SettingsHost.bundle,
                   comment: "Warning in Settings; the argument is the macOS major version, e.g. 28.")
        case let .safeMode(crashes):
            // Two is the usual case (the limit), said in words; more takes the catalog's plural.
            crashes == 2
                ? String(localized: "Tabber quit unexpectedly twice in 10 minutes, so ⌘⇥ uses the macOS app switcher until you click Try Again or 10 minutes pass.",
                         table: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Warning in Settings after two crashes in a row.")
                : String(localized: "Tabber quit unexpectedly \(crashes) times in 10 minutes, so ⌘⇥ uses the macOS app switcher until you click Try Again or 10 minutes pass.",
                         table: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Warning in Settings after several crashes in a row; the argument is how many.")
        }
    }

    /// Try Again or Turn On: asks Tabber to take ⌘⇥ again, and says if nothing changed.
    private func retry() {
        let before = shortcut
        Task {
            await model.request(.retry)
            // Taking ⌘⇥ waits for TabberGuard off Tabber's main thread: judge it once that's settled.
            if shortcut == .starting {
                retriedFrom = before
                return
            }
            finishRetry(from: before)
        }
    }

    /// The retry's outcome is known: say so if nothing changed.
    private func finishRetry(from before: ShortcutStatus) {
        guard shortcut == before else { return }
        stillUnavailable = true
        announce(String(localized: "Still unavailable.", table: SettingsHost.table, bundle: SettingsHost.bundle,
                        comment: "Shown and spoken after Try Again or Turn On didn't get ⌘⇥ for Tabber."))
        Task {
            try? await Task.sleep(for: Self.stillUnavailableDuration)
            stillUnavailable = false
        }
    }

    /// Has VoiceOver say `text` at once, even while Settings isn't the active app.
    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// What the chosen option does, or why the picker is off.
    private var restoreFooter: String {
        // Windows mode lists windows only: a chosen one always comes back, so the picker is off.
        if preferences.allWindows {
            return String(localized: "Choosing a minimized window always brings it back.",
                          table: SettingsHost.table, bundle: SettingsHost.bundle,
                          comment: "Footer under Restore windows in Windows mode, where the picker is grayed out: a chosen window always comes back.")
        }
        guard preferences.isAvailable(.restoreOnSwitch) else {
            return String(localized: "Turn on Minimized windows to use this.",
                          table: SettingsHost.table, bundle: SettingsHost.bundle,
                          comment: "Footer under Restore windows while Minimized windows is off.")
        }
        return preferences.restoreOnSwitch == .always
            ? String(localized: "Switching to an app whose windows are all minimized brings one back.",
                     table: SettingsHost.table, bundle: SettingsHost.bundle,
                     comment: "Footer under Restore windows, set to Always. If several are minimized, the app chooses which, as when it's clicked in the Dock.")
            : String(localized: "Hold ⌥ as you release ⌘ to bring back an app’s minimized window.",
                     table: SettingsHost.table, bundle: SettingsHost.bundle,
                     comment: "Footer under Restore windows, set to Only when ⌥ is held.")
    }

    private var backwardShortcutFooter: String {
        if let shortcutError { return validationMessage(for: shortcutError) }
        return preferences.backwardShortcut == .disabled
            ? String(localized: "Only ⌘⇧⇥ steps backward while the switcher is open.",
                     table: SettingsHost.table, bundle: SettingsHost.bundle,
                     comment: "Footer under Cycle backward when no extra shortcut is set.")
            : String(localized: "Press this shortcut while the switcher is open to step backward, in addition to ⌘⇧⇥.",
                     table: SettingsHost.table, bundle: SettingsHost.bundle,
                     comment: "Footer under Cycle backward when a shortcut is set.")
    }

    private func validationMessage(for error: ShortcutValidationError) -> String {
        switch error {
        case .missingCommand:
            String(localized: "Include ⌘ in the shortcut.",
                   table: SettingsHost.table, bundle: SettingsHost.bundle,
                   comment: "Validation message under Cycle backward when a recorded key lacks Command.")
        case .reserved:
            String(localized: "That shortcut is already used while the switcher is open.",
                   table: SettingsHost.table, bundle: SettingsHost.bundle,
                   comment: "Validation message under Cycle backward when a recorded shortcut conflicts with another switcher key.")
        }
    }

    /// The Show section's footer: only while a toggle there is linked to another, or unavailable.
    private var showFooter: String? {
        var sentences: [String] = []
        if minimizedActsWithAllDesktops {
            sentences.append(String(localized: "Without Accessibility access, Minimized windows and Apps on all desktops change together.",
                                    table: SettingsHost.table, bundle: SettingsHost.bundle,
                                    comment: "Footer under Show, when the Minimized windows and Apps on all desktops toggles are linked: Tabber can't tell the two apart without Accessibility access (or its private spaces reader)."))
        }
        if !canSeeFullScreen {
            sentences.append(String(localized: "Full-screen apps follow Apps on all desktops on this Mac.",
                                    table: SettingsHost.table, bundle: SettingsHost.bundle,
                                    comment: "Footer under Show, when the Full-screen apps toggle is unavailable."))
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// A section's footer note, in the secondary style.
    private func footnote(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var showHeader: some View {
        Text("Show", tableName: SettingsHost.table, bundle: SettingsHost.bundle,
             comment: "Settings section header: which apps the switcher lists.")
    }

    /// The toggles under Show.
    @ViewBuilder private var showToggles: some View {
        Toggle(String(localized: "Minimized windows", table: SettingsHost.table, bundle: SettingsHost.bundle,
                      comment: "Toggle under Show: list apps whose windows are all minimized."),
               isOn: together(binding(.showMinimized), with: binding(.allDesktops)))
        Toggle(String(localized: "Hidden apps", table: SettingsHost.table, bundle: SettingsHost.bundle,
                      comment: "Toggle under Show: list hidden apps."), isOn: binding(.showHidden))
        Toggle(String(localized: "Apps on all desktops", table: SettingsHost.table, bundle: SettingsHost.bundle,
                      comment: "Toggle under Show: list apps whose windows are on other desktops."),
               isOn: together(binding(.allDesktops), with: binding(.showMinimized)))
        Toggle(String(localized: "Full-screen apps", table: SettingsHost.table, bundle: SettingsHost.bundle,
                      comment: "Toggle under Show: list apps in full screen."),
               isOn: binding(.showFullScreen))
            .disabled(!canSeeFullScreen)
        // Stored the other way round (`hideAppsWithoutWindows`, off by default), shown as the
        // other Show toggles are: on by default, uncheck to narrow.
        Toggle(String(localized: "Include windowless apps",
                      table: SettingsHost.table, bundle: SettingsHost.bundle,
                      comment: "Toggle under Show: list apps that have no window open at all. Checked by default, as macOS's switcher lists them."),
               isOn: inverted(binding(.hideAppsWithoutWindows)))
            .disabled(!preferences.isAvailable(.hideAppsWithoutWindows))
    }

    /// Shown whenever Tabber lacks Accessibility access. Asked for before (and so off
    /// now, or turned off since): a warning with a way to the Accessibility list. Never
    /// asked for: what it's for, and the button to ask.
    @ViewBuilder private var accessibilityRow: some View {
        if accessRequested {
            HStack {
                Label(String(localized: "Accessibility access is off, so window titles, restoring minimized windows, global scrolling, and the W key don’t work.",
                             table: SettingsHost.table, bundle: SettingsHost.bundle,
                             comment: "Warning in Settings after Tabber asked for Accessibility access and doesn't have it."),
                      systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(String(localized: "Open Settings…", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "Button: opens System Settings' Accessibility list.")) { openAccessibilityPane() }
            }
        } else {
            HStack {
                Text("Window titles, restoring minimized windows, global scrolling, and the W key need Accessibility access.",
                     tableName: SettingsHost.table, bundle: SettingsHost.bundle,
                     comment: "Explains the Allow Access button, before Tabber has asked for Accessibility access.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(String(localized: "Allow Access…", table: SettingsHost.table, bundle: SettingsHost.bundle,
                              comment: "Button: asks macOS for Accessibility access.")) { requestAccess() }
            }
        }
    }

    /// Shown while Tabber is allowed but macOS refuses its Accessibility calls: the grant
    /// most likely belongs to an earlier signature. Removing Tabber from the list and adding it again
    /// fixes it; the button opens the list (never a menu path, which changes between releases).
    private var staleAccessibilityRow: some View {
        HStack {
            Label(String(localized: "Accessibility access isn’t working, often after an update. Remove Tabber from the list, add it again, and reopen Tabber.",
                         table: SettingsHost.table, bundle: SettingsHost.bundle,
                         comment: "Warning in Settings when Tabber is allowed Accessibility access but macOS refuses its calls, usually because the grant belongs to an earlier build. \"The list\" is the one the Open Settings… button beside it opens."),
                  systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(String(localized: "Open Settings…", table: SettingsHost.table, bundle: SettingsHost.bundle,
                          comment: "Button: opens System Settings' Accessibility list.")) {
                openAccessibilityPane()
            }
        }
    }

    /// Full-screen apps are told apart only through the private spaces reader;
    /// without it they're among the windows "Apps on all desktops" lists.
    private var canSeeFullScreen: Bool {
        capabilities.canSeparateMinimized && !capabilities.privateSpacesDisabled
    }

    /// Minimized windows and other desktops' windows look the same only without both
    /// readers: the private spaces reader (missing, or its kill switch on) and
    /// Accessibility, whose reader tells them apart by `AXMinimized`.
    private var minimizedActsWithAllDesktops: Bool {
        (!capabilities.canSeparateMinimized || capabilities.privateSpacesDisabled) && !isTrusted
    }

    /// While the two can't be told apart, switching one switches both.
    private func together(_ setting: Binding<Bool>, with partner: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { setting.wrappedValue },
                set: { isOn in
                    setting.wrappedValue = isOn
                    if minimizedActsWithAllDesktops { partner.wrappedValue = isOn }
                })
    }

    /// The opposite of `setting`: a checkbox shown on for a preference stored as off.
    private func inverted(_ setting: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { !setting.wrappedValue }, set: { setting.wrappedValue = !$0 })
    }

    /// Only ever from the Allow Access button: Tabber asks macOS for Accessibility access
    /// once (showing macOS's prompt). Subsequent attempts use Open Settings… directly.
    private func requestAccess() {
        Task {
            await model.request(.requestAccess)
        }
    }

    /// Opens System Settings' Accessibility list; a failure is logged, as there's nothing else to open.
    private func openAccessibilityPane() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        NSWorkspace.shared.open(Self.accessibilityPane, configuration: configuration) { _, error in
            if let error {
                Self.log.error("""
                    Couldn't open System Settings' Accessibility list: \((error as NSError).domain, privacy: .public) \
                    \((error as NSError).code, privacy: .public)
                    """)
            }
        }
    }

    // MARK: - Tabber's state

    /// Whether ⌘⇥ is Tabber's, and if not, why.
    private var shortcut: ShortcutStatus { model.state.shortcut }
    /// The shortcut status shown in the warning banner, kept steady across `.starting`.
    private var displayedShortcut: ShortcutStatus { model.displayedShortcut }
    private var preferences: SettingsPreferences { model.state.preferences }
    private var capabilities: SettingsCapabilities { model.state.capabilities }
    /// Whether Tabber has Accessibility access.
    private var isTrusted: Bool { model.state.isTrusted }
    /// Whether that access looks stale (granted, but refused).
    private var accessibilityStale: Bool { model.state.accessibilityStale }
    /// Whether macOS's one-time Accessibility alert has been asked for.
    private var accessRequested: Bool { model.state.accessRequested }
    private var loginStatus: LoginItemStatus { model.state.openAtLogin }

    /// A toggle's or picker's binding to one of the preferences, through Tabber.
    private func binding(_ preference: SettingsPreference) -> Binding<Bool> {
        Binding(get: {
            if case let .bool(isOn) = model.state.preferences[preference] { isOn } else { false }
        }, set: { isOn in
            model.set(.bool(isOn), for: preference)
        })
    }

    private var restoreOnSwitchBinding: Binding<RestoreMode> {
        Binding(get: { model.state.preferences.restoreOnSwitch },
                set: { model.set(.restoreMode($0), for: .restoreOnSwitch) })
    }

    private var windowsLayoutBinding: Binding<WindowsLayoutStyle> {
        Binding(get: { model.state.preferences.windowsLayout },
                set: { model.set(.windowsLayout($0), for: .windowsLayout) })
    }
}
