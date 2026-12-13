# NotchPad

A macOS notch panel. Hover the notch (or press ⌥⌘N) to open it.

## Install

On an Apple silicon Mac, paste this into Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/NamanGuggilam/notchpad/main/install.sh | bash
```

It fetches the source, builds it on your Mac (this needs Apple's free Command Line Tools; the script asks for them if they are missing) and puts NotchPad in `~/Applications`. Run it again to update. Built and used on macOS 27; no developer account needed. To remove it, quit NotchPad and delete `~/Applications/NotchPad.app`.

## The three apps together

This is one of three Mac apps made to work as a set. Each works on its own; together they share a focus mode, a
day plan and one command.

| App | What it is |
|---|---|
| [Lumen](https://github.com/NamanGuggilam/lumen) | A browser with Spaces, a tab tree and a Liquid Glass look |
| [Ledge](https://github.com/NamanGuggilam/dock) | A dock with live tiles, a Spotlight-style launcher (find apps and files, run actions, ask Claude) and a morning planner |
| [NotchPad](https://github.com/NamanGuggilam/notchpad) | Notes, tasks, a clock and a Claude terminal in the notch |

### Set up all three

1. Install them, one after the other (paste into Terminal):

   ```sh
   for app in lumen dock notchpad; do
     curl -fsSL https://raw.githubusercontent.com/NamanGuggilam/$app/main/install.sh | bash
   done
   ```

2. Let the `desk` command be found (Ledge installs it in `~/.local/bin`):

   ```sh
   echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc && source ~/.zshrc
   desk status      # should print the state of Zen and today's plan
   ```

3. Make Lumen the default browser: System Settings, Desktop & Dock, Default web browser. Links opened from the
   dock, the notch and `desk open` then land in Lumen.
4. Optional, for the parts that use Claude (the morning planner, the dock's assistant, NotchPad's ask bar and
   terminal): install [Claude Code](https://claude.com/claude-code) and sign in once by running `claude`.
5. Allow what macOS asks for the first time each app needs it (Calendar and Reminders for the plan and the clock;
   Accessibility for Ledge's window tiles).

There is nothing to connect by hand: the apps find each other through two small files and macOS notifications.

### What then works across them

- **Zen (focus mode).** Start it anywhere: the leaf button in NotchPad, the Zen tile on the dock, Lumen's Zen
  command, or `desk zen start "Problem set" 50`. All three follow: Lumen blocks the distracting sites and hides
  its extras, the dock drops to the tiles you need, and NotchPad shows the task and the time left. Ending it in
  one ends it in all. (Shared file: `~/Library/Application Support/DeskZen/state.json`.)
- **The day plan.** Ledge asks each morning what you want to get done and builds a timed plan (this part needs
  Claude Code). The dock's plan tile shows the current block, NotchPad announces each block as it starts, and
  clicking that announcement starts Zen for the block and opens its pages in Lumen.
  (Shared file: `~/Library/Application Support/Ledge/plan.json`.)
- **One command, `desk`**, for scripts and assistants:

  | Command | Does |
  |---|---|
  | `desk status` | Zen and the plan, in a few lines |
  | `desk zen start [task] [minutes]`, `desk zen stop` | Focus mode in all three |
  | `desk plan`, `desk plan change <words>` | Show today's plan; change it in plain words |
  | `desk todo done <n>` | Tick a to-do off |
  | `desk task add <words>`, `desk note add <words>` | Add to NotchPad's tasks and notes |
  | `desk open <address or words>` | Open a page or a search in Lumen |
  | `desk launcher`, `desk settings`, `desk notch [page]` | Open the dock's launcher or settings, or a NotchPad page |

- **Small links.** NotchPad's "All apps" button opens Ledge's launcher; the dock's launcher can open pages in
  Lumen; `notchpad://open/<page>` opens a NotchPad page from anywhere.

Designed and directed by Naman Guggilam; the code was written with Claude Code.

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

## Links

`notchpad://task?title=…` adds a task and `notchpad://note?text=…` saves a note (used by the `desk` command in the Ledge repo), beside `notchpad://open/<page>`, `notchpad://ask?q=…` and `notchpad://close`.

## Round buttons

Beside the open panel: all apps (opens the Ledge launcher), Focus (a green leaf while Zen is on), settings (the menu-bar menu, plus Dock Settings) and mute.

## Zen

One switch shared with the Ledge dock and the Lumen browser (`~/Library/Application Support/DeskZen/state.json` plus the `com.naman.zen.changed` notification); any of the three can flip it. In NotchPad:

- A focus timer starts Zen (with what you typed as the task) and ends it; a break does not. The leaf on a task starts Zen on that task.
- While it is on: the closed notch shows only the Zen clock, the open panel keeps the working tabs and shows the session with an End button, and song-change and hourly-reminder peeks stay quiet.
- When it ends, the notch says how long it lasted and how many pulls away (closed apps, resting sites) were turned back.

## Licence

MIT. See `LICENSE`.
