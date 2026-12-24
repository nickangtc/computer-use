#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="ComputerUse"
BUNDLE_ID="${CU_BUNDLE_ID:-dev.computer-use.app}"
APP_DIR="${CU_APP_PATH:-$HOME/Applications/${APP_NAME}.app}"
BIN_DIR="${CU_BIN_DIR:-$HOME/.local/bin}"
SOCKET_PATH="${CU_SOCKET_PATH:-$HOME/.local/run/cu.sock}"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/${BUNDLE_ID}.plist"

UID_NUM="$(id -u)"
echo "==> Stopping ${APP_NAME}..."
launchctl bootout "gui/${UID_NUM}/${BUNDLE_ID}" 2>/dev/null || true
pkill -x "${APP_NAME}" 2>/dev/null || true

echo "==> Removing installed app, CLI symlink, socket, and LaunchAgent..."
rm -f "$LAUNCH_AGENT" "${BIN_DIR}/cu" "$SOCKET_PATH"
rm -rf "$APP_DIR"

# Remove skill symlinks only if they point to this repo's skill directory
for base in "$HOME/.pi/agent" "$HOME/.gemini/config" "$HOME/.agents"; do
  target="$base/skills/computer-use"
  if [ -L "$target" ]; then
    dest="$(readlink "$target" || true)"
    if [ "$dest" = "$ROOT/skill" ]; then
      rm -f "$target"
      echo "==> Removed skill symlink: $target"
    fi
  fi
done

echo "==> Done. Source repository was not deleted."
