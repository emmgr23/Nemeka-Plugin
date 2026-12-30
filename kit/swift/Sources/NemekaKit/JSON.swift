import Foundation

/// Any JSON, read and written.
public nonisolated enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null } else if let v = try? c.decode(Bool.self) { self = .bool(v) } else if let v = try? c.decode(Double.self) { self = .number(v) } else if let v = try? c.decode(String.self) { self = .string(v) } else if let v = try? c.decode([JSONValue].self) { self = .array(v) } else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try v == v.rounded() && abs(v) < 9e15 ? c.encode(Int64(v)) : c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] }; return nil }
    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var boolValue: Bool? { if case .bool(let b) = self { return b }; return stringValue.flatMap { ["true": true, "false": false][$0.lowercased()] } }
    public var doubleValue: Double? { if case .number(let n) = self { return n }; return stringValue.flatMap(Double.init) }
    public var intValue: Int? { doubleValue.flatMap { $0.isFinite && abs($0) < 9e15 ? Int($0) : nil } }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }

    public var text: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null" }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral, ExpressibleByStringInterpolation {
    public nonisolated init(stringLiteral v: String) { self = .string(v) }
    public nonisolated init(booleanLiteral v: Bool) { self = .bool(v) }
    public nonisolated init(integerLiteral v: Int) { self = .number(Double(v)) }
    public nonisolated init(floatLiteral v: Double) { self = .number(v) }
    public nonisolated init(arrayLiteral v: JSONValue...) { self = .array(v) }
    public nonisolated init(dictionaryLiteral v: (String, JSONValue)...) { self = .object(Dictionary(v) { $1 }) }
    public nonisolated init(nilLiteral: ()) { self = .null }
    public nonisolated init(_ v: String?) { self = v.map(JSONValue.string) ?? .null }
    public nonisolated init(_ v: Int?) { self = v.map { .number(Double($0)) } ?? .null }
}
