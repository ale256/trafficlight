#!/bin/bash
# Replays hook sequences against a scratch state directory and checks what the
# light ends up saying. Covers the rule that keeps a finished session from being
# dragged back to "running" by background work.
set -euo pipefail
cd "$(dirname "$0")/.."

export TL_DIR="$(mktemp -d)/sessions"
# These hooks are fired by hand, so if a `claude -p` is what runs this script,
# they would all count as its own and light nothing.
export TL_SHOW_HEADLESS=1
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
export TL_CURSOR_PROJECTS="$(dirname "$TL_DIR")/projects"
WS="/tmp/proj/parser"
WS2="/tmp/proj/builder"

python3 - "$TL_CURSOR_DB" "$WS" "$WS2" <<'FIXTURE'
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
LOCAL2 = {"scheme": "file", "path": sys.argv[3]}
REMOTE = {"scheme": "vscode-remote", "path": "/home/dev/parser",
          "authority": "ssh-remote+devbox"}
row("run1",    "Fix the parser",     uri=LOCAL,  unfinishedRunAt=now)
row("many1",   "Building",           uri=LOCAL2, unfinishedRunAt=now)
row("remote1", "Server access",      uri=REMOTE, unfinishedRunAt=now)
row("block1",  "Needs permission",   uri=LOCAL,  hasBlockingPendingActions=True)
row("unread1", "Finished, unread",   uri=LOCAL,  hasUnreadMessages=True)
row("quiet1",  "Read and done with", uri=LOCAL)
row("sub1",    "A subagent",         uri=LOCAL,  subagent=1, unfinishedRunAt=now)
row("arch1",   "Archived",           uri=LOCAL,  archived=1, unfinishedRunAt=now)
row("old1",    "Yesterday",          uri=LOCAL,  updated=now - 13 * 3600 * 1000,
                                     unfinishedRunAt=now)
# A conversation twenty minutes into one long tool call: Cursor rewrites neither
# its stamp nor its subtitle for the whole run, so the row looks frozen even
# though it is the busiest thing on the machine.
row("long1",   "Training a model",   uri=LOCAL,  updated=now - 40 * 60 * 1000,
                                     unfinishedRunAt=now - 40 * 60 * 1000)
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

# The freshness a light ages out on is Cursor's, not the row's. A row can sit
# still for the length of a long tool call; as long as Cursor is writing to its
# database, that is not silence, and the light must not go stale underneath a
# session that is still working.
age() { python3 -c "import json,time; print(int(time.time() - json.load(open('$1'))['updated']))"; }
fresh="$(age "$TL_DIR/cursor-long1.json")"
if (( fresh < 60 )); then printf 'ok   %-38s %ss old\n' "a long run stays fresh" "$fresh"
else printf 'FAIL %-38s %ss old, would go stale\n' "a long run stays fresh" "$fresh"; failures=$((failures + 1)); fi

# And when Cursor is gone, its database stops moving and every light it owns
# ages out on the ordinary rule.
touch -t "$(date -v-30M +%Y%m%d%H%M)" "$TL_CURSOR_DB"
"$TL" cursor
gone="$(age "$TL_DIR/cursor-long1.json")"
if (( gone > 1500 )); then printf 'ok   %-38s %ss old\n' "a closed Cursor ages out" "$gone"
else printf 'FAIL %-38s %ss old, would never go stale\n' "a closed Cursor ages out" "$gone"; failures=$((failures + 1)); fi

# Cursor writes every command its agent runs to a file of its own, and rewrites
# that file's header the moment the command ends. A header with a command, no
# status, and a pid still answering is therefore work that is still going —
# which is the half a conversation's own row never says, because the command
# that matters is exactly the one that outlives the turn that started it.
echo
now_iso="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
ago_iso="$(date -u -v-1M +%Y-%m-%dT%H:%M:%S.000Z)"
sleep 0 & dead=$!; wait $dead     # a pid that is definitely nobody's any more

term() {  # term <project> <id> <cwd> <pid> <started> <title> [status]
  local dir="$TL_CURSOR_PROJECTS/$1/terminals"
  mkdir -p "$dir"
  {
    echo "---"
    echo "pid: $4"
    echo "cwd: \"$3\""
    echo "command: \"python train.py --epochs 200\""
    echo "title: \"$6\""
    if [[ -n "${7:-}" ]]; then echo "status: $7   "; fi
    echo "started_at: $5"
    echo "running_for_ms: 1000   "
    echo "---"
    echo "epoch 1/200"
  } > "$dir/$2.txt"
}

term p1 100 "$WS"  $$     "$now_iso" "Training a model"
term p1 101 "$WS"  $$     "$now_iso" "Yesterday's build"  succeeded
term p1 102 "$WS"  $dead  "$now_iso" "Killed with Cursor"
term p1 103 "$WS"  $$     "2020-01-01T00:00:00.000Z" "Somebody else's pid"
term p2 200 "$WS2" $$     "$now_iso" "Serving the docs"
term p2 201 "$WS2" $$     "$ago_iso" "Watching the tests"
# The terminal you opened yourself: a pid and a directory, no command. Never the
# agent's, so never a row's business.
mkdir -p "$TL_CURSOR_PROJECTS/p1/terminals"
printf -- '---\npid: %s\ncwd: %s\n---\n' $$ "$WS" > "$TL_CURSOR_PROJECTS/p1/terminals/1.txt"

# Four files in that project, one of them running: the finished one, the one
# whose pid died with Cursor, and the one whose pid now belongs to somebody
# else all have to drop out for this to read singular.
"$TL" cursor
want "a running command outranks the row" "$(get "$TL_DIR/cursor-run1.json" detail)" \
     "running: Training a model"
# The one that pays for all of this: the conversation is finished and yellow,
# and the run it started is still going.
want "a finished light still says so"     "$(get "$TL_DIR/cursor-unread1.json" detail)" \
     "running: Training a model"
want "two of them count, newest first"    "$(get "$TL_DIR/cursor-many1.json" detail)" \
     "2 running: Serving the docs"
# Nothing in that directory is running, so the row goes back to saying what the
# conversation last did.
want "a remote command is not ours"       "$(get "$TL_DIR/cursor-remote1.json" detail)" "Read a.py"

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

# `claude -p` gets no light unless asked for. What tells it apart is the command
# line of the Claude Code above the hook, so stand one in: bash under the name
# `claude`, whose arguments after the script are its own to ignore. The `:` keeps
# bash from exec'ing the last command and vanishing from the chain.
echo
FAKE="$(dirname "$TL_DIR")/claude"
ln -s /bin/bash "$FAKE"
under() {  # under <show> <session> <event> [claude's arguments...]
  local show="$1" id="$2" event="$3"; shift 3
  TL_SHOW_HEADLESS="$show" "$FAKE" --norc -c \
    "'$TL' report --agent claude --session $id --cwd /tmp/proj --event $event </dev/null; :" "$@"
}
light() { get "$TL_DIR/claude-$1.json" state; }
under "" p1 UserPromptSubmit -p --model haiku
want "claude -p gets no light"            "$(light p1)" "(no file)"
under "" p2 UserPromptSubmit --model haiku --print
want "nor does --print"                   "$(light p2)" "(no file)"
under "" p3 UserPromptSubmit -cp
want "nor -p folded in with -c"           "$(light p3)" "(no file)"
under "" p4 UserPromptSubmit --model haiku
want "claude without it does"             "$(light p4)" running
under "" p5 UserPromptSubmit -- -p
want "a prompt that says -p is not one"   "$(light p5)" running
under 1 p6 UserPromptSubmit -p
want "TL_SHOW_HEADLESS=1 shows it"        "$(light p6)" running
under 0 p7 UserPromptSubmit -p
want "TL_SHOW_HEADLESS=0 does not"        "$(light p7)" "(no file)"
# A light from before it was hidden must not be left behind.
under "" p6 PreToolUse -p
want "a light it already had goes out"    "$(light p6)" "(no file)"
# Only the nearest one counts: a session you opened, somewhere below a `-p`.
TL_SHOW_HEADLESS="" "$FAKE" --norc -c "'$FAKE' --norc -c \"'$TL' report --agent claude \
  --session p8 --cwd /tmp/proj --event UserPromptSubmit </dev/null; :\"; :" -p
want "the nearest claude is what counts"  "$(light p8)" running
under "" p9 SessionStart -p
want "the log says why it is dark"        "$("$TL" log | grep -c 'hidden (claude -p)')" 1
rm -f "$TL_DIR"/claude-p?.json

# A window with a name of its own is called by it. Claude Code writes the title
# you see in the sidebar into the transcript — rewritten every turn — and every
# hook names the transcript, so the light reads it off the tail.
echo
TR="$(dirname "$TL_DIR")/transcript.jsonl"
printf '{"type":"summary","summary":"x"}\n{"type":"custom-title","customTitle":"评估 DeepSeek","sessionId":"t1"}\n{"type":"user","message":"hi"}\n' > "$TR"
hook() {  # hook <session> <event>
  printf '{"session_id":"%s","cwd":"/tmp/proj","transcript_path":"%s"}' "$1" "$TR" \
    | "$TL" report --agent claude --event "$2"
}
hook t1 UserPromptSubmit
want "a titled window is called by it"    "$(get "$TL_DIR/claude-t1.json" title)"   "评估 DeepSeek"
want "the directory is still on record"   "$(get "$TL_DIR/claude-t1.json" project)" proj
want "and tl list says the title"         "$("$TL" list | grep -c '评估 DeepSeek')" 1
# Renamed mid-session: the newest line wins, with its escapes undone.
printf '{"type":"custom-title","customTitle":"Round \\"two\\"","sessionId":"t1"}\n' >> "$TR"
hook t1 PreToolUse
want "a rename shows on the next hook"    "$(get "$TL_DIR/claude-t1.json" title)"   'Round "two"'
# A title at the very top of a long transcript — the first hook of a resumed
# session — is found by reading back as far as it takes. After that only the
# tail is read, and a tail with no title in it keeps the one on record.
{ printf '{"type":"custom-title","customTitle":"deep","sessionId":"t2"}\n'
  head -c 600000 /dev/zero | tr '\0' 'x'; printf '\n'; } > "$TR"
hook t2 UserPromptSubmit
want "a title far back is still found"    "$(get "$TL_DIR/claude-t2.json" title)"   deep
hook t2 PreToolUse
want "and kept while only the tail is read" "$(get "$TL_DIR/claude-t2.json" title)" deep
# No transcript, no title: the row falls back to the directory on its own.
printf '{"session_id":"t3","cwd":"/tmp/proj"}' | "$TL" report --agent claude --event UserPromptSubmit
want "no title means the directory"       "$(get "$TL_DIR/claude-t3.json" title)"   ""

# A question is a red light. The turn is still open while AskUserQuestion waits
# for you, so no Stop fires and the idle Notification is a minute away — but the
# agent cannot move, which is exactly what red means.
echo
printf '{"session_id":"q1","cwd":"/tmp/proj","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which fix first?"}]}}' \
  | "$TL" report --agent claude --event PreToolUse
want "a question blocks on you"           "$(get "$TL_DIR/claude-q1.json" state)"  waiting
want "and the row says what it asked"     "$(get "$TL_DIR/claude-q1.json" detail)" "Which fix first?"
printf '{"session_id":"q1","cwd":"/tmp/proj","tool_name":"AskUserQuestion","tool_response":{}}' \
  | "$TL" report --agent claude --event PostToolUse
want "your answer gets it moving again"   "$(get "$TL_DIR/claude-q1.json" state)"  running
printf '{"session_id":"q1","cwd":"/tmp/proj","tool_name":"ExitPlanMode"}' \
  | "$TL" report --agent claude --event PreToolUse
want "so does a plan awaiting approval"   "$(get "$TL_DIR/claude-q1.json" state)"  waiting
printf '{"session_id":"q1","cwd":"/tmp/proj","tool_name":"Bash"}' \
  | "$TL" report --agent claude --event PreToolUse
want "an ordinary tool call is green"     "$(get "$TL_DIR/claude-q1.json" state)"  running

# The desktop app's own tools put up an approval dialog from inside the call, so
# Claude Code never sees a permission prompt and sends no Notification at all.
asks() {  # asks <tool> <tool_input>
  printf '{"session_id":"a1","cwd":"/tmp/proj","tool_name":"%s","tool_input":%s}' "$1" "$2" \
    | "$TL" report --agent claude --event PreToolUse
  get "$TL_DIR/claude-a1.json" state
}
answered() {
  printf '{"session_id":"a1","cwd":"/tmp/proj","tool_name":"x","tool_response":{}}' \
    | "$TL" report --agent claude --event PostToolUse
  get "$TL_DIR/claude-a1.json" state
}
want "asking for an app blocks on you" \
     "$(asks mcp__computer-use__request_access '{"apps":["Notes"],"reason":"Read the list"}')" waiting
want "and the row says why it asks"       "$(get "$TL_DIR/claude-a1.json" detail)" "Read the list"
want "approving it turns green again"     "$(answered)" running
want "asking for the screen blocks too"   "$(asks mcp__computer-use__request_full_control '{}')" waiting
answered >/dev/null
want "so does asking for a site"          "$(asks mcp__Claude_Browser__request_access '{"url":"https://example.com"}')" waiting
answered >/dev/null
want "and asking for a folder"            "$(asks mcp__ccd_directory__request_directory '{}')" waiting
answered >/dev/null
# Same name, different thing: Drive's mails the file's owner and moves on.
want "a request to someone else is green" "$(asks mcp__drive__request_access '{"fileId":"f"}')" running

# Codex's notify names the thread, and the Codex app keeps that thread's title
# in its own database — so the light is one per thread, called what the app
# calls it, rather than one per directory called after the folder.
echo
export TL_CODEX_DB="$(dirname "$TL_DIR")/state_5.sqlite"
python3 - "$TL_CODEX_DB" <<'CODEX'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("CREATE TABLE threads (id TEXT PRIMARY KEY, title TEXT NOT NULL, name TEXT, cwd TEXT NOT NULL)")
c.execute("INSERT INTO threads VALUES ('th1', 'what is jev', 'Define jev', '/tmp/proj')")
c.execute("INSERT INTO threads VALUES ('th2', '如果我有创业经历，那我找实习的简历里要写吗\n第二行', '', '/tmp/proj')")
c.commit()
CODEX
"$TL" report --agent codex --event agent-turn-complete \
  '{"type":"agent-turn-complete","thread-id":"th1","cwd":"/tmp/proj"}'
want "a codex light is one per thread"    "$(get "$TL_DIR/codex-th1.json" state)" done
want "named what the Codex app calls it"  "$(get "$TL_DIR/codex-th1.json" title)" "Define jev"
"$TL" report --agent codex --event agent-turn-complete \
  '{"type":"agent-turn-complete","thread-id":"th2","cwd":"/tmp/proj"}'
want "an unnamed thread uses its first line" "$(get "$TL_DIR/codex-th2.json" title)" "如果我有创业经历，那我找实习的简历里要写吗"

# A resumed desktop thread has a different execution id in the history DB.
history="$(dirname "$TL_DIR")/thread_history_1.sqlite"
python3 - "$TL_CODEX_DB" "$history" <<'PYTEST'
import sqlite3,sys,time
now=int(time.time())
key="00000000-0000-4000-8000-000000000001"
with sqlite3.connect(sys.argv[1]) as db:
    for col in ["rollout_path TEXT", "updated_at INTEGER", "source TEXT", "archived INTEGER"]:
        db.execute("ALTER TABLE threads ADD COLUMN "+col)
    for sid,source,age in [('public','vscode',0),('old','vscode',3600),('child','subagent',0)]:
        db.execute("INSERT INTO threads VALUES (?, 'prompt', 'Task', '/tmp', ?, ?, ?, 0)",
                   (sid,'rollout_'+(key if sid=='public' else sid)+'.jsonl',now-age,source))
with sqlite3.connect(sys.argv[2]) as db:
    db.execute("CREATE TABLE thread_turns(thread_id,turn_id,status,started_at,completed_at,rollout_ordinal)")
    for sid,age in [(key,0),('old',3600),('child',0)]:
        db.execute("INSERT INTO thread_turns VALUES (?, 'turn', 'inProgress', ?, NULL, 1)",(sid,now-age))
PYTEST
"$TL" codex
light="$TL_DIR/codex-public.json"
want "desktop turn uses public id" "$(get "$light" state)" running
want "ignore old and internal turns" "$(find "$TL_DIR" -name codex-old.json -o -name codex-child.json)" ""
rm "$light"
"$TL" codex
want "dismissal survives polling" "$(find "$TL_DIR" -name codex-public.json)" ""
sqlite3 "$history" "UPDATE thread_turns SET status='completed',completed_at=unixepoch() WHERE thread_id LIKE '0000%'"
"$TL" codex
want "completion lights it again" "$(get "$light" state)" done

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
