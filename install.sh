#!/bin/bash
# TrafficLight installer. Idempotent: safe to re-run after editing the sources.
#   ./install.sh              build + install + wire hooks + start
#   ./install.sh --uninstall  undo all of it
set -euo pipefail

REPO="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Applications/TrafficLight.app"
BIN="$HOME/.local/bin/tl"
LABEL="io.github.ale256.trafficlight"
LEGACY_LABEL="com.ale.trafficlight"   # what installs before v1.0 were called
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
SETTINGS="$HOME/.claude/settings.json"

stop_app() {
  for l in "$LABEL" "$LEGACY_LABEL"; do
    launchctl bootout "gui/$(id -u)/$l" 2>/dev/null || true
  done
  # launchd loads everything in ~/Library/LaunchAgents at login, so an old
  # label left behind would quietly start a second menu bar icon next reboot.
  rm -f "$HOME/Library/LaunchAgents/$LEGACY_LABEL.plist"
  pkill -f "TrafficLight.app/Contents/MacOS/trafficlight" 2>/dev/null || true
}

if [[ "${1:-}" == "--uninstall" ]]; then
  stop_app
  rm -f "$AGENT" "$BIN"
  rm -rf "$APP" "$HOME/.trafficlight"
  python3 - "$SETTINGS" <<'PY'
import json, re, sys, os
# The command is quoted ("…/tl" report …), so match the path, not "tl ".
IS_TL = lambda c: bool(re.search(r'/tl["\']?\s', c))
p = sys.argv[1]
if not os.path.exists(p): sys.exit(0)
cfg = json.load(open(p))
hooks = cfg.get("hooks", {})
for ev in list(hooks):
    hooks[ev] = [g for g in hooks[ev]
                 if not any(IS_TL(h.get("command", "")) for h in g.get("hooks", []))]
    if not hooks[ev]: del hooks[ev]
if not hooks: cfg.pop("hooks", None)
json.dump(cfg, open(p, "w"), indent=2, ensure_ascii=False)
PY
  python3 - "$HOME/.codex/config.toml" <<'CODEXPY'
import os, re, sys
p = sys.argv[1]
if os.path.exists(p):
    t = re.sub(r'(?m)^notify\s*=.*/tl".*\n', '', open(p).read())
    open(p, "w").write(t)
CODEXPY
  echo "uninstalled."
  exit 0
fi

echo "==> building"
mkdir -p "$REPO/build"
clang -fobjc-arc -O2 -framework Foundation -framework CoreImage \
      -framework CoreGraphics -lsqlite3 \
      -o "$REPO/build/tl" "$REPO/src/tl.m" "$REPO/src/serve.m" \
      "$REPO/src/session.m" "$REPO/src/strings.m"
clang -fobjc-arc -O2 -framework AppKit -framework Foundation -framework IOKit -framework Carbon \
      -framework UniformTypeIdentifiers \
      -o "$REPO/build/trafficlight" \
      "$REPO/src/trafficlight.m" "$REPO/src/hud.m" "$REPO/src/approval.m" "$REPO/src/ring.m" \
      "$REPO/src/pad.m" "$REPO/src/deck.m" "$REPO/src/hive.m" "$REPO/src/keyboards.m" \
      "$REPO/src/session.m" "$REPO/src/strings.m"

echo "==> installing CLI -> $BIN"
mkdir -p "$(dirname "$BIN")"
install -m 755 "$REPO/build/tl" "$BIN"

echo "==> installing app bundle -> $APP"
stop_app
mkdir -p "$APP/Contents/MacOS"
install -m 755 "$REPO/build/trafficlight" "$APP/Contents/MacOS/trafficlight"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>TrafficLight</string>
  <key>CFBundleDisplayName</key><string>TrafficLight</string>
  <key>CFBundleIdentifier</key><string>io.github.ale256.trafficlight</string>
  <key>CFBundleExecutable</key><string>trafficlight</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST

echo "==> wiring Claude Code hooks -> $SETTINGS"
mkdir -p "$(dirname "$SETTINGS")"
[[ -f "$SETTINGS" ]] || echo '{}' > "$SETTINGS"
python3 - "$SETTINGS" "$BIN" <<'PY'
import json, re, sys
IS_TL = lambda c: bool(re.search(r'/tl["\']?\s', c))
path, tl = sys.argv[1], sys.argv[2]
cfg = json.load(open(path))
hooks = cfg.setdefault("hooks", {})

# Tool events need a matcher; lifecycle events don't.
EVENTS = {
    "SessionStart":     None,
    "UserPromptSubmit": None,
    "PreToolUse":       "*",
    "PostToolUse":      "*",
    "PreCompact":       None,
    "Notification":     None,
    "Stop":             None,
    "SubagentStop":     None,
    "SessionEnd":       None,
}

for event, matcher in EVENTS.items():
    groups = hooks.setdefault(event, [])
    # Drop any TrafficLight hook from a previous install, keep everything else.
    groups[:] = [g for g in groups
                 if not any(IS_TL(h.get("command", "")) for h in g.get("hooks", []))]
    entry = {"hooks": [{
        "type": "command",
        "command": f'"{tl}" report --agent claude --event {event}',
        "timeout": 5,
    }]}
    if matcher:
        entry["matcher"] = matcher
    groups.append(entry)

json.dump(cfg, open(path, "w"), indent=2, ensure_ascii=False)
print("   hooks:", ", ".join(EVENTS))
PY

echo "==> wiring Codex notify -> $HOME/.codex/config.toml"
python3 - "$HOME/.codex/config.toml" "$BIN" <<'CODEXPY'
import os, re, sys
path, tl = sys.argv[1], sys.argv[2]
if not os.path.isdir(os.path.dirname(path)):
    print("   ~/.codex missing, skipped"); sys.exit(0)
text = open(path).read() if os.path.exists(path) else ""
line = 'notify = ["%s", "report", "--agent", "codex", "--event", "agent-turn-complete"]\n' % tl
# Something else may own the notify line and already pass events on to us —
# the Codex app's Computer Use client chains the previous notify behind its own
# — and the chained path is JSON inside TOML, slashes escaped. Leave that alone.
have = re.search(r'(?m)^notify\s*=.*$', text)
if have and tl in have.group(0).replace("\\", ""):
    print("   notify already reaches tl, left as is"); sys.exit(0)
text = re.sub(r'(?m)^notify\s*=.*\n', '', text)   # replace any previous notify
# Top-level keys have to sit above the first [table] header.
m = re.search(r'(?m)^\[', text)
text = (text[:m.start()] + line + text[m.start():]) if m else (text.rstrip() + "\n" + line)
open(path, "w").write(text)
print("   notify -> agent-turn-complete")
CODEXPY

echo "==> installing login item -> $AGENT"
mkdir -p "$(dirname "$AGENT")"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>$APP/Contents/MacOS/trafficlight</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
</dict></plist>
PLIST
launchctl bootstrap "gui/$(id -u)" "$AGENT" 2>/dev/null || launchctl load -w "$AGENT" 2>/dev/null || true

echo
echo "done. menu bar dot should be live now (a dim ○ when nothing is running)."
echo "  tl list    # current state from the shell"
echo "  tl clear   # wipe all lights"
