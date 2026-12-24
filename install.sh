#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="${CU_BIN_DIR:-$HOME/.local/bin}"
INSTALL_SKILLS=1
FORCE_SKILLS=0

for arg in "$@"; do
  case "$arg" in
    --no-skills) INSTALL_SKILLS=0 ;;
    --force-skills) FORCE_SKILLS=1 ;;
    -h|--help)
      echo "Usage: ./install.sh [--no-skills] [--force-skills]"
      exit 0
      ;;
  esac
done

"$ROOT/build.sh"

# Install portable agent skill symlinks safely (never dirty git-tracked dotfiles repos or delete real dirs)
link_skill() {
  local base_dir="$1"
  local label="$2"
  [ -d "$base_dir" ] || return 0

  local skills_dir="$base_dir/skills"
  local target="$skills_dir/computer-use"

  if [ "$FORCE_SKILLS" -eq 0 ]; then
    # Skip if skills/ itself is a symlink to another directory (e.g. ~/dotfiles/...) or inside a git repo
    if [ -L "$skills_dir" ]; then
      local resolved
      resolved="$(cd "$skills_dir" 2>/dev/null && pwd -P || true)"
      if [ -n "$resolved" ] && git -C "$resolved" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        echo "==> Skipped ${label} skill (${skills_dir} -> ${resolved} is git-tracked; pass --force-skills or copy skill/SKILL.md into your dotfiles)."
        return 0
      fi
    elif [ -d "$skills_dir" ] && git -C "$skills_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      echo "==> Skipped ${label} skill (${skills_dir} is git-tracked; pass --force-skills or copy skill/SKILL.md manually)."
      return 0
    fi
  fi

  mkdir -p "$skills_dir"

  if [ -L "$target" ]; then
    rm -f "$target"
  elif [ -e "$target" ]; then
    echo "==> Skipped ${label} skill (${target} already exists as a real directory/file; leaving untouched)."
    return 0
  fi

  ln -s "$ROOT/skill" "$target"
  echo "==> Linked ${label} skill: ${target} -> ${ROOT}/skill"
}

if [ "$INSTALL_SKILLS" -eq 1 ]; then
  link_skill "$HOME/.pi/agent" "Pi"
  link_skill "$HOME/.gemini/config" "AGY"
  link_skill "$HOME/.agents" "shared agents"
fi

RESOLVED_CU="$(command -v cu 2>/dev/null || true)"
if [ "$RESOLVED_CU" != "${BIN_DIR}/cu" ]; then
  echo ""
  if [ "$RESOLVED_CU" = "/usr/bin/cu" ]; then
    echo "WARNING: macOS built-in /usr/bin/cu is ahead of ${BIN_DIR} in your PATH!"
    echo "Prepend ${BIN_DIR} in BOTH ~/.zprofile and ~/.zshrc so 'cu' runs ${BIN_DIR}/cu:"
  else
    echo "NOTE: ${BIN_DIR} is not ahead in your PATH. Add this to ~/.zprofile and ~/.zshrc:"
  fi
  echo "  export PATH=\"${BIN_DIR}:\$PATH\""
fi

echo ""
echo "Next steps (one-time macOS permissions while logged into an unlocked GUI session):"
echo "  1. Run: cu setup                 (enable ComputerUse under Accessibility)"
echo "  2. Run: cu setup --pane screen   (enable ComputerUse under Screen & System Audio Recording)"
echo "  3. Run: cu browser tabs          (click Allow on the Chrome Automation prompt)"
echo "  4. Verify: cu status"
