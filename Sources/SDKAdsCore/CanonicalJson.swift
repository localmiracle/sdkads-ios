import Foundation

/// A value of the flat JSON object the bootstrap document is: strings, integers and booleans only.
enum JsonPrimitive: Equatable {
    case string(String)
    case integer(Int64)
    case bool(Bool)

    var encoded: String {
        switch self {
        case .string(let value): return CanonicalJson.quote(value)
        case .integer(let value): return String(value)
        case .bool(let value): return value ? "true" : "false"
        }
    }
}

struct CanonicalJsonError: Error, Equatable, CustomStringConvertible {
    let description: String
}

/// Canonical JSON matching Python `json.dumps(..., separators=(",", ":"), ensure_ascii=False, sort_keys=True)`,
/// which is how the server signs the bootstrap document.
enum CanonicalJson {
    static func stringify(_ fields: [String: JsonPrimitive]) -> String {
        // Python sorts keys by code point; Swift's String ordering is not that, so compare scalars.
        let keys = fields.keys.sorted { lhs, rhs in
            lhs.unicodeScalars.lexicographicallyPrecedes(rhs.unicodeScalars) { $0.value < $1.value }
        }
        var out = "{"
        for (index, key) in keys.enumerated() {
            if index > 0 { out += "," }
            out += quote(key)
            out += ":"
            out += fields[key]!.encoded
        }
        out += "}"
        return out
    }

    static func payloadBytes(_ fields: [String: JsonPrimitive]) -> Data {
        Data(stringify(fields).utf8)
    }

    static func quote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
        return out
    }

    /// Parses a flat JSON object. Nested values, fractions and repeated keys are refused.
    static func parseObject(_ raw: String) throws -> [String: JsonPrimitive] {
        var parser = Parser(Array(raw.unicodeScalars))
        let object = try parser.parseObject()
        parser.skipWhitespace()
        guard parser.atEnd else { throw CanonicalJsonError(description: "Trailing JSON content") }
        return object
    }
}

private struct Parser {
    private let input: [Unicode.Scalar]
    private var index = 0

    init(_ input: [Unicode.Scalar]) {
        self.input = input
    }

    var atEnd: Bool { index >= input.count }

    mutating func skipWhitespace() {
        while index < input.count, [" ", "\n", "\r", "\t"].contains(input[index]) {
            index += 1
        }
    }

    mutating func parseObject() throws -> [String: JsonPrimitive] {
        skipWhitespace()
        try expect("{")
        var out: [String: JsonPrimitive] = [:]
        skipWhitespace()
        if try peek() == "}" {
            index += 1
            return out
        }
        while true {
            skipWhitespace()
            let key = try parseString()
            skipWhitespace()
            try expect(":")
            skipWhitespace()
            let value = try parsePrimitive()
            // A repeated key would let the signed and the read values differ.
            guard out[key] == nil else { throw fail("Repeated key \(key)") }
            out[key] = value
            skipWhitespace()
            switch try peek() {
            case ",":
                index += 1
            case "}":
                index += 1
                return out
            default:
                throw fail("Expected comma or end of object")
            }
        }
    }

    private mutating func parsePrimitive() throws -> JsonPrimitive {
        let scalar = try peek()
        switch scalar {
        case "\"":
            return .string(try parseString())
        case "t":
            try expectWord("true")
            return .bool(true)
        case "f":
            try expectWord("false")
            return .bool(false)
        case "-", "0"..."9":
            return .integer(try parseInteger())
        default:
            throw fail("Unsupported JSON value")
        }
    }

    private mutating func parseInteger() throws -> Int64 {
        let start = index
        if input[index] == "-" { index += 1 }
        guard index < input.count, ("0"..."9").contains(input[index]) else { throw fail("Invalid number") }
        if input[index] == "0" {
            index += 1
        } else {
            while index < input.count, ("0"..."9").contains(input[index]) { index += 1 }
        }
        if index < input.count, [".", "e", "E"].contains(input[index]) {
            throw fail("Non-integer JSON numbers are not allowed")
        }
        var text = ""
        text.unicodeScalars.append(contentsOf: input[start..<index])
        guard let value = Int64(text) else { throw fail("Number out of range") }
        return value
    }

    private mutating func parseString() throws -> String {
        try expect("\"")
        var out = String.UnicodeScalarView()
        while index < input.count {
            let scalar = input[index]
            index += 1
            switch scalar {
            case "\"":
                return String(out)
            case "\\":
                out.append(try parseEscape())
            default:
                guard scalar.value >= 0x20 else { throw fail("Unescaped control character in string") }
                out.append(scalar)
            }
        }
        throw fail("Unterminated string")
    }

    private mutating func parseEscape() throws -> Unicode.Scalar {
        guard index < input.count else { throw fail("Unterminated escape") }
        let scalar = input[index]
        index += 1
        switch scalar {
        case "\"", "\\", "/": return scalar
        case "b": return "\u{08}"
        case "f": return "\u{0C}"
        case "n": return "\n"
        case "r": return "\r"
        case "t": return "\t"
        case "u":
            let unit = try parseHex4()
            if (0xD800...0xDBFF).contains(unit) {
                // A character outside the BMP comes as a surrogate pair: \uD83D\uDE00.
                guard index + 1 < input.count, input[index] == "\\", input[index + 1] == "u" else {
                    throw fail("Unpaired surrogate")
                }
                index += 2
                let low = try parseHex4()
                guard (0xDC00...0xDFFF).contains(low) else { throw fail("Unpaired surrogate") }
                let combined = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                guard let value = Unicode.Scalar(combined) else { throw fail("Invalid unicode escape") }
                return value
            }
            guard let value = Unicode.Scalar(unit) else { throw fail("Unpaired surrogate") }
            return value
        default:
            throw fail("Invalid escape")
        }
    }

    private mutating func parseHex4() throws -> UInt32 {
        guard index + 4 <= input.count else { throw fail("Invalid unicode escape") }
        var text = ""
        text.unicodeScalars.append(contentsOf: input[index..<index + 4])
        guard text.unicodeScalars.allSatisfy({ $0.properties.isASCIIHexDigit }), let value = UInt32(text, radix: 16) else {
            throw fail("Invalid unicode escape")
        }
        index += 4
        return value
    }

    private mutating func expect(_ scalar: Unicode.Scalar) throws {
        guard index < input.count, input[index] == scalar else { throw fail("Expected '\(scalar)'") }
        index += 1
    }

    private mutating func expectWord(_ word: String) throws {
        let scalars = Array(word.unicodeScalars)
        guard index + scalars.count <= input.count, Array(input[index..<index + scalars.count]) == scalars else {
            throw fail("Expected \(word)")
        }
        index += scalars.count
    }

    private func peek() throws -> Unicode.Scalar {
        guard index < input.count else { throw fail("Unexpected end of JSON") }
        return input[index]
    }

    private func fail(_ message: String) -> CanonicalJsonError {
        CanonicalJsonError(description: message)
    }
}
