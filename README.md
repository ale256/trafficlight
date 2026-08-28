<div align="center">

<img src="docs/hero.svg" alt="TrafficLight — a strip of coloured dots in the macOS menu bar, one per live agent session" width="880">

### One light per live agent session, in your macOS menu bar.

Claude Code · Codex · Cursor — including Cursor's Remote‑SSH windows.<br>
No daemon, no network, no telemetry. Two small binaries and a folder of JSON.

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
More than eight busy sessions collapse into a `+N`.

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

Nothing leaves the machine, and nothing is written outside your home directory.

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

- **Drag** it from anywhere on the panel; the position sticks across restarts,
  and is reset if the screen it lived on gets unplugged.
- **Grouped by app**: rows sit in one block per agent, each under its own
  label, so a couple of Claude Code sessions and a Cursor window read as two
  blocks rather than a shuffled list. Blocks keep the urgency order — the one
  holding the loudest light is still on top — and the labels only appear once
  there is more than one app on the panel.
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

## Naming a light

By default a row is called after the directory the session is running in, which
stops being useful the moment two sessions share one repo. Right-click either a
panel row or the menu bar's *Rename one light* list and type something; leave the
box empty to go back to the directory name.

Names are kept in `~/.trafficlight/names.json`, keyed by state file — not in the
state file itself, which `tl` overwrites on every single hook. So the name sticks
through the session's whole life, survives dismissing the light (it comes back
named on the next hook), and is dropped only when the record is pruned for good
after 12h. Claude sessions are keyed by session id, so a name belongs to that
one session; Codex has no session id, so a name there belongs to the directory.
Cursor lights are keyed by conversation, and already arrive with a name of their
own — renaming one overrides that.

Dismissing a light deletes its state file. A session that is still alive lights
up again on its next hook — which is the point: it comes back when there is
something new to say.

## Shell

```bash
tl list     # current state as text
tl log      # what the hooks actually reported, newest last
tl cursor   # one pass over Cursor's state database (the app runs this for you)
tl clear    # wipe all lights
tl dir      # where the state files live
```

`tl log` is the thing to reach for when a light looks wrong: hooks fire out of
sight, so it's the only way to tell "wrong state written" from "the event never
arrived".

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
  it has no path to reveal in Finder.
- **[`src/trafficlight.m`](src/trafficlight.m)** + **[`src/hud.m`](src/hud.m)** —
  the menu bar app and its panel. Polls that directory twice a second and renders
  it. It never writes a state file — only prunes dead ones, and keeps the names
  you give lights in a sidecar of its own — so a wedged agent cannot wedge the
  UI, and killing either side leaves the other working. The one thing it
  initiates is `tl cursor`, every three seconds, because Cursor has no hook that
  could call it (see below); even there it spawns the reporter rather than
  writing the record itself.

State is derived from which hook fired:

| hook event | light |
|---|---|
| `SessionStart` | ⚪ idle |
| `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PreCompact` | 🟢 working |
| `PostToolUse` with an error in `tool_response` | 🟣 error |
| `Notification` (permission prompt, idle nag) | 🔴 waiting |
| `Stop`, `SubagentStop` after the turn, Codex `agent-turn-complete` | 🟡 finished |
| `SessionEnd` | light removed |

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

Because Cursor keeps the flags honest, its lights need no dismissing: a
conversation stops being a light the moment you read it. Anything Cursor no
longer claims is swept up on the next pass, so `tl cursor` is the whole truth
about Cursor every time it runs rather than an increment on the last run.

The menu bar app runs it every three seconds — it is already awake twice a
second, so it does the asking, but `tl` still does the writing. `updated` follows
the row's own pulse (`lastUpdatedAt`, plus the subtitle changing as tools run)
rather than the clock, so a conversation abandoned mid-run — `unfinishedRunAt`
left set, nothing moving — ages out on the ordinary 15-minute stale rule instead
of glowing green for ever.

Cursor's hook events still arrive, and are dropped on the floor. Two writers on
one record would only fight over the clock.

## Codex

Codex has no per-turn hooks, only a `notify` program, so its light shows 🟡 when
a turn ends but never 🟢 while it works. It also passes no session id or working
directory, so the reporter falls back to `basename-hash(cwd)` — one light per
project directory rather than per session.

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
fallback, and the decay rules — the app object is compiled with its `main()`
renamed away so the test can link the real functions.
[`test/turn_test.sh`](test/turn_test.sh) replays hook sequences against a scratch
`TL_DIR` and checks the state machine, including that background work cannot
un-finish a session and that a hook rewriting a record does not lose the name you
gave that light. It also builds a fixture `composerHeaders` database and points
`TL_CURSOR_DB` at it, to check every column that becomes a light, that a
Remote-SSH conversation lights up with nothing to reveal, that subagent and
archived rows are not sessions of yours, and that a light Cursor no longer claims
is swept up.

Both binaries honour `TL_DIR`, so you can run a whole second world of lights
without touching the real one.

## License

[MIT](LICENSE).
