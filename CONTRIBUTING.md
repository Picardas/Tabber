# Contributing to Tabber

## Prerequisites, Build & Test

Requires **macOS 27+** and **Xcode 27.2+** (Swift 6). Open `Tabber.xcodeproj` and press **⌘R** to run **Tabber Debug** (`com.picardas.Tabber.debug`). For signing details and `Config/Local.xcconfig` (to keep Accessibility grants across rebuilds), see [docs/architecture.md](docs/architecture.md).

```bash
Tools/test-unit.sh                  # Pure-Foundation Model/ & Shared/ + recorded-session replays
Tools/test-unit.sh --sanitize=thread
# Or press ⌘U in Tabber.xcodeproj for the full TabberTests suite (Tabber.xctestplan)
```

Keep new business logic in `Tabber/Model/` free of AppKit so `Tools/test-unit.sh` stays headless.

## Architecture & Swift Conventions

- **Boundaries:** Pure Foundation logic lives in `Tabber/Model/`; code shared with helpers lives in `Shared/`; all direct OS and private-API calls stay in `Tabber/System/` or `Tabber/Switcher/DockGlass.swift` (see [docs/architecture.md](docs/architecture.md) for the full directory layout).
- **Swift 6 & MainActor isolation:** Both Xcode (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`) and the SwiftPM harness (`.defaultIsolation(MainActor.self)`) default to `@MainActor`. Both also build with approachable concurrency (`SWIFT_APPROACHABLE_CONCURRENCY = YES`; the harness enables its `NonisolatedNonsendingByDefault` and `InferIsolatedConformances`), so a `nonisolated` async function runs on its caller's actor unless marked `@concurrent`. Mark pure value types, state machines, and background helpers explicitly `nonisolated` and `Sendable`.
- **Structure & spelling:** One primary type per file with a concise `///` doc comment. Use US English in code, comments, and docs (the persisted key string `"switcher.showMinimised"` is kept only for backwards compatibility).
- **Logging:** Use `Logger(category:)` from `Shared/Log.swift` (subsystem `com.picardas.Tabber`) with explicit `privacy:` on every interpolation—`.private` for app names, window titles, and user text; `.public` for counts, enums, and `NSError` domain/code. Never log window titles or third-party `localizedDescription`.
- **Preferences:** Define keys in `PrefKey` (`<area>.<name>`) and defaults once in `PrefDefault`, registered at launch. Kill switches follow `switcher.disable<Feature>`.
- **Swift Testing:** Write unit tests in `TabberTests/` (`import Testing`, `@Suite`, `@Test`, one `<Type>Tests.swift` per type with sentence-style names). Tests touching `UserDefaults` must use a `TestDefaults` suite (`TestSupport.swift`) and call `remove()` before returning; it lives in its own temporary folder, so nothing is left in Library/Preferences. Run with `KEEP_TEST_DEFAULTS=1` (`TEST_RUNNER_KEEP_TEST_DEFAULTS=1` for `Tools/test-app.sh`) to keep the suites and print their paths.

## Private APIs, Guards & Fixtures

Any private API or undocumented SPI requires strong justification and must satisfy:

1. **Strict gate order (`PrivateAPIGate.order`):** Kill switch (`PrefKey.disable*`) → macOS major-version gate (`supportedMajors` vs `MacOS.major`) → runtime symbol/signature check (`dlsym` or `ObjCSignature`).
2. **Graceful fallback & crash protection:** Missing symbols, changed signatures, or untested macOS versions must fail closed to public behavior. Global-state or private-UI integrations add crash latches or supervision (`LaunchGuard`, `TabberGuard`, `DockGlassGate`, `CalendarIconGate`).
3. **Documentation:** Document every private API, fallback, and kill switch in [docs/architecture.md](docs/architecture.md) and [SECURITY.md](SECURITY.md), and re-verify before expanding `supportedMajors`.
4. **Synthetic fixtures & no secrets:** All fixtures in `Tools/fixtures/recorded/`, test inputs in `TabberTests/`, and screenshots in `docs/images/` must use synthetic, anonymized data. Never commit `Config/Local.xcconfig`, team IDs, certificate hashes, or local paths.
