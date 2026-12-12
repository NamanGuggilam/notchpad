# NotchPad

A macOS notch panel. Hover the notch (or press ⌥⌘N) to open it.

| Tab | What it does |
|---|---|
| Home | Ask bar (quick `claude -p` answers, Fast = Haiku / Smart = your default model), clock, next events, open tasks, quick note, Now Playing |
| Calendar | Month grid of your macOS Calendar events; add an event to the selected day |
| Notes | Write, save (⌘S) and delete notes (stored in `~/Library/Application Support/NotchPad/notes.json`) |
| Tasks | Add tasks; each open task with 🔔 gets an hourly notification and a peek from the notch |
| Claude | A real terminal running `claude` in a folder you pick; "Continue last" runs `claude --continue` |
| Clipboard | Last 40 copied strings, in memory only; password-manager copies are skipped |
| Focus | Pomodoro-style timer. Starting a focus session turns Zen on for the dock and the browser too, and ends it when time is up |

Now Playing reads macOS's system Now Playing (YouTube Music in a browser, Spotify, …) through a JXA helper run by `/usr/bin/osascript`, since Apple only lets its own binaries read MediaRemote. Cover art comes from the iTunes catalog. The equalizer follows the real audio through a private Core Audio tap on system output (levels only, nothing recorded; status in `visualizer-status.txt`), falling back to an animation if the tap isn't allowed.

Claude chats launched from the notch get `--settings` with hooks that call `NotchPad --hook <event>`; the notch shows when a chat is working (orange), needs you (yellow) or finished while you weren't looking (cyan), and drops a peek you can hover to jump to that chat.

Closed notch "ears" show album art and the equalizer while music plays, the open-task count, a green dot while Claude is running, and the timer.
📌 pins the panel open (useful while coding). Esc closes it (except in the Claude tab, where Esc goes to the terminal).

URL scheme: `notchpad://open/<home|calendar|notes|tasks|code|clipboard|timer>`, `notchpad://claude/start`, `notchpad://ask?q=…`, `notchpad://close`.

Google Calendar: add the Google account in System Settings → Internet Accounts; NotchPad reads everything macOS Calendar has.

Chats are saved to `chats.json` and come back after a relaunch: each tab keeps its folder and name, and Claude chats `--resume` their conversation (Claude's session id is captured by a SessionStart hook) the first time you open them.

Drag files onto the notch to start a Claude chat with them (a folder opens the chat there) or paste their paths into the current chat. Pictures work too, from anywhere: Photos, a browser, or the screenshot thumbnail (they are saved to `~/Library/Caches/NotchPad/Drops` for a week; HEIC becomes JPEG). You can also drop straight onto a chat, including a popped-out one. A third drop zone, **Keep on the shelf**, puts the files in the Shelf tab: thumbnails you can click to select (Command or Shift for several), drag back out, open with a double-click, or right-click to show in Finder, copy, share or add to the Claude chat. The shelf holds references, so taking a file off it never deletes the file. ⌘1–⌘8 switch tabs; notes can be pinned and searched.

Equation snap (⌥⌘E or the camera button): drag a box around an equation to get LaTeX and a short explanation.

Tasks can have a due date or time, with a notification when due. A Claude chat can be popped out into its own window. A thin line around the closed notch fills from 7 AM to 11 PM and warms toward red as the next event nears.

## Build

```sh
./scripts/setup-signing.sh   # once: self-signed identity in its own keychain, so permissions survive rebuilds
./build.sh   # builds, ad-hoc signs, installs ~/Applications/NotchPad.app
```

Needs only the Xcode Command Line Tools. Two workarounds make that possible:
- `Vendor/SwiftTerm` is SwiftTerm 1.20.0 with `Shaders.metal` copied instead of compiled (the Metal compiler ships only with full Xcode; SwiftTerm's default renderer doesn't need it).
- Views use `@ViewState` (a typealias for `State`) because `@State` is a macro in the macOS 27 SDK whose plugin isn't in the CLT.

Launch at login and Quit live in the menu bar icon.

## Look and pages

Hovering the notch drops a rounded Liquid Glass card out from under it. It opens small, on the **clock**: the time and,
in small words, the date. Nothing else. Scroll (or swipe sideways on any page, or click the dots) to move through the
pages: Clock, Notes, Tasks, Claude, Ask, Shelf, Clipboard. Left alone for a minute it opens on the clock again, unless
a chat is waiting on you. The accent is a cool glass blue; the old orange is gone.

- **Tasks** is also today: the day plan the Ledge dock makes each morning (its blocks and to-dos, tick them here), or,
  with no plan yet, today's calendar and a "Plan my day" button that opens the dock's panel. Your task list sits beside it.
- Focus and Calendar are no longer pages (the calendar is on Tasks; Zen is the leaf button beside the card).
- Checks: `NotchPad --plan-test`; `NotchPad --page-shot out.png tasks` draws a page offscreen.

## Floating layout

Open, the notch is a row of floating buttons (each page in its own small glass circle, then pin and close) and, under
it, the page on a glass card of its own. There are three cards, one per size (clock, ordinary page, Claude); turning
to a page of another size fades one card out and the other in. Nothing is resized on screen and the window is always
one size, which is what keeps page turns smooth. `NotchPad --page-shot <png> <page> live` photographs a page with
real glass.

## The plan runs the day

As each block of the day plan begins, a glass message says so ("Now: Kerr-Newman until 10:30 AM"). Clicking it on a
work block starts Zen for that block, ending when the block ends, and opens the block's pages; on a break or a fixed
event it opens the Tasks page. A block you join late is not announced.

## another notch app

The assistant that works the Mac is another notch app (installed separately); NotchPad's own Sidekick page was removed in
its favour. The two share the notch: the camera cutout itself is OtherNotch's button (hover swells it, a tap opens it),
and NotchPad opens from the ears beside it (a thin strip is always kept there). While the pointer is on the cutout or
OtherNotch's panel is out, NotchPad's closed shape fades away so OtherNotch's animation is seen whole, and NotchPad stays
closed. The star button beside the open panel calls OtherNotch from NotchPad (it presses right Command for you; needs
Accessibility for NotchPad).

## Links

`notchpad://task?title=…` adds a task and `notchpad://note?text=…` saves a note (used by the `desk` command in the Ledge repo), beside `notchpad://open/<page>`, `notchpad://ask?q=…` and `notchpad://close`.

## Round buttons

Beside the open panel: all apps (opens the Ledge launcher), Focus (a green leaf while Zen is on), settings (the menu-bar menu, plus Dock Settings) and mute.

## Zen

One switch shared with the Ledge dock and the Lumen browser (`~/Library/Application Support/DeskZen/state.json` plus the `com.naman.zen.changed` notification); any of the three can flip it. In NotchPad:

- A focus timer starts Zen (with what you typed as the task) and ends it; a break does not. The leaf on a task starts Zen on that task.
- While it is on: the closed notch shows only the Zen clock, the open panel keeps the working tabs and shows the session with an End button, and song-change and hourly-reminder peeks stay quiet.
- When it ends, the notch says how long it lasted and how many pulls away (closed apps, resting sites) were turned back.
