# Features & Shortcuts

Tabber replaces the built-in `⌘⇥` switcher on the same shortcut and matches its look: a glass panel of icons, the selected item on a rounded square with its name underneath, and Calendar showing today's date. No window previews, no Dock icon, and no menu bar item unless you turn it on.

## App & Window Listing

- **Every app, as natively.** By default Tabber lists every app macOS's switcher does: each app with a Dock icon, whether its windows are on this desktop or another, minimized, hidden or full screen, or it has none open (such as Finder or Preview with every window closed). Apps without a Dock icon (menu bar apps, overlays) aren't listed, even with a full-screen window. Floating and modal windows count too (Phone and FaceTime show theirs as a panel while frontmost), only while on screen.
- **Show filters.** Settings has four separate toggles under *Show*: *Minimized windows*, *Hidden apps*, *Apps on all desktops*, and *Full-screen apps*, all on by default; turn one off to narrow the list. *Hidden apps* off leaves out every hidden app; the others leave out an app whose windows are all minimized, on other desktops, or in full screen, but never an app with no windows open. A fifth toggle, *Include windowless apps*, also on by default, applies in both Apps and Windows modes: turn it off to leave out apps with no window open at all (a minimized, hidden, full-screen, or other-desktop window still counts), Finder included (in Apps mode, the frontmost app and any still launching stay listed).
  - From inside a full-screen app, apps on the desktop behind it count as on the current desktop, as natively.
  - With Stage Manager on, apps in the strip are listed too.
  - If Tabber cannot distinguish minimized windows from ones on other desktops, *Minimized windows* and *Apps on all desktops* act together.
  - Settings follows the system's spelling: *Minimized* in US English, *Minimised* in British English.
- **Apps or Windows (Icons or List).** *Switch between: Apps* (default) lists apps like the native switcher. *Windows* lists each open window instead (plus running apps with no open windows while *Include windowless apps* is on; turn it off to list windows only). Windows mode supports both a horizontal **Icons** strip (showing the selected window's title underneath, with the same truncation as app names) and a vertical **List** mode showing each window's app icon, title, and **state cues** (minimized, hidden, full-screen, or on another desktop).
  - Window titles require Accessibility permission, requested only when you click *Allow Access…* in Settings; without it, each window shows its app's name and a number.
  - With Accessibility granted, windows on other desktops and in full screen get their titles too, and choosing a window brings only that window forward wherever it is; without it, the app comes forward as usual. A window Tabber cannot identify for certain shows its app's name and a number, and choosing it brings its app forward.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/switcher-windows-dark.png">
    <img src="images/switcher-windows-light.png" width="640" alt="Windows mode: one item per window, the selected window's title underneath">
  </picture>
</p>

- **MRU ordering & 3 s launch grace.** Items appear in order of last use with the frontmost app first, so one `⌘⇥` switches back to the previous app. An app opened in the background or still launching goes at the end, as natively; for its first 3 seconds, toggles other than *Hidden apps* do not leave it out, as its windows may still be arriving. Apps keep the place where they were first seen so the order does not shuffle with window stacking.
- **Display scaling & chevrons.** The panel centers on the display containing the pointer, following the native switcher's layout rules across display sizes and mixed Retina/non-Retina setups by shrinking icons to fit one row. Whereas macOS shrinks icons until the switcher stops appearing (~196 apps on a 1470 pt display), Tabber stops shrinking at 16 pt icons and scrolls the row instead, showing **clickable chevrons** at each overflowing end.
- **VoiceOver.** Announces the selected app's or window's name when the switcher opens and on each step, matching the native switcher. The panel takes keyboard focus while open without activating Tabber, so VoiceOver tracks it while the current app stays active and undimmed. The list exposes a `"process switcher list"` role description.

## Shortcuts

- **`⌘⇥` and `⌘⇧⇥`:** Open the switcher and step through it. Hold `⇥` to keep stepping; holding stops at either end, and a fresh press wraps around.
- **`⌘`+`` ` `` (rebindable):** Including with `⇧` or `⌥` held, steps backward like `⌘⇧⇥` by default, and can be rebound or cleared under **Cycle backward** in Settings. When it overlaps with macOS's symbolic hot key `27` (*Move focus to next window*), Tabber temporarily suspends that system shortcut while the switcher is open (or while recording a shortcut in Settings) and restores its previous state immediately afterward.
- **`←` / `→` (and `↑` / `↓` in Windows List):** Move the selection; holding repeats, just like a held `⇥`.
- **Releasing `⌘`:** Switches to the selected app or window. A quick `⌘⇥` switches to the previous app without showing the panel; a quick `⌘⇧⇥` switches to the least recently used one.
- **`Esc`:** Cancels the session.
- **`Q`:** Asks the selected app to quit via `NSRunningApplication.terminate()`, so apps with unsaved work prompt first, without requiring Accessibility. The app stays listed until it exits, and stays if it declines to quit (a cancelled save prompt, say); `Q` beeps and does nothing only if the request can't be sent. Finder can't be quit, as with macOS: `Q` on Finder beeps and leaves it running and listed (Force Quit, `⌘⌥Esc`, offers *Relaunch*). In Windows mode `Q` still quits the whole app.
- **`W` (Windows mode):** Closes the selected window by pressing its close button via Accessibility (`kAXCloseButtonSubrole`); windows with unsaved changes prompt once you release `⌘` and stay listed. The switcher remains open and the next item takes its place. Without Accessibility, or if the window cannot be identified, `W` beeps and does nothing. Works across desktops and full-screen spaces.
- **`H`:** Hides the selected app. `Q`, `H`, and `W` follow your keyboard layout.
- **`⌘,`:** Opens **Settings** directly from the open switcher, ending the session cleanly.
- **Modifiers & swallowed keys:** Session shortcuts work with `⇧` or `⌥` held (`⌥` restores a minimized window on release). `⌘⌥Esc` is left untouched so Force Quit still opens. `⌘M` (plus `⌘W` in Apps mode, and `⌘↑`/`⌘↓` in Apps and Windows Icons modes) are swallowed while the switcher is open rather than reaching the app behind it.
- **Pointer & scroll:** Pointing selects an item, clicking switches to it, and clicking an overflow chevron scrolls the strip. Scrolling with a mouse wheel, trackpad, or Magic Mouse moves the selection (wheel down moves left, one item per notch; trackpad at native pace; stops at either end). With Accessibility, scrolling works anywhere on screen without scrolling the window behind the switcher; without it, scrolling works over the panel only.
- **Secure Event Input:** `⌘⇥` still reaches Tabber while another app has Secure Event Input enabled (such as Terminal at a `sudo` password prompt).

## Settings

- **Opening Settings:** Launch Tabber again (from Finder or Spotlight), press **`⌘,`** while the switcher is open, or choose *Settings…* from the optional menu bar icon. Only one copy of Tabber runs at a time; launching a second copy checks the running copy's code signature, looked up by audit token, for an Apple-issued certificate for the same Team ID, or the same CDHash for ad-hoc builds, and opens the first copy's Settings. Settings runs in an isolated helper (`TabberSettings`) launched via `posix_spawn` and exits when closed (`⌘W` or `⌘Q`) while Tabber keeps running.
  - Settings also opens automatically on first launch and whenever `⌘⇥` is not Tabber's (another app owns it, Tabber is in safe mode, or the macOS version is unsupported, once per version), explaining why and offering *Try Again* where applicable.
- **Switch between & layout:** Choose *Apps* or *Windows*, and in Windows mode choose *Icons* or *List* (with window state cues).
- **Show toggles:** *Minimized windows*, *Hidden apps*, *Apps on all desktops*, *Full-screen apps*, and *Include windowless apps* (all on by default).
- **Restore windows:** Controls when switching to an app whose only window is minimized restores it: *Only when `⌥` is held* (default, matching macOS) or *Always*. If several windows are minimized, the app chooses, as when clicking its Dock icon. Hidden apps are always shown, as natively. Grayed out in Windows mode, where a chosen window always comes back.
- **Cycle backward:** Defaults to **`⌘`+`` ` ``**; click to rebind to another `⌘`-shortcut (such as `⌘§` on ISO keyboards), press Delete to clear, or reset to default.
- **Optional menu bar icon & Pause:** Hidden by default. Enable **Show menu bar icon** in Settings for quick access to **Pause Tabber** / **Resume Tabber**, **Settings…**, and **Quit**, or toggle **Pause switching** directly in Settings. Pausing restores macOS's native `⌘⇥` switcher and re-takes it on resume without quitting Tabber.
- **Open at login & Quit Tabber:** *Open at login* is off by default and uses `SMAppService`.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/settings-dark.png">
    <img src="images/settings-light.png" width="368" alt="Tabber Settings: Switch between, the Show toggles, Restore windows, Open at login and Quit Tabber">
  </picture>
</p>
