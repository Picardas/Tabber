# Tabber

A `⌘⇥` app switcher for macOS that matches the native Dock switcher and optionally switches between individual windows.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/switcher-apps-dark.png">
    <img src="docs/images/switcher-apps-light.png" width="640" alt="Tabber's switcher: a glass panel of six app icons, the second selected, with its name underneath">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/switcher-windows-dark.png">
    <img src="docs/images/switcher-windows-light.png" width="640" alt="Windows mode: one item per window, the selected window's title underneath">
  </picture>
</p>

## Features

- **Native Dock-glass fidelity & optional menu bar icon:** Rebuilds the Dock's Core Animation glass panel and selection highlight (with public fallback glass), live Calendar date icon, VoiceOver announcements, and an optional menu bar icon with a Pause toggle.
- **Apps or Windows (Icons or List):** Switch apps like the native switcher or list individual windows in a horizontal **Icons** strip or vertical **List** with state cues (minimized, hidden, full-screen, other desktop).
- **Granular Show filters:** Separate toggles for minimized windows, hidden apps, apps on all desktops, full-screen apps, and windowless apps, plus Stage Manager and full-screen desktop rules.
- **Power shortcuts:** `⌘⇥` and `⌘⇧⇥`, a rebindable backward shortcut defaulting to `⌘`+`` ` `` (suspending conflicting system hot key `27` while open), `←`/`→`/`↑`/`↓`, `Esc`, `Q` (quit), `W` (close window), `H` (hide), `⌘,`, pointer/scroll-wheel stepping, and Secure Event Input support.
- **Zero default permissions / opt-in Accessibility:** Requests no permissions at install or launch; opt in to Accessibility in Settings only when you want window titles, per-window raise/unminimize/`W`, and screen-wide scroll stepping.
- **Crash-safe `⌘⇥` takeover:** Supervised by `TabberGuard` to restore the native `⌘⇥` switcher immediately on crash or `kill -9`, backed by automatic safe mode after repeated unexpected exits.

## Requirements & Quick Start

- **macOS 27** or later
- **Xcode 27.2** or later

```bash
open Tabber.xcodeproj   # Press ⌘R to build and run Tabber Debug
```

Ad-hoc signing works out of the box. To preserve Accessibility grants across rebuilds, create a git-ignored `Config/Local.xcconfig` with your `Apple Development` signing identity and team ID (see [Signing and Accessibility grants](docs/architecture.md#signing-and-accessibility-grants)).

Run the pure-Foundation headless unit tests (including recorded-session replays) via SwiftPM:

```bash
Tools/test-unit.sh
```

## More docs

- [Features & Shortcuts](docs/features.md) — filters, Apps/Windows Icons & List modes, shortcuts, and Settings
- [Architecture, Private APIs & Signing](docs/architecture.md) — signing, design notes, private APIs, kill switches, testing, and layout
- [Security](SECURITY.md) — permissions, data handling, guards, Hardened Runtime, and vulnerability reporting
- [Contributing](CONTRIBUTING.md) — contributor workflow, Swift 6 rules, logging, and fixture guidelines
