# ComputerUse (`cu`)

A lightweight, zero-dependency, native Swift macOS computer-use daemon and CLI designed for terminal AI agents (**AGY**, **Pi**, **Claude Code**, **Codex**, or any shell script).

Drive Google Chrome and any macOS application directly from the terminal — combining **Accessibility trees (`@eN`)**, **on-device Apple Vision OCR (`@tN`)**, **logical 1:1 annotated screenshots**, **Chrome AppleScript/CDP control**, **mouse/keyboard synthesis**, and **clipboard handoff** in ~12 MB idle RAM and 0.0% idle CPU.

## Why a Menu-Bar `.app` Daemon + Thin CLI?

On macOS, TCC permissions (Accessibility & Screen Recording) are attributed to the responsible GUI application. Running a single signed menu-bar helper (`~/Applications/ComputerUse.app`) over a user-only local Unix socket (`~/.local/run/cu.sock`, `chmod 0600`) solves three problems at once:

1. **Grant permissions once:** Every terminal, IDE, SSH session, or agent CLI (`agy`, `pi`, `claude`, `codex`) shares the daemon without granting TCC to every terminal app.
2. **Visible & safe:** A menu-bar icon shows live status, recent actions, permission health, a 1-click Pause button, and a global **Emergency Pause hotkey (`Ctrl+Option+Cmd+Escape`)**.
3. **Fast & tiny:** Native Swift stays warm in ~12 MB RAM (0.0% idle CPU, zero polling, no continuous screen recording). `cu status` runs in ~30 ms; `cu tree` in ~250 ms.

## Requirements

- macOS 14.0+ (Sonoma / Sequoia), Apple Silicon (`arm64`) or Intel (`x86_64`)
- Xcode Command Line Tools (`xcode-select --install` for `swiftc`)

## Quick Install

```bash
git clone https://github.com/nickangtc/computer-use.git ~/Code/computer-use
cd ~/Code/computer-use
./install.sh
```

`install.sh` compiles both `ComputerUse.app` and `cu`, code-signs them (auto-detecting an `Apple Development` certificate if present so TCC remembers permissions across rebuilds, or ad-hoc otherwise), installs the LaunchAgent, symlinks `~/.local/bin/cu`, and links the bundled agent skill (`skill/SKILL.md`) into `~/.pi/agent/skills/`, `~/.gemini/config/skills/`, and `~/.agents/skills/` if those directories exist.

### One-Time macOS Permissions

1. Run `cu setup` (or click the desktop icon in the menu bar).
2. Enable **ComputerUse** in:
   - **System Settings → Privacy & Security → Accessibility**
   - **System Settings → Privacy & Security → Screen & System Audio Recording**
3. Verify:
   ```bash
   cu status
   ```
   All three should read `OK`: `Accessibility=OK | ScreenRecording=OK | PostEvents=OK`.
4. *(Optional, for instant Chrome DOM/JS control on your regular Chrome)*:
   In Chrome’s menu bar, enable **View → Developer → Allow JavaScript from Apple Events** (or launch Chrome with `--remote-debugging-port=9222`).

## Command Reference

Add `--json` to any command for structured JSON output.

### System & Safety
```bash
cu status                                 # Daemon state, permissions, displays, Chrome CDP
cu setup                                  # Open macOS System Settings permission panes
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

`cu` works cleanly over SSH / Tailscale on a headless Mac once the GUI session is active:

1. **Active GUI session:** macOS WindowServer, Accessibility, and ScreenCaptureKit require an active logged-in Aqua GUI session. Enable **Automatic Login** (or stay signed in via macOS Screen Sharing / VNC) so the LaunchAgent runs in `gui/$(id -u)`.
2. **Display output:** If no physical monitor is attached, attach a cheap **HDMI dummy plug** or create a virtual display (e.g. with BetterDisplay) so `ScreenCaptureKit` always has a crisp display resolution. Check `cu status` — `Displays: 1 (...)` confirms a live display.
3. **Grant permissions once via Screen Sharing:** Connect over Screen Sharing / VNC once, run `cu setup`, and toggle **Accessibility** and **Screen Recording** on for `ComputerUse`. After that, SSH agents can drive the machine headlessly.
4. **Keep permissions across updates:** Sign with an `Apple Development` certificate (auto-detected by `build.sh`, or set `CU_SIGN_ID="..."`) so macOS TCC preserves grants when you pull updates and re-run `./build.sh`.

## Environment Variables

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `CU_BUNDLE_ID` | `dev.computer-use.app` | Bundle ID & LaunchAgent label |
| `CU_APP_PATH` | `~/Applications/ComputerUse.app` | Daemon `.app` bundle install location |
| `CU_BIN_DIR` | `~/.local/bin` | Directory for the `cu` CLI symlink |
| `CU_SOCKET_PATH` | `~/.local/run/cu.sock` | Local Unix socket path (`chmod 0600`) |
| `CU_CDP_PORT` | *(auto: 9222, 9223)* | Preferred Chrome DevTools Protocol HTTP port |
| `CU_SIGN_ID` | *(auto-detect Apple Development)* | Explicit `codesign` signing identity |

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
