import Foundation

/// 任意 JSON 值，用来承接未知字段（前向兼容：读进来不认识，也要原样写回去）。
public enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case decimal(Decimal)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            if let exact = try? container.decode(Decimal.self),
               let rounded = Decimal(string: String(value), locale: Self.posixLocale),
               exact != rounded {
                self = .decimal(exact)
            } else {
                self = .number(value)
            }
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .decimal(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// Single-pass UTF-8 RFC 8259 parser avoiding `JSONDecoder` error-throwing cascades and per-number `Locale` allocations.
    public static func parse(_ data: Data) throws -> JSONValue {
        try data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            var parser = FastJSONParser(bytes: bytes)
            let value = try parser.parseValue()
            parser.skipWhitespace()
            guard parser.index == bytes.count else {
                throw FastJSONError.trailingCharacters
            }
            return value
        }
    }
}

public extension JSONValue {
    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var doubleValue: Double? {
        switch self {
        case .number(let value): value
        case .decimal(let value): NSDecimalNumber(decimal: value).doubleValue
        default: nil
        }
    }

    var integerValue: Int? {
        switch self {
        case .number(let value): Int(exactly: value)
        case .decimal(let value): Int(value.description)
        default: nil
        }
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }
}

private enum FastJSONError: Error, CustomStringConvertible {
    case unexpectedEOF
    case unexpectedByte(UInt8)
    case invalidString
    case invalidNumber
    case trailingCharacters
    case maxDepthExceeded

    var description: String {
        switch self {
        case .unexpectedEOF: "Unexpected end of JSON"
        case .unexpectedByte(let b): "Unexpected byte \(b) in JSON"
        case .invalidString: "Invalid JSON string"
        case .invalidNumber: "Invalid JSON number"
        case .trailingCharacters: "Trailing characters after JSON value"
        case .maxDepthExceeded: "JSON nesting depth exceeded"
        }
    }
}

private struct FastJSONParser {
    let bytes: UnsafeBufferPointer<UInt8>
    var index: Int = 0
    var depth: Int = 0

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let powersOf10: [Double] = [
        1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15
    ]

    mutating func skipWhitespace() {
        let count = bytes.count
        while index < count {
            let b = bytes[index]
            if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 {
                index &+= 1
            } else {
                break
            }
        }
    }

    mutating func parseValue() throws -> JSONValue {
        skipWhitespace()
        guard index < bytes.count else { throw FastJSONError.unexpectedEOF }
        switch bytes[index] {
        case 0x7B: return try parseObject() // {
        case 0x5B: return try parseArray()  // [
        case 0x22: return .string(try parseString()) // "
        case 0x74: return try parseTrue()   // t
        case 0x66: return try parseFalse()  // f
        case 0x6E: return try parseNull()   // n
        case 0x2D, 0x30...0x39: return try parseNumber()
        default: throw FastJSONError.unexpectedByte(bytes[index])
        }
    }

    private mutating func parseTrue() throws -> JSONValue {
        guard index &+ 4 <= bytes.count,
              bytes[index] == 0x74, bytes[index &+ 1] == 0x72,
              bytes[index &+ 2] == 0x75, bytes[index &+ 3] == 0x65 else {
            throw FastJSONError.unexpectedByte(bytes[index])
        }
        index &+= 4
        return .bool(true)
    }

    private mutating func parseFalse() throws -> JSONValue {
        guard index &+ 5 <= bytes.count,
              bytes[index] == 0x66, bytes[index &+ 1] == 0x61,
              bytes[index &+ 2] == 0x6C, bytes[index &+ 3] == 0x73,
              bytes[index &+ 4] == 0x65 else {
            throw FastJSONError.unexpectedByte(bytes[index])
        }
        index &+= 5
        return .bool(false)
    }

    private mutating func parseNull() throws -> JSONValue {
        guard index &+ 4 <= bytes.count,
              bytes[index] == 0x6E, bytes[index &+ 1] == 0x75,
              bytes[index &+ 2] == 0x6C, bytes[index &+ 3] == 0x6C else {
            throw FastJSONError.unexpectedByte(bytes[index])
        }
        index &+= 4
        return .null
    }

    private mutating func parseArray() throws -> JSONValue {
        depth &+= 1
        if depth > 512 { throw FastJSONError.maxDepthExceeded }
        defer { depth &-= 1 }

        index &+= 1 // skip '['
        skipWhitespace()
        guard index < bytes.count else { throw FastJSONError.unexpectedEOF }
        if bytes[index] == 0x5D { // ]
            index &+= 1
            return .array([])
        }
        var items: [JSONValue] = []
        items.reserveCapacity(8)
        while true {
            items.append(try parseValue())
            skipWhitespace()
            guard index < bytes.count else { throw FastJSONError.unexpectedEOF }
            let b = bytes[index]
            if b == 0x2C { // ,
                index &+= 1
            } else if b == 0x5D { // ]
                index &+= 1
                return .array(items)
            } else {
                throw FastJSONError.unexpectedByte(b)
            }
        }
    }

    private mutating func parseObject() throws -> JSONValue {
        depth &+= 1
        if depth > 512 { throw FastJSONError.maxDepthExceeded }
        defer { depth &-= 1 }

        index &+= 1 // skip '{'
        skipWhitespace()
        guard index < bytes.count else { throw FastJSONError.unexpectedEOF }
        if bytes[index] == 0x7D { // }
            index &+= 1
            return .object([:])
        }
        var dict: [String: JSONValue] = [:]
        dict.reserveCapacity(8)
        while true {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 0x22 else {
                throw index < bytes.count ? FastJSONError.unexpectedByte(bytes[index]) : FastJSONError.unexpectedEOF
            }
            let key = try parseString()
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 0x3A else { // :
                throw index < bytes.count ? FastJSONError.unexpectedByte(bytes[index]) : FastJSONError.unexpectedEOF
            }
            index &+= 1
            dict[key] = try parseValue()
            skipWhitespace()
            guard index < bytes.count else { throw FastJSONError.unexpectedEOF }
            let b = bytes[index]
            if b == 0x2C { // ,
                index &+= 1
            } else if b == 0x7D { // }
                index &+= 1
                return .object(dict)
            } else {
                throw FastJSONError.unexpectedByte(b)
            }
        }
    }

    private mutating func parseString() throws -> String {
        index &+= 1 // skip opening '"'
        let start = index
        let count = bytes.count
        while index < count {
            let b = bytes[index]
            if b == 0x22 { // closing '"' without escapes
                let slice = UnsafeBufferPointer(rebasing: bytes[start..<index])
                index &+= 1
                return String(decoding: slice, as: UTF8.self)
            }
            if b == 0x5C { // backslash
                return try parseEscapedString(from: start)
            }
            if b < 0x20 { throw FastJSONError.invalidString }
            index &+= 1
        }
        throw FastJSONError.unexpectedEOF
    }

    private mutating func parseEscapedString(from start: Int) throws -> String {
        var out: [UInt8] = []
        out.reserveCapacity(max(16, (index - start) + 16))
        if index > start {
            out.append(contentsOf: bytes[start..<index])
        }
        let count = bytes.count
        while index < count {
            let b = bytes[index]
            if b == 0x22 {
                index &+= 1
                return String(decoding: out, as: UTF8.self)
            }
            if b == 0x5C {
                index &+= 1
                guard index < count else { throw FastJSONError.unexpectedEOF }
                let esc = bytes[index]
                index &+= 1
                switch esc {
                case 0x22: out.append(0x22) // "
                case 0x5C: out.append(0x5C) // \
                case 0x2F: out.append(0x2F) // /
                case 0x62: out.append(0x08) // \b
                case 0x66: out.append(0x0C) // \f
                case 0x6E: out.append(0x0A) // \n
                case 0x72: out.append(0x0D) // \r
                case 0x74: out.append(0x09) // \t
                case 0x75: // \uXXXX
                    let codeUnit = try parseHex4()
                    let scalarValue: UInt32
                    if (0xD800...0xDBFF).contains(codeUnit) {
                        guard index &+ 2 <= count, bytes[index] == 0x5C, bytes[index &+ 1] == 0x75 else {
                            throw FastJSONError.invalidString
                        }
                        index &+= 2
                        let low = try parseHex4()
                        guard (0xDC00...0xDFFF).contains(low) else { throw FastJSONError.invalidString }
                        scalarValue = 0x10000 + ((UInt32(codeUnit) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                    } else if (0xDC00...0xDFFF).contains(codeUnit) {
                        throw FastJSONError.invalidString
                    } else {
                        scalarValue = UInt32(codeUnit)
                    }
                    guard let scalar = UnicodeScalar(scalarValue) else { throw FastJSONError.invalidString }
                    for byte in String(scalar).utf8 { out.append(byte) }
                default:
                    throw FastJSONError.invalidString
                }
            } else if b < 0x20 {
                throw FastJSONError.invalidString
            } else {
                out.append(b)
                index &+= 1
            }
        }
        throw FastJSONError.unexpectedEOF
    }

    private mutating func parseHex4() throws -> UInt16 {
        guard index &+ 4 <= bytes.count else { throw FastJSONError.unexpectedEOF }
        var value: UInt16 = 0
        for _ in 0..<4 {
            let b = bytes[index]
            index &+= 1
            let digit: UInt16
            if b >= 0x30 && b <= 0x39 { digit = UInt16(b - 0x30) }
            else if b >= 0x41 && b <= 0x46 { digit = UInt16(b - 0x37) }
            else if b >= 0x61 && b <= 0x66 { digit = UInt16(b - 0x57) }
            else { throw FastJSONError.invalidString }
            value = (value << 4) | digit
        }
        return value
    }

    private mutating func parseNumber() throws -> JSONValue {
        let start = index
        let count = bytes.count
        var negative = false
        if bytes[index] == 0x2D {
            negative = true
            index &+= 1
            guard index < count else { throw FastJSONError.invalidNumber }
        }
        var significand: Int64 = 0
        var totalDigits = 0
        if bytes[index] == 0x30 {
            index &+= 1
            totalDigits = 1
        } else if bytes[index] >= 0x31 && bytes[index] <= 0x39 {
            while index < count {
                let b = bytes[index]
                if b >= 0x30 && b <= 0x39 {
                    if totalDigits < 15 {
                        significand = significand &* 10 &+ Int64(b &- 0x30)
                    }
                    totalDigits &+= 1
                    index &+= 1
                } else {
                    break
                }
            }
        } else {
            throw FastJSONError.invalidNumber
        }

        var fracDigits = 0
        var hasFraction = false
        if index < count && bytes[index] == 0x2E { // .
            hasFraction = true
            index &+= 1
            let fracStart = index
            while index < count {
                let b = bytes[index]
                if b >= 0x30 && b <= 0x39 {
                    if totalDigits < 15 {
                        significand = significand &* 10 &+ Int64(b &- 0x30)
                    }
                    totalDigits &+= 1
                    fracDigits &+= 1
                    index &+= 1
                } else {
                    break
                }
            }
            if index == fracStart { throw FastJSONError.invalidNumber }
        }

        var hasExponent = false
        if index < count && (bytes[index] == 0x65 || bytes[index] == 0x45) { // e / E
            hasExponent = true
            index &+= 1
            if index < count && (bytes[index] == 0x2B || bytes[index] == 0x2D) {
                index &+= 1
            }
            let expStart = index
            while index < count && bytes[index] >= 0x30 && bytes[index] <= 0x39 {
                index &+= 1
            }
            if index == expStart { throw FastJSONError.invalidNumber }
        }

        // Fast path: <= 15 decimal digits and no exponent always round-trip losslessly in IEEE-754 Double.
        if !hasExponent && totalDigits <= 15 {
            let signed = negative ? -Double(significand) : Double(significand)
            if !hasFraction {
                return .number(signed)
            }
            if fracDigits < Self.powersOf10.count {
                return .number(signed / Self.powersOf10[fracDigits])
            }
        }

        // Slow path: high-precision integer/decimal or scientific notation.
        let slice = UnsafeBufferPointer(rebasing: bytes[start..<index])
        let token = String(decoding: slice, as: UTF8.self)
        guard let doubleValue = Double(token), doubleValue.isFinite else {
            throw FastJSONError.invalidNumber
        }
        if let exact = Decimal(string: token, locale: Self.posixLocale),
           let rounded = Decimal(string: String(doubleValue), locale: Self.posixLocale),
           exact != rounded {
            return .decimal(exact)
        }
        return .number(doubleValue)
    }
}
