import Foundation
import AppKit
import Carbon

// Global reference for Carbon hotkey callback
private weak var globalAppDelegate: AppDelegate?

private func hotKeyHandler(nextHandler: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?) -> OSStatus {
    DispatchQueue.main.async {
        globalAppDelegate?.emergencyPause()
    }
    return noErr
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let router = CommandRouter()
    private var server: UnixSocketServer?
    private var hotKeyRef: EventHotKeyRef?
    private let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        globalAppDelegate = self

        // Ensure single instance
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: CUConstants.bundleID)
        if running.count > 1 {
            NSApp.terminate(nil)
            return
        }

        setupMenuBar()
        registerEmergencyHotKey()

        router.onStateChange = { [weak self] in
            self?.refreshMenu()
        }

        let srv = UnixSocketServer(socketPath: CUConstants.socketPath) { [weak self] req in
            guard let self = self else {
                return .failure(id: req.id, error: "Daemon shutting down")
            }
            return self.router.handle(req)
        }
        do {
            try srv.start()
            self.server = srv
        } catch {
            NSLog("ComputerUse failed to start socket server: \(error)")
        }

        refreshMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.stop()
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
        }
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateIcon()
    }

    private func updateIcon() {
        guard let btn = statusItem.button else { return }
        let symbolName = router.isPaused ? "pause.circle.fill" : "desktopcomputer"
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "ComputerUse") {
            img.isTemplate = true
            btn.image = img
        } else {
            btn.title = router.isPaused ? "CU⏸" : "CU"
        }
        btn.toolTip = router.isPaused
            ? "ComputerUse — PAUSED (click to resume)"
            : "ComputerUse — Ready (Ctrl+Opt+Cmd+Esc to pause)"
    }

    private func refreshMenu() {
        updateIcon()
        let menu = NSMenu()

        let statusTitle = router.isPaused
            ? "Status: PAUSED (Agent input blocked)"
            : "Status: Ready (Listening on cu.sock)"
        let statusEntry = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusEntry.isEnabled = false
        menu.addItem(statusEntry)

        let pauseTitle = router.isPaused ? "Resume Agent Control" : "Pause / Emergency Stop (⌃⌥⌘⎋)"
        let pauseItem = NSMenuItem(title: pauseTitle, action: #selector(togglePauseAction), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        menu.addItem(NSMenuItem.separator())

        let axOK = router.ax.isTrusted()
        let scOK = router.vision.hasScreenCapturePermission()

        let axItem = NSMenuItem(
            title: "Accessibility: \(axOK ? "Granted ✓" : "Missing — Click to Grant")",
            action: #selector(openAccessibilitySettings),
            keyEquivalent: ""
        )
        axItem.target = self
        menu.addItem(axItem)

        let scItem = NSMenuItem(
            title: "Screen Recording: \(scOK ? "Granted ✓" : "Missing — Click to Grant")",
            action: #selector(openScreenRecordingSettings),
            keyEquivalent: ""
        )
        scItem.target = self
        menu.addItem(scItem)

        if !router.recentActions.isEmpty {
            menu.addItem(NSMenuItem.separator())
            let header = NSMenuItem(title: "Recent Actions", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for (date, desc) in router.recentActions.prefix(6) {
                let item = NSMenuItem(title: "\(timeFormatter.string(from: date))  \(desc)", action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        }

        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "Quit ComputerUse", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func togglePauseAction() {
        _ = router.togglePaused()
    }

    func emergencyPause() {
        router.setPaused(true)
        NSSound.beep()
    }

    @objc private func openAccessibilitySettings() {
        router.ax.requestTrustPrompt()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openScreenRecordingSettings() {
        router.vision.requestScreenCapturePermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    private func registerEmergencyHotKey() {
        // Global Ctrl+Option+Cmd+Escape emergency pause
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &eventType, nil, nil)
        let hotKeyID = EventHotKeyID(signature: OSType(0x43555053), id: 1) // 'CUPS'
        let modifiers = UInt32(cmdKey | optionKey | controlKey)
        RegisterEventHotKey(UInt32(53), modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef) // 53 = Escape
    }
}

@main
struct ComputerUseMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
