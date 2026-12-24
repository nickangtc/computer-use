import Foundation
import CoreGraphics
import AppKit
import Carbon

final class InputEngine {
    static let keyCodeMap: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
        "tab": 48, "space": 49, "`": 50,
        "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
        "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "forwarddelete": 117, "end": 119, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126
    ]

    func canPostEvents() -> Bool {
        CGPreflightPostEventAccess()
    }

    func move(x: Double, y: Double) {
        let pt = CGPoint(x: x, y: y)
        if let ev = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) {
            ev.post(tap: .cghidEventTap)
        }
    }

    func click(x: Double, y: Double, right: Bool = false, doubleClick: Bool = false) {
        let pt = CGPoint(x: x, y: y)
        move(x: x, y: y)
        usleep(25_000)

        let downType: CGEventType = right ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = right ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = right ? .right : .left

        let clicks = doubleClick ? 2 : 1
        for i in 1...clicks {
            if let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: pt, mouseButton: button),
               let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: pt, mouseButton: button) {
                down.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                up.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                down.post(tap: .cghidEventTap)
                usleep(25_000)
                up.post(tap: .cghidEventTap)
                if i < clicks { usleep(45_000) }
            }
        }
    }

    func drag(x1: Double, y1: Double, x2: Double, y2: Double, steps: Int = 18) {
        let start = CGPoint(x: x1, y: y1)
        let end = CGPoint(x: x2, y: y2)
        move(x: x1, y: y1)
        usleep(30_000)

        if let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left) {
            down.post(tap: .cghidEventTap)
        }
        usleep(40_000)

        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let cur = CGPoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)
            if let dragEv = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: cur, mouseButton: .left) {
                dragEv.post(tap: .cghidEventTap)
            }
            usleep(12_000)
        }

        if let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left) {
            up.post(tap: .cghidEventTap)
        }
    }

    func scroll(direction: String, amount: Int = 5, at: (Double, Double)? = nil) {
        if let (x, y) = at {
            move(x: x, y: y)
            usleep(20_000)
        }
        var dy: Int32 = 0
        var dx: Int32 = 0
        let mag = Int32(max(1, amount))
        switch direction.lowercased() {
        case "up": dy = mag
        case "down": dy = -mag
        case "left": dx = mag
        case "right": dx = -mag
        default: dy = -mag
        }
        if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) {
            ev.post(tap: .cghidEventTap)
        }
    }

    func pressCombo(_ combo: String) throws {
        let parts = combo.lowercased().split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }
        guard let keyPart = parts.last, !keyPart.isEmpty else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Empty key combo"])
        }
        var flags: CGEventFlags = []
        for mod in parts.dropLast() {
            switch mod {
            case "cmd", "command", "meta", "super": flags.insert(.maskCommand)
            case "ctrl", "control": flags.insert(.maskControl)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "shift": flags.insert(.maskShift)
            case "fn": flags.insert(.maskSecondaryFn)
            default:
                throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Unknown modifier: \(mod)"])
            }
        }
        guard let code = Self.keyCodeMap[keyPart] else {
            throw NSError(domain: "CU", code: 400, userInfo: [NSLocalizedDescriptionKey: "Unknown key: \(keyPart)"])
        }

        let src = CGEventSource(stateID: .hidSystemState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false) {
            down.flags = flags
            up.flags = flags
            down.post(tap: .cghidEventTap)
            usleep(25_000)
            up.post(tap: .cghidEventTap)
        }
    }

    private static let shiftedCharMap: [Character: CGKeyCode] = [
        "!": 18, "@": 19, "#": 20, "$": 21, "%": 23, "^": 22, "&": 26, "*": 28, "(": 25, ")": 29,
        "_": 27, "+": 24, "{": 33, "}": 30, "|": 42, ":": 41, "\"": 39, "<": 43, ">": 47, "?": 44, "~": 50
    ]

    func typeText(_ text: String, paste: Bool = true, delayMs: Int = 8) throws {
        // Default to clipboard-preserving Cmd+V paste: works reliably across macOS 14/15/26,
        // supports all Unicode/multiline text, and avoids macOS 26 dropping virtualKey=0 Unicode CGEvents.
        if paste || text.contains("\n") || text.count > 120 {
            try pasteTextPreservingClipboard(text)
            return
        }
        let src = CGEventSource(stateID: .hidSystemState)
        for ch in text {
            let lower = String(ch).lowercased()
            var keyCode: CGKeyCode? = nil
            var flags: CGEventFlags = []

            if ch == " " {
                keyCode = 49
            } else if ch == "\t" {
                keyCode = 48
            } else if let shifted = Self.shiftedCharMap[ch] {
                keyCode = shifted
                flags = .maskShift
            } else if let code = Self.keyCodeMap[lower] {
                keyCode = code
                if ch.isUppercase { flags = .maskShift }
            }

            if let code = keyCode,
               let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true),
               let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false) {
                down.flags = flags
                up.flags = flags
                down.post(tap: .cghidEventTap)
                usleep(UInt32(max(2, delayMs) * 500))
                up.post(tap: .cghidEventTap)
                usleep(UInt32(max(2, delayMs) * 500))
            } else {
                try pasteTextPreservingClipboard(String(ch))
            }
        }
    }

    func pasteTextPreservingClipboard(_ text: String) throws {
        var previousString: String?
        DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            previousString = pb.string(forType: .string)
            pb.clearContents()
            pb.setString(text, forType: .string)
        }
        usleep(40_000)
        try pressCombo("cmd+v")
        usleep(120_000)
        if let prev = previousString {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(prev, forType: .string)
            }
        }
    }
}
