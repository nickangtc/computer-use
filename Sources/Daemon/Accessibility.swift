import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

struct AXElementRecord {
    let ref: String
    let role: String
    let subrole: String
    let title: String
    let label: String
    let value: String
    let box: RectBox
    let pid: pid_t
    let element: AXUIElement
    let interactive: Bool

    var displayLabel: String {
        let parts = [title, label, value].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var dedup: [String] = []
        for p in parts {
            if !dedup.contains(p) { dedup.append(p) }
        }
        let joined = dedup.joined(separator: " | ")
        if joined.count > 100 {
            return String(joined.prefix(97)) + "..."
        }
        return joined
    }

    var shortRole: String {
        role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
    }

    var json: JSONValue {
        .object([
            "ref": .string(ref),
            "role": .string(shortRole),
            "subrole": .string(subrole),
            "title": .string(title),
            "label": .string(label),
            "value": .string(value),
            "interactive": .bool(interactive),
            "box": box.json
        ])
    }
}

struct WindowInfo {
    let id: CGWindowID
    let pid: pid_t
    let app: String
    let title: String
    let box: RectBox
    let layer: Int

    var json: JSONValue {
        .object([
            "id": .int(Int(id)),
            "pid": .int(Int(pid)),
            "app": .string(app),
            "title": .string(title),
            "box": box.json
        ])
    }
}

final class AccessibilityEngine {
    private let lock = NSLock()
    private var elementCache: [String: AXElementRecord] = [:]

    static let interactiveRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXSecureTextField",
        "AXComboBox", "AXPopUpButton", "AXMenuButton", "AXCheckBox", "AXRadioButton",
        "AXSwitch", "AXSlider", "AXLink", "AXMenuItem", "AXTab", "AXTabButton",
        "AXIncrementor", "AXDisclosureTriangle", "AXToolbarButton", "AXSegmentedControl",
        "AXCell", "AXRow"
    ]

    static let meaningfulTextRoles: Set<String> = [
        "AXStaticText", "AXHeading", "AXImage", "AXWebArea", "AXWindow", "AXSheet", "AXDialog"
    ]

    func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    func requestTrustPrompt() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    func lookup(ref: String) -> AXElementRecord? {
        lock.lock()
        defer { lock.unlock() }
        return elementCache[ref]
    }

    func cachedElements() -> [AXElementRecord] {
        lock.lock()
        defer { lock.unlock() }
        return elementCache.values.sorted { a, b in
            let ai = Int(a.ref.dropFirst(2)) ?? 0
            let bi = Int(b.ref.dropFirst(2)) ?? 0
            return ai < bi
        }
    }

    func listApps() -> [[String: JSONValue]] {
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
            .map { app in
                [
                    "name": .string(app.localizedName ?? "Unknown"),
                    "bundleId": .string(app.bundleIdentifier ?? ""),
                    "pid": .int(Int(app.processIdentifier)),
                    "active": .bool(app.processIdentifier == frontPID),
                    "hidden": .bool(app.isHidden)
                ]
            }
    }

    func findApp(named query: String) -> NSRunningApplication? {
        let q = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if let exact = apps.first(where: { ($0.localizedName ?? "").lowercased() == q }) {
            return exact
        }
        if let bundleExact = apps.first(where: { ($0.bundleIdentifier ?? "").lowercased() == q }) {
            return bundleExact
        }
        return apps.first(where: {
            ($0.localizedName ?? "").lowercased().contains(q) ||
            ($0.bundleIdentifier ?? "").lowercased().contains(q)
        })
    }

    func listWindows(appFilter: String? = nil) -> [WindowInfo] {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let filterLower = appFilter?.lowercased()
        var results: [WindowInfo] = []
        for w in list {
            let layer = w[kCGWindowLayer as String] as? Int ?? -1
            if layer != 0 { continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            if let fl = filterLower, !owner.lowercased().contains(fl) { continue }
            let pid = w[kCGWindowOwnerPID as String] as? pid_t ?? 0
            let wid = w[kCGWindowNumber as String] as? CGWindowID ?? 0
            let title = w[kCGWindowName as String] as? String ?? ""
            guard let boundsDict = w[kCGWindowBounds as String] as? [String: Any],
                  let x = boundsDict["X"] as? Double,
                  let y = boundsDict["Y"] as? Double,
                  let width = boundsDict["Width"] as? Double,
                  let height = boundsDict["Height"] as? Double else { continue }
            if width < 10 || height < 10 { continue }
            results.append(WindowInfo(
                id: wid,
                pid: pid,
                app: owner,
                title: title,
                box: RectBox(x: x, y: y, w: width, h: height),
                layer: layer
            ))
        }
        return results
    }

    func focusApp(named name: String, windowTitleSubstr: String? = nil) throws -> String {
        guard let app = findApp(named: name) else {
            throw NSError(domain: "CU", code: 404, userInfo: [NSLocalizedDescriptionKey: "Running app not found: \(name). Use `cu open \"\(name)\"` to launch it."])
        }
        if app.isHidden {
            app.unhide()
        }
        let activated = app.activate(options: [.activateAllWindows])
        if !activated {
            // Fallback via NSRunningApplication open
            if let url = app.bundleURL {
                NSWorkspace.shared.open(url)
            }
        }
        if let titleFilter = windowTitleSubstr, !titleFilter.isEmpty, isTrusted() {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            if let windows = copyAXArray(axApp, kAXWindowsAttribute as CFString) {
                let q = titleFilter.lowercased()
                for win in windows {
                    let t = copyAXString(win, kAXTitleAttribute as CFString).lowercased()
                    if t.contains(q) {
                        AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                        AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
                        break
                    }
                }
            }
        }
        return app.localizedName ?? name
    }

    func walkTree(
        appName: String?,
        maxDepth: Int = 8,
        interactiveOnly: Bool = false,
        filterText: String? = nil,
        maxElements: Int = 180
    ) throws -> (appName: String, windowTitle: String, elements: [AXElementRecord]) {
        guard isTrusted() else {
            throw NSError(domain: "CU", code: 403, userInfo: [
                NSLocalizedDescriptionKey: "Accessibility permission not granted to ComputerUse.app. Run `cu setup` and enable ComputerUse in System Settings -> Privacy & Security -> Accessibility."
            ])
        }

        let targetApp: NSRunningApplication
        if let appName = appName, !appName.isEmpty {
            guard let found = findApp(named: appName) else {
                throw NSError(domain: "CU", code: 404, userInfo: [NSLocalizedDescriptionKey: "Running app not found: \(appName)"])
            }
            targetApp = found
        } else {
            guard let front = NSWorkspace.shared.frontmostApplication else {
                throw NSError(domain: "CU", code: 404, userInfo: [NSLocalizedDescriptionKey: "No frontmost application found"])
            }
            targetApp = front
        }

        let pid = targetApp.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)

        // Enable manual accessibility for Chromium/Electron apps if supported
        AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        var rootElement: AXUIElement = axApp
        var windowTitle = ""
        if let focusedWin = copyAXElement(axApp, kAXFocusedWindowAttribute as CFString) {
            rootElement = focusedWin
            windowTitle = copyAXString(focusedWin, kAXTitleAttribute as CFString)
        } else if let mainWin = copyAXElement(axApp, kAXMainWindowAttribute as CFString) {
            rootElement = mainWin
            windowTitle = copyAXString(mainWin, kAXTitleAttribute as CFString)
        } else if let wins = copyAXArray(axApp, kAXWindowsAttribute as CFString), let first = wins.first {
            rootElement = first
            windowTitle = copyAXString(first, kAXTitleAttribute as CFString)
        }

        let screenBounds = NSScreen.screens.reduce(CGRect.zero) { $0.union($1.frame) }
        let filterLower = filterText?.lowercased()
        var records: [AXElementRecord] = []
        var visited = 0
        let maxVisited = 2500

        func visit(_ el: AXUIElement, depth: Int) {
            if depth > maxDepth || records.count >= maxElements || visited >= maxVisited { return }
            visited += 1

            let role = copyAXString(el, kAXRoleAttribute as CFString)
            let subrole = copyAXString(el, kAXSubroleAttribute as CFString)
            let title = copyAXString(el, kAXTitleAttribute as CFString)
            let desc = copyAXString(el, kAXDescriptionAttribute as CFString)
            let help = copyAXString(el, kAXHelpAttribute as CFString)
            let value = copyAXValueSummary(el)
            let label = !desc.isEmpty ? desc : help

            let isInteractive = Self.interactiveRoles.contains(role) || hasPressAction(el)
            let hasContent = !title.isEmpty || !label.isEmpty || !value.isEmpty

            if let box = copyAXFrame(el), box.w >= 4, box.h >= 4 {
                // Skip completely off-screen elements
                let onScreen = box.x + box.w > -50 && box.y + box.h > -50 &&
                               box.x < Double(screenBounds.width) + 50 &&
                               box.y < Double(screenBounds.height) + 50
                if onScreen {
                    let includeByType = interactiveOnly
                        ? isInteractive
                        : (isInteractive || (Self.meaningfulTextRoles.contains(role) && hasContent))

                    if includeByType && (isInteractive || hasContent) {
                        var matchesFilter = true
                        if let fl = filterLower, !fl.isEmpty {
                            let haystack = "\(role) \(title) \(label) \(value)".lowercased()
                            matchesFilter = haystack.contains(fl)
                        }
                        if matchesFilter {
                            let ref = "@e\(records.count + 1)"
                            records.append(AXElementRecord(
                                ref: ref,
                                role: role,
                                subrole: subrole,
                                title: title,
                                label: label,
                                value: value,
                                box: box,
                                pid: pid,
                                element: el,
                                interactive: isInteractive
                            ))
                        }
                    }
                }
            }

            if depth < maxDepth && records.count < maxElements {
                if let children = copyAXArray(el, kAXVisibleChildrenAttribute as CFString), !children.isEmpty {
                    for child in children {
                        visit(child, depth: depth + 1)
                        if records.count >= maxElements || visited >= maxVisited { break }
                    }
                } else if let children = copyAXArray(el, kAXChildrenAttribute as CFString) {
                    for child in children {
                        visit(child, depth: depth + 1)
                        if records.count >= maxElements || visited >= maxVisited { break }
                    }
                }
            }
        }

        visit(rootElement, depth: 0)

        lock.lock()
        elementCache.removeAll()
        for r in records {
            elementCache[r.ref] = r
        }
        lock.unlock()

        return (targetApp.localizedName ?? appName ?? "Unknown", windowTitle, records)
    }

    func pressAX(ref: String) -> Bool {
        guard let rec = lookup(ref: ref) else { return false }
        let err = AXUIElementPerformAction(rec.element, kAXPressAction as CFString)
        return err == .success
    }

    func setAXValue(ref: String, text: String) -> Bool {
        guard let rec = lookup(ref: ref) else { return false }
        AXUIElementSetAttributeValue(rec.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let err = AXUIElementSetAttributeValue(rec.element, kAXValueAttribute as CFString, text as CFTypeRef)
        return err == .success
    }

    // MARK: - Low-level AX Helpers

    private func copyAXString(_ el: AXUIElement, _ attr: CFString) -> String {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success, let s = val as? String else {
            return ""
        }
        return s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func copyAXValueSummary(_ el: AXUIElement) -> String {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &val) == .success, let v = val else {
            return ""
        }
        if let s = v as? String {
            let clean = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.count > 80 ? String(clean.prefix(77)) + "..." : clean
        }
        if let n = v as? NSNumber {
            return n.stringValue
        }
        return ""
    }

    private func copyAXElement(_ el: AXUIElement, _ attr: CFString) -> AXUIElement? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success, let v = val else { return nil }
        if CFGetTypeID(v) == AXUIElementGetTypeID() {
            return (v as! AXUIElement)
        }
        return nil
    }

    private func copyAXArray(_ el: AXUIElement, _ attr: CFString) -> [AXUIElement]? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr, &val) == .success, let arr = val as? [AXUIElement] else {
            return nil
        }
        return arr
    }

    private func copyAXFrame(_ el: AXUIElement) -> RectBox? {
        var posVal: AnyObject?
        var sizeVal: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posVal) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeVal) == .success,
              let p = posVal, let s = sizeVal else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        if AXValueGetValue(p as! AXValue, .cgPoint, &pt) && AXValueGetValue(s as! AXValue, .cgSize, &sz) {
            return RectBox(x: Double(pt.x), y: Double(pt.y), w: Double(sz.width), h: Double(sz.height))
        }
        return nil
    }

    private func hasPressAction(_ el: AXUIElement) -> Bool {
        var actions: CFArray?
        guard AXUIElementCopyActionNames(el, &actions) == .success, let list = actions as? [String] else {
            return false
        }
        return list.contains(kAXPressAction as String)
    }
}
