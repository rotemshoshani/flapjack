# Flapjack

A keyboard-driven window manager for macOS. Each workspace is a stack of full-screen windows; splitting is something you ask for.

## Before you install

- **Early and personal.** It has been used on one Mac, with Apple silicon and macOS 26. It is set to allow macOS 14 and later, but nothing older than 26 has been tried, and neither has a real second display.
- **Private macOS calls.** It uses a few that Apple does not document, to identify and focus windows. System Integrity Protection stays on, but a macOS update could break them.
- **The default signature is weak.** `build.sh` signs without a developer certificate, and tells macOS that any program with the identifier `local.flapjack.windowmanager` counts as Flapjack. That keeps your Accessibility permission when you rebuild, but another program on your Mac could use the same identifier to get that permission, which allows controlling your other apps. To close that, sign with a certificate of your own: `FLAPJACK_SIGN_ID="My Certificate" ./install.sh`

## Run it

You need Apple's Command Line Tools (`xcode-select --install`).

1. Quit AeroSpace. Flapjack waits while AeroSpace is running, but only checks this when it starts, so do not start AeroSpace while Flapjack is running.
2. Run `./install.sh`. It builds Flapjack, puts it in Applications and opens it. Run it again after changing the code.
3. The first time, allow it in System Settings > Privacy & Security > Accessibility.

To have it start at login, right-click the menu bar item and choose Start at Login.

To stop it, right-click the menu bar item and choose Quit Flapjack. All windows come back on screen.

Tests: `./test.sh`

## Keys

| Keys | Action |
| --- | --- |
| Cmd + 1–9, 0 | Go to the workspace (0 is workspace 10). Pressed again: next window |
| Cmd + Shift + 1–9, 0 | Move the focused window there |
| Cmd + \ | Two-way split on or off. On an app with a [pair](#pairs), the pair on or off |
| Cmd + Shift + \ | Float or unfloat the focused window |
| Cmd + Ctrl + \ | Trade places with the other display, only while two are connected |
| Cmd + left/right | Move between halves, only while split |
| Cmd + Q | Close the window, or quit the app if it was the last one |
| Cmd + F | New Finder window here (set in the config) |
| Cmd + Shift + left/right | Move the divider, only while split and only if `divider_keys = true` |

The stack is a loop. Each press of the workspace's number goes to the next window, always in the same order, and after the last one comes the first. Holding the number keeps going. The icons in the menu bar show the order and stay in place: the highlight moves one to the right each time, then back to the first. While split, the two visible apps come first.

A window in macOS full screen, such as a video, stays in its workspace. Its number takes you to it, and any other number takes you away while it stays full screen. It cannot be split or floated until it leaves full screen.

When the menu bar is full, macOS hides items, starting from the left. Flapjack starts out near the system's icons on the right so that it stays, and gets narrower if there is still no room. Cmd-drag it to move it.

Clicking a window or using Cmd-Tab goes to that window without changing the order. A new window goes just left of the one you were on, so the next press takes you back there. While split, the half you are in moves through the waiting windows and the other half stays put.

Cmd + Q lets the app ask about unsaved work first, and never quits Finder. While Cmd + F is set, apps do not receive it, so it does not open Find.

## Pairs

Two apps can count as one window, side by side, while the rest of the workspace stays full screen:

```toml
[[pair]]
left = "ru.keepcoder.Telegram"     # bundle identifiers
right = "com.todoist.mac.Todoist"
```

- **Opening:** they join once both are open. The one that just opened decides the workspace, by its own rule if it has one, and the other comes to it. Opening one does not open the other.
- **Going through the workspace:** the pair is one stop. Cmd + left/right moves between its halves.
- **Cmd + \ on either app** separates or rejoins them, fetching the other from another workspace if needed. If the other is not open, it is an ordinary split. An ordinary split in the same workspace also separates them.
- **Moving** takes both. Separate them first to move one.
- **Closing, hiding, minimizing or floating one** gives the other the whole screen. They join again when it comes back; after floating, press Cmd + \.
- Only the first window of each app joins.

## Two displays

Give a workspace a display of its own in the config and it is always visible there, while the others switch on the main display:

```toml
[[workspace]]
number = 10
display = 2   # 1 = the main display, as set in System Settings; 2 = the next one
```

With one display connected, or the lid closed, it is a workspace like any other. Without this setting, only the main display is used.

Cmd + Ctrl + \ swaps what the two displays show, so nothing gets covered. The keyboard stays with your workspace:

| You do | Main | Second |
| --- | --- | --- |
| Start, working in 3 | **3** | 10 |
| Cmd + Ctrl + \ | 10 | **3** |
| Cmd + 1 | **1** | 3 |
| Cmd + Ctrl + \ | 3 | **1** |
| Cmd + Ctrl + \ again | **1** | 10 |

Pressing it in either of the two that traded sends both home. So does connecting or disconnecting a display.

A window dragged to the other display joins the workspace showing there. In the menu bar, the workspace on the other display has an outline.

## Config

`~/.config/flapjack/config.toml`, created on first run, applied on save. A mistake in it shows as ⚠︎ in the menu bar (right-click for the line), and the last good version stays in use.

```toml
divider_keys = false
at_start = "/opt/homebrew/bin/borders width=4.0"   # a command to run each time Flapjack starts

[[rule]]
app = "com.apple.finder"   # name or bundle identifier
float = true               # false = always stack
width = 70                 # size when it opens floating, in percent of the screen, centered
height = 75                # leave both out to let the app decide

[[rule]]
app = "Slack"
workspace = 3

[[key]]
press = "cmd+f"            # cmd, optionally shift, and a letter or enter
new_window = "com.apple.finder"   # bundle identifier
```

A `[[key]]` opens a new window of the app in the workspace you are in, starting the app if needed. Remove one to give the shortcut back to apps.

A `[[pair]]` has two apps count as one window, see [Pairs](#pairs).

## Design choices

- **Every workspace starts stacked.** There is no default layout per workspace.
- **Up and down arrows** are never captured. The halves are left and right, so those keys stay with the app.
- **A new window while split** takes the focused half. The window it replaces waits.
- **A closed half** is filled by the next waiting window. With none waiting, the split ends.
- **Split needs two windows.** With fewer, the key beeps.
- **Minimum widths:** if an app cannot get as narrow as its half, the divider gives way.
- **Closing a window never changes workspace,** even when macOS hands the focus to a window elsewhere.
- **A window that will not resize to fill the screen** floats by itself.
- **Settings windows** float even if they can be resized. Flapjack knows one by a title such as "Settings" or "Mail Settings", by a turned-off yellow button, or by SwiftUI's own label.

## Known limits

- Clicking a stacked window covers floating windows. macOS does not let an app prevent this with System Integrity Protection on. They come back on top at the next window, split or workspace change.
- If Flapjack restarts while an app is hidden (Cmd-H) or minimized, that window reappears in the current workspace, not its old one.
- Going in or out of full screen takes macOS about half a second. A number pressed during that time may be undone when it finishes.
- A resizable settings window titled after its tab, such as "General", with a working yellow button looks like any other window and joins the stack. So does one with a title in another language, unless SwiftUI labels it. Cmd + Shift + \ floats it.
- A main window titled just "Settings" when it opens will float. `float = false` in a rule keeps that app stacked.
- Two displays have only been tried with a simulated second one. Three or more should follow the same rules, but the trade key only uses the main one and one other.
- Not built: hiding whole apps natively, and offering to save a manual float as a rule.

## Layout of the code

- `Sources/StackCore`: what happens on each action, with no macOS calls. Fully unit tested.
- `Sources/Flapjack`: `WindowManager` applies that to real windows, `ManagedApp` talks to one app, plus `Hotkeys`, `MenuBar` and `ConfigFile`.

For a log of every decision: `open /Applications/Flapjack.app --args --log /tmp/flapjack.log`

## License

[MIT](LICENSE)
