# Architecture, Private APIs & Signing

## Signing and Accessibility grants

Debug builds run as **Tabber Debug** (`com.picardas.Tabber.debug`) and Release builds as **Tabber** (`com.picardas.Tabber`), each with its own preferences and Accessibility grant. Only the first launched copy owns `⌘⇥`; launching another opens the running instance's Settings. If the running copy can't be verified as the same app (for example an ad-hoc build next to a team-signed one), the new copy leaves `⌘⇥` and its saved state alone and asks whether to keep the running copy or quit it and use the new one.

Signing is configured at the project level in `Config/Tabber.xcconfig` using ad-hoc signing (`CODE_SIGN_IDENTITY = -`) by default so a fresh clone builds immediately. Because macOS ties Accessibility (TCC) grants to a code signature, ad-hoc rebuilds can lose Accessibility permission. To preserve the grant across rebuilds, create `Config/Local.xcconfig` (git-ignored):

```xcconfig
CODE_SIGN_STYLE = Manual
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = <your team ID>
```

If Accessibility stops working after changing signing identities or reinstalling, remove Tabber in **System Settings › Privacy & Security › Accessibility** and re-add it, or run:

```bash
tccutil reset Accessibility com.picardas.Tabber       # Release
tccutil reset Accessibility com.picardas.Tabber.debug # Debug
```

Release builds set `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` so `get-task-allow` never ships. Because Tabber runs unsandboxed and uses private APIs, it is distributed outside the Mac App Store.

## Design notes

- **Permissions & timeouts.** None by default: `⌘⇥` uses a Carbon hot key, modifier flags are checked only while the switcher is open, and Tabber never reads keystrokes or screen pixels. Opt-in Accessibility reads window titles, minimized state, bounds, and window-server IDs (`_AXUIElementGetWindow`), raises/unminimizes windows off the main thread, and presses `kAXCloseButtonSubrole` for `W` (never reading `AXValue`). Window titles are read only in Windows mode, kept in memory for at most 60 s after an app's last read, purged immediately on lock/session switch via `WindowDetails.reset()`, and never logged or saved. Each app read has a 50 ms Accessibility timeout (80 ms overall budget); slow apps fall back to a cached read (<=60 s) and retry in the background, while unresponsive apps are skipped for 30 s. Revoking Accessibility falls back cleanly to app names and numbers.
- **Taking over `⌘⇥`, `TabberGuard`, and safe mode.** Because macOS provides no public API to disable the system switcher, Tabber looks up `CGSSetSymbolicHotKeyEnabled` / `CGSIsSymbolicHotKeyEnabled` / `CGSGetSymbolicHotKeyValue` at runtime for hot keys `1` (`⌘⇥`) and `2` (`⌘⇧⇥`), plus hot key `27` (*Move focus to next window*) suspended temporarily during a session or shortcut recording when overlapping the backward shortcut, only while `TabberGuard` is ready to restore it (never while paused, in safe mode, or with `switcher.disableTakeover`). Tabber disables the system switcher first and registers its hot keys, re-enabling the system switcher on failure and restoring saved state on quit (including `SIGTERM`) or Pause. If turning the system switcher back on fails when Tabber lets go of `⌘⇥` (`TabberGuard` lost for good, or Pause), Tabber keeps answering `⌘⇥` itself, without crash protection, retries the restore (backing off to every 5 minutes), and Settings says so. A Pause caught this way shows as paused; *Resume* drops the hand-back and takes `⌘⇥` as any start does (`TabberGuard` first, then the system switcher off again), and *Try Again* retries the restore after a Pause or takes `⌘⇥` back after a give-back. If that takeover fails, `⌘⇥` is handed back the same way. A start that `TakeoverGate` blocks (the kill switch, an untested macOS, safe mode) never takes `⌘⇥` back meanwhile: the hand-back goes on and ends in that block's status. A restore left over from a crashed run that fails at launch is retried on the same schedule, only while `⌘⇥` isn't Tabber's. `TabberGuard` must be running before takeover; if Tabber crashes, is killed (`kill -9`), or is force-quit, `TabberGuard` restores `⌘⇥` immediately (if `TabberGuard` cannot start or exits unexpectedly three times, `⌘⇥` stays with macOS). Two unexpected exits within 10 minutes trigger **safe mode**, keeping `⌘⇥` on the system switcher and opening Settings until *Try Again* is clicked or 10 minutes elapse. Gated to macOS 27 with kill switch `switcher.disableTakeover`.
- **Hardened Runtime & isolated helpers.** All four targets (`Tabber`, `TabberGuard`, `TabberCalendarIcon`, `TabberSettings`) run unsandboxed with Hardened Runtime in Debug and Release and empty entitlements (no Mach-lookup, JIT, or dyld exceptions, and `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` in Release). Helpers spawn via `posix_spawn` with `POSIX_SPAWN_CLOEXEC_DEFAULT`, `POSIX_SPAWN_SETPGROUP`, and reset signal handlers, communicating strictly over stdin/stdout pipes. Because Tabber is unsandboxed, `Q` terminates apps directly via `NSRunningApplication.terminate()` without Accessibility, never Finder, which macOS doesn't quit either (`SessionActions.mayQuit`). Single-instance handover verifies the rival's code signature via Security.framework, looked up by audit token (an Apple-issued certificate for the same Team ID, or the same CDHash for ad-hoc builds); a rival that fails verification blocks takeover rather than being ignored.
- **Session lifecycle, energy & switching.** Session hot keys (`Esc`, `Q`, `H`, `W`, `⌘,`, `←`/`→`/`↑`/`↓`, backward shortcut, and swallowed `⌘M` and, in Apps/Windows Icons modes, `⌘↑`/`⌘↓`; `W` is taken in every mode but acts only on a window's item, so in Apps mode `⌘W` does nothing) are registered only while open and unregistered immediately when the session closes (restoring hot key `27`). Nothing polls when closed: Tabber wakes only on app switches for MRU order. Opening takes one window snapshot; a 10 ms tick timer runs only during an active session (dropping to a 50 ms safety poll once the shown panel handles modifier release directly). The panel is reused across sessions and drops its icon cache when hidden. Activation retries once through Launch Services if macOS declines.
- **Rebuilt Dock glass & crash latch.** Public `NSGlassEffectView` cannot select the Dock's `"appSwitcher"` material or blend the selection highlight, so Tabber rebuilds the Dock's Core Animation layer tree (`CABackdropLayer`, `CASDFLayer`, filters) with values measured on macOS 27.2, validating every private class, setter, argument type, and filter input before use and falling back to tinted clear glass otherwise. Accessibility display options (Increase Contrast, Reduce Transparency, Show borders, Liquid Glass slider) are read on each `⌘⇥`. A build-scoped crash latch (`switcher.dockGlassPending`) skips rebuilt glass after a crash on the same macOS and Tabber build.
- **`TabberCalendarIcon`.** Renders Calendar's dated icon via `CalendarUIKit` inside an isolated helper that runs briefly once per day, keeping the private framework out of Tabber. Three consecutive failures or a crash latch (`switcher.calendarIconPending`) fall back to the standard icon.
- **SkyLight spaces, tags & remote AX scan.** Read-only SkyLight calls (`SLSMainConnectionID`, `SLSGetActiveSpace`, `SLSCopyManagedDisplaySpaces`, `SLSCopyWindowsWithOptionsAndTags`) run off the main thread (30 ms timeout) on macOS 27 to distinguish minimized windows from other-desktop/full-screen windows without Accessibility. A batched SkyLight tag query (`SLSWindowQueryWindows` / `SLSWindowIteratorGetTags`) filters kept-closed windows (e.g., Activity Monitor) and full-screen title bars. In Windows mode, Tabber retains seen `AXUIElement`s by window ID and optionally scans remote tokens (`_AXUIElementCreateWithRemoteToken`) in the background between sessions for windows on other desktops or full screen.
- **Screen lock.** `SessionLock` tracks `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` and `NSWorkspace` `.sessionDidResignActive` / `.sessionDidBecomeActive` alongside `CGSessionCopyCurrentDictionary` (`CGSSessionScreenIsLocked`) to block hot keys while locked or switched away, cancelling read-ahead, calling `WindowDetails.reset()`, and ending any open session.

## Private APIs

Every private call is gated by `PrivateAPIGate` (kill switch → macOS major version check → runtime symbol/signature check) and falls back cleanly. Enable-only restores (`NativeSwitcher.restore`, `TabberGuard`) skip the gate on purpose, so a leftover marker is restored on any macOS.

| Private API | Purpose | Fallback if missing or disabled |
|---|---|---|
| `CGSSetSymbolicHotKeyEnabled`, `CGSIsSymbolicHotKeyEnabled`, `CGSGetSymbolicHotKeyValue` | Toggle system `⌘⇥`/`⌘⇧⇥` (`1`, `2`) and suspend hot key `27` while open/recording | `⌘⇥` stays with macOS if `1`/`2` fail; if re-enabling them fails, Tabber keeps `⌘⇥` and retries; `27` suspended only while `TabberGuard` is ready and restored on session/record end; `TabberGuard` restores it on crash; otherwise the recorder can't capture 27's key (*Reset to default* still sets ⌘`) |
| Core Animation `CABackdropLayer`, `CASDFLayer`, `glassBackground`/`vibrantColorMatrix`, `plusD`/`plusL` | Native switcher glass and selection highlight | Public clear glass tinted to closest match |
| CalendarUIKit `CUIKIcon` | Calendar's live dated icon (in `TabberCalendarIcon`) | Calendar's standard icon |
| SkyLight `SLSMainConnectionID`, `SLSGetActiveSpace`, `SLSCopyManagedDisplaySpaces`, `SLSCopyWindowsWithOptionsAndTags` | Distinguish minimized vs other-desktop/full-screen windows | Accessibility if granted; otherwise *Minimized windows* and *Apps on all desktops* act together |
| SkyLight `SLSWindowQueryWindows`, `SLSWindowQueryResultCopyWindows`, `SLSWindowIteratorAdvance`, `SLSWindowIteratorGetWindowID`, `SLSWindowIteratorGetTags` | Filter kept-closed windows and full-screen title bars | Falls back to window list alone |
| Accessibility `_AXUIElementGetWindow` | Match `AXUIElement` windows to window-server IDs | No window titles; choosing activates the app |
| Accessibility `_AXUIElementCreateWithRemoteToken` | Titles/actions for other-desktop and full-screen windows | Those windows show app name + number; choosing activates app |
| `CGSSessionScreenIsLocked` | Early locked-screen check before lock notifications arrive | Explicit lock/console-session notifications still block and reset `WindowDetails` |
| Accessibility subrole `AXProcessSwitcherList` | Native VoiceOver list announcement | Label only; no behavioral change |

## Kill switches

Disable any private integration for a single launch via arguments (`open -a Tabber --args -switcher.disableDockGlass YES`) or persistently in `com.picardas.Tabber` (or `com.picardas.Tabber.debug`), then relaunch:

| Key | What it disables | Turn off | Undo |
|---|---|---|---|
| `switcher.disableTakeover` | `⌘⇥` takeover and hot key `27` suspension (Settings offers *Turn On*) | `defaults write com.picardas.Tabber switcher.disableTakeover -bool YES` | `defaults delete com.picardas.Tabber switcher.disableTakeover` |
| `switcher.disableDockGlass` | Rebuilt Dock glass (uses public fallback) | `defaults write com.picardas.Tabber switcher.disableDockGlass -bool YES` | `defaults delete com.picardas.Tabber switcher.disableDockGlass` |
| `switcher.disableCalendarIcon` | Calendar's live dated icon | `defaults write com.picardas.Tabber switcher.disableCalendarIcon -bool YES` | `defaults delete com.picardas.Tabber switcher.disableCalendarIcon` |
| `switcher.disablePrivateSpaces` | SkyLight space reader | `defaults write com.picardas.Tabber switcher.disablePrivateSpaces -bool YES` | `defaults delete com.picardas.Tabber switcher.disablePrivateSpaces` |
| `switcher.disableWindowTags` | SkyLight batched window tags | `defaults write com.picardas.Tabber switcher.disableWindowTags -bool YES` | `defaults delete com.picardas.Tabber switcher.disableWindowTags` |
| `switcher.disableAXWindowID` | `_AXUIElementGetWindow` ID matching | `defaults write com.picardas.Tabber switcher.disableAXWindowID -bool YES` | `defaults delete com.picardas.Tabber switcher.disableAXWindowID` |
| `switcher.disableAXRemoteWindows` | `_AXUIElementCreateWithRemoteToken` sweep | `defaults write com.picardas.Tabber switcher.disableAXRemoteWindows -bool YES` | `defaults delete com.picardas.Tabber switcher.disableAXRemoteWindows` |
| `switcher.disableScrollTap` | Active scroll-wheel event tap (panel-only scroll) | `defaults write com.picardas.Tabber switcher.disableScrollTap -bool YES` | `defaults delete com.picardas.Tabber switcher.disableScrollTap` |
| `switcher.disableModifierCommit` | Direct modifier release on panel (keeps 10 ms poll) | `defaults write com.picardas.Tabber switcher.disableModifierCommit -bool YES` | `defaults delete com.picardas.Tabber switcher.disableModifierCommit` |

Reset build-scoped crash latches manually while Tabber is quit:

```bash
defaults delete com.picardas.Tabber switcher.dockGlassPending
defaults delete com.picardas.Tabber switcher.calendarIconPending
```

## Testing & logs

- **Headless unit tests (`Model/` & `Shared/` + `Tools/fixtures/recorded/sessions/`):**
  ```bash
  Tools/test-unit.sh
  Tools/test-unit.sh --sanitize=thread
  ```
- **Full Xcode test suite:** Open `Tabber.xcodeproj` and press **⌘U** (`Tabber.xctestplan`, **Default** and **Thread Sanitizer**). Debug test runs skip hot-key takeover.
- **Logs** (subsystem `com.picardas.Tabber`, private redaction for app names and user text):
  ```bash
  log stream --level debug --predicate 'subsystem == "com.picardas.Tabber"'
  ```

## Project layout

```
Tabber/
  App/                  Entry point, AppDelegate, optional menu bar item
  Model/                Pure Foundation logic (SwiftPM-tested): window rules, MRU, session state, layout, glass metrics, prefs, gates
  Switcher/             Panel window, icon strip, Windows List, chevrons, DockGlass, FallbackGlass, VoiceOver
  System/               AppKit, Accessibility, Carbon hot keys, SkyLight boundary, helper/Settings IPC
  Settings/             Shortcut state, Pause state, and capabilities snapshot for Settings
Shared/                 Shared across Tabber, helpers, and TabberSettings (IPC pipes, gates, prefs, logging)
TabberGuard/            Helper restoring system ⌘⇥ on abnormal exit
TabberCalendarIcon/     Helper rendering Calendar's dated icon
TabberSettings/         Settings UI helper process
TabberTests/            Swift Testing unit test suite
Config/                 Tabber-Info.plist and Tabber.xcconfig (Local.xcconfig is git-ignored)
Tools/                  test-app.sh, test-unit.sh, harness/, fixtures/recorded/
docs/                   Documentation and images/ screenshots
```
