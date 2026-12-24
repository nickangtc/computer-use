---
name: computer-use
description: Drives macOS directly via the native `cu` CLI and `ComputerUse.app` daemon — inspects and controls Chrome tabs/DOM, reads and clicks any macOS app via Accessibility trees (`@eN`), Apple Silicon Vision OCR (`@tN`), annotated screenshots, mouse/keyboard synthesis, and clipboard. Use whenever an agent needs to browse directly in Chrome, read visible app content, or work across multiple macOS apps without making the user copy-paste between the terminal and GUI apps.
---

# Computer Use (`cu`)

`cu` is a local, native Swift macOS automation CLI (`~/.local/bin/cu`) backed by the menu-bar daemon `~/Applications/ComputerUse.app` over `~/.local/run/cu.sock`. It works identically from **AGY**, **Pi**, **Claude Code**, **Codex**, or any shell.

> **Sandbox note:** Run `cu` outside restrictive OS sandboxes (sandboxes block connecting to `~/.local/run/cu.sock`).

## Quick Health Check

Start multi-step GUI workflows by checking status if unsure:

```bash
cu status
```

- If `Accessibility=MISSING` or `ScreenRecording=MISSING`, ask the user to run `cu setup` (and `cu setup --pane screen`) and enable **ComputerUse** in **System Settings → Privacy & Security → Accessibility** and **Screen & System Audio Recording**.
- If `Frontmost: loginwindow`, the Mac’s screen is locked — ask the user to unlock the GUI session via Screen Sharing / VNC before granting permissions or driving GUI apps.
- If `cu browser tabs` times out or reports Automation denied, ask the user to allow **System Settings → Privacy & Security → Automation → ComputerUse → Google Chrome**.

## Golden Workflow (Fastest → Most General)

Always prefer the most structured, lowest-latency layer first:

### 1. Google Chrome (Browser tasks)
Avoid OCR/screenshots when Chrome tab or DOM commands work directly:

```bash
cu browser tabs                                  # List all Chrome windows & tabs
cu browser switch "Gmail"                        # Switch by title/URL substring or win:tab (e.g. 1:3)
cu browser open "https://example.com"            # Open in new tab (--same-tab to reuse)
cu browser text --max 12000                      # Read visible text of active tab (or --tab "substr")
cu browser dom --filter "Sign in"                # List visible clickable/input DOM elements with selectors
cu browser click "Continue"                      # Click by CSS selector or visible text
cu browser fill "input[name=q]" "query" --enter  # Fill input (React/Vue safe) and submit
cu browser eval "document.title"                 # Run JS expression in active/matched tab
```

> Note: `browser tabs`, `open`, and `switch` use AppleScript (with a 5s timeout) or HTTP CDP fallback. For `text`/`dom`/`click`/`fill`/`eval`, `cu` tries in order: (1) explicit `--port` / `CU_CDP_PORT`, (2) local HTTP CDP (`9222`/`9223`), (3) Chrome AppleScript JS (`View → Developer → Allow JavaScript from Apple Events`), (4) Chrome `DevToolsActivePort`.

### 2. Native macOS Apps (Accessibility Tree `@eN`)
Works across Finder, Chrome, Obsidian, VS Code, Notes, TextEdit, Slack, WhatsApp, System Settings, etc.:

```bash
cu apps                                          # List running GUI apps
cu windows --app "Obsidian"                      # List visible windows with IDs & bounds
cu focus "Obsidian"                              # Bring app to front
cu tree --app "Obsidian" --interactive           # Inspect UI elements -> assigns @e1, @e2, ...
cu click @e14                                    # Click element center (--ax for native AXPress)
cu fill @e7 "Meeting notes" --enter              # Focus, clear, type/paste, press Enter
cu key "cmd+k"                                   # Keyboard shortcuts (cmd, ctrl, opt, shift)
```

### 3. Visual Perception (Apple Vision OCR `@tN` & Annotated Screenshots)
Use when an app has a sparse AX tree (canvas, PDFs, images) or to visually verify layout:

```bash
cu ocr --app "Google Chrome"                     # On-device Vision OCR -> assigns @t1, @t2, ...
cu ocr --app "Google Chrome" --find "Export"     # Find exact coordinates of visible text
cu click @t4                                     # Click recognized text directly
cu click --text "Export" --app "Google Chrome"   # Find via AX or OCR and click in one command
cu screenshot --app "Google Chrome" --annotate   # Logical 1:1 screenshot with @eN bounding boxes
```

Default `--scale 1` saves screenshots at logical display coordinates so every `(x, y)` pixel in the image maps **1:1** to `cu click x,y`.

### 4. Multi-App Handoff & Synchronization
```bash
cu clip get                                      # Read clipboard into terminal context
cu clip set "Formatted text"                     # Put text on clipboard (or pipe with --stdin)
cu wait-for --text "Saved" --timeout 10          # Wait for UI state change before next step
cu drag 200,300 600,300                          # Drag across logical coordinates or @refs
cu scroll down --amount 6 --at 640,400           # Scroll at specific point or @ref
```

## Safety & Trust Guardrails

The user has a **Menu Bar status icon** and a global **Emergency Pause hotkey (`Ctrl+Option+Cmd+Escape`)**. If paused, mutating commands return `PAUSED_BY_USER` — stop immediately and wait for the user.

When driving real logged-in apps and browsers:
- **Always ask for explicit confirmation** before:
  - Sending messages or emails
  - Submitting forms with real-world side effects, purchases, bookings, or account/security changes
  - Deleting files, notes, emails, or records
  - Interacting with password managers, hardware/crypto wallets, or banking/financial portals
- **Never** attempt to solve or bypass CAPTCHAs, anti-bot challenges, or 2FA prompts — stop and ask the user to complete them directly.
- Pass `--json` to any `cu` command for structured machine-readable output.
