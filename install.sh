#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
LABEL=com.markpinero.granola-autostart
BIN="$HOME/.local/bin/granola-autostart"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/granola-autostart.log"

./build.sh
./build/granola-autostart --selftest
mkdir -p "$(dirname "$BIN")" "$(dirname "$PLIST")"

IGNORED_FILE="$HOME/.config/granola-autostart/ignored-urls"
if [ ! -e "$IGNORED_FILE" ]; then
  mkdir -p "$(dirname "$IGNORED_FILE")"
  cat > "$IGNORED_FILE" <<'EOF'
# URLs where granola-autostart will not initialize Granola (one per line).
# Changes take effect immediately; no restart needed.
#
# Always ignored by default:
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

echo
echo "Installed. Log: $LOG"
echo "Ignored URLs: $IGNORED_FILE"
echo "Load (or reload) the Chrome extension: chrome://extensions → Developer mode → Load unpacked → $(pwd)/extension"
