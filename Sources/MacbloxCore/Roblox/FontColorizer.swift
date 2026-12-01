import Foundation

public struct RGBColor: Equatable, Sendable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public init?(hex: String) {
        let clean = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard clean.count == 6, clean.allSatisfy(\.isHexDigit), let value = UInt32(clean, radix: 16) else { return nil }
        self.init(r: UInt8(value >> 16 & 0xff), g: UInt8(value >> 8 & 0xff), b: UInt8(value & 0xff))
    }

    public var hex: String { String(format: "#%02X%02X%02X", r, g, b) }
}

/// Tints a font by adding COLR and CPAL tables that paint every glyph with one palette colour.
public enum FontColorizer {
    public struct FontError: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    private struct Table {
        let tag: String
        var data: [UInt8]
    }

    public static func colorize(_ font: Data, color: RGBColor) throws -> Data {
        let bytes = [UInt8](font)
        guard bytes.count >= 12 else { throw FontError(message: "The font file is too small.") }
        let version = read32(bytes, 0)
        guard version == 0x0001_0000 || version == 0x4F54_544F || version == 0x7472_7565 else {
            throw FontError(message: "Unsupported font format.")
        }
        let count = Int(read16(bytes, 4))
        guard bytes.count >= 12 + count * 16 else { throw FontError(message: "The font table directory is truncated.") }

        var tables: [Table] = []
        for i in 0..<count {
            let entry = 12 + i * 16
            let tag = String(decoding: bytes[entry..<entry + 4], as: UTF8.self)
            let offset = Int(read32(bytes, entry + 8))
            let length = Int(read32(bytes, entry + 12))
            guard offset >= 0, length >= 0, offset <= bytes.count, length <= bytes.count - offset else {
                throw FontError(message: "The font table \(tag) is out of bounds.")
            }
            if tag != "COLR" && tag != "CPAL" {
                tables.append(Table(tag: tag, data: Array(bytes[offset..<offset + length])))
            }
        }

        guard let maxp = tables.first(where: { $0.tag == "maxp" })?.data, maxp.count >= 6 else {
            throw FontError(message: "The font has no glyph count.")
        }
        let glyphCount = read16(maxp, 4)
        guard tables.contains(where: { $0.tag == "head" && $0.data.count >= 12 }) else {
            throw FontError(message: "The font has no header table.")
        }

        tables.append(Table(tag: "COLR", data: colrTable(glyphCount: glyphCount)))
        tables.append(Table(tag: "CPAL", data: cpalTable(color)))
        // OpenType requires the directory in ASCII order of tags.
        tables.sort { Array($0.tag.utf8).lexicographicallyPrecedes(Array($1.tag.utf8)) }

        let n = tables.count
        let entrySelector = Int.bitWidth - 1 - n.leadingZeroBitCount
        let searchRange = (1 << entrySelector) * 16

        var output: [UInt8] = []
        append32(&output, version)
        append16(&output, UInt16(n))
        append16(&output, UInt16(searchRange))
        append16(&output, UInt16(entrySelector))
        append16(&output, UInt16(n * 16 - searchRange))

        var offset = 12 + n * 16
        var headOffset = 0
        var body: [UInt8] = []
        for var table in tables {
            if table.tag == "head" {
                table.data.replaceSubrange(8..<12, with: [0, 0, 0, 0])
                headOffset = offset
            }
            output.append(contentsOf: Array(table.tag.utf8))
            append32(&output, checksum(table.data[...]))
            append32(&output, UInt32(offset))
            append32(&output, UInt32(table.data.count))
            body.append(contentsOf: table.data)
            let padding = (4 - table.data.count % 4) % 4
            body.append(contentsOf: repeatElement(0, count: padding))
            offset += table.data.count + padding
        }
        output.append(contentsOf: body)

        let adjustment = 0xB1B0_AFBA &- checksum(output[...])
        var patch: [UInt8] = []
        append32(&patch, adjustment)
        output.replaceSubrange(headOffset + 8..<headOffset + 12, with: patch)
        return Data(output)
    }

    private static func cpalTable(_ color: RGBColor) -> [UInt8] {
        var t: [UInt8] = []
        for value in [0, 1, 1, 1] as [UInt16] { append16(&t, value) } // version, entries, palettes, records
        append32(&t, 14)                                              // offset of first colour record
        append16(&t, 0)                                               // first palette index
        t.append(contentsOf: [color.b, color.g, color.r, 255])
        return t
    }

    private static func colrTable(glyphCount: UInt16) -> [UInt8] {
        var t: [UInt8] = []
        append16(&t, 0)
        append16(&t, glyphCount)
        append32(&t, 14)
        append32(&t, UInt32(14 + Int(glyphCount) * 6))
        append16(&t, glyphCount)
        for i in 0..<glyphCount {
            append16(&t, i) // glyph
            append16(&t, i) // first layer
            append16(&t, 1) // layer count
        }
        for i in 0..<glyphCount {
            append16(&t, i) // layer glyph
            append16(&t, 0) // palette entry
        }
        return t
    }

    static func checksum(_ data: ArraySlice<UInt8>) -> UInt32 {
        var sum: UInt32 = 0
        var word: UInt32 = 0
        var n = 0
        for byte in data {
            word = word << 8 | UInt32(byte)
            n += 1
            if n == 4 {
                sum = sum &+ word
                word = 0
                n = 0
            }
        }
        if n > 0 { sum = sum &+ (word << UInt32((4 - n) * 8)) }
        return sum
    }

    private static func read16(_ b: [UInt8], _ o: Int) -> UInt16 { UInt16(b[o]) << 8 | UInt16(b[o + 1]) }
    private static func read32(_ b: [UInt8], _ o: Int) -> UInt32 { UInt32(read16(b, o)) << 16 | UInt32(read16(b, o + 2)) }
    private static func append16(_ b: inout [UInt8], _ v: UInt16) { b.append(UInt8(v >> 8)); b.append(UInt8(v & 0xff)) }
    private static func append32(_ b: inout [UInt8], _ v: UInt32) {
        append16(&b, UInt16(v >> 16))
        append16(&b, UInt16(v & 0xffff))
    }
}
