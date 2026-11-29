import Foundation

/// archive.org returns the same field as a string, a number or an array depending on the item,
/// so everything is decoded loosely and read through these helpers.
enum JSONValue: Decodable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .null }
    }

    /// All string values, flattening arrays. Numbers are rendered without decimals when whole.
    var strings: [String] {
        switch self {
        case .string(let s): return [s]
        case .number(let n): return [n.rounded() == n ? String(Int64(n)) : String(n)]
        case .bool(let b): return [b ? "true" : "false"]
        case .array(let a): return a.flatMap(\.strings)
        default: return []
        }
    }

    var string: String? { strings.first }

    var int: Int? {
        switch self {
        case .number(let n): return Int(n)
        case .string(let s): return Int(s.trimmingCharacters(in: .whitespaces))
        case .array(let a): return a.first?.int
        default: return nil
        }
    }

    var object: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    var array: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    subscript(key: String) -> JSONValue? { object?[key] }
}
