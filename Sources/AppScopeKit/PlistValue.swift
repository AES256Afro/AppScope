import Foundation

/// A property-list value that's Codable and Sendable (preferences, profile payloads).
public indirect enum PlistValue: Sendable, Equatable, Codable {
    case string(String)
    case integer(Int)
    case real(Double)
    case bool(Bool)
    case date(Date)
    case data(Data)
    case array([PlistValue])
    case dict([String: PlistValue])

    public init?(_ any: Any) {
        switch any {
        case let v as String: self = .string(v)
        case let v as Data: self = .data(v)
        case let v as Date: self = .date(v)
        case let v as NSNumber:
            if CFGetTypeID(v) == CFBooleanGetTypeID() { self = .bool(v.boolValue) }
            else if CFNumberIsFloatType(v) { self = .real(v.doubleValue) }
            else { self = .integer(v.intValue) }
        case let v as [Any]: self = .array(v.compactMap(PlistValue.init))
        case let v as [String: Any]: self = .dict(v.compactMapValues(PlistValue.init))
        default: return nil
        }
    }

    /// Foundation objects for PropertyListSerialization.
    public var object: Any {
        switch self {
        case .string(let v): return v
        case .integer(let v): return v
        case .real(let v): return v
        case .bool(let v): return v
        case .date(let v): return v
        case .data(let v): return v
        case .array(let v): return v.map(\.object)
        case .dict(let v): return v.mapValues(\.object)
        }
    }

    public var typeName: String {
        switch self {
        case .string: return "string"
        case .integer: return "integer"
        case .real: return "real"
        case .bool: return "boolean"
        case .date: return "date"
        case .data: return "data"
        case .array: return "array"
        case .dict: return "dictionary"
        }
    }

    /// One line for lists: `true`, `"dark"`, `3 items`, `<412 bytes>`.
    public var summary: String {
        switch self {
        case .string(let v): return "\"" + (v.count > 60 ? String(v.prefix(57)) + "…" : v) + "\""
        case .integer(let v): return String(v)
        case .real(let v): return String(v)
        case .bool(let v): return v ? "true" : "false"
        case .date(let v): return ISO8601DateFormatter().string(from: v)
        case .data(let v): return "<\(v.count) bytes>"
        case .array(let v): return "\(v.count) item\(v.count == 1 ? "" : "s")"
        case .dict(let v): return "\(v.count) key\(v.count == 1 ? "" : "s")"
        }
    }

    public static func xml(_ object: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
    }

    public static func read(file: String) -> [String: PlistValue]? {
        guard let data = FileManager.default.contents(atPath: file),
              let obj = try? PropertyListSerialization.propertyList(from: data, format: nil),
              case .dict(let d)? = PlistValue(obj) else { return nil }
        return d
    }

    // Codable as the plain value, so JSON reports read naturally.
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .integer(v) }
        else if let v = try? c.decode(Double.self) { self = .real(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([PlistValue].self) { self = .array(v) }
        else { self = .dict(try c.decode([String: PlistValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .integer(let v): try c.encode(v)
        case .real(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .date(let v): try c.encode(ISO8601DateFormatter().string(from: v))
        case .data(let v): try c.encode(v.base64EncodedString())
        case .array(let v): try c.encode(v)
        case .dict(let v): try c.encode(v)
        }
    }
}
