import Foundation

/// Parses the loosely formatted JSON people paste when sharing FastFlags: comments, missing
/// braces, unquoted keys, single quotes, trailing or missing commas.
public enum LenientJSON {
    public struct ParseError: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public static func parseObject(_ input: String) throws -> [(String, JSONValue)] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ParseError(message: "The input is empty. Please provide some JSON data.") }
        var parser = Parser(chars: Array(trimmed))
        return try parser.object()
    }

    private struct Parser {
        let chars: [Character]
        var index = 0

        var line: Int { chars[..<min(index, chars.count)].filter { $0.isNewline }.count + 1 }
        var current: Character? { index < chars.count ? chars[index] : nil }

        func fail(_ reason: String) -> ParseError { ParseError(message: "\(reason) (line \(line))") }

        mutating func skipTrivia() {
            while let c = current {
                if c.isWhitespace || c.isNewline {
                    index += 1
                } else if c == "/", index + 1 < chars.count, chars[index + 1] == "/" {
                    while let d = current, !d.isNewline { index += 1 }
                } else if c == "/", index + 1 < chars.count, chars[index + 1] == "*" {
                    index += 2
                    while index + 1 < chars.count, !(chars[index] == "*" && chars[index + 1] == "/") { index += 1 }
                    index = min(index + 2, chars.count)
                } else {
                    break
                }
            }
        }

        mutating func object() throws -> [(String, JSONValue)] {
            var result: [(String, JSONValue)] = []
            skipTrivia()
            if current == "{" { index += 1 }
            while true {
                skipTrivia()
                while current == "," { index += 1; skipTrivia() }
                guard let c = current else { break }
                if c == "}" { index += 1; break }
                let key: String
                if c == "\"" || c == "'" {
                    key = try string()
                } else {
                    key = bareWord()
                    if key.isEmpty { throw fail("Unexpected character '\(c)'") }
                }
                skipTrivia()
                guard current == ":" else { throw fail("Missing ':' after the key '\(key)'") }
                index += 1
                result.removeAll { $0.0 == key }
                result.append((key, try value(forKey: key)))
            }
            skipTrivia()
            if current != nil { throw fail("Unexpected content after the closing brace") }
            if result.isEmpty { throw fail("No flags were found") }
            return result
        }

        mutating func value(forKey key: String, depth: Int = 0) throws -> JSONValue {
            guard depth < 32 else { throw fail("The data is nested too deeply") }
            skipTrivia()
            guard let c = current else { return .null }
            if c == "\"" || c == "'" { return .string(try string()) }
            if c == "{" {
                index += 1
                var object: [String: JSONValue] = [:]
                while true {
                    skipTrivia()
                    while current == "," { index += 1; skipTrivia() }
                    guard let d = current else { throw fail("Missing '}' in the value of '\(key)'") }
                    if d == "}" { index += 1; return .object(object) }
                    let name = d == "\"" || d == "'" ? try string() : bareWord()
                    skipTrivia()
                    guard !name.isEmpty, current == ":" else { throw fail("Invalid object in the value of '\(key)'") }
                    index += 1
                    object[name] = try value(forKey: name, depth: depth + 1)
                }
            }
            if c == "[" {
                index += 1
                var array: [JSONValue] = []
                while true {
                    skipTrivia()
                    while current == "," { index += 1; skipTrivia() }
                    guard let d = current else { throw fail("Missing ']' in the value of '\(key)'") }
                    if d == "]" { index += 1; return .array(array) }
                    array.append(try value(forKey: key, depth: depth + 1))
                }
            }
            if c == "," || c == "}" { return .null }
            let word = bareWord()
            if word.isEmpty { throw fail("Missing value for '\(key)'") }
            switch word.lowercased() {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null", "undefined", "nan": return .null
            default:
                if let i = Int(word) { return .int(i) }
                if let d = Double(word), d.isFinite { return .double(d) }
                return .string(word)
            }
        }

        mutating func bareWord() -> String {
            var word = ""
            while let c = current, !c.isWhitespace, !c.isNewline, !",:{}[]\"'".contains(c) {
                word.append(c)
                index += 1
            }
            return word
        }

        mutating func string() throws -> String {
            let quote = chars[index]
            index += 1
            var result = ""
            while let c = current {
                index += 1
                if c == quote { return result }
                if c.isNewline { break }
                if c == "\\", let next = current {
                    index += 1
                    switch next {
                    case "n": result.append("\n")
                    case "t": result.append("\t")
                    case "r": result.append("\r")
                    case "u" where index + 4 <= chars.count:
                        if let code = UInt32(String(chars[index..<index + 4]), radix: 16), let scalar = Unicode.Scalar(code) {
                            result.unicodeScalars.append(scalar)
                            index += 4
                        }
                    default: result.append(next)
                    }
                } else {
                    result.append(c)
                }
            }
            throw fail("A string is missing its closing quote")
        }
    }
}
