#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

CONFIG_DIR="$HOME/.config/granola-autostart"
MODE_FILE="$CONFIG_DIR/extension-mode"
IGNORED_FILE="$CONFIG_DIR/ignored-urls"
REQUESTED_MODE=""
PRINT_MODE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --meet-only|--all-sites)
      if [ -n "$REQUESTED_MODE" ] && [ "$REQUESTED_MODE" != "${1#--}" ]; then
        echo "error: pass only one of --meet-only or --all-sites" >&2
        exit 2
      fi
      REQUESTED_MODE="${1#--}"
      ;;
    --print-mode)
      PRINT_MODE=1
      ;;
    -h|--help)
      echo "usage: ./build.sh [--meet-only | --all-sites]"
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

if [ -n "$REQUESTED_MODE" ]; then
  EXT_MODE="$REQUESTED_MODE"
elif [ -e "$MODE_FILE" ]; then
  EXT_MODE="$(tr -d '[:space:]' < "$MODE_FILE")"
else
  EXT_MODE="meet-only"
fi

case "$EXT_MODE" in
  meet-only)
    MANIFEST_SRC="extension/manifest.meet.json"
    ;;
  all-sites)
    MANIFEST_SRC="extension/manifest.all-sites.json"
    ;;
  *)
    echo "error: invalid extension mode '$EXT_MODE' in $MODE_FILE (expected meet-only or all-sites; fix with ./install.sh --meet-only or ./install.sh --all-sites)" >&2
    exit 1
    ;;
esac

if [ "$PRINT_MODE" -eq 1 ]; then
  printf '%s\n' "$EXT_MODE"
  exit 0
fi

if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if ! git diff --quiet HEAD -- extension/manifest.meet.json extension/manifest.all-sites.json 2>/dev/null; then
    echo "warning: extension/manifest.{meet,all-sites}.json has local edits." >&2
    echo "warning: if an older local extension/manifest.json edit moved there during git pull, restore with: git checkout -- extension/manifest.meet.json extension/manifest.all-sites.json" >&2
  fi
fi

if [ -z "$REQUESTED_MODE" ] && [ ! -e "$MODE_FILE" ] && [ -e "$IGNORED_FILE" ]; then
  echo "warning: Chrome extension now defaults to meet-only (no $MODE_FILE found)." >&2
  echo "warning: run ./install.sh --all-sites and reload the extension + open tabs to keep ignoring non-Meet Chrome mic URLs." >&2
fi

mkdir -p build "$CONFIG_DIR"

swiftc -O Sources/*.swift -o build/granola-autostart \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist

if [ -n "$REQUESTED_MODE" ]; then
  printf '%s\n' "$REQUESTED_MODE" > "$MODE_FILE"
fi
cp "$MANIFEST_SRC" extension/manifest.json

# Shared secret between the background app and the Chrome extension.
TOKEN_FILE="$CONFIG_DIR/token"
if [ ! -s "$TOKEN_FILE" ]; then
  (umask 077; openssl rand -hex 16 > "$TOKEN_FILE")
fi
printf 'const TOKEN = "%s";\n' "$(cat "$TOKEN_FILE")" > extension/config.js
