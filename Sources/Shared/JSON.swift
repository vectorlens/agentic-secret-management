/// Any JSON value, for messages whose shape the protocol leaves open.
public enum JSON: Codable, Hashable {
    case null, bool(Bool), int(Int), number(Double), string(String), array([JSON]), object([String: JSON])

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let one = try? value.decode(Bool.self) { self = .bool(one) }
        else if let one = try? value.decode(Int.self) { self = .int(one) }
        else if let one = try? value.decode(Double.self) { self = .number(one) }
        else if let one = try? value.decode(String.self) { self = .string(one) }
        else if let one = try? value.decode([JSON].self) { self = .array(one) }
        else { self = .object(try value.decode([String: JSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let one): try value.encode(one)
        case .int(let one): try value.encode(one)
        case .number(let one): try value.encode(one)
        case .string(let one): try value.encode(one)
        case .array(let one): try value.encode(one)
        case .object(let one): try value.encode(one)
        }
    }

    public subscript(key: String) -> JSON? { if case .object(let fields) = self { fields[key] } else { nil } }
    public var string: String? { if case .string(let one) = self { one } else { nil } }
    public var int: Int? { if case .int(let one) = self { one } else { nil } }
    public var bool: Bool? { if case .bool(let one) = self { one } else { nil } }
    public var array: [JSON]? { if case .array(let one) = self { one } else { nil } }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(arrayLiteral elements: JSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { $1 }) }
}
