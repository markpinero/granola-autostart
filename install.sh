#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

BUILD_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --meet-only|--all-sites)
      BUILD_ARGS+=("$1")
      ;;
    -h|--help)
      echo "usage: ./install.sh [--meet-only | --all-sites]"
      echo "  --meet-only  Limit the Chrome extension to https://meet.google.com/* (default)."
      echo "  --all-sites  Also inspect Chrome mic URLs on all sites for ignored-urls."
      exit 0
      ;;
    *)
      echo "error: unknown option: $1 (use --meet-only or --all-sites)" >&2
      exit 2
      ;;
  esac
  shift
done

LABEL=com.markpinero.granola-autostart
BIN="$HOME/.local/bin/granola-autostart"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/granola-autostart.log"
CONFIG_DIR="$HOME/.config/granola-autostart"
MODE_FILE="$CONFIG_DIR/extension-mode"

./build.sh ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}
./build/granola-autostart --selftest
mkdir -p "$(dirname "$BIN")" "$(dirname "$PLIST")"

IGNORED_FILE="$CONFIG_DIR/ignored-urls"
if [ ! -e "$IGNORED_FILE" ]; then
  mkdir -p "$(dirname "$IGNORED_FILE")"
  cat > "$IGNORED_FILE" <<'EOF'
# URLs where granola-autostart will not initialize Granola (one per line).
# Changes take effect immediately; no restart needed.
#
# Always ignored by default (when Chrome extension is installed with --all-sites):
#   localhost, *.localhost, 127.0.0.0/8, ::1, 0.0.0.0
#   *.ts.net, 100.64.0.0/10, fd7a:115c:a1e0::/48, bare MagicDNS hostnames (e.g. http://mybox:3000)
#
# Examples:
#   chatgpt.com
#   *.internal.example.com
#   https://example.com/voice
#   192.168.1.0/24
EOF
fi
# Stop first, then replace the file (new inode). cp over a running signed
# binary makes macOS kill the new one with "Code Signature Invalid".
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
cp build/granola-autostart "$BIN.new" && mv -f "$BIN.new" "$BIN"

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$BIN</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST

launchctl bootstrap "gui/$(id -u)" "$PLIST"

EXT_MODE="$(./build.sh --print-mode)"
if [ -e "$MODE_FILE" ]; then
  EXT_MODE_NOTE="$EXT_MODE ($MODE_FILE)"
else
  EXT_MODE_NOTE="$EXT_MODE (default; enable all-sites URL ignoring with ./install.sh --all-sites)"
fi

echo
echo "Installed. Log: $LOG"
echo "Extension mode: $EXT_MODE_NOTE"
if [ "$EXT_MODE" = "all-sites" ]; then
  echo "Ignored URLs: $IGNORED_FILE"
else
  echo "Ignored URLs: $IGNORED_FILE (Meet URLs only; run ./install.sh --all-sites to also ignore non-Meet Chrome mic URLs)"
fi
echo "Load (or reload) the Chrome extension: chrome://extensions → Developer mode → Load unpacked → $(pwd)/extension"
echo "After reloading the extension, reload any open Meet or browser tabs to apply the updated scripts."
