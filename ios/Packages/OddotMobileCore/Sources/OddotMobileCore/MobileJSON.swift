import Foundation

public typealias MobileBody = [String: JSONValue]

/// Codable JSON tree for method-specific RPC bodies. Integer cursors and timestamps
/// never take a round trip through floating point.
public enum JSONValue: Equatable, Sendable, Codable, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByDictionaryLiteral,
    ExpressibleByArrayLiteral, ExpressibleByNilLiteral
{
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case object(MobileBody)
    case array([JSONValue])
    case null

    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, new in new }))
    }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(nilLiteral: ()) { self = .null }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Int.self) {
            self = .int(n)
        } else if let n = try? c.decode(Double.self) {
            self = .double(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode(MobileBody.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .string(let s): try c.encode(s)
        case .bool(let b): try c.encode(b)
        case .int(let n): try c.encode(n)
        case .double(let n): try c.encode(n)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public var string: String? { if case .string(let v) = self { v } else { nil } }
    public var int: Int? { if case .int(let v) = self { v } else { nil } }
    public var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    public var double: Double? {
        switch self {
        case .double(let n): n
        case .int(let n): Double(n)
        default: nil
        }
    }
    public var object: MobileBody? { if case .object(let v) = self { v } else { nil } }
    public var array: [JSONValue]? { if case .array(let v) = self { v } else { nil } }
    public subscript(key: String) -> JSONValue? { object?[key] }

    public static func encode<T: Encodable>(_ value: T) throws -> Self {
        try MobileJSON.decoder().decode(Self.self, from: MobileJSON.encoder().encode(value))
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try MobileJSON.decoder().decode(type, from: MobileJSON.encoder().encode(self))
    }
}

public enum MobileJSON {
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            if let n = try? c.decode(Double.self) {
                return Date(timeIntervalSince1970: abs(n) >= 1e11 ? n / 1000 : n)
            }
            let s = try c.decode(String.self)
            if let d = try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return d }
            return try Date(s, strategy: .iso8601)
        }
        return decoder
    }

    public static func body<T: Encodable>(_ value: T) throws -> MobileBody {
        guard let object = try JSONValue.encode(value).object else { throw MobileProtocolError.invalidFrame }
        return object
    }
}

public struct MobileEnvelope: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case req, res, event, voice, ping, pong }
    public var kind: Kind
    public var id: String
    public var op: String
    public var opId: String?
    public var baseRev: Int?
    public var cursor: Int?
    public var ts: Int64
    public var body: MobileBody

    public init(
        kind: Kind = .req, id: String = UUID().uuidString, op: String, opId: String? = nil,
        baseRev: Int? = nil, cursor: Int? = nil, ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        body: MobileBody = [:]
    ) {
        self.kind = kind
        self.id = id
        self.op = op
        self.opId = opId
        self.baseRev = baseRev
        self.cursor = cursor
        self.ts = ts
        self.body = body
    }

    enum CodingKeys: String, CodingKey {
        case kind, id, op, cursor, ts, body
        case opId = "op_id"
        case baseRev = "base_rev"
    }

    public func response(body: MobileBody, cursor: Int? = nil) -> Self {
        .init(kind: kind == .ping ? .pong : .res, id: id, op: op, opId: opId, cursor: cursor, body: body)
    }
}
