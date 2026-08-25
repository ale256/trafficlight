#!/bin/bash
# Replays hook sequences against a scratch state directory and checks what the
# light ends up saying. Covers the rule that keeps a finished session from being
# dragged back to "running" by background work.
set -euo pipefail
cd "$(dirname "$0")/.."

export TL_DIR="$(mktemp -d)/sessions"
mkdir -p "$TL_DIR"
trap 'rm -rf "$(dirname "$TL_DIR")"' EXIT
TL=./build/tl
FILE="$TL_DIR/claude-s1.json"
failures=0

fire() { "$TL" report --agent claude --session s1 --cwd /tmp/proj --event "$1" </dev/null; }

state() { python3 -c "import json,sys; print(json.load(open('$FILE'))['state'])" 2>/dev/null || echo "(no file)"; }

check() {  # check <what> <want>
  got="$(state)"
  if [[ "$got" == "$2" ]]; then printf 'ok   %-38s %s\n' "$1" "$got"
  else printf 'FAIL %-38s got %s want %s\n' "$1" "$got" "$2"; failures=$((failures + 1)); fi
}

fire SessionStart      ; check "session start is idle"            idle
fire UserPromptSubmit  ; check "a prompt starts the turn"         running
fire PreToolUse        ; check "tool calls keep it running"       running
fire Stop              ; check "stop finishes the turn"           done
fire PostToolUse       ; check "background tool leaves it done"   done
fire PreToolUse        ; check "still done, not running"          done
fire SubagentStop      ; check "background agent also finishes"   done
fire Notification      ; check "permission prompt blocks on you"  waiting
fire PostToolUse       ; check "background tool leaves red alone" waiting
fire SubagentStop      ; check "subagent leaves red alone"        waiting
fire UserPromptSubmit  ; check "your next prompt restarts it"     running
fire SessionEnd        ; check "session end removes the light"    "(no file)"

# The clock the rows show is "how long has it meant this", not "when did we last
# hear from it" — so the tool calls inside a turn must not restart it.
field() { python3 -c "import json; print(json.load(open('$FILE'))['$1'])" 2>/dev/null || echo ""; }

same() {  # same <what> <before>
  got="$(field since)"
  if [[ "$got" == "$2" ]]; then printf 'ok   %-38s clock held\n' "$1"
  else printf 'FAIL %-38s clock restarted (%s -> %s)\n' "$1" "$2" "$got"; failures=$((failures + 1)); fi
}

differs() {  # differs <what> <before>
  got="$(field since)"
  if [[ "$got" != "$2" ]]; then printf 'ok   %-38s clock restarted\n' "$1"
  else printf 'FAIL %-38s clock held but should restart\n' "$1"; failures=$((failures + 1)); fi
}

echo
fire UserPromptSubmit ; started="$(field since)"
fire PreToolUse       ; same    "a tool call keeps the clock"       "$started"
fire PostToolUse      ; same    "so does the result"                "$started"
fire PreToolUse       ; same    "and the next tool call"            "$started"
fire Stop             ; differs "a finish restarts the clock"       "$started"
finished="$(field since)"
fire PostToolUse      ; same    "background work keeps it too"      "$finished"
fire UserPromptSubmit ; differs "your next prompt restarts it"      "$finished"

# Names live in a sidecar, not in the state file, so a hook rewriting the record
# can't wipe one — and `tl list` says what the light is actually called.
echo
fire UserPromptSubmit
printf '{"claude-s1": "\u5b9e\u9a8c A"}' > "$(dirname "$TL_DIR")/names.json"
fire PreToolUse
got="$("$TL" list | cut -c20- )"
if [[ "$got" == "实验 A" ]]; then printf 'ok   %-38s %s\n' "a named light keeps its name" "$got"
else printf 'FAIL %-38s got %s want 实验 A\n' "a named light keeps its name" "$got"; failures=$((failures + 1)); fi

# Cursor's lights don't come from hooks at all — see tl.m. They are read out of
# Cursor's own state database, which is the only source that covers a Remote-SSH
# window, whose agent runs on a machine our hooks were never installed on.
echo
export TL_CURSOR_DB="$(dirname "$TL_DIR")/state.vscdb"
WS="/tmp/proj/parser"

python3 - "$TL_CURSOR_DB" "$WS" <<'FIXTURE'
import sqlite3, sys, json, time
db, ws = sys.argv[1], sys.argv[2]
now = int(time.time() * 1000)
c = sqlite3.connect(db)
c.execute("CREATE TABLE composerHeaders (composerId TEXT PRIMARY KEY, workspaceId TEXT,"
          " createdAt INTEGER, lastUpdatedAt INTEGER, isArchived INTEGER,"
          " isSubagent INTEGER, recency INTEGER, checkpointAt INTEGER, value TEXT)")

def row(cid, name, updated=now, archived=0, subagent=0, uri=None, **flags):
    v = {"name": name, "subtitle": "Read a.py", **flags}
    if uri: v["workspaceIdentifier"] = {"uri": uri}
    c.execute("INSERT INTO composerHeaders VALUES (?,?,?,?,?,?,?,?,?)",
              (cid, "w", now, updated, archived, subagent, 0, 0, json.dumps(v)))

LOCAL  = {"scheme": "file", "path": ws}
REMOTE = {"scheme": "vscode-remote", "path": "/home/dev/parser",
          "authority": "ssh-remote+devbox"}
row("run1",    "Fix the parser",     uri=LOCAL,  unfinishedRunAt=now)
row("remote1", "Server access",      uri=REMOTE, unfinishedRunAt=now)
row("block1",  "Needs permission",   uri=LOCAL,  hasBlockingPendingActions=True)
row("unread1", "Finished, unread",   uri=LOCAL,  hasUnreadMessages=True)
row("quiet1",  "Read and done with", uri=LOCAL)
row("sub1",    "A subagent",         uri=LOCAL,  subagent=1, unfinishedRunAt=now)
row("arch1",   "Archived",           uri=LOCAL,  archived=1, unfinishedRunAt=now)
row("old1",    "Yesterday",          uri=LOCAL,  updated=now - 13 * 3600 * 1000,
                                     unfinishedRunAt=now)
c.commit()
FIXTURE

get() {  # get <file> <key>
  python3 -c "import json; print(json.load(open('$1')).get('$2',''))" 2>/dev/null || echo "(no file)"
}

want() {  # want <what> <got> <expected>
  if [[ "$2" == "$3" ]]; then printf 'ok   %-38s %s\n' "$1" "$2"
  else printf 'FAIL %-38s got %s want %s\n' "$1" "$2" "$3"; failures=$((failures + 1)); fi
}

# A light from a previous pass that Cursor no longer claims must not survive one.
echo '{"agent":"cursor","state":"running"}' > "$TL_DIR/cursor-vanished.json"
"$TL" cursor

want "a running conversation is a light"  "$(get "$TL_DIR/cursor-run1.json" state)"   running
want "named by Cursor, not by directory"  "$(get "$TL_DIR/cursor-run1.json" project)" "Fix the parser"
want "a local workspace is revealable"    "$(get "$TL_DIR/cursor-run1.json" cwd)"     "$WS"
want "and it is Cursor's light"           "$(get "$TL_DIR/cursor-run1.json" agent)"   cursor
# The whole point: a Remote-SSH session, which no hook of ours can ever see.
want "a remote session still lights up"   "$(get "$TL_DIR/cursor-remote1.json" state)" running
want "but has nothing local to reveal"    "$(get "$TL_DIR/cursor-remote1.json" cwd)"   ""
# Red is the state Cursor's hooks cannot report at all — it sends no Notification.
want "a blocked conversation is red"      "$(get "$TL_DIR/cursor-block1.json" state)"  waiting
want "an unread finish is yellow"         "$(get "$TL_DIR/cursor-unread1.json" state)" done
want "one you have read is no light"      "$(get "$TL_DIR/cursor-quiet1.json" state)"  "(no file)"
want "a subagent is not your session"     "$(get "$TL_DIR/cursor-sub1.json" state)"    "(no file)"
want "nor is an archived one"             "$(get "$TL_DIR/cursor-arch1.json" state)"   "(no file)"
want "nor one from yesterday"             "$(get "$TL_DIR/cursor-old1.json" state)"    "(no file)"
want "and a dropped light is swept up"    "$(get "$TL_DIR/cursor-vanished.json" state)" "(no file)"

# Cursor also runs Claude Code's hook line verbatim. Those events are dropped on
# the floor: the database says it better, and two writers on one record would
# fight over the clock.
printf '{"cursor_version":"3.17.8","session_id":"h1","workspace_roots":["%s"]}' "$WS" \
  | "$TL" report --agent claude --event UserPromptSubmit
want "a cursor hook writes nothing"       "$(get "$TL_DIR/claude-h1.json" state)"      "(no file)"
want "not under cursor's name either"     "$(get "$TL_DIR/cursor-h1.json" state)"      "(no file)"

# Claude Code sends no cursor_version, and must be left exactly as it was.
printf '{"session_id":"cc1","cwd":"/tmp/proj"}' | "$TL" report --agent claude --event UserPromptSubmit
want "claude is untouched"                "$(get "$TL_DIR/claude-cc1.json" agent)"     claude
want "and still named for its directory"  "$(get "$TL_DIR/claude-cc1.json" project)"   proj

# Interface strings follow the system language, or TL_LANG when it is set. The
# one string `tl` renders itself is the label for a session with no project.
echo
lang_project() {  # lang_project <lang>
  TL_LANG="$1" "$TL" report --agent claude --session lang --cwd "$HOME/.claude" \
      --event UserPromptSubmit </dev/null
  get "$TL_DIR/claude-lang.json" project
}
want "english is the default"             "$(lang_project en)"      "no directory"
want "TL_LANG=zh translates it"           "$(lang_project zh-Hans)" "无目录"

echo
[[ $failures == 0 ]] && echo "all passed" || echo "$failures FAILED"
exit $((failures > 0))
