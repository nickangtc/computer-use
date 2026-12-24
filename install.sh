#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="${CU_BIN_DIR:-$HOME/.local/bin}"

"$ROOT/build.sh"

# Install portable agent skills if agent config directories exist
link_skill() {
  local base_dir="$1"
  local label="$2"
  if [ -d "$base_dir" ]; then
    local target="$base_dir/skills/computer-use"
    mkdir -p "$base_dir/skills"
    if [ -L "$target" ] || [ -e "$target" ]; then
      rm -rf "$target"
    fi
    ln -s "$ROOT/skill" "$target"
    echo "==> Linked ${label} skill: ${target} -> ${ROOT}/skill"
  fi
}

link_skill "$HOME/.pi/agent" "Pi"
link_skill "$HOME/.gemini/config" "AGY"
link_skill "$HOME/.agents" "shared agents"

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *)
    echo ""
    echo "NOTE: $BIN_DIR is not in your PATH. Add this to your ~/.zshrc:"
    echo "  export PATH=\"$BIN_DIR:\$PATH\""
    ;;
esac

echo ""
echo "Next step (one-time macOS permissions):"
echo "  Run: cu setup"
echo "  Enable ComputerUse in System Settings -> Privacy & Security -> Accessibility & Screen Recording."
