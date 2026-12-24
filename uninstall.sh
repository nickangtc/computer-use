#!/usr/bin/env bash
set -euo pipefail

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

echo "==> Removing installed files..."
rm -f "$LAUNCH_AGENT" "${BIN_DIR}/cu" "$SOCKET_PATH"
rm -rf "$APP_DIR"

echo "==> Done. Source repository was not deleted."
