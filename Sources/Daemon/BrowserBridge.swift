import Foundation
import AppKit

struct ChromeTabInfo {
    let windowIndex: Int
    let tabIndex: Int
    let active: Bool
    let title: String
    let url: String
    let targetId: String?
    let wsUrl: String?

    var json: JSONValue {
        .object([
            "window": .int(windowIndex),
            "tab": .int(tabIndex),
            "active": .bool(active),
            "title": .string(title),
            "url": .string(url),
            "targetId": targetId.map { .string($0) } ?? .null
        ])
    }
}

final class BrowserBridge {
    private let cdpTimeout: TimeInterval = 8.0

    // MARK: - AppleScript helpers

    private func runAppleScript(_ script: String, timeout: TimeInterval = 5.0) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let doneSema = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            doneSema.signal()
        }

        try proc.run()

        if doneSema.wait(timeout: .now() + timeout) == .timedOut {
            proc.terminate()
            usleep(100_000)
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
            throw NSError(domain: "AppleScript", code: 408, userInfo: [
                NSLocalizedDescriptionKey: "AppleScript timed out after \(Int(timeout))s (likely waiting on a macOS Automation prompt for Google Chrome or a locked screen at loginwindow). Unlock the GUI session and allow System Settings -> Privacy & Security -> Automation -> ComputerUse -> Google Chrome."
            ])
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let outStr = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if proc.terminationStatus != 0 {
            throw NSError(domain: "AppleScript", code: Int(proc.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: errStr.isEmpty ? "osascript exited \(proc.terminationStatus)" : errStr
            ])
        }
        return outStr
    }

    private func escapeAS(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
         .replacingOccurrences(of: "\n", with: "\\n")
         .replacingOccurrences(of: "\r", with: "")
    }

    // MARK: - Endpoint detection

    private var candidateCDPPorts: [Int] {
        var ports: [Int] = []
        if let envPort = CUConstants.defaultCDPPort {
            ports.append(envPort)
        }
        for p in [9222, 9223] where !ports.contains(p) {
            ports.append(p)
        }
        return ports
    }

    func cdpStatus() -> [String: JSONValue] {
        var info: [String: JSONValue] = [:]
        var httpPorts: [JSONValue] = []
        for p in candidateCDPPorts {
            if let ver = fetchHTTPJSON("http://127.0.0.1:\(p)/json/version") {
                httpPorts.append(.int(p))
                if let browser = ver["Browser"] as? String {
                    info["cdpBrowser"] = .string(browser)
                }
            }
        }
        info["httpPorts"] = .array(httpPorts)

        // Check main Chrome DevToolsActivePort
        let activePortPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Google/Chrome/DevToolsActivePort")
        if let raw = try? String(contentsOfFile: activePortPath, encoding: .utf8) {
            let lines = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if lines.count >= 2, let port = Int(lines[0]) {
                info["devToolsActivePort"] = .int(port)
            }
        }
        return info
    }

    private func fetchHTTPJSON(_ urlStr: String) -> [String: Any]? {
        guard let url = URL(string: urlStr) else { return nil }
        let sema = DispatchSemaphore(value: 0)
        var result: [String: Any]?
        var req = URLRequest(url: url, timeoutInterval: 1.5)
        req.httpMethod = "GET"
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let data = data,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                result = obj
            }
            sema.signal()
        }.resume()
        _ = sema.wait(timeout: .now() + 2.0)
        return result
    }

    private func fetchHTTPJSONArray(_ urlStr: String) -> [[String: Any]]? {
        guard let url = URL(string: urlStr) else { return nil }
        let sema = DispatchSemaphore(value: 0)
        var result: [[String: Any]]?
        var req = URLRequest(url: url, timeoutInterval: 1.5)
        req.httpMethod = "GET"
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let data = data,
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                result = arr
            }
            sema.signal()
        }.resume()
        _ = sema.wait(timeout: .now() + 2.0)
        return result
    }

    // MARK: - Tabs, Open, Switch

    func listTabs(port: Int? = nil) throws -> [ChromeTabInfo] {
        if let p = port, let arr = fetchHTTPJSONArray("http://127.0.0.1:\(p)/json/list") {
            return parseCDPTabs(arr)
        }

        // 1. Check listening HTTP CDP endpoints first if AppleScript might block, or try AppleScript with strict timeout
        var lastError: Error?
        let script = """
        set sep to character id 9
        tell application "Google Chrome"
          set out to ""
          set wi to 1
          repeat with w in windows
            set activeIdx to active tab index of w
            set ti to 1
            repeat with t in tabs of w
              set isAct to "0"
              if ti is equal to activeIdx then set isAct to "1"
              set tTitle to title of t
              set tURL to URL of t
              set out to out & wi & sep & ti & sep & isAct & sep & tTitle & sep & tURL & linefeed
              set ti to ti + 1
            end repeat
            set wi to wi + 1
          end repeat
          return out
        end tell
        """
        do {
            let raw = try runAppleScript(script, timeout: 5.0)
            var tabs: [ChromeTabInfo] = []
            for line in raw.components(separatedBy: .newlines) where !line.isEmpty {
                let parts = line.components(separatedBy: "\t")
                if parts.count >= 5 {
                    tabs.append(ChromeTabInfo(
                        windowIndex: Int(parts[0]) ?? 1,
                        tabIndex: Int(parts[1]) ?? 1,
                        active: parts[2] == "1",
                        title: parts[3],
                        url: parts[4],
                        targetId: nil,
                        wsUrl: nil
                    ))
                }
            }
            return tabs
        } catch {
            lastError = error
        }

        // Fallback to any listening HTTP CDP endpoint
        for p in candidateCDPPorts {
            if let arr = fetchHTTPJSONArray("http://127.0.0.1:\(p)/json/list") {
                return parseCDPTabs(arr)
            }
        }
        throw lastError ?? NSError(domain: "CU", code: 404, userInfo: [NSLocalizedDescriptionKey: "Could not read tabs from Google Chrome"])
    }

    private func parseCDPTabs(_ arr: [[String: Any]]) -> [ChromeTabInfo] {
        var tabs: [ChromeTabInfo] = []
        var idx = 1
        for item in arr {
            guard (item["type"] as? String) == "page" else { continue }
            tabs.append(ChromeTabInfo(
                windowIndex: 1,
                tabIndex: idx,
                active: idx == 1,
                title: item["title"] as? String ?? "",
                url: item["url"] as? String ?? "",
                targetId: item["id"] as? String,
                wsUrl: item["webSocketDebuggerUrl"] as? String
            ))
            idx += 1
        }
        return tabs
    }

    func openURL(_ urlStr: String, newTab: Bool = true, focus: Bool = true) throws -> String {
        let escaped = escapeAS(urlStr)
        let activateLine = focus ? "activate" : ""
        let script: String
        if newTab {
            script = """
            tell application "Google Chrome"
              if (count of windows) is 0 then make new window
              tell front window to make new tab with properties {URL:"\(escaped)"}
              \(activateLine)
            end tell
            """
        } else {
            script = """
            tell application "Google Chrome"
              if (count of windows) is 0 then make new window
              set URL of active tab of front window to "\(escaped)"
              \(activateLine)
            end tell
            """
        }
        _ = try runAppleScript(script)
        return urlStr
    }

    func switchTab(match: String, focus: Bool = true) throws -> ChromeTabInfo {
        let tabs = try listTabs()
        let chosen: ChromeTabInfo?
        if match.contains(":") {
            let parts = match.split(separator: ":")
            if parts.count == 2, let wi = Int(parts[0]), let ti = Int(parts[1]) {
                chosen = tabs.first { $0.windowIndex == wi && $0.tabIndex == ti }
            } else {
                chosen = nil
            }
        } else if let idx = Int(match) {
            chosen = tabs.first { $0.windowIndex == 1 && $0.tabIndex == idx } ?? (idx > 0 && idx <= tabs.count ? tabs[idx - 1] : nil)
        } else {
            let q = match.lowercased()
            chosen = tabs.first { $0.title.lowercased().contains(q) || $0.url.lowercased().contains(q) }
        }

        guard let tab = chosen else {
            throw NSError(domain: "CU", code: 404, userInfo: [NSLocalizedDescriptionKey: "No Chrome tab matched '\(match)'"])
        }

        let activateLine = focus ? "activate" : ""
        let script = """
        tell application "Google Chrome"
          set index of window \(tab.windowIndex) to 1
          set active tab index of window 1 to \(tab.tabIndex)
          \(activateLine)
        end tell
        """
        _ = try runAppleScript(script)
        return tab
    }

    // MARK: - JavaScript Evaluation (Explicit Port -> Local HTTP CDP -> AppleScript JS (timed) -> DevToolsActivePort)

    func evaluateJS(_ js: String, tabMatch: String? = nil, port: Int? = nil) throws -> String {
        // 1. If explicit port specified, go straight to CDP on that port
        if let p = port {
            return try evalViaHTTPCDP(port: p, js: js, tabMatch: tabMatch)
        }

        // 2. Try local HTTP CDP endpoints first (CU_CDP_PORT, 9222, 9223) — zero Automation prompts and never hangs
        for p in candidateCDPPorts {
            if fetchHTTPJSON("http://127.0.0.1:\(p)/json/version") != nil {
                return try evalViaHTTPCDP(port: p, js: js, tabMatch: tabMatch)
            }
        }

        // 3. Try AppleScript JS on main Chrome (with 5s timeout so missing Automation consent fails fast)
        var asError: String? = nil
        do {
            return try evalViaAppleScript(js: js, tabMatch: tabMatch)
        } catch {
            asError = error.localizedDescription
        }

        // 4. Try main Chrome's DevToolsActivePort (browser-level WebSocket)
        if let wsResult = try? evalViaBrowserDevToolsActivePort(js: js, tabMatch: tabMatch) {
            return wsResult
        }

        let detail = asError.map { "\nDetails: \($0)" } ?? ""
        throw NSError(domain: "CU", code: 403, userInfo: [
            NSLocalizedDescriptionKey: """
            Chrome JavaScript execution is currently unavailable. Enable ONE of:
            1) Grant Automation permission (System Settings -> Privacy & Security -> Automation -> ComputerUse -> Google Chrome) AND in Chrome's menu bar enable: View -> Developer -> Allow JavaScript from Apple Events
            2) Or launch Chrome with --remote-debugging-port=9222 (or set CU_CDP_PORT / pass --port <port>)\(detail)
            """
        ])
    }

    private func evalViaAppleScript(js: String, tabMatch: String?) throws -> String {
        let escapedJS = escapeAS(js)
        var targetExpr = "active tab of front window"
        if let m = tabMatch, !m.isEmpty {
            let tab = try switchTab(match: m, focus: false)
            targetExpr = "tab \(tab.tabIndex) of window \(tab.windowIndex)"
        }
        let script = """
        tell application "Google Chrome"
          execute \(targetExpr) javascript "\(escapedJS)"
        end tell
        """
        return try runAppleScript(script)
    }

    private func evalViaHTTPCDP(port: Int, js: String, tabMatch: String?) throws -> String {
        guard let list = fetchHTTPJSONArray("http://127.0.0.1:\(port)/json/list") else {
            throw NSError(domain: "CDP", code: 503, userInfo: [NSLocalizedDescriptionKey: "CDP port \(port) unavailable"])
        }
        let pages = list.filter { ($0["type"] as? String) == "page" && ($0["webSocketDebuggerUrl"] as? String) != nil }
        guard !pages.isEmpty else {
            throw NSError(domain: "CDP", code: 404, userInfo: [NSLocalizedDescriptionKey: "No open page tabs on CDP port \(port)"])
        }
        let target: [String: Any]
        if let m = tabMatch, !m.isEmpty {
            let q = m.lowercased()
            target = pages.first {
                (($0["title"] as? String)?.lowercased().contains(q) ?? false) ||
                (($0["url"] as? String)?.lowercased().contains(q) ?? false)
            } ?? pages[0]
        } else {
            target = pages[0]
        }
        guard let wsStr = target["webSocketDebuggerUrl"] as? String, let wsURL = URL(string: wsStr) else {
            throw NSError(domain: "CDP", code: 500, userInfo: [NSLocalizedDescriptionKey: "Missing webSocketDebuggerUrl"])
        }

        return try runCDPWebSocket(url: wsURL) { send in
            let resp = try send("Runtime.evaluate", [
                "expression": js,
                "returnByValue": true,
                "awaitPromise": true
            ], nil)
            return Self.extractCDPResult(resp)
        }
    }

    private func evalViaBrowserDevToolsActivePort(js: String, tabMatch: String?) throws -> String {
        let activePortPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Google/Chrome/DevToolsActivePort")
        let raw = try String(contentsOfFile: activePortPath, encoding: .utf8)
        let lines = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count >= 2, let wsURL = URL(string: "ws://127.0.0.1:\(lines[0])\(lines[1])") else {
            throw NSError(domain: "CDP", code: 404, userInfo: [NSLocalizedDescriptionKey: "Invalid DevToolsActivePort"])
        }

        return try runCDPWebSocket(url: wsURL) { send in
            let targetsResp = try send("Target.getTargets", [:], nil)
            guard let result = targetsResp["result"] as? [String: Any],
                  let infos = result["targetInfos"] as? [[String: Any]] else {
                throw NSError(domain: "CDP", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to list CDP targets"])
            }
            let pages = infos.filter { ($0["type"] as? String) == "page" }
            guard !pages.isEmpty else {
                throw NSError(domain: "CDP", code: 404, userInfo: [NSLocalizedDescriptionKey: "No page targets found"])
            }
            let target: [String: Any]
            if let m = tabMatch, !m.isEmpty {
                let q = m.lowercased()
                target = pages.first {
                    (($0["title"] as? String)?.lowercased().contains(q) ?? false) ||
                    (($0["url"] as? String)?.lowercased().contains(q) ?? false)
                } ?? pages[0]
            } else {
                target = pages[0]
            }
            guard let targetId = target["targetId"] as? String else {
                throw NSError(domain: "CDP", code: 500, userInfo: [NSLocalizedDescriptionKey: "Missing targetId"])
            }
            let attachResp = try send("Target.attachToTarget", ["targetId": targetId, "flatten": true], nil)
            guard let attachRes = attachResp["result"] as? [String: Any],
                  let sessionId = attachRes["sessionId"] as? String else {
                throw NSError(domain: "CDP", code: 500, userInfo: [NSLocalizedDescriptionKey: "Failed to attach to tab"])
            }
            let evalResp = try send("Runtime.evaluate", [
                "expression": js,
                "returnByValue": true,
                "awaitPromise": true
            ], sessionId)
            return Self.extractCDPResult(evalResp)
        }
    }

    private func runCDPWebSocket(
        url: URL,
        block: (@escaping (String, [String: Any], String?) throws -> [String: Any]) throws -> String
    ) throws -> String {
        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: url)
        task.resume()
        defer {
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }

        var nextId = 1
        func send(_ method: String, _ params: [String: Any], _ sessionId: String?) throws -> [String: Any] {
            let reqId = nextId
            nextId += 1
            var payload: [String: Any] = ["id": reqId, "method": method, "params": params]
            if let sid = sessionId { payload["sessionId"] = sid }
            let jsonData = try JSONSerialization.data(withJSONObject: payload)
            let jsonStr = String(data: jsonData, encoding: .utf8)!

            let sendSema = DispatchSemaphore(value: 0)
            var sendErr: Error?
            task.send(.string(jsonStr)) { err in
                sendErr = err
                sendSema.signal()
            }
            if sendSema.wait(timeout: .now() + cdpTimeout) == .timedOut {
                throw NSError(domain: "CDP", code: 408, userInfo: [NSLocalizedDescriptionKey: "CDP send timeout"])
            }
            if let err = sendErr { throw err }

            // Read messages until matching response id arrives
            let deadline = Date().addingTimeInterval(cdpTimeout)
            while Date() < deadline {
                let recvSema = DispatchSemaphore(value: 0)
                var msgText: String?
                var recvErr: Error?
                task.receive { res in
                    switch res {
                    case .success(let msg):
                        switch msg {
                        case .string(let s): msgText = s
                        case .data(let d): msgText = String(data: d, encoding: .utf8)
                        @unknown default: break
                        }
                    case .failure(let err):
                        recvErr = err
                    }
                    recvSema.signal()
                }
                let remaining = max(0.1, deadline.timeIntervalSinceNow)
                if recvSema.wait(timeout: .now() + remaining) == .timedOut {
                    throw NSError(domain: "CDP", code: 408, userInfo: [NSLocalizedDescriptionKey: "CDP receive timeout"])
                }
                if let err = recvErr { throw err }
                guard let text = msgText,
                      let data = text.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let respId = obj["id"] as? Int, respId == reqId {
                    if let errObj = obj["error"] as? [String: Any], let msg = errObj["message"] as? String {
                        throw NSError(domain: "CDP", code: 500, userInfo: [NSLocalizedDescriptionKey: "CDP error: \(msg)"])
                    }
                    return obj
                }
            }
            throw NSError(domain: "CDP", code: 408, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for CDP response"])
        }

        return try block(send)
    }

    private static func extractCDPResult(_ resp: [String: Any]) -> String {
        guard let res = resp["result"] as? [String: Any],
              let inner = res["result"] as? [String: Any] else {
            return ""
        }
        if let val = inner["value"] {
            if let s = val as? String { return s }
            if let data = try? JSONSerialization.data(withJSONObject: val, options: [.fragmentsAllowed]),
               let s = String(data: data, encoding: .utf8) {
                return s
            }
            return "\(val)"
        }
        return inner["description"] as? String ?? ""
    }

    // MARK: - High-level Page Helpers

    func getPageText(tabMatch: String? = nil, maxChars: Int = 15000, port: Int? = nil) throws -> String {
        let js = """
        JSON.stringify({
          title: document.title,
          url: location.href,
          text: (document.body ? document.body.innerText : '').slice(0, \(maxChars))
        })
        """
        return try evaluateJS(js, tabMatch: tabMatch, port: port)
    }

    func getInteractiveDOM(tabMatch: String? = nil, filter: String? = nil, port: Int? = nil) throws -> String {
        let filterJSON: String
        if let f = filter, let d = try? JSONSerialization.data(withJSONObject: f), let s = String(data: d, encoding: .utf8) {
            filterJSON = s
        } else {
            filterJSON = "null"
        }
        let js = """
        (() => {
          const filter = \(filterJSON) ? \(filterJSON).toLowerCase() : null;
          const sel = 'a[href],button,input,textarea,select,[role="button"],[role="link"],[role="tab"],[role="menuitem"],[contenteditable="true"]';
          const nodes = Array.from(document.querySelectorAll(sel));
          const out = [];
          let i = 1;
          for (const el of nodes) {
            const r = el.getBoundingClientRect();
            if (r.width < 4 || r.height < 4) continue;
            if (r.bottom < 0 || r.top > window.innerHeight + 200) continue;
            const style = getComputedStyle(el);
            if (style.visibility === 'hidden' || style.display === 'none') continue;
            const text = (el.innerText || el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.getAttribute('title') || el.value || '').replace(/\\s+/g, ' ').trim().slice(0, 80);
            const tag = el.tagName.toLowerCase();
            if (filter && !(text.toLowerCase().includes(filter) || tag.includes(filter) || (el.id || '').toLowerCase().includes(filter))) continue;
            let css = tag;
            if (el.id) css = '#' + CSS.escape(el.id);
            else if (el.getAttribute('name')) css = tag + '[name="' + el.getAttribute('name').replace(/"/g, '\\\\"') + '"]';
            else if (el.getAttribute('aria-label')) css = tag + '[aria-label="' + el.getAttribute('aria-label').replace(/"/g, '\\\\"') + '"]';
            else if (el.getAttribute('placeholder')) css = tag + '[placeholder="' + el.getAttribute('placeholder').replace(/"/g, '\\\\"') + '"]';
            out.push({ ref: '@b' + i++, tag, text, selector: css, x: Math.round(r.left + r.width/2), y: Math.round(r.top + r.height/2) });
            if (out.length >= 120) break;
          }
          return JSON.stringify({ title: document.title, url: location.href, elements: out });
        })()
        """
        return try evaluateJS(js, tabMatch: tabMatch, port: port)
    }

    func clickDOM(target: String, tabMatch: String? = nil, port: Int? = nil) throws -> String {
        let targetJSON = String(data: try JSONSerialization.data(withJSONObject: target), encoding: .utf8)!
        let js = """
        (() => {
          const q = \(targetJSON);
          let el = null;
          try { el = document.querySelector(q); } catch (e) {}
          if (!el) {
            const ql = q.toLowerCase();
            const candidates = Array.from(document.querySelectorAll('a,button,[role="button"],[role="link"],[role="tab"],input[type="submit"],label'));
            el = candidates.find(e => ((e.innerText || e.getAttribute('aria-label') || e.value || '').trim().toLowerCase()).includes(ql));
          }
          if (!el) return JSON.stringify({ ok: false, error: 'Element not found: ' + q });
          el.scrollIntoView({ block: 'center', inline: 'center' });
          el.focus();
          el.click();
          return JSON.stringify({ ok: true, tag: el.tagName.toLowerCase(), text: (el.innerText || el.getAttribute('aria-label') || '').trim().slice(0, 80) });
        })()
        """
        return try evaluateJS(js, tabMatch: tabMatch, port: port)
    }

    func fillDOM(selector: String, value: String, enter: Bool = false, tabMatch: String? = nil, port: Int? = nil) throws -> String {
        let selJSON = String(data: try JSONSerialization.data(withJSONObject: selector), encoding: .utf8)!
        let valJSON = String(data: try JSONSerialization.data(withJSONObject: value), encoding: .utf8)!
        let js = """
        (() => {
          const sel = \(selJSON);
          const val = \(valJSON);
          let el = null;
          try { el = document.querySelector(sel); } catch (e) {}
          if (!el) {
            const ql = sel.toLowerCase();
            const inputs = Array.from(document.querySelectorAll('input,textarea,[contenteditable="true"]'));
            el = inputs.find(e => ((e.getAttribute('aria-label') || e.getAttribute('placeholder') || e.getAttribute('name') || '').toLowerCase()).includes(ql));
          }
          if (!el) return JSON.stringify({ ok: false, error: 'Input not found: ' + sel });
          el.scrollIntoView({ block: 'center' });
          el.focus();
          if (el.isContentEditable) {
            el.textContent = val;
            el.dispatchEvent(new Event('input', { bubbles: true }));
          } else {
            const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
            if (setter) setter.call(el, val);
            else el.value = val;
            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
          }
          if (\(enter ? "true" : "false")) {
            el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true }));
            el.dispatchEvent(new KeyboardEvent('keyup', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true }));
            if (el.form) el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit();
          }
          return JSON.stringify({ ok: true, tag: el.tagName.toLowerCase(), valueLength: val.length });
        })()
        """
        return try evaluateJS(js, tabMatch: tabMatch, port: port)
    }
}
