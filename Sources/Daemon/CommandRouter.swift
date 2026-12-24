import Foundation
import AppKit
import CoreGraphics

final class CommandRouter {
    let ax = AccessibilityEngine()
    let input = InputEngine()
    let vision = ScreenVisionEngine()
    let browser = BrowserBridge()

    private let stateLock = NSLock()
    private(set) var isPaused = false
    private(set) var recentActions: [(Date, String)] = []

    var onStateChange: (() -> Void)?

    private static let mutatingCommands: Set<String> = [
        "click", "move", "drag", "scroll", "type", "fill", "key",
        "focus", "open", "clip.set",
        "browser.open", "browser.switch", "browser.click", "browser.fill", "browser.eval"
    ]

    func setPaused(_ paused: Bool) {
        stateLock.lock()
        isPaused = paused
        stateLock.unlock()
        notifyUI()
    }

    func togglePaused() -> Bool {
        stateLock.lock()
        isPaused.toggle()
        let val = isPaused
        stateLock.unlock()
        notifyUI()
        return val
    }

    private func recordAction(_ summary: String) {
        stateLock.lock()
        recentActions.insert((Date(), summary), at: 0)
        if recentActions.count > 12 {
            recentActions = Array(recentActions.prefix(12))
        }
        stateLock.unlock()
        notifyUI()
    }

    private func notifyUI() {
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?()
        }
    }

    func handle(_ req: CURequest) -> CUResponse {
        if Self.mutatingCommands.contains(req.command) {
            stateLock.lock()
            let paused = isPaused
            stateLock.unlock()
            if paused {
                return .failure(id: req.id, error: "PAUSED_BY_USER: ComputerUse is currently paused. Click Resume in the menu bar or run `cu resume`.")
            }
        }

        recordAction(formatActionSummary(req))

        do {
            switch req.command {
            case "status": return handleStatus(req)
            case "pause":
                setPaused(true)
                return .success(id: req.id, text: "Paused agent control.", data: .object(["paused": .bool(true)]))
            case "resume":
                setPaused(false)
                return .success(id: req.id, text: "Resumed agent control.", data: .object(["paused": .bool(false)]))
            case "setup": return handleSetup(req)
            case "apps": return handleApps(req)
            case "windows": return handleWindows(req)
            case "focus": return try handleFocus(req)
            case "open": return try handleOpen(req)
            case "tree": return try handleTree(req)
            case "screenshot": return try handleScreenshot(req)
            case "ocr": return try handleOCR(req)
            case "click": return try handleClick(req)
            case "move": return try handleMove(req)
            case "drag": return try handleDrag(req)
            case "scroll": return try handleScroll(req)
            case "type": return try handleType(req)
            case "fill": return try handleFill(req)
            case "key": return try handleKey(req)
            case "clip.get": return handleClipGet(req)
            case "clip.set": return handleClipSet(req)
            case "wait": return handleWait(req)
            case "wait-for": return try handleWaitFor(req)
            case "browser.tabs": return try handleBrowserTabs(req)
            case "browser.open": return try handleBrowserOpen(req)
            case "browser.switch": return try handleBrowserSwitch(req)
            case "browser.text": return try handleBrowserText(req)
            case "browser.dom": return try handleBrowserDOM(req)
            case "browser.click": return try handleBrowserClick(req)
            case "browser.fill": return try handleBrowserFill(req)
            case "browser.eval": return try handleBrowserEval(req)
            default:
                return .failure(id: req.id, error: "Unknown command: \(req.command)")
            }
        } catch {
            return .failure(id: req.id, error: error.localizedDescription)
        }
    }

    private func formatActionSummary(_ req: CURequest) -> String {
        if let target = req.string("target") ?? req.string("app") ?? req.string("url") ?? req.string("combo") ?? req.string("text") {
            let short = target.count > 36 ? String(target.prefix(33)) + "..." : target
            return "\(req.command) \(short)"
        }
        return req.command
    }

    // MARK: - Command Handlers

    private func handleStatus(_ req: CURequest) -> CUResponse {
        let axOK = ax.isTrusted()
        let scOK = vision.hasScreenCapturePermission()
        let evOK = input.canPostEvents()
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown"
        let mainScreen = NSScreen.main ?? NSScreen.screens.first
        let w = Int(mainScreen?.frame.width ?? 0)
        let h = Int(mainScreen?.frame.height ?? 0)
        let scale = mainScreen?.backingScaleFactor ?? 1.0
        let cdp = browser.cdpStatus()

        stateLock.lock()
        let paused = isPaused
        stateLock.unlock()

        let httpPortsStr: String
        if case .array(let arr) = cdp["httpPorts"], !arr.isEmpty {
            httpPortsStr = arr.compactMap { $0.intValue.map(String.init) }.joined(separator: ",")
        } else {
            httpPortsStr = "none"
        }
        let activePortStr = cdp["devToolsActivePort"]?.intValue.map(String.init) ?? "none"
        let displayCount = NSScreen.screens.count

        let lockedNote = (front == "loginwindow")
            ? "\nWarning: Session is locked at loginwindow — unlock via Screen Sharing / VNC before granting TCC permissions or driving GUI apps."
            : ""

        let text = """
        ComputerUse v\(CUConstants.version) (\(paused ? "PAUSED" : "READY")) [\(CUConstants.bundleID)]
        Permissions: Accessibility=\(axOK ? "OK" : "MISSING") | ScreenRecording=\(scOK ? "OK" : "MISSING") | PostEvents=\(evOK ? "OK" : "MISSING")
        Displays: \(displayCount) (main \(w)x\(h) logical, scale \(Int(scale))x) | Frontmost: \(front)
        Chrome CDP: httpPorts=\(httpPortsStr) | devToolsActivePort=\(activePortStr)
        Socket: \(CUConstants.socketPath)\(lockedNote)
        """

        let data: JSONValue = .object([
            "version": .string(CUConstants.version),
            "bundleId": .string(CUConstants.bundleID),
            "paused": .bool(paused),
            "accessibility": .bool(axOK),
            "screenRecording": .bool(scOK),
            "postEvents": .bool(evOK),
            "frontmostApp": .string(front),
            "displayCount": .int(displayCount),
            "screen": .object(["width": .int(w), "height": .int(h), "scale": .double(Double(scale))]),
            "chrome": .object(cdp),
            "socket": .string(CUConstants.socketPath)
        ])
        return .success(id: req.id, text: text, data: data)
    }

    private func handleSetup(_ req: CURequest) -> CUResponse {
        let axOK = ax.isTrusted()
        let scOK = vision.hasScreenCapturePermission()
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown"
        let requestedPane = req.string("pane")?.lowercased()

        var openedPane: String? = nil
        var missing: [String] = []
        if !axOK { missing.append("Accessibility") }
        if !scOK { missing.append("Screen Recording") }

        let targetPane: String?
        if let rp = requestedPane {
            targetPane = rp
        } else if !axOK {
            targetPane = "accessibility"
        } else if !scOK {
            targetPane = "screen"
        } else {
            targetPane = nil
        }

        if let pane = targetPane {
            DispatchQueue.main.async {
                switch pane {
                case "screen", "screen-recording", "screenrecording":
                    self.vision.requestScreenCapturePermission()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                case "automation":
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                        NSWorkspace.shared.open(url)
                    }
                default:
                    self.ax.requestTrustPrompt()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            openedPane = pane
        }

        var msg: String
        if let pane = openedPane {
            msg = "Opened System Settings -> Privacy & Security -> \(pane). Missing permissions: \(missing.isEmpty ? "none" : missing.joined(separator: ", "))."
            if !axOK && !scOK && requestedPane == nil {
                msg += "\nAfter enabling Accessibility for ComputerUse (\(CUConstants.appPath)), run `cu setup --pane screen` (or navigate to Screen & System Audio Recording)."
            }
            msg += "\nAlso grant Automation -> ComputerUse -> Google Chrome when prompted by `cu browser tabs`."
        } else {
            msg = "Accessibility and Screen Recording are already granted! (For Chrome tabs/JS, also allow Automation -> ComputerUse -> Google Chrome if prompted.)"
        }
        if front == "loginwindow" {
            msg += "\nNote: Frontmost app is loginwindow — unlock the GUI session via Screen Sharing / VNC first."
        }

        return .success(id: req.id, text: msg, data: .object([
            "accessibility": .bool(axOK),
            "screenRecording": .bool(scOK),
            "openedPane": openedPane.map { .string($0) } ?? .null,
            "frontmostApp": .string(front),
            "appPath": .string(CUConstants.appPath)
        ]))
    }

    private func handleApps(_ req: CURequest) -> CUResponse {
        let apps = ax.listApps()
        let lines = apps.map { a -> String in
            let act = (a["active"]?.boolValue == true) ? "*" : " "
            let hid = (a["hidden"]?.boolValue == true) ? " [hidden]" : ""
            return "\(act) \(a["name"]?.stringValue ?? "") (pid \(a["pid"]?.intValue ?? 0))\(hid)"
        }
        return .success(id: req.id, text: lines.joined(separator: "\n"), data: .array(apps.map { .object($0) }))
    }

    private func handleWindows(_ req: CURequest) -> CUResponse {
        let wins = ax.listWindows(appFilter: req.string("app"))
        let lines = wins.map { w -> String in
            let t = w.title.isEmpty ? "(untitled)" : w.title
            return "[\(w.id)] \(w.app) — \(t) (\(w.box.compactString))"
        }
        return .success(id: req.id, text: lines.isEmpty ? "No visible windows found." : lines.joined(separator: "\n"), data: .array(wins.map { $0.json }))
    }

    private func handleFocus(_ req: CURequest) throws -> CUResponse {
        guard let app = req.string("app"), !app.isEmpty else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing app name"])
        }
        let focused = try ax.focusApp(named: app, windowTitleSubstr: req.string("window"))
        usleep(120_000)
        return .success(id: req.id, text: "Focused \(focused)", data: .object(["app": .string(focused)]))
    }

    private func handleOpen(_ req: CURequest) throws -> CUResponse {
        guard let target = req.string("target"), !target.isEmpty else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing target app, URL, or path"])
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        if target.hasPrefix("http://") || target.hasPrefix("https://") || target.hasPrefix("file://") || target.hasPrefix("/") || target.hasPrefix("~") {
            let expanded = (target as NSString).expandingTildeInPath
            proc.arguments = [target.contains("://") ? target : expanded]
        } else {
            proc.arguments = ["-a", target]
        }
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw NSError(domain: "CU", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "Failed to open \(target)"])
        }
        return .success(id: req.id, text: "Opened \(target)", data: .object(["target": .string(target)]))
    }

    private func handleTree(_ req: CURequest) throws -> CUResponse {
        let app = req.string("app")
        let depth = req.int("depth") ?? 16
        let interactive = req.bool("interactive")
        let filter = req.string("filter")
        let maxEl = req.int("max") ?? 180

        let (appName, winTitle, elements) = try ax.walkTree(
            appName: app,
            maxDepth: depth,
            interactiveOnly: interactive,
            filterText: filter,
            maxElements: maxEl
        )

        var lines: [String] = ["App: \(appName) | Window: \(winTitle.isEmpty ? "(untitled)" : winTitle) | Elements: \(elements.count)"]
        for el in elements {
            let lbl = el.displayLabel.isEmpty ? "" : " \"\(el.displayLabel)\""
            lines.append("\(el.ref) [\(el.shortRole)]\(lbl) @(\(Int(el.box.centerX.rounded())),\(Int(el.box.centerY.rounded()))) [\(el.box.compactString)]")
        }

        return .success(id: req.id, text: lines.joined(separator: "\n"), data: .object([
            "app": .string(appName),
            "window": .string(winTitle),
            "elements": .array(elements.map { $0.json })
        ]))
    }

    private func handleScreenshot(_ req: CURequest) throws -> CUResponse {
        let app = req.string("app")
        let wid = req.int("window").map { CGWindowID($0) }
        let annotate = req.bool("annotate")
        let scale = req.double("scale") ?? 1.0

        let ts = Int(Date().timeIntervalSince1970 * 1000)
        let outPath = req.string("out") ?? "/tmp/cu-shot-\(ts).png"

        let (rawImg, origin, logicalSize) = try vision.captureImage(appName: app, windowID: wid, scale: scale)

        var finalImg = rawImg
        var legendLines: [String] = []
        if annotate && ax.isTrusted() {
            if let (_, _, elements) = try? ax.walkTree(appName: app, maxDepth: 16, interactiveOnly: true, filterText: nil, maxElements: 80) {
                finalImg = vision.annotate(image: rawImg, origin: origin, elements: elements)
                for el in elements where el.interactive {
                    let lbl = el.displayLabel
                    if !lbl.isEmpty {
                        legendLines.append("\(el.ref) [\(el.shortRole)] \"\(lbl)\" @(\(Int(el.box.centerX.rounded())),\(Int(el.box.centerY.rounded())))")
                    }
                }
            }
        }

        try vision.savePNG(finalImg, to: outPath)
        var text = "Saved screenshot: \(outPath) (\(finalImg.width)x\(finalImg.height)px, origin \(Int(origin.x)),\(Int(origin.y)), logical \(Int(logicalSize.width))x\(Int(logicalSize.height)))"
        if !legendLines.isEmpty {
            text += "\nAnnotated elements:\n" + legendLines.prefix(50).joined(separator: "\n")
        }

        return .success(id: req.id, text: text, data: .object([
            "path": .string(outPath),
            "width": .int(finalImg.width),
            "height": .int(finalImg.height),
            "originX": .int(Int(origin.x)),
            "originY": .int(Int(origin.y)),
            "annotated": .bool(annotate)
        ]))
    }

    private func handleOCR(_ req: CURequest) throws -> CUResponse {
        let app = req.string("app")
        let wid = req.int("window").map { CGWindowID($0) }
        let find = req.string("find")
        let records = try vision.runOCR(appName: app, windowID: wid, findQuery: find)

        let lines = records.map { r in
            "\(r.ref) \"\(r.text)\" @(\(Int(r.box.centerX.rounded())),\(Int(r.box.centerY.rounded()))) [\(r.box.compactString)]"
        }
        return .success(id: req.id, text: lines.isEmpty ? "No text found." : lines.joined(separator: "\n"), data: .array(records.map { $0.json }))
    }

    // MARK: - Coordinate Resolution & Input

    private func resolvePoint(target: String?, textQuery: String?, appName: String?) throws -> (x: Double, y: Double, desc: String, axRef: String?) {
        if let tq = textQuery, !tq.isEmpty {
            // 1. Try AX tree first (fast & semantic)
            if ax.isTrusted(), let (_, _, els) = try? ax.walkTree(appName: appName, maxDepth: 16, interactiveOnly: false, filterText: tq, maxElements: 40) {
                if let best = els.first(where: { $0.interactive }) ?? els.first {
                    return (best.box.centerX, best.box.centerY, "\(best.ref) \"\(best.displayLabel)\"", best.ref)
                }
            }
            // 2. Fallback to Vision OCR
            if vision.hasScreenCapturePermission(), let ocrMatches = try? vision.runOCR(appName: appName, findQuery: tq), let first = ocrMatches.first {
                return (first.box.centerX, first.box.centerY, "\(first.ref) \"\(first.text)\"", nil)
            }
            throw NSError(domain: "CU", code: 404, userInfo: [NSLocalizedDescriptionKey: "Could not find visible element or text matching '\(tq)'"])
        }

        guard let t = target, !t.isEmpty else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing target (@eN, @tN, x,y, or --text)"])
        }

        if t.hasPrefix("@e") {
            guard let rec = ax.lookup(ref: t) else {
                throw NSError(domain: "CU", code: 404, userInfo: [NSLocalizedDescriptionKey: "Unknown element ref \(t). Run `cu tree` first."])
            }
            return (rec.box.centerX, rec.box.centerY, "\(t) [\(rec.shortRole)] \"\(rec.displayLabel)\"", t)
        }
        if t.hasPrefix("@t") {
            guard let rec = vision.lookupOCR(ref: t) else {
                throw NSError(domain: "CU", code: 404, userInfo: [NSLocalizedDescriptionKey: "Unknown OCR ref \(t). Run `cu ocr` first."])
            }
            return (rec.box.centerX, rec.box.centerY, "\(t) \"\(rec.text)\"", nil)
        }

        let parts = t.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) {
            return (x, y, "(\(Int(x)),\(Int(y)))", nil)
        }
        throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid target '\(t)'. Expected @eN, @tN, or x,y"])
    }

    private func requireInputPermission(_ action: String) throws {
        guard ax.isTrusted() || input.canPostEvents() else {
            throw NSError(domain: "CU", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "Accessibility permission required for \(action). Run `cu setup` and enable ComputerUse in System Settings -> Privacy & Security -> Accessibility."
            ])
        }
    }

    private func handleClick(_ req: CURequest) throws -> CUResponse {
        let right = req.bool("right")
        let doubleClick = req.bool("double")
        let useAX = req.bool("ax")
        let resolved = try resolvePoint(target: req.string("target"), textQuery: req.string("text"), appName: req.string("app"))

        if useAX, let axRef = resolved.axRef, !right, !doubleClick {
            if ax.pressAX(ref: axRef) {
                return .success(id: req.id, text: "AXPressed \(resolved.desc)", data: .object(["method": .string("ax"), "target": .string(resolved.desc)]))
            }
        }

        try requireInputPermission("mouse clicks")
        input.click(x: resolved.x, y: resolved.y, right: right, doubleClick: doubleClick)
        return .success(id: req.id, text: "Clicked \(resolved.desc) at (\(Int(resolved.x)),\(Int(resolved.y)))", data: .object([
            "x": .int(Int(resolved.x)), "y": .int(Int(resolved.y)), "target": .string(resolved.desc)
        ]))
    }

    private func handleMove(_ req: CURequest) throws -> CUResponse {
        try requireInputPermission("mouse movement")
        let resolved = try resolvePoint(target: req.string("target"), textQuery: req.string("text"), appName: req.string("app"))
        input.move(x: resolved.x, y: resolved.y)
        return .success(id: req.id, text: "Moved to (\(Int(resolved.x)),\(Int(resolved.y)))", data: .object(["x": .int(Int(resolved.x)), "y": .int(Int(resolved.y))]))
    }

    private func handleDrag(_ req: CURequest) throws -> CUResponse {
        try requireInputPermission("mouse drag")
        let p1 = try resolvePoint(target: req.string("from"), textQuery: nil, appName: nil)
        let p2 = try resolvePoint(target: req.string("to"), textQuery: nil, appName: nil)
        input.drag(x1: p1.x, y1: p1.y, x2: p2.x, y2: p2.y)
        return .success(id: req.id, text: "Dragged (\(Int(p1.x)),\(Int(p1.y))) -> (\(Int(p2.x)),\(Int(p2.y)))")
    }

    private func handleScroll(_ req: CURequest) throws -> CUResponse {
        try requireInputPermission("scrolling")
        let dir = req.string("direction") ?? "down"
        let amount = req.int("amount") ?? 5
        var pt: (Double, Double)? = nil
        if let at = req.string("at") {
            let r = try resolvePoint(target: at, textQuery: nil, appName: nil)
            pt = (r.x, r.y)
        }
        input.scroll(direction: dir, amount: amount, at: pt)
        return .success(id: req.id, text: "Scrolled \(dir) by \(amount)")
    }

    private func handleType(_ req: CURequest) throws -> CUResponse {
        try requireInputPermission("typing")
        guard let text = req.string("text") else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing text to type"])
        }
        let usePaste = !req.bool("keystrokes")
        try input.typeText(text, paste: usePaste, delayMs: req.int("delay") ?? 8)
        if req.bool("enter") {
            usleep(40_000)
            try input.pressCombo("return")
        }
        return .success(id: req.id, text: "Typed \(text.count) chars")
    }

    private func handleFill(_ req: CURequest) throws -> CUResponse {
        try requireInputPermission("filling fields")
        guard let text = req.string("text") else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing text to fill"])
        }
        let resolved = try resolvePoint(target: req.string("target"), textQuery: nil, appName: req.string("app"))
        let clear = req.bool("clear", default: true)
        let enter = req.bool("enter")

        input.click(x: resolved.x, y: resolved.y)
        usleep(80_000)
        if clear {
            try input.pressCombo("cmd+a")
            usleep(40_000)
            try input.pressCombo("delete")
            usleep(40_000)
        }
        try input.typeText(text, paste: req.bool("paste", default: text.count > 40))
        if enter {
            usleep(50_000)
            try input.pressCombo("return")
        }
        return .success(id: req.id, text: "Filled \(resolved.desc) with \(text.count) chars")
    }

    private func handleKey(_ req: CURequest) throws -> CUResponse {
        try requireInputPermission("keyboard shortcuts")
        guard let combo = req.string("combo"), !combo.isEmpty else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing key combo"])
        }
        try input.pressCombo(combo)
        return .success(id: req.id, text: "Pressed \(combo)")
    }

    private func handleClipGet(_ req: CURequest) -> CUResponse {
        var content = ""
        DispatchQueue.main.sync {
            content = NSPasteboard.general.string(forType: .string) ?? ""
        }
        return .success(id: req.id, text: content, data: .object(["text": .string(content)]))
    }

    private func handleClipSet(_ req: CURequest) -> CUResponse {
        let text = req.string("text") ?? ""
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
        }
        return .success(id: req.id, text: "Copied \(text.count) chars to clipboard", data: .object(["length": .int(text.count)]))
    }

    private func handleWait(_ req: CURequest) -> CUResponse {
        let secs = max(0.05, min(30.0, req.double("seconds") ?? 1.0))
        usleep(UInt32(secs * 1_000_000))
        return .success(id: req.id, text: "Waited \(secs)s")
    }

    private func handleWaitFor(_ req: CURequest) throws -> CUResponse {
        guard let query = req.string("text"), !query.isEmpty else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing --text query"])
        }
        let app = req.string("app")
        let timeout = max(1.0, min(60.0, req.double("timeout") ?? 10.0))
        let deadline = Date().addingTimeInterval(timeout)

        while Date() < deadline {
            if ax.isTrusted(), let (_, _, els) = try? ax.walkTree(appName: app, maxDepth: 8, interactiveOnly: false, filterText: query, maxElements: 10), let first = els.first {
                return .success(id: req.id, text: "Found via AX: \(first.ref) \"\(first.displayLabel)\" @(\(Int(first.box.centerX)),\(Int(first.box.centerY)))", data: first.json)
            }
            if vision.hasScreenCapturePermission(), let recs = try? vision.runOCR(appName: app, findQuery: query), let first = recs.first {
                return .success(id: req.id, text: "Found via OCR: \(first.ref) \"\(first.text)\" @(\(Int(first.box.centerX)),\(Int(first.box.centerY)))", data: first.json)
            }
            usleep(400_000)
        }
        throw NSError(domain: "CU", code: 408, userInfo: [NSLocalizedDescriptionKey: "Timed out after \(Int(timeout))s waiting for '\(query)'"])
    }

    // MARK: - Browser Handlers

    private func handleBrowserTabs(_ req: CURequest) throws -> CUResponse {
        let tabs = try browser.listTabs(port: req.int("port"))
        let lines = tabs.map { t in
            let act = t.active ? "*" : " "
            return "\(act) [\(t.windowIndex):\(t.tabIndex)] \(t.title) — \(t.url)"
        }
        return .success(id: req.id, text: lines.isEmpty ? "No tabs open." : lines.joined(separator: "\n"), data: .array(tabs.map { $0.json }))
    }

    private func handleBrowserOpen(_ req: CURequest) throws -> CUResponse {
        guard let url = req.string("url"), !url.isEmpty else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing URL"])
        }
        let newTab = req.bool("newTab", default: true)
        let focus = req.bool("focus", default: true)
        let opened = try browser.openURL(url, newTab: newTab, focus: focus)
        return .success(id: req.id, text: "Opened \(opened) in Chrome", data: .object(["url": .string(opened)]))
    }

    private func handleBrowserSwitch(_ req: CURequest) throws -> CUResponse {
        guard let match = req.string("target"), !match.isEmpty else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing tab index or title/URL match"])
        }
        let tab = try browser.switchTab(match: match, focus: req.bool("focus", default: true))
        return .success(id: req.id, text: "Switched to [\(tab.windowIndex):\(tab.tabIndex)] \(tab.title) — \(tab.url)", data: tab.json)
    }

    private func handleBrowserText(_ req: CURequest) throws -> CUResponse {
        let maxChars = req.int("max") ?? 15000
        let raw = try browser.getPageText(tabMatch: req.string("tab"), maxChars: maxChars, port: req.int("port"))
        if let data = raw.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let title = obj["title"] as? String ?? ""
            let url = obj["url"] as? String ?? ""
            let text = obj["text"] as? String ?? ""
            return .success(id: req.id, text: "Title: \(title)\nURL: \(url)\n---\n\(text)", data: .object([
                "title": .string(title), "url": .string(url), "text": .string(text)
            ]))
        }
        return .success(id: req.id, text: raw)
    }

    private func handleBrowserDOM(_ req: CURequest) throws -> CUResponse {
        let raw = try browser.getInteractiveDOM(tabMatch: req.string("tab"), filter: req.string("filter"), port: req.int("port"))
        if let data = raw.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let els = obj["elements"] as? [[String: Any]] {
            let title = obj["title"] as? String ?? ""
            let url = obj["url"] as? String ?? ""
            var lines = ["Page: \(title) (\(url)) | Elements: \(els.count)"]
            for el in els {
                let ref = el["ref"] as? String ?? ""
                let tag = el["tag"] as? String ?? ""
                let text = el["text"] as? String ?? ""
                let sel = el["selector"] as? String ?? ""
                let x = el["x"] as? Int ?? 0
                let y = el["y"] as? Int ?? 0
                lines.append("\(ref) <\(tag)> \"\(text)\" sel=`\(sel)` @(\(x),\(y))")
            }
            return .success(id: req.id, text: lines.joined(separator: "\n"))
        }
        return .success(id: req.id, text: raw)
    }

    private func handleBrowserClick(_ req: CURequest) throws -> CUResponse {
        guard let target = req.string("target"), !target.isEmpty else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing CSS selector or visible text"])
        }
        let raw = try browser.clickDOM(target: target, tabMatch: req.string("tab"), port: req.int("port"))
        return .success(id: req.id, text: raw)
    }

    private func handleBrowserFill(_ req: CURequest) throws -> CUResponse {
        guard let target = req.string("target"), let text = req.string("text") else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing selector and value"])
        }
        let raw = try browser.fillDOM(selector: target, value: text, enter: req.bool("enter"), tabMatch: req.string("tab"), port: req.int("port"))
        return .success(id: req.id, text: raw)
    }

    private func handleBrowserEval(_ req: CURequest) throws -> CUResponse {
        guard let js = req.string("js"), !js.isEmpty else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Missing JS expression"])
        }
        let res = try browser.evaluateJS(js, tabMatch: req.string("tab"), port: req.int("port"))
        return .success(id: req.id, text: res, data: .object(["result": .string(res)]))
    }
}
