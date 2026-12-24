# ComputerUse (`cu`)

A lightweight, zero-dependency, native Swift macOS computer-use daemon and CLI designed for terminal AI agents (**AGY**, **Pi**, **Claude Code**, **Codex**, or any shell script).

Drive Google Chrome and any macOS application directly from the terminal — combining **Accessibility trees (`@eN`)**, **on-device Apple Vision OCR (`@tN`)**, **logical 1:1 annotated screenshots**, **Chrome AppleScript/CDP control**, **mouse/keyboard synthesis**, and **clipboard handoff** in ~12 MB idle RAM and 0.0% idle CPU.

## Why a Menu-Bar `.app` Daemon + Thin CLI?

On macOS, TCC permissions (Accessibility, Screen Recording, Automation) are attributed to the responsible GUI application. Running a single signed menu-bar helper (`~/Applications/ComputerUse.app`) over a user-only local Unix socket (`~/.local/run/cu.sock`, `chmod 0600`) solves three problems at once:

1. **Grant permissions once:** Every terminal, IDE, SSH session, or agent CLI (`agy`, `pi`, `claude`, `codex`) shares the daemon without granting TCC to every terminal app.
2. **Visible & safe:** A menu-bar icon shows live status, recent actions, permission health, a 1-click Pause button, and a global **Emergency Pause hotkey (`Ctrl+Option+Cmd+Escape`)**.
3. **Fast & tiny:** Native Swift stays warm in ~12 MB RAM (0.0% idle CPU, zero polling, no continuous screen recording). `cu status` runs in ~25 ms; `cu tree` in ~250 ms.

## Requirements

- macOS 14.0+ (Sonoma / Sequoia / Tahoe+), Apple Silicon (`arm64`) or Intel (`x86_64`)
- Xcode Command Line Tools (`xcode-select --install` for `swiftc`)
- **Agent shell sandbox note:** Sandboxed shells (e.g., AGY’s default macOS sandbox) block `swiftc`’s clang module cache and Unix socket connections to `~/.local/run/cu.sock`. Run `./install.sh` and `cu` commands outside restrictive sandboxes.

## Quick Install

```bash
git clone https://github.com/nickangtc/computer-use.git ~/Code/computer-use
cd ~/Code/computer-use
./install.sh
```

`install.sh` compiles `ComputerUse.app` and `cu`, code-signs them (auto-detecting an `Apple Development` or `ComputerUse Local Sign` certificate, or falling back to ad-hoc), installs the LaunchAgent (`dev.computer-use.app`), symlinks `~/.local/bin/cu`, and links `skill/SKILL.md` into `~/.pi/agent/skills/`, `~/.gemini/config/skills/`, and `~/.agents/skills/` (automatically skipping git-tracked dotfiles directories unless `--force-skills` is passed; pass `--no-skills` to skip all skill links).

> **Important `PATH` note (macOS `/usr/bin/cu`):** macOS ships a legacy UUCP utility at `/usr/bin/cu`. Make sure `~/.local/bin` is **prepended** before `/usr/bin` in both `~/.zprofile` and `~/.zshrc` (`export PATH="$HOME/.local/bin:$PATH"`) so interactive and non-interactive login shells both resolve `cu` to `~/.local/bin/cu`.

### One-Time macOS Permissions

While logged into an **unlocked** GUI session (not `loginwindow`):

1. **Accessibility** (required for `tree`, `click`, `move`, `drag`, `scroll`, `type`, `fill`, `key`):
   ```bash
   cu setup
   ```
   Toggle **ComputerUse** (`~/Applications/ComputerUse.app`) on in **System Settings → Privacy & Security → Accessibility**.
2. **Screen & System Audio Recording** (required for `screenshot`, `ocr`, and real window titles in `windows`):
   ```bash
   cu setup --pane screen
   ```
   Toggle **ComputerUse** on in **System Settings → Privacy & Security → Screen & System Audio Recording**.
3. **Automation → Google Chrome** (required for `cu browser tabs`, `open`, `switch`, and AppleScript JS):
   Run `cu browser tabs` while unlocked and click **Allow** on *"ComputerUse wants to control Google Chrome"* (or check **System Settings → Privacy & Security → Automation → ComputerUse → Google Chrome**).
   *(Note: AppleScript calls time out cleanly after 5 seconds if Automation consent is missing or the screen is locked.)*
4. *(Optional, for instant Chrome DOM/JS control on your regular Chrome)*:
   In Chrome’s menu bar, enable **View → Developer → Allow JavaScript from Apple Events** — or launch Chrome with `--remote-debugging-port=9222` (HTTP CDP is tried before AppleScript JS and requires no Automation prompt).
5. **Verify:**
   ```bash
   cu status   # Expect: Accessibility=OK | ScreenRecording=OK | PostEvents=OK
   ```

## Command Reference

Add `--json` to any command for structured JSON output.

### System & Safety
```bash
cu status                                 # Daemon state, permissions, displays, Chrome CDP
cu setup [--pane accessibility|screen|automation]
                                          # Open macOS System Settings permission panes
cu pause | resume                         # Block or allow mutating actions (hotkey: Ctrl+Opt+Cmd+Esc)
```

### Apps & Windows
```bash
cu apps                                   # List running GUI apps
cu windows [--app <name>]                 # List visible windows with IDs and bounds
cu focus <app> [--window <substr>]        # Focus app / matching window
cu open <app|url|path>                    # Launch an app or open a URL/file
```

### Perception (See & Inspect)
```bash
cu tree [--app <name>] [--depth 16] [--interactive] [--filter <text>] [--max 180]
cu ocr [--app <name>] [--window <id>] [--find <text>]
cu screenshot [--app <name>] [--window <id>] [--annotate] [--out <path>] [--scale <1|2>]
```
- `tree` assigns `@e1`, `@e2`, ... element refs with roles, labels, and logical screen coordinates.
- `ocr` uses Apple’s on-device `Vision` framework and assigns `@t1`, `@t2`, ... text box refs.
- `screenshot` defaults to `--scale 1` (logical display resolution), so image pixel `(x, y)` maps **1:1** to `cu click x,y`. `--annotate` draws `@eN` boxes onto the screenshot.

### Input & Clipboard
```bash
cu click <@eN|@tN|x,y> [--right] [--double] [--ax]
cu click --text <query> [--app <name>]
cu move <@eN|@tN|x,y>
cu drag <from> <to>
cu scroll <up|down|left|right> [--amount <n>] [--at <x,y|@ref>]
cu type <text> [--paste] [--enter] [--delay <ms>]
cu fill <@eN|@tN|x,y> <text> [--no-clear] [--enter] [--paste]
cu key <combo>                            # e.g. return, tab, escape, cmd+l, cmd+shift+p
cu clip get
cu clip set <text>                        # or pipe via: echo "hi" | cu clip set --stdin
cu wait <seconds>
cu wait-for --text <query> [--app <name>] [--timeout 10]
```

### Google Chrome
```bash
cu browser tabs [--port <port>]
cu browser open <url> [--same-tab] [--no-focus]
cu browser switch <win:tab|idx|substr> [--no-focus]
cu browser text [--tab <match>] [--max 15000] [--port <port>]
cu browser dom [--tab <match>] [--filter <text>] [--port <port>]
cu browser click <selector-or-text> [--tab <match>] [--port <port>]
cu browser fill <selector-or-label> <value> [--enter] [--tab <match>] [--port <port>]
cu browser eval <js> [--tab <match>] [--port <port>]
```

## Running on a Headless Mac (e.g. Mac Studio)

`cu` works cleanly over SSH / Tailscale on a headless Mac once the GUI session is unlocked:

1. **Unlocked GUI session:** macOS WindowServer, Accessibility, ScreenCaptureKit, and Automation prompts require an active, unlocked Aqua GUI session. If `cu status` shows `Frontmost: loginwindow`, unlock via **macOS Screen Sharing / VNC** (or enable Automatic Login) before granting permissions or driving apps.
2. **Display output:** If no physical monitor is attached, attach an **HDMI dummy plug** or create a virtual display (e.g., BetterDisplay) so `ScreenCaptureKit` has a crisp display. `cu status` should show `Displays: 1 (...)`.
3. **Keep TCC permissions across rebuilds (no Apple Developer account required):**
   Ad-hoc signing (`--sign -`) causes macOS to reset TCC permissions whenever you rebuild. To create a local self-signed Code Signing certificate in one command (no Keychain Access GUI clicking needed):
   ```bash
   ./scripts/create-local-cert.sh
   ./build.sh
   ```
   `build.sh` automatically detects `ComputerUse Local Sign` (or set `CU_SIGN_ID="<name>"`).
4. **Grant the 3 permissions once over Screen Sharing:** Run `cu setup`, `cu setup --pane screen`, and `cu browser tabs` while unlocked via Screen Sharing. Afterward, SSH/Herdr agents can drive the machine headlessly.

## Environment Variables

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `CU_BUNDLE_ID` | `dev.computer-use.app` | Bundle ID & LaunchAgent label |
| `CU_APP_PATH` | `~/Applications/ComputerUse.app` | Daemon `.app` bundle install location |
| `CU_BIN_DIR` | `~/.local/bin` | Directory for the `cu` CLI symlink |
| `CU_SOCKET_PATH` | `~/.local/run/cu.sock` | Local Unix socket path (`chmod 0600`) |
| `CU_CDP_PORT` | *(auto: 9222, 9223)* | Preferred Chrome DevTools Protocol HTTP port |
| `CU_SIGN_ID` | *(auto: Apple Development, then `ComputerUse Local Sign`)* | Explicit `codesign` signing identity |

## Security Model

- **Local-only IPC:** Listens only on a `chmod 0600` Unix domain socket owned by your user. No TCP ports are opened.
- **No telemetry or cloud dependencies:** Screenshots and Apple Vision OCR run 100% locally on-device.
- **Instant human override:** Press **`Ctrl+Option+Cmd+Escape`** (or click **Pause** in the menu bar) to block all mutating commands immediately.

## Uninstall

```bash
./uninstall.sh
```

## License

MIT — see [LICENSE](LICENSE).
