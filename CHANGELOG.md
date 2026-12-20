# Changelog
All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](http://keepachangelog.com/en/1.0.0/)
and this project adheres to [Semantic Versioning](http://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Grok Build posts a macOS notification when it is waiting for you to allow, reject, or answer a question
- Settings: App display size (Full, Left half, Right half); half mode keeps Align, Split, and dragging on that side. The layout is full-screen wide, only the half is visible, and a two-finger swipe pages through it with navigation dots at the bottom
- App Display Size in the status menu and Window menu (Full, Left half, Right half)
- Half-screen mode sizes each window to an Align grid cell and turns off minimize and resize

### Changed
- macOS attention notifications use the window’s host name as the title so you can see which session needs a response
- Attention uses macOS notifications only (Notification Center and the Dock badge). Click a notification to focus that window.
- Half-screen swipe slides the layout as a group; windows keep their relative positions and hide when they would leave the half. A stacked column that already fits does not move.
- Settings host list: a click selects the host; edit, delete, and drag-to-reorder icons sit on the right; host names sit closer to the left edge. Dragging shows an insertion line so the rows below stay put until you drop.
- Settings is split into Settings and Hosts tabs (native centered segmented control); Settings items are left-aligned with padding under the last row; Hosts has padding under the +/−/Add Group buttons
- Settings Hosts: each group has a chevron to collapse and expand its hosts
- Each `./build.sh` bumps the app version (1.0.N) and the ShuttleTerm.app modified date so Finder and About show the new build
- Settings popups sit on the right and are only as wide as their titles
- File and status menus list hosts in the same order as Settings

### Fixed
- Local Grok Build conversation scroll works without ⌘R. The first ⌘R was sending cursor keys into the composer; leftover X10 mouse (1006 reset) made Grok ignore the wheel. Agent TUIs always send SGR 64/65. ⌘R toggles the key window
- Settings checkboxes draw their checked state again, sit with left-aligned labels, and toggle on click. The custom checkbox cell always painted the empty box and centered the title
- Local Grok Build leftover shell letters no longer appear while another app is focused. Losing key dumps the opaque layer; Grok’s focus-out then paints only a few cells. ShuttleTerm now full-paints on resign and while Grok updates in the background
- Settings rows sit on the left of the window and use the full width, so long labels and the lock hint no longer clip. Vertical stack `.width` alignment was ignored and the content sat in the center
- A normal terminal window scrolls its buffer again. Leftover Grok mouse tracking / alt-screen no longer turns the wheel into ignored SGR; only an agent TUI gets SGR wheel. Vertical swipes stay with the terminal in half mode
- A Grok Build window under the pointer no longer drops two-finger scroll when half-mode hit-testing disagrees with the on-screen frame
- Grok Build is drawn by AppKit again instead of an offscreen bitmap stuffed into the layer, so the TUI is no longer a black screen with only a few glyphs
- SSH broken pipe / dropped connections reconnect again. The exit status is reaped with a blocking waitpid, “broken pipe” is remembered even if later output overwrites it, and the window shows a reconnect countdown
- Mouse reporting stays with the window under the pointer. A Grok window with reporting on no longer keeps receiving motion after you move into a sibling that has reporting off
- Local Grok Build empty cells no longer show leftover login-shell letters over the TUI; each frame replaces the full opaque layer (remote Grok was already clear)
- Settings tab checkboxes and labels sit 12pt from the left window edge; the extra checkbox-cell indent is gone
- Settings Hosts drag-to-reorder autoscroll moves a couple of points at a time instead of jumping rows
- Local Grok Build empty cells no longer keep leftover shell letters or show a terminal behind; each frame is a full opaque image
- Settings and Hosts tab labels sit in the center of the Settings window
- Half-screen hover-focus works on the first two columns when a third column is open; you no longer have to click, and paging to the right two columns still focuses on hover
- Clicking the titlebar or traffic lights in a half-screen overflow column no longer pans back to the first two columns
- Restored half-screen windows keep their column and row, including overflow columns parked off the outer edge; the swipe page is saved too
- Hover-focus works on the two visible columns in right-half mode when a third column is parked off the outer edge
- A slow few-pixel diagonal swipe no longer flashes the overflow column into the half
- Attention notifications show as soon as a waiting terminal needs a response
- Half-screen mode hides overflow windows until a swipe brings them in; they no longer stack on the visible half
- Switching App display size from Full to Left/Right half keeps each window’s current position
- Half-screen mode puts a new window in the next Align-grid cell with the others, instead of on its own page
- Right-half mode places a new window on the left of the half and pushes the rightmost column out of the viewport; left-half mode is the mirror
- Closing a window in half-screen mode removes it from the swipe carousel so it does not come back
- Closing the last window on an overflow page in half-screen mode slides back to the remaining windows
- Vertical and slightly diagonal swipes no longer page window blocks sideways in half-screen mode
- Quitting no longer clears restored windows; open terminals come back on the next launch
- Half-screen navigation dots hide when only one vertical block of windows fits in the half
- Empty cells in a coding-agent TUI no longer show characters from a terminal window behind them, including next to Grok’s thinking line and above the composer
- After grok or SSH exits, Up-arrow in the shell recalls the host command from Settings without typing into the terminal
- Swiping a single stacked column in half-screen mode no longer drops one window onto another
- ⌘R toggles Allow Mouse Reporting on the window under the pointer and shows a green ON or red OFF notice; Run Command… has no shortcut
- Two-finger scroll and clicks in Grok Build stay with the TUI instead of paging windows or selecting text
- After a dropped SSH/grok session, leftover mouse tracking no longer prints garbage when the pointer moves
- Hovering over Settings no longer focuses a terminal underneath and unfocuses Settings
- Dragging a window onto another column in half-screen mode snaps it to a free cell, drops the empty column, and slides the remaining windows into the half
- Returning from a fullscreen app (for example Calendar) shows every terminal on that desktop; you no longer have to click one to bring the rest back
- Half-screen two-finger swipe follows the gesture, including trackpad momentum; columns slide out of the half instead of vanishing
- Half-screen page dots appear only for a horizontal page swipe, not when scrolling a terminal vertically
- A waiting terminal posts one macOS notification; focusing that window dismisses it
- A half-screen column that leaves on swipe fades, scales down, and recedes behind the remaining windows
- Half-screen swipe recedes only the leaving column; the next inner column no longer fades in in front of it
- Half-screen swipe keeps the leaving column behind the one sliding over it (column 1 no longer fades on top of column 2)
- Hover-focus works when more than two columns are open in half-screen mode; overflow columns no longer steal the pointer
- Half-screen hover-focus works on every visible column, not only the first two; overflow columns stay in the layout strip instead of being clamped onto those two
- Settings tab labels are centered; Settings items sit closer to the left edge
- Settings and Hosts tab titles sit in the center of the window; Settings rows use a tighter left inset
- Settings and Hosts are equal centered headings; Settings checkboxes sit flush to the left window edge
- Local Grok Build no longer keeps login-shell letters in empty TUI cells (thinking line and composer). Remote Grok was already clear because that PTY has no local shell.
- Auto-reconnect waits 5 seconds between attempts (was 2)
- Half-screen swipe snaps columns to the nearest page edge when you lift your fingers; a column cannot rest halfway across the half
- Settings Hosts drag-to-reorder autoscroll is slower
- Grok Build windows no longer show leftover terminal text in empty cells, and ⌘R / two-finger scroll stay with that window even when those cells are empty
- Empty Grok Build cells are painted opaque so text from a terminal behind cannot show through the TUI
- After lock screen, sleep, or display wake, terminal windows redraw opaque so a window behind cannot show through Grok or other TUIs
- Half-screen page dots hide when another app is focused; ShuttleTerm no longer raises its windows over other apps until you focus it again

## [1.0.0] - 2026-10-12

First release of ShuttleTerm: a macOS menubar launcher with a built-in terminal.

### Added
- Built-in terminal (SwiftTerm); hosts open in ShuttleTerm windows
- Hosts in File (after New Window) and in the status item
- Settings for hosts, groups, theme, font, Align grid, launch at login, restore windows, and lock after sleep
- Split 2…20 and Align Right / Left / Top / Bottom (5×4 or 4×3 grid)
- Per-window and default theme and font
- SSH/mosh/telnet reconnect, per-host `after` and `startup`, Run Command…
- Hover title bar, focus on hover, Copy/Paste and Find
- Session restore keeps window layout and resumes a coding-agent TUI only when it was still running in that window
- Attention: one banner per window that needs a response; Dock badge is that count (host name and “Action required”)
- Optional lock after sleep or screen lock (Touch ID or Mac password)
- About 1.0.0; English UI; MIT licenses for Shuttle, SwiftTerm, and LaunchAtLoginController
