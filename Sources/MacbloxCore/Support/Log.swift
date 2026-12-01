import Foundation
import os

public enum LogLevel: String, Sendable {
    case debug, info, warning, error
}

public struct LogEntry: Sendable {
    public let date: Date
    public let level: LogLevel
    public let context: String
    public let message: String

    public var formatted: String {
        "[\(LogEntry.formatter.string(from: date))] [\(level.rawValue.uppercased())] [\(context)] \(message)"
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()
}

/// Thread-safe logger writing to the unified log and a per-run file. Credentials are always redacted.
public final class Log: @unchecked Sendable {
    public static let shared = Log()

    private let queue = DispatchQueue(label: "macblox.log")
    private var handle: FileHandle?
    private var buffer: [LogEntry] = []
    private let bufferLimit = 500
    private let system = os.Logger(subsystem: AppInfo.bundleID, category: "app")

    public static func debug(_ message: String, _ context: String = "App") { shared.write(.debug, context, message) }
    public static func info(_ message: String, _ context: String = "App") { shared.write(.info, context, message) }
    public static func warn(_ message: String, _ context: String = "App") { shared.write(.warning, context, message) }
    public static func error(_ message: String, _ context: String = "App") { shared.write(.error, context, message) }

    /// Starts writing to a new file in `directory`, keeping the newest 20 log files.
    public func startFileLogging(in directory: URL) {
        queue.sync {
            let fm = FileManager.default
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let old = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? [])
                .filter { $0.hasSuffix(".log") }
                .sorted()
            for name in old.dropLast(19) {
                try? fm.removeItem(at: directory.appendingPathComponent(name))
            }
            let stamp = DateFormatter()
            stamp.locale = Locale(identifier: "en_US_POSIX")
            stamp.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let file = directory.appendingPathComponent("\(stamp.string(from: Date())).log")
            fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            handle = try? FileHandle(forWritingTo: file)
        }
    }

    private func write(_ level: LogLevel, _ context: String, _ message: String) {
        let entry = LogEntry(date: Date(), level: level, context: context, message: Log.redact(message))
        queue.async { [self] in
            buffer.append(entry)
            if buffer.count > bufferLimit { buffer.removeFirst(buffer.count - bufferLimit) }
            if let data = (entry.formatted + "\n").data(using: .utf8) {
                try? handle?.write(contentsOf: data)
            }
            system.log("\(entry.formatted, privacy: .public)")
        }
    }

    public func recentErrors(limit: Int = 10) -> [LogEntry] {
        queue.sync { Array(buffer.filter { $0.level == .error }.suffix(limit)) }
    }

    private static let redactions: [(NSRegularExpression, String)] = {
        let patterns: [(String, String)] = [
            (#"\.ROBLOSECURITY[=:]\s*[^\s;,'"}\]]+"#, ".ROBLOSECURITY=[REDACTED]"),
            (#"_\|WARNING:-DO-NOT-SHARE-THIS[^\s;,'"}\]]*"#, "[REDACTED_COOKIE]"),
            (#"Cookie:\s*[^\n]+"#, "Cookie: [REDACTED]"),
            (#"Bearer\s+[A-Za-z0-9\-_=.]+"#, "Bearer [REDACTED]"),
            (#"gameinfo:[^+\s]+"#, "gameinfo:[REDACTED]"),
            (#"(x-csrf-token|rbx-authentication-ticket)["']?\s*[:=]\s*["']?[^\s;,'"}\]]+"#, "$1: [REDACTED]"),
            (#"(accessCode|linkCode|privateServerLinkCode)=[^&\s+]+"#, "$1=[REDACTED]"),
        ]
        return patterns.map {
            (try! NSRegularExpression(pattern: $0.0, options: [.caseInsensitive]), $0.1)
        }
    }()

    public static func redact(_ input: String) -> String {
        var output = input
        for (regex, template) in redactions {
            let range = NSRange(output.startIndex..., in: output)
            output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: template)
        }
        return output
    }
}
