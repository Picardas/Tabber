# Security Policy

## Reporting a vulnerability

Report security or privacy issues privately via **GitHub Security Advisories** (*Security › Advisories › Report a vulnerability*). Include your macOS version, Tabber version/build, reproduction steps, and redacted output from `log stream --level debug --predicate 'subsystem == "com.picardas.Tabber"'` (never attach logs or screenshots with personal window titles).

## Accessibility & Event Tap FAQ

- **By default (no Accessibility permission):** Tabber requests no permissions at install or launch. It registers Carbon hot keys for `⌘⇥` and `⌘⇧⇥` (plus session keys only while open), reads window-server metadata (PID, layer, bounds, on-screen status, space/tags), checks modifier flags only while the switcher is open to detect `⌘` release, and handles `Q` via `NSRunningApplication.terminate()`.
- **When you opt in to Accessibility** (*Allow Access…* in Settings):
  - *Window titles & metadata (Windows mode):* Reads `AXWindows`, `AXRole`, `AXTitle`, `AXMinimized`, `AXPosition`, `AXSize`, and IDs via `_AXUIElementGetWindow` (plus `_AXUIElementCreateWithRemoteToken` when enabled). Titles are queried only in Windows mode, kept strictly in memory (<=60 s after an app's last read, and cleared immediately via `WindowDetails.reset()` on leaving Windows mode, revoking permission, screen lock, or console-session switch), and never saved to disk or logged (logs record counts only).
  - *Window actions:* Raises, focuses, or unminimizes the selected window (`AXRaise`, `kAXMinimizedAttribute`, `kAXMainAttribute`), sets the target app frontmost (`kAXFrontmostAttribute`) as a one-off retry when macOS declines a regular activation, or presses its close button for `W` (`kAXCloseButtonAttribute` verified as `kAXCloseButtonSubrole`).
  - *Scroll-wheel tap (`ScrollTap`):* Lazily creates a `CGEvent.tapCreate` tap listening **only** for `.scrollWheel` events on a dedicated thread, enabled strictly from panel show until session end and swallowing scroll events only while `⌘` is held.
- **What Tabber NEVER accesses:** No keyboard `CGEventTap` or keylogging (session keys are temporary Carbon hot keys); no `kAXValueAttribute`, text fields, or document contents; no Screen Recording (`SCShareableContent` or pixel capture); no network connections or telemetry (`Tabber/PrivacyInfo.xcprivacy`: `NSPrivacyTracking = false`, `NSPrivacyCollectedDataTypes = []`).

## Private API guards, crash latches & kill switches

- **Strict gating (`PrivateAPIGate.order`):** Every private call checks (1) its kill switch (`PrefKey.disable*`), (2) `supportedMajors = 27...27` against `MacOS.major`, and (3) runtime `dlsym` / Objective-C type encodings (`Shared/ObjCSignature.swift`), failing closed to public behavior. Enable-only restores (`NativeSwitcher.restore`, `TabberGuard`) skip the gate on purpose, so a leftover marker is restored on any macOS. `AXWindowIDCheck` and `RemoteWindowsHealth` verify returned IDs and remote sweeps at runtime.
- **Screen-lock protection (`SessionLock`):** Tracks `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` and `NSWorkspace` `.sessionDidResignActive` / `.sessionDidBecomeActive` alongside `CGSessionCopyCurrentDictionary` (`CGSSessionScreenIsLocked`) to block sessions/actions while locked or switched away, cancel read-ahead, and purge `WindowDetails.reset()`.
- **Crash latches & safe mode:** `LaunchGuard` records `app.running` and `app.recentCrashes`; two unexpected exits within 10 minutes enter safe mode (leaving `⌘⇥` with macOS until reset or 10 minutes pass). `TabberGuard` runs alongside takeover to restore `⌘⇥`/`⌘⇧⇥` (and hot key `27` when Tabber suspended it) immediately on crash, `kill -9`, or Force Quit. `DockGlassGate` (`switcher.dockGlassPending`) and `CalendarIconGate` (`switcher.calendarIconPending`) record build-scoped crash latches.
- **Kill switches:** All 9 private integrations (`disableTakeover`, `disableDockGlass`, `disableCalendarIcon`, `disablePrivateSpaces`, `disableWindowTags`, `disableAXWindowID`, `disableAXRemoteWindows`, `disableScrollTap`, `disableModifierCommit`) can be disabled independently via launch arguments or `defaults write`; see [docs/architecture.md#kill-switches](docs/architecture.md#kill-switches).

## Hardened Runtime, entitlements & isolation

- **Zero entitlements:** All four targets (`Tabber`, `TabberGuard`, `TabberCalendarIcon`, `TabberSettings`) run unsandboxed with **Hardened Runtime** and empty entitlements (`<dict/>`)—no Mach-lookup, JIT, unsigned-memory, or dyld exceptions, and `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` in Release (`XCTestConfigurationFilePath` bypass is `#if DEBUG` only). Distributed outside the Mac App Store.
- **Process spawning (`HelperRun`):** Helpers launch via `posix_spawn` with `POSIX_SPAWN_CLOEXEC_DEFAULT`, `POSIX_SPAWN_SETPGROUP`, and reset signals, communicating strictly over stdin/stdout pipes.
- **Handover verification (`TabberIdentity`):** Single-instance handover verifies both processes via Security.framework (`SecCodeCopySelf`, `SecCodeCopyGuestWithAttributes`, `SecCodeCheckValidity`, `SecCodeCopyStaticCode`, `SecCodeCopySigningInformation`), requiring valid signatures with a matching non-empty Team ID (or matching CDHash when ad-hoc).
