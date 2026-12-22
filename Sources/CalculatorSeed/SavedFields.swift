// SPDX-License-Identifier: Apache-2.0
import Foundation

// Lets saved state carry fields this version doesn't know. An older version loading a newer save would otherwise
// drop them on its next write. `Calculator` and `TapeEntry` keep what they don't recognise and write it back.

/// Any JSON value.
enum JSONValue: Codable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}

struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ name: String) { stringValue = name }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

extension Decoder {
    /// Every field whose name is not in `known`.
    func unknownFields(excluding known: [String]) -> [String: JSONValue] {
        guard let c = try? container(keyedBy: AnyKey.self) else { return [:] }
        var fields: [String: JSONValue] = [:]
        for key in c.allKeys where !known.contains(key.stringValue) {
            fields[key.stringValue] = try? c.decode(JSONValue.self, forKey: key)
        }
        return fields
    }
}

extension KeyedEncodingContainer where K == AnyKey {
    func encodeUnknown(_ fields: [String: JSONValue], excluding known: [String]) throws {
        var c = self
        for (name, value) in fields where !known.contains(name) { try c.encode(value, forKey: AnyKey(name)) }
    }
}
