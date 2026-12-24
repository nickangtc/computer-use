import Foundation
import Darwin

func printUsage() {
    let usage = """
    cu — Native macOS Computer Use CLI (for AGY, Pi, Claude, Codex, & shell)

    USAGE:
      cu [--json] <command> [args...]

    SYSTEM & SAFETY:
      cu status                                Show daemon, permissions, display & Chrome status
      cu setup [--pane accessibility|screen|automation]
                                               Open macOS System Settings for permissions
      cu pause | resume                        Pause or resume agent control (hotkey: Ctrl+Opt+Cmd+Esc)

    APPS & WINDOWS:
      cu apps                                  List running GUI applications
      cu windows [--app <name>]                List visible windows with IDs and bounds
      cu focus <app> [--window <substr>]       Bring an app/window to the front
      cu open <app|url|path>                   Launch an app or open a URL/file

    SEE & INSPECT:
      cu screenshot [--app <name>] [--window <id>] [--annotate] [--out <path>] [--scale <1|2>]
      cu tree [--app <name>] [--depth <n>] [--interactive] [--filter <text>] [--max <n>]
      cu ocr [--app <name>] [--window <id>] [--find <text>]

    ACT (MOUSE & KEYBOARD):
      cu click <@eN|@tN|x,y> [--right] [--double] [--ax]
      cu click --text <query> [--app <name>] [--right] [--double]
      cu move <@eN|@tN|x,y>
      cu drag <x1,y1|@ref> <x2,y2|@ref>
      cu scroll <up|down|left|right> [--amount <n>] [--at <x,y|@ref>]
      cu type <text> [--paste] [--enter] [--delay <ms>]
      cu fill <@eN|@tN|x,y> <text> [--no-clear] [--enter] [--paste]
      cu key <combo>                           e.g. return, tab, escape, cmd+l, cmd+c, cmd+shift+p

    CLIPBOARD:
      cu clip get                              Read clipboard text
      cu clip set <text>                       Write text to clipboard (or --stdin)

    CHROME BROWSER:
      cu browser tabs [--port <port>]          List open Chrome windows & tabs
      cu browser open <url> [--same-tab] [--no-focus]
      cu browser switch <win:tab|idx|substr> [--no-focus]
      cu browser text [--tab <match>] [--max <chars>] [--port <port>]
      cu browser dom [--tab <match>] [--filter <text>] [--port <port>]
      cu browser click <selector-or-text> [--tab <match>] [--port <port>]
      cu browser fill <selector-or-label> <value> [--enter] [--tab <match>] [--port <port>]
      cu browser eval <js> [--tab <match>] [--port <port>]

    WAIT:
      cu wait <seconds>
      cu wait-for --text <query> [--app <name>] [--timeout <sec>]
    """
    print(usage)
}

func connectSocket(_ path: String) -> Int32? {
    signal(SIGPIPE, SIG_IGN)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = path.utf8CString
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard bytes.count <= maxLen else { close(fd); return nil }
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
            for i in 0..<bytes.count { dst[i] = bytes[i] }
        }
    }
    let res = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if res != 0 {
        close(fd)
        return nil
    }
    return fd
}

func ensureDaemonAndConnect() throws -> Int32 {
    if let fd = connectSocket(CUConstants.socketPath) {
        return fd
    }
    // Launch ~/Applications/ComputerUse.app in background
    if FileManager.default.fileExists(atPath: CUConstants.appPath) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-g", CUConstants.appPath]
        try? proc.run()
        proc.waitUntilExit()
        for _ in 0..<40 {
            usleep(100_000)
            if let fd = connectSocket(CUConstants.socketPath) {
                return fd
            }
        }
    }
    throw NSError(domain: "CU", code: 503, userInfo: [
        NSLocalizedDescriptionKey: "Could not connect to ComputerUse daemon at \(CUConstants.socketPath). Launch \(CUConstants.appPath) and try again."
    ])
}

func sendRequest(_ req: CURequest) throws -> CUResponse {
    let fd = try ensureDaemonAndConnect()
    defer { close(fd) }

    var encoded = try JSONEncoder().encode(req)
    encoded.append(0x0A)
    encoded.withUnsafeBytes { rawBuf in
        guard let base = rawBuf.baseAddress else { return }
        var written = 0
        while written < encoded.count {
            let w = write(fd, base.advanced(by: written), encoded.count - written)
            if w <= 0 { break }
            written += w
        }
    }

    var respData = Data()
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(fd, &buf, buf.count)
        if n <= 0 { break }
        respData.append(contentsOf: buf[0..<n])
        if let nl = respData.firstIndex(of: 0x0A) {
            respData = respData.subdata(in: 0..<nl)
            break
        }
    }
    return try JSONDecoder().decode(CUResponse.self, from: respData)
}

func parseArgs(_ rawArgs: [String]) -> (jsonOutput: Bool, command: String, params: [String: JSONValue])? {
    var args = rawArgs
    var jsonOut = false
    if let idx = args.firstIndex(of: "--json") {
        jsonOut = true
        args.remove(at: idx)
    }
    guard !args.isEmpty else { return nil }
    let first = args[0]
    if first == "-h" || first == "--help" || first == "help" { return nil }

    var command = first
    var rest = Array(args.dropFirst())
    if (first == "browser" || first == "clip") && !rest.isEmpty && !rest[0].hasPrefix("-") {
        command = "\(first).\(rest[0])"
        rest.removeFirst()
    }

    var params: [String: JSONValue] = [:]
    var positionals: [String] = []

    let booleanFlags: Set<String> = [
        "--interactive", "--annotate", "--right", "--double", "--ax",
        "--paste", "--keystrokes", "--enter", "--clear", "--no-clear", "--stdin",
        "--new-tab", "--same-tab", "--focus", "--no-focus"
    ]

    var i = 0
    while i < rest.count {
        let a = rest[i]
        if a.hasPrefix("--") {
            if booleanFlags.contains(a) {
                switch a {
                case "--no-clear": params["clear"] = .bool(false)
                case "--same-tab": params["newTab"] = .bool(false)
                case "--new-tab": params["newTab"] = .bool(true)
                case "--no-focus": params["focus"] = .bool(false)
                default:
                    let key = String(a.dropFirst(2))
                    params[key] = .bool(true)
                }
                i += 1
            } else if i + 1 < rest.count {
                let key = String(a.dropFirst(2))
                params[key] = .string(rest[i + 1])
                i += 2
            } else {
                let key = String(a.dropFirst(2))
                params[key] = .bool(true)
                i += 1
            }
        } else {
            positionals.append(a)
            i += 1
        }
    }

    // Map positional args per command
    switch command {
    case "focus":
        if !positionals.isEmpty { params["app"] = .string(positionals[0]) }
    case "open":
        if !positionals.isEmpty { params["target"] = .string(positionals[0]) }
    case "click", "move":
        if !positionals.isEmpty { params["target"] = .string(positionals[0]) }
    case "drag":
        if positionals.count >= 2 {
            params["from"] = .string(positionals[0])
            params["to"] = .string(positionals[1])
        }
    case "scroll":
        if !positionals.isEmpty { params["direction"] = .string(positionals[0]) }
        if positionals.count >= 2 { params["amount"] = .string(positionals[1]) }
    case "type":
        if !positionals.isEmpty { params["text"] = .string(positionals.joined(separator: " ")) }
    case "fill":
        if positionals.count >= 2 {
            params["target"] = .string(positionals[0])
            params["text"] = .string(positionals.dropFirst().joined(separator: " "))
        }
    case "key":
        if !positionals.isEmpty { params["combo"] = .string(positionals[0]) }
    case "clip.set":
        if params["stdin"]?.boolValue == true {
            let stdinData = FileHandle.standardInput.readDataToEndOfFile()
            params["text"] = .string(String(data: stdinData, encoding: .utf8) ?? "")
        } else if !positionals.isEmpty {
            params["text"] = .string(positionals.joined(separator: " "))
        }
    case "wait":
        if !positionals.isEmpty { params["seconds"] = .string(positionals[0]) }
    case "wait-for":
        if params["text"] == nil && !positionals.isEmpty {
            params["text"] = .string(positionals.joined(separator: " "))
        }
    case "browser.open":
        if !positionals.isEmpty { params["url"] = .string(positionals[0]) }
    case "browser.switch", "browser.click":
        if !positionals.isEmpty { params["target"] = .string(positionals.joined(separator: " ")) }
    case "browser.fill":
        if positionals.count >= 2 {
            params["target"] = .string(positionals[0])
            params["text"] = .string(positionals.dropFirst().joined(separator: " "))
        }
    case "browser.eval":
        if !positionals.isEmpty { params["js"] = .string(positionals.joined(separator: " ")) }
    default:
        if !positionals.isEmpty && params["target"] == nil {
            params["target"] = .string(positionals[0])
        }
    }

    return (jsonOut, command, params)
}

let rawArgs = Array(CommandLine.arguments.dropFirst())
guard let parsed = parseArgs(rawArgs) else {
    printUsage()
    exit(rawArgs.isEmpty ? 1 : 0)
}

do {
    let req = CURequest(command: parsed.command, params: parsed.params)
    let resp = try sendRequest(req)
    if parsed.jsonOutput {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(resp), let s = String(data: data, encoding: .utf8) {
            print(s)
        }
    } else if resp.ok {
        if let text = resp.text, !text.isEmpty {
            print(text)
        }
    } else {
        fputs("Error: \(resp.error ?? "Unknown error")\n", stderr)
        exit(1)
    }
    exit(resp.ok ? 0 : 1)
} catch {
    if parsed.jsonOutput {
        let errResp = CUResponse.failure(id: "cli", error: error.localizedDescription)
        if let data = try? JSONEncoder().encode(errResp), let s = String(data: data, encoding: .utf8) {
            print(s)
        }
    } else {
        fputs("Error: \(error.localizedDescription)\n", stderr)
    }
    exit(1)
}
