import Foundation

/// Loosely typed JSON for undocumented endpoints, so a renamed or odd field degrades to nil (or `.null`) instead of
/// failing the whole decode.
public enum JSONValue: Codable, Hashable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        // Strings first: they are the most common, and every wrong guess costs a thrown error.
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { self = .null }   // e.g. 1e400, which no Double holds
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }

    public static func parse(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public subscript(index: Int) -> JSONValue? {
        if case .array(let a) = self, a.indices.contains(index) { return a[index] }
        return nil
    }

    /// All string values, flattening arrays (archive.org returns a field as a string, a number or a list).
    public var strings: [String] {
        switch self {
        case .array(let a): return a.flatMap(\.strings)
        case .bool(let b): return [b ? "true" : "false"]
        default: return string.map { [$0] } ?? []
        }
    }

    /// A single string or number. Nil for a list: use `strings.first` when a field can be either.
    public var string: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() ? (Int64(exactly: n).map(String.init) ?? String(n)) : String(n)
        default: return nil
        }
    }
    public var double: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s)
        default: return nil
        }
    }
    /// Truncates. Trims text and takes the first item of a list. Nil for a number too large for Int (`Int(1e300)`
    /// would crash).
    public var int: Int? {
        switch self {
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespaces)
            return Int(t) ?? JSONValue.whole(Double(t))
        case .array(let a): return a.first?.int
        default: return JSONValue.whole(double)
        }
    }
    private static func whole(_ n: Double?) -> Int? { n.flatMap { Int(exactly: $0.rounded(.towardZero)) } }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    public var isNull: Bool { self == .null }
}
