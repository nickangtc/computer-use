import Foundation

public enum CUConstants {
    public static let defaultBundleID = "dev.computer-use.app"

    public static var bundleID: String {
        if let env = ProcessInfo.processInfo.environment["CU_BUNDLE_ID"], !env.isEmpty {
            return env
        }
        return Bundle.main.bundleIdentifier ?? defaultBundleID
    }

    public static var appPath: String {
        if let env = ProcessInfo.processInfo.environment["CU_APP_PATH"], !env.isEmpty {
            return (env as NSString).expandingTildeInPath
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent("Applications/ComputerUse.app")
    }

    public static var socketPath: String {
        if let env = ProcessInfo.processInfo.environment["CU_SOCKET_PATH"], !env.isEmpty {
            return (env as NSString).expandingTildeInPath
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent(".local/run/cu.sock")
    }

    public static var defaultCDPPort: Int? {
        if let env = ProcessInfo.processInfo.environment["CU_CDP_PORT"], let p = Int(env) {
            return p
        }
        return nil
    }

    public static let version = "0.2.1"
}

public struct CURequest: Codable {
    public let id: String
    public let command: String
    public let params: [String: JSONValue]

    public init(id: String = UUID().uuidString, command: String, params: [String: JSONValue] = [:]) {
        self.id = id
        self.command = command
        self.params = params
    }

    public func string(_ key: String) -> String? {
        params[key]?.stringValue
    }

    public func int(_ key: String) -> Int? {
        params[key]?.intValue
    }

    public func double(_ key: String) -> Double? {
        params[key]?.doubleValue
    }

    public func bool(_ key: String, default def: Bool = false) -> Bool {
        params[key]?.boolValue ?? def
    }
}

public struct CUResponse: Codable {
    public let id: String
    public let ok: Bool
    public let text: String?
    public let data: JSONValue?
    public let error: String?

    public static func success(id: String, text: String? = nil, data: JSONValue? = nil) -> CUResponse {
        CUResponse(id: id, ok: true, text: text, data: data, error: nil)
    }

    public static func failure(id: String, error: String) -> CUResponse {
        CUResponse(id: id, ok: false, text: nil, data: nil, error: error)
    }
}

public enum JSONValue: Codable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .bool(let b): try container.encode(b)
        case .object(let o): try container.encode(o)
        case .array(let a): try container.encode(a)
        case .null: try container.encodeNil()
        }
    }

    public var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int(d)
        case .string(let s): return Int(s)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        case .string(let s): return Double(s)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        case .string(let s):
            let l = s.lowercased()
            if l == "true" || l == "1" || l == "yes" { return true }
            if l == "false" || l == "0" || l == "no" { return false }
            return nil
        case .int(let i): return i != 0
        default: return nil
        }
    }
}

public struct RectBox: Codable {
    public let x: Double
    public let y: Double
    public let w: Double
    public let h: Double

    public var centerX: Double { x + w / 2.0 }
    public var centerY: Double { y + h / 2.0 }

    public var json: JSONValue {
        .object([
            "x": .int(Int(x.rounded())),
            "y": .int(Int(y.rounded())),
            "w": .int(Int(w.rounded())),
            "h": .int(Int(h.rounded()))
        ])
    }

    public var compactString: String {
        "\(Int(x.rounded())),\(Int(y.rounded())) \(Int(w.rounded()))x\(Int(h.rounded()))"
    }
}
