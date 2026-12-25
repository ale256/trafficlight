<div align="center">

<img src="docs/hero.svg" alt="TrafficLight — a strip of coloured dots in the macOS menu bar, one per live agent session" width="880">

### One light per live agent session, in your macOS menu bar.

Claude Code · Codex · Cursor — including Cursor's Remote‑SSH windows.<br>
No daemon, no telemetry, nothing on the network unless you ask.<br>
Two small binaries and a folder of JSON.

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-1d1d1f?logo=apple&logoColor=white)](#install)
[![tests](https://github.com/ale256/trafficlight/actions/workflows/test.yml/badge.svg)](https://github.com/ale256/trafficlight/actions/workflows/test.yml)
[![license: MIT](https://img.shields.io/badge/license-MIT-2f81f7)](LICENSE)
[![dependencies: none](https://img.shields.io/badge/dependencies-none-2ea043)](#how-it-works)

**English** · [简体中文](README.zh-CN.md)

</div>

---

## The problem

You have four agents running in four windows. Three of them are working. One
finished ninety seconds ago and has been sitting there, quietly, waiting for
you. You will find out when you next tab through your windows.

TrafficLight puts that in your peripheral vision instead.

```
🟢 working    🟡 just finished — you're up    🔴 blocked on you    🟣 error    ⚪ idle
```

Read it as an actual traffic light: **green** means the agent is driving itself
and you can look away, **yellow** means it stopped and wants you back, **red**
means it cannot move at all until you answer something.

Lights are sorted by urgency, so the session that is blocking on you is always
leftmost. Idle sessions get no dot in the menu bar — they'd just be a
meaningless row of white — but they stay listed in the dropdown and the panel.
More than eight busy sessions collapse into a `+N` — except that every agent
keeps at least one dot, so a swarm of sessions under one of them cannot push
another out of the row entirely. Without that rule, five Claude sessions
restarting every few seconds take the whole strip: they keep sorting to the
front of "running", and the Cursor conversation that has been going steadily for
ten minutes ends up inside the `+N`, which is exactly the light you wanted.

## Install

Requires macOS 13 or newer and the Xcode command line tools
(`xcode-select --install`). Nothing else — no Homebrew, no runtime, no SDK.

```bash
git clone https://github.com/ale256/trafficlight.git
cd trafficlight
./install.sh
```

That builds two binaries, installs `tl` to `~/.local/bin`, drops a
`TrafficLight.app` in `~/Applications`, wires the agent hooks, and registers a
login item so the light comes back after a reboot. Re-run it any time after
editing `src/` — it's idempotent.

The dot appears in the menu bar immediately: a dim `○` when nothing is running.
Start an agent and it lights up.

<details>
<summary><strong>What it touches on your machine</strong></summary>

| path | what goes there |
|---|---|
| `~/.local/bin/tl` | the reporter the hooks call |
| `~/Applications/TrafficLight.app` | the menu bar app |
| `~/Library/LaunchAgents/io.github.ale256.trafficlight.plist` | the login item |
| `~/.claude/settings.json` | Claude Code hook entries, merged into whatever is already there |
| `~/.codex/config.toml` | a `notify` line, only if `~/.codex` already exists |
| `~/.trafficlight/` | session state, your names for lights, the event log |
| `~/.trafficlight/serve-token` | the key to the phone page, written the first time you run `tl serve` |

Nothing leaves the machine, and nothing is written outside your home directory.
`tl serve` is the one thing here that opens a socket, and only while you run it.

</details>

### Uninstall

```bash
./install.sh --uninstall
```

Removes all of the above, including the hook entries it added — and only those,
leaving any other hooks in `settings.json` alone.

## What the lights mean

| light | state | meaning |
|:--:|---|---|
| 🟢 | working | the agent is driving itself; look away |
| 🟡 | just finished | it stopped and wants you back |
| 🔴 | waiting on you | a permission prompt or a question — it cannot move |
| 🟣 | error | a tool call came back broken |
| ⚪ | idle / lost | open but doing nothing, or gone quiet for 15 minutes |

A finish does **not** decay. Yellow stays yellow until you go back to that
session; only a real notification turns a light red. A fresh finish blinks for
six seconds so it catches your eye, then holds steady.

## The floating panel

A HUD panel that sits above every other window, on every Space, without ever
taking focus. Toggle it from the menu bar under **Desktop panel**.

- **Every row is its light**: a pale wash of its colour behind it. With the
  keyboard ring on, the row the ring is showing is in its full colour, so you can
  tell which session the ring means.
- **Drag** it from anywhere on the panel; the position sticks across restarts,
  and is reset if the screen it lived on gets unplugged.
- **Grouped by app**: rows sit in one block per agent, each under its own
  label, so a couple of Claude Code sessions and a Cursor window read as two
  blocks rather than a shuffled list. Blocks keep the urgency order — the one
  holding the loudest light is still on top — and the labels only appear once
  there is more than one app on the panel. When there are more lights than rows,
  the rows go out one at a time, so every block has a row before any block has a
  second: ten Claude sessions cannot take a ten-row panel and leave the Cursor
  block off it entirely, header and all.
- **Resize** it from the grip in the bottom-right corner: sideways sets the
  width, up and down sets how many rows the panel will show. The height itself
  is never yours to set — the panel is always exactly as tall as the rows it is
  showing — so dragging down raises that ceiling and the panel grows into it as
  sessions arrive. Both stick across restarts; *Reset the panel size* in the
  right-click menu puts them back.
- **Click** a row to reveal that session's directory in Finder.
- **Right-click** a row for *Dismiss*, *Rename…*, *Reveal in Finder*, and the
  panel-wide items. The menu bar has the same per-session lists under
  **Dismiss one light** and **Rename one light**.
- **Auto-hide when idle** hides the panel whenever nothing is busy.

## The keyboard ring

Some keyboards can be one more light. TrafficLight knows them by their USB id, so
there is nothing to choose: plug one in and the menu bar names it, as in
*Keyboard: Angry Miao ATM 98*, and offers what that keyboard has. Today that is
the ATM 98 and, with [agent keys](#agent-keys) instead of a ring, the MelGeek
MADE90; [`docs/keyboards`](docs/keyboards/README.md) says how to add another.

Turn the light ring around the knob on under **Keyboard light ring**.

The ring takes the busy sessions in turn, a second each, in the order of their
dots, with a moment of dark between two so two greens in a row read as two; one
busy session alone just stays lit. When a session finishes, the ring breaks off
and flashes white for three seconds, and after that the finish takes its turn in
yellow like the rest. When nothing is busy it is white, so you can tell it is on.
It goes back to whatever lighting you had when you turn this off or quit. No lighting is saved
to the keyboard, so replugging it gets yours back.

**Knob switches lights**, the item below it, turns the knob from volume into a
selector. Each click moves to the next busy light: the ring dips and takes its
colour, and the menu bar shows its name and place, like `two 2/3`. Leave the knob
alone for five seconds and the ring goes back to the most urgent. Fn and the knob
keep doing what they did.

That one *is* stored in the keyboard, because VIA has no other way to reassign a
key. Volume is put back when you turn this off or quit, so do that before
moving the keyboard to another computer; if you unplug it while this is on, the
knob does nothing elsewhere until it has been back here. Underneath, the knob
sends F16 and F17, and TrafficLight takes those two keys while this is on.

**Knob scrolls in small steps** sends two Up or Down keystrokes per detent via F16/F17. Without macOS Accessibility access or if those hotkeys are unavailable, it falls back to one hardware arrow per detent. It replaces task switching and leaves Fn unchanged. Turn it off to restore volume.

## The number pad

Any keyboard's number pad can open sessions instead of typing digits. Turn it on
from the menu bar under **Number pad opens sessions**; after that the **Num** key
(*Clear* on an Apple keyboard) switches between the two, and the menu bar shows a
`⌨` while the pad is not a number pad.

| key | opens |
|---|---|
| `1`–`9` | the session with that number |
| `0` | the most urgent one |
| `.` | Dismiss the current light. Press once to see its name in a pop-up on the display under the pointer, then again within 3 seconds to confirm. The conversation stays intact. |
| `Enter` | the one the ring is showing right now |
| `/` `*` `-` | Claude, ChatGPT, Cursor |
| `+` | a new conversation in Claude or ChatGPT: the one in front, else the one you were in last. Cursor has no link for that and only comes forward. |

A session keeps its number for as long as it has a light, however the lights are
sorted. The panel shows each row's number whenever this is on; the dots and the
menu show them too while the mode is on.
A session in the Claude or ChatGPT app opens at that conversation. Cursor has no
link to one, so its app comes forward, and a Claude session running in a terminal
can only beep.

On an ATM 98 the lights under the keys breathe in cyan for as long as the mode is
on, about fifteen breaths a minute like someone at rest, at full brightness;
your own brightness comes back with the rest of your lighting. Nothing is written to the keyboard for any of this and
no permission is needed: quit TrafficLight and the pad types digits.

In small-step mode, opening a Codex chat with a number key also tries to focus the conversation for arrow-key scrolling. This optional step needs macOS Accessibility access for TrafficLight. It never clicks or moves the pointer.

## Agent keys

A MelGeek MADE90 connected by cable has six keys with a light each and one big
light, made for OpenAI's Codex. Turn on **Agent keys show and open sessions** and
they show every agent TrafficLight knows, not only Codex:

- **`1`–`9`** each show the session with that number, and open it. `1`–`6` have a light
  each. `7`–`9` have to share one colour, so when they differ the most urgent one shows
  and the others show the backlight. The key you press goes dark and comes back when
  you let go.
- **The big light** shows how it all stands, which is the most urgent session: red waits
  for you and purple is an error, both breathing; green is working, yellow has finished.
  With nothing to say it moves slowly from blue to violet. When a session finishes it
  flashes white for three seconds. Turn off **Big light shows the overall state** in the
  menu and it stays blue to violet, with only the flash; the number keys still tell.
- **The right-hand knob** goes from one lit number key to the next. Its key turns white for
  five seconds; press the knob to open it.
- **The left-hand knob** is the brightness of the whole keyboard: the big light, the
  backlight and the number keys together, all the way down to dark. Keys that show a
  session stay at full until the rest is below 30 percent. Past full it goes on turning
  up the big light. Press it for a red heart around `O` and `P` that breathes until the
  next press; that and the one after change how it moves, and the fourth makes it grow
  outwards and be gone. It means nothing, and makes way while a session on `7`–`9` is
  working, waiting or failed, because the keyboard cannot show both. When they are only
  finished or idle the heart stays and hides them.
- **The backlight** changes to an effect without red, yellow or green, which would look
  like a state.
- **The other keys** do what they do in the number pad mode above.
- **The two buttons beside the knobs**, once Hive or you have set them to F18 and F20:
  the first goes round the sessions that want you, blocked ones before finished ones,
  one a press; the second shows and hides the desktop panel. The first can open an app
  of your choice instead: pick it under **Button A opens** in the menu, on each Mac by itself.
  [How to set them](docs/keyboards/303a-8360.md#the-two-buttons).

Put the keyboard in its Codex mode first, with `Fn`+`Num Lock`. While this is on, the
ChatGPT app cannot use these keys and lights; it gets them back when you turn it off or
quit. The colours of the big light, the backlight and `7`–`9` are settings stored in the
keyboard. TrafficLight notes yours before it changes them and puts them back when you turn
this off, quit, or switch the keyboard to its standard mode by cable; the brightness stays
as you last turned it. Pull the cable instead and they stay as they
were until it is back.
[`docs/keyboards/303a-8360.md`](docs/keyboards/303a-8360.md) says what has been tested.

## Naming a light

A row is called what its window is called. The Claude desktop app titles a
session after its first turn (and you can rename it there, or with `/rename` in
a terminal), the Codex app names each thread, and Cursor titles its
conversations — a light carries that name, with the directory in small type
beside it, because four sessions in one repo are four rows called `dpsk`
otherwise. A session with no title of its own is called after its directory.
Right-click either a panel row or the menu bar's *Rename one light* list and
type something; leave the box empty to go back to the window's own name.

Names are kept in `~/.trafficlight/names.json`, keyed by state file — not in the
state file itself, which `tl` overwrites on every single hook. So the name sticks
through the session's whole life, survives dismissing the light (it comes back
named on the next hook), and is dropped only when the record is pruned for good
after 12h. Claude sessions are keyed by session id, so a name belongs to that
one session; Codex lights are keyed by thread, Cursor lights by conversation.
Renaming a light overrides whatever its window is called.

Dismissing a light deletes its state file. A session that is still alive lights
up again on its next hook — which is the point: it comes back when there is
something new to say.

## Your phone

The same lights in a browser, over your own network. Nothing is installed on the
phone and nothing is signed:

```bash
tl serve
```

That prints a QR code and holds the terminal. Point the camera at it and the page
is live: a strip of dots and one row per session, in the same order and the same
colours as the menu bar. **Share › Add to Home Screen** makes it full-screen, and
an old iPhone on a stand becomes a desk light for the price of the stand.

- **Tap the header** to cycle brightness — full, half, barely there. A light on a
  desk gets asked exactly one question at midnight, and it is *less*.
- **Tap ✕** on a row to dismiss that light, with the same meaning it has in the
  menu bar: a session that is still alive comes back on its next hook.
- The screen is kept awake while the page is in front.

It is a screen, not a notification. Put Safari in the background and the lights
stop arriving; waking the phone brings them back within the second. Getting a
light onto the lock screen means a signed app and a Live Activity, which is a
different project.

A frame goes out once a second, and the page drains its own colours — grey, with
a red *disconnected* — after three seconds of silence. That is the 15-minute
stale rule again, and it matters more here: a phone across the room has no other
way to tell you it stopped listening, and a light that is confidently wrong is
worse than no light at all.

### What it opens

This is the only part of TrafficLight that touches the network. Nothing starts it
for you — not the installer, not the login item — and it stops when you Ctrl-C.

It listens on port 8787 on every interface, so anything on that Wi-Fi can reach
the port. The URL therefore carries a token, generated on first use and kept in
`~/.trafficlight/serve-token`; a request without it gets a 401 and nothing else.
One shared secret over plain HTTP is enough for a home or an office desk. It is
not café Wi-Fi material.

```bash
tl serve --port 9000        # somewhere else
tl serve --no-qr            # just print the URL
```

## Shell

```bash
tl list     # current state as text
tl log      # what the hooks actually reported, newest last
tl cursor   # one pass over Cursor's state database (the app runs this for you)
tl serve    # the lights in a browser, for a phone on the same network
tl clear    # wipe all lights
tl dir      # where the state files live
```

`tl log` is the thing to reach for when a light looks wrong: hooks fire out of
sight, so it's the only way to tell "wrong state written" from "the event never
arrived".

### Scripts that call `claude -p`

`claude -p` answers one prompt and exits, and a script can run hundreds of them,
so by default they get no light. To watch one — a long task you started that way,
say — set `TL_SHOW_HEADLESS` where you launch it:

```bash
TL_SHOW_HEADLESS=1 claude -p "fix the failing tests"
```

Anything launched from there inherits it, so putting it in front of a script
shows every `claude -p` the script runs. A hidden one leaves a single
`hidden (claude -p)` line in `tl log`.

## Language

The interface is English, and switches to Simplified Chinese when your system
language is Chinese. Force either one with `TL_LANG`:

```bash
TL_LANG=zh ~/Applications/TrafficLight.app/Contents/MacOS/trafficlight
```

Adding a language means adding one table to [`src/strings.m`](src/strings.m) —
the English strings are the keys, so an untranslated string falls back to
English rather than breaking. Pull requests welcome.

## How it works

Two pieces, deliberately not talking to each other directly:

- **[`src/tl.m`](src/tl.m)** — a reporter the agents call from their hooks. Each
  invocation writes one JSON file to
  `~/.trafficlight/sessions/<agent>-<session>.json` and exits. No daemon, no
  locking, no IPC. A session with no project directory of its own — one whose
  hook sends no cwd, so the fallback lands on `~/.claude`, the config directory —
  still gets a light, but it is called *no directory* rather than `.claude`, and
  it has no path to reveal in Finder. A `claude -p` gets none; `tl` knows it by
  the command line of the Claude Code process that fired the hook.
- **[`src/trafficlight.m`](src/trafficlight.m)** + **[`src/hud.m`](src/hud.m)** —
  the menu bar app and its panel. Polls that directory twice a second and renders
  it. It never writes a state file — only prunes dead ones, and keeps the names
  you give lights in a sidecar of its own — so a wedged agent cannot wedge the
  UI, and killing either side leaves the other working. The one thing it
  initiates is `tl cursor`, every three seconds, because Cursor has no hook that
  could call it (see below); even there it spawns the reporter rather than
  writing the record itself. [`src/ring.m`](src/ring.m) is the keyboard ring,
  spoken to over USB in VIA's raw HID protocol, with no driver;
  [`src/approval.m`](src/approval.m) finds the Codex conversations that wait for an
  approval; [`src/pad.m`](src/pad.m) is the number pad and what its keys open;
  [`src/deck.m`](src/deck.m) is the agent keys, in the Codex Micro's protocol, and
  [`src/hive.m`](src/hive.m) the MADE90's other lights, in that of its configurator.

State is derived from which hook fired:

| hook event | light |
|---|---|
| `SessionStart` | ⚪ idle |
| `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PreCompact` | 🟢 working |
| `PostToolUse` with an error in `tool_response` | 🟣 error |
| `Notification` (permission prompt, idle nag) | 🔴 waiting |
| `PreToolUse` for `AskUserQuestion` or `ExitPlanMode` | 🔴 waiting |
| `PreToolUse` for the desktop app's own requests: an app, the screen, a site, a folder | 🔴 waiting |
| `Stop`, `SubagentStop` after the turn, Codex `agent-turn-complete` | 🟡 finished |
| `SessionEnd` | light removed |

A question is a red light the moment it is asked. The turn is still open while
`AskUserQuestion` waits for you — no `Stop` fires, and the idle `Notification` is
a minute away — but the agent cannot move, which is exactly what red means; the
row shows the question itself. Your answer is the `PostToolUse` that turns it
green again. A plan waiting for approval is the same light.

So is the desktop app asking to control an app or the whole screen, to open a
site in its browser, or to read a folder. Those tools put up their own dialog
from inside the call, so Claude Code sees no permission prompt and never sends a
`Notification`; `tl` knows them by name.

The name on a row is read on every hook as well. Claude Code writes the title you
see in the sidebar into the session's transcript as a `custom-title` line and
rewrites it there each turn, and every hook names the transcript, so `tl` reads
the last of those off the transcript's tail — all of it only on the first hook
of a session it has no record of. That is why the title arrives a turn after
the light does, and why a rename shows up on the next hook rather than at once.

Each record also carries whether the **turn** is still going: `UserPromptSubmit`
starts one, `Stop` ends one. It matters because hooks keep firing after a turn
ends — a backgrounded command, a subagent tidying up — and treating those as
"working" is what leaves a finished session glowing green when it has actually
stopped. So once the turn has ended, background events cannot pull a 🟡 or 🔴
back to 🟢; they can only be replaced by your next prompt.

The elapsed time on each row is "how long has it meant this", not "when did we
last hear from it". Every hook rewrites the record, so the last-seen timestamp
restarts on every tool call — useless as a clock. Each record therefore carries
a separate `since`, stamped only when the light actually changes meaning or a
new turn begins.

Two time-based rules keep the bar honest without any extra process:

- 🟢 working → ⚪ lost after 15min of silence (the agent probably died)
- any file older than 12h is deleted

## Cursor

Cursor's lights don't come from hooks. They can't: Cursor reads Claude Code's
`~/.claude/settings.json` and maps its own events onto Claude's names, but it
does that wherever the window's backend runs — so a **Remote-SSH window looks
for our hook on the server**, finds nothing, and reports nothing. Its own log
says so plainly:

```
Claude user config path: /home/you/.claude/settings.json
No user hooks configuration found
```

No local config can change that, and nothing on the server should have to be
installed to fix it. But the window's *interface* is local even when its backend
is not, so Cursor keeps a row for every open conversation — remote ones included
— in a database on this machine:

```
~/Library/Application Support/Cursor/User/globalStorage/state.vscdb
```

`tl cursor` reads `composerHeaders` out of it, read-only, and writes the same
records a hook would:

| column | light |
|---|---|
| `hasBlockingPendingActions` | 🔴 waiting |
| `unfinishedRunAt` | 🟢 working |
| `hasUnreadMessages` | 🟡 finished |
| none of them | no light — you've read it, so it isn't news |

It is the better source even for local windows. Cursor's event map has no entry
for `Notification` or `PermissionRequest`, so a hook-fed Cursor light could never
turn red at all; `hasBlockingPendingActions` does. The row also carries `name` —
Cursor's own title for the conversation, which beats naming every light after a
directory two of them share — and `subtitle`, which becomes the detail line. A
remote workspace gets no cwd, since its path means nothing on this machine and
there is nothing here to reveal.

### What is still running

The database says nothing about a command that outlives the turn that started
it — which is the one you would most want to be told about. The conversation
goes quiet, its light turns 🟡, and the training run it kicked off an hour ago
is still going.

Cursor writes every command its agent runs to a file of its own:

```
~/.cursor/projects/<project>/terminals/<shell>.txt
```

A short front matter block — pid, cwd, command, title, `started_at` — and then
that command's output as it arrives. The block is padded to a fixed width and
rewritten in place, so `status:` appears the moment the command ends and nothing
below it moves. A file with a command and no status is the file's own word that
it is still running, and it becomes the detail line of every light in that
directory: `running: Training a model`, or `2 running: …` when there is more
than one. Matching is on the directory the command runs in, not on the project
folder's name — the name is a mangling of the path we would have to reproduce
exactly, and the file states the path itself.

That word alone is not enough. Cursor quitting mid-command leaves a file saying
`running` for ever, so the pid gets asked too — and asked properly: pids are
recycled and one of these files can outlive its process by months, so whatever
holds the number now has to have existed by the time the command was launched.
Files last written before this boot are skipped without being opened, which is
what keeps a three-second poll off a few hundred dead ones.

Local commands only, necessarily: a Remote-SSH window writes these files on the
far end.

Because Cursor keeps the flags honest, its lights need no dismissing: a
conversation stops being a light the moment you read it. Anything Cursor no
longer claims is swept up on the next pass, so `tl cursor` is the whole truth
about Cursor every time it runs rather than an increment on the last run.

The menu bar app runs it every three seconds — it is already awake twice a
second, so it does the asking, but `tl` still does the writing.

The freshness a Cursor light ages out on is Cursor's, not the row's. A
conversation can spend twenty minutes inside one long tool call without Cursor
rewriting either its `lastUpdatedAt` or its subtitle, so a row that looks frozen
is not the same as a session that has gone quiet — read it that way and the light
goes ⚪ stale underneath something that is still working, which is exactly what it
did before this rule. What silence really looks like is Cursor being gone, and
its database says so: it is written constantly while the app is open. So the
modification time of `state.vscdb` (its `-wal`, in practice) is the last moment
we can say Cursor was there, and it dates every row in the file. When Cursor
quits, that stops moving, and every light it owns ages out on the ordinary
15-minute rule.

Cursor's hook events still arrive, and are dropped on the floor. Two writers on
one record would only fight over the clock.

## Codex

Every three seconds TrafficLight reads thread names and latest turn states from
`~/.codex/state_*.sqlite` and `thread_history_1.sqlite` in read-only mode.
Running turns show green, completed turns yellow and failures purple. The ring
and number pad use the same thread IDs as the menu. If the local history schema
is unavailable, `notify` can still report completed turns.

For live Codex turns, TrafficLight checks visible approval badges and permission buttons using macOS Accessibility. A matching conversation takes priority in red until the prompt clears. An unmatched permission card shows a general red Codex indicator. Hidden or unrecognized prompts may be missed. This check does not answer requests or save UI text.

## Wiring up another agent

Anything that can run a command on an event can light a dot. The reporter takes
its payload on stdin or as a trailing JSON argument, and nothing about it is
Claude-specific:

```bash
tl report --agent myagent --event UserPromptSubmit --session abc123 --cwd "$PWD"
tl report --agent myagent --state waiting --session abc123    # set a light directly
tl end    --agent myagent --session abc123                    # remove it
```

`--state` accepts `idle`, `running`, `done`, `waiting`, `error`. Without it, the
state is derived from `--event` using the table above.

## Hacking

```bash
make build     # build both binaries into build/
make test      # unit tests + a replay of hook sequences
make install   # same as ./install.sh
```

[`test/title_test.m`](test/title_test.m) covers the bar-title logic (ordering,
blink window, `+N` collapse, the idle-gets-no-dot rule), the name-or-directory
fallback, the decay rules, and what the keyboard ring and the agent keys show — the app object is compiled with its `main()`
renamed away so the test can link the real functions.
[`test/turn_test.sh`](test/turn_test.sh) replays hook sequences against a scratch
`TL_DIR` and checks the state machine, including that background work cannot
un-finish a session and that a hook rewriting a record does not lose the name you
gave that light. It also builds a fixture `composerHeaders` database and points
`TL_CURSOR_DB` at it, to check every column that becomes a light, that a
Remote-SSH conversation lights up with nothing to reveal, that subagent and
archived rows are not sessions of yours, and that a light Cursor no longer claims
is swept up.

[`test/serve_test.sh`](test/serve_test.sh) starts `tl serve` on a real socket and
asks it what the browser would: that the frame is sorted and decayed by the same
shared rules, that the wrong token gets a 401, that the stream actually sends
frames, and that a dismiss deletes exactly the one state file it names and no
path it does not.

The rules a light is read by — where the files are, when green goes stale, which
colour outranks which — live in [`src/session.m`](src/session.m), which both
binaries link. There is nowhere for the menu bar and the phone to disagree.

Both binaries honour `TL_DIR`, so you can run a whole second world of lights
without touching the real one.

## License

[MIT](LICENSE).
