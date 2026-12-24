#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="ComputerUse"
BUNDLE_ID="${CU_BUNDLE_ID:-dev.computer-use.app}"
APP_DIR="${CU_APP_PATH:-$HOME/Applications/${APP_NAME}.app}"
BIN_DIR="${CU_BIN_DIR:-$HOME/.local/bin}"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
BUILD_DIR="$ROOT/.build"
CLI_BIN="$BUILD_DIR/cu"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/${BUNDLE_ID}.plist"
ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macosx14.0"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Error: swiftc not found. Install Xcode Command Line Tools with: xcode-select --install" >&2
  exit 1
fi

mkdir -p "$BUILD_DIR" "$MACOS_DIR" "$BIN_DIR" "$HOME/.local/run" "$HOME/.local/var/log" "$HOME/Library/LaunchAgents"

echo "==> Compiling ${APP_NAME} daemon (${TARGET})..."
swiftc \
  -O \
  -swift-version 5 \
  -target "$TARGET" \
  -framework AppKit \
  -framework CoreGraphics \
  -framework ApplicationServices \
  -framework ScreenCaptureKit \
  -framework Vision \
  -framework Carbon \
  -framework UniformTypeIdentifiers \
  -framework ImageIO \
  "$ROOT/Sources/Shared/Protocol.swift" \
  "$ROOT/Sources/Daemon/SocketServer.swift" \
  "$ROOT/Sources/Daemon/Accessibility.swift" \
  "$ROOT/Sources/Daemon/InputEngine.swift" \
  "$ROOT/Sources/Daemon/ScreenCapture.swift" \
  "$ROOT/Sources/Daemon/BrowserBridge.swift" \
  "$ROOT/Sources/Daemon/CommandRouter.swift" \
  "$ROOT/Sources/Daemon/MenuBarApp.swift" \
  -o "$MACOS_DIR/${APP_NAME}"

echo "==> Compiling cu CLI (${TARGET})..."
swiftc \
  -O \
  -swift-version 5 \
  -target "$TARGET" \
  "$ROOT/Sources/Shared/Protocol.swift" \
  "$ROOT/Sources/CLI/main.swift" \
  -o "$CLI_BIN"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.2.3</string>
  <key>CFBundleVersion</key>
  <string>5</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSAppleEventsUsageDescription</key>
  <string>ComputerUse drives macOS applications and Google Chrome on your behalf.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>ComputerUse captures screenshots and runs on-device OCR so your AI agent can see and interact with visible windows.</string>
</dict>
</plist>
PLIST

# Sign with a stable certificate if available so macOS TCC preserves permissions across rebuilds
if [ -n "${CU_SIGN_ID:-}" ]; then
  SIGN_ID="$CU_SIGN_ID"
else
  VALID_IDS="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  ALL_IDS="$(security find-identity -p codesigning 2>/dev/null || true)"
  SIGN_ID="$(printf '%s\n' "$VALID_IDS" | grep "Apple Development" | head -1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
  if [ -z "$SIGN_ID" ]; then
    SIGN_ID="$(printf '%s\n' "$ALL_IDS" | grep "ComputerUse Local Sign" | head -1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
  fi
fi

if [ -n "$SIGN_ID" ]; then
  echo "==> Signing with identity: $SIGN_ID"
  codesign --force --deep --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$APP_DIR"
  codesign --force --sign "$SIGN_ID" "$CLI_BIN"
else
  echo "==> Signing ad-hoc (TCC grants will reset on future rebuilds; run ./scripts/create-local-cert.sh first for a stable local signing cert)."
  codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_DIR"
  codesign --force --sign - "$CLI_BIN"
fi

echo "==> Installing ${BIN_DIR}/cu symlink..."
ln -sf "$CLI_BIN" "${BIN_DIR}/cu"

echo "==> Installing LaunchAgent (${LAUNCH_AGENT})..."
cat > "$LAUNCH_AGENT" <<AGENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${BUNDLE_ID}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${MACOS_DIR}/${APP_NAME}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>StandardOutPath</key>
  <string>${HOME}/.local/var/log/computer-use.out.log</string>
  <key>StandardErrorPath</key>
  <string>${HOME}/.local/var/log/computer-use.err.log</string>
</dict>
</plist>
AGENT

echo "==> Starting ${APP_NAME} LaunchAgent..."
UID_NUM="$(id -u)"
launchctl bootout "gui/${UID_NUM}/${BUNDLE_ID}" 2>/dev/null || true
pkill -x "${APP_NAME}" 2>/dev/null || true
sleep 0.4

if launchctl bootstrap "gui/${UID_NUM}" "$LAUNCH_AGENT" 2>/dev/null; then
  launchctl enable "gui/${UID_NUM}/${BUNDLE_ID}" 2>/dev/null || true
  launchctl kickstart -k "gui/${UID_NUM}/${BUNDLE_ID}" 2>/dev/null || true
  sleep 0.8
  echo "==> Verifying:"
  "${BIN_DIR}/cu" status || true
else
  echo "Warning: Could not bootstrap gui/${UID_NUM} LaunchAgent (are you logged into a macOS GUI session?)." >&2
  echo "On a headless Mac, enable auto-login or sign in via Screen Sharing once, then run:" >&2
  echo "  launchctl bootstrap gui/${UID_NUM} \"${LAUNCH_AGENT}\"" >&2
fi
