#!/bin/bash
# Drives `tl serve` over a real socket against a scratch state directory: what
# the browser is told, what it is refused, and what a dismiss actually does.
set -euo pipefail
cd "$(dirname "$0")/.."

export TL_DIR="$(mktemp -d)/sessions"
mkdir -p "$TL_DIR"
TL=./build/tl
TOKEN=test-token
PORT="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')"
BASE="http://127.0.0.1:$PORT"
failures=0

record() {  # record <file> <state> <project> <age-seconds>
  now=$(python3 -c 'import time; print(int(time.time()))')
  cat > "$TL_DIR/$1.json" <<JSON
{"agent":"claude","session":"$1","state":"$2","event":"","turn":"ended",
 "cwd":"/tmp/$3","project":"$3","detail":"","updated":$((now - $4)),"since":$((now - $4))}
JSON
}

record claude-s1 waiting  alpha 5
record claude-s2 running  beta  3
record claude-s3 running  gamma 2000     # silent long enough to have gone stale

"$TL" serve --port "$PORT" --token "$TOKEN" --no-qr >/dev/null 2>&1 &
server=$!
# Waiting for a server we just killed reports the kill, and under set -e that
# would become the result of the whole run.
trap '{ kill $server && wait $server; } 2>/dev/null || true; rm -rf "$(dirname "$TL_DIR")"' EXIT

for _ in $(seq 40); do
  curl -fsS "$BASE/state?t=$TOKEN" >/dev/null 2>&1 && break
  sleep 0.1
done

check() {  # check <what> <got> <want>
  if [[ "$2" == "$3" ]]; then printf 'ok   %-40s %s\n' "$1" "$2"
  else printf 'FAIL %-40s got %s want %s\n' "$1" "$2" "$3"; failures=$((failures + 1)); fi
}

field() {  # field <expr over the frame>
  curl -fsS "$BASE/state?t=$TOKEN" | python3 -c "import json,sys; f=json.load(sys.stdin); print($1)"
}

check "the frame lists every light"   "$(field 'len(f["sessions"])')" 3
# Same order as the menu bar: whatever is blocking on you comes first.
check "sorted by urgency"             "$(field '[s["state"] for s in f["sessions"]][0]')" waiting
check "a named directory becomes the row name" \
                                      "$(field 'f["sessions"][0]["name"]')" alpha
# The decay rules are the shared ones, not a second copy that can drift.
check "a silent green light is lost"  "$(field '[s["state"] for s in f["sessions"] if s["name"]=="gamma"][0]')" stale
check "a live green light is not"     "$(field '[s["state"] for s in f["sessions"] if s["name"]=="beta"][0]')" running

code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

check "the page is served"            "$(code "$BASE/?t=$TOKEN")" 200
check "the wrong token gets nothing"  "$(code "$BASE/state?t=nope")" 401
check "no token at all gets nothing"  "$(code "$BASE/state")" 401
check "an unknown path is a 404"      "$(code "$BASE/nope?t=$TOKEN")" 404

# The stream is the whole point: a frame a second, so silence means something.
frames="$(curl -sN --max-time 2.5 "$BASE/events?t=$TOKEN" | grep -c '^data: {' || true)"
check "the stream sends frames"       "$([[ "$frames" -ge 2 ]] && echo yes || echo "no ($frames)")" yes

# An id is matched against the records, never turned into a path, so a request
# cannot name a file outside the state directory.
check "traversal is not a light"      "$(code -X POST "$BASE/dismiss?t=$TOKEN&id=../../names")" 404
check "an unknown id is not a light"  "$(code -X POST "$BASE/dismiss?t=$TOKEN&id=claude-s9")" 404

check "dismiss removes the light"     "$(code -X POST "$BASE/dismiss?t=$TOKEN&id=claude-s1")" 200
check "and the state file with it"    "$([[ -f "$TL_DIR/claude-s1.json" ]] && echo there || echo gone)" gone
check "the others are untouched"      "$(field 'len(f["sessions"])')" 2

echo
if [[ $failures -eq 0 ]]; then echo "all passed"; else echo "$failures FAILED"; fi
exit $failures
