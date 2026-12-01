import Foundation

/// Reader for Apple's `.binarycookies` format, used to find the account the Roblox app is signed in to.
public enum BinaryCookies {
    public struct Cookie: Equatable, Sendable {
        public let domain: String
        public let name: String
        public let path: String
        public let value: String
    }

    public struct FormatError: LocalizedError {
        public var errorDescription: String? { "Not a valid binarycookies file." }
    }

    public static func parse(_ data: Data) throws -> [Cookie] {
        let bytes = [UInt8](data)
        func big(_ o: Int) throws -> Int {
            guard o >= 0, o <= bytes.count - 4 else { throw FormatError() }
            return (0..<4).reduce(0) { $0 << 8 | Int(bytes[o + $1]) }
        }
        func little(_ o: Int) throws -> Int {
            guard o >= 0, o <= bytes.count - 4 else { throw FormatError() }
            return (0..<4).reduce(0) { $0 | Int(bytes[o + $1]) << (8 * $1) }
        }
        func string(_ o: Int, before end: Int) throws -> String {
            guard o >= 0, o < end, let stop = bytes[o..<end].firstIndex(of: 0) else { throw FormatError() }
            return String(decoding: bytes[o..<stop], as: UTF8.self)
        }

        guard bytes.count >= 8, bytes[0..<4].elementsEqual("cook".utf8) else { throw FormatError() }
        let pageCount = try big(4)
        guard pageCount <= (bytes.count - 8) / 4 else { throw FormatError() }

        var cookies: [Cookie] = []
        var pageStart = 8 + pageCount * 4
        for page in 0..<pageCount {
            let size = try big(8 + page * 4)
            let pageEnd = pageStart + size
            guard pageEnd <= bytes.count else { throw FormatError() }
            let count = try little(pageStart + 4)
            guard count <= size / 4 else { throw FormatError() }
            for index in 0..<count {
                let start = pageStart + (try little(pageStart + 8 + index * 4))
                guard start >= pageStart, start <= pageEnd - 56 else { continue }
                let end = min(pageEnd, start + (try little(start)))
                guard let domain = try? string(start + little(start + 16), before: end),
                      let name = try? string(start + little(start + 20), before: end),
                      let path = try? string(start + little(start + 24), before: end),
                      let value = try? string(start + little(start + 28), before: end) else { continue }
                cookies.append(Cookie(domain: domain, name: name, path: path, value: value))
            }
            pageStart = pageEnd
        }
        return cookies
    }

    public static func roblosecurity(in cookies: [Cookie]) -> String? {
        cookies.first {
            $0.name == ".ROBLOSECURITY" && ($0.domain == "roblox.com" || $0.domain.hasSuffix(".roblox.com"))
        }?.value
    }
}
