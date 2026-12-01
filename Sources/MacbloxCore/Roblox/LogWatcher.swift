import Foundation

public enum GameEvent: Equatable, Sendable {
    case joining(placeID: String, jobID: String)
    case joined(serverIP: String, port: String)
    case message(json: String)
    case disconnected
    case leaving
    case returnedToApp
}

// Log markers adapted from Bloxstrap's ActivityWatcher.
public enum LogParser {
    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let joining = regex(#"! Joining game '([0-9a-fA-F\-]{36})' place ([0-9]+) at "#)
    private static let joined = regex(#"serverId: ([0-9\.]+)\|([0-9]+)"#)

    private static func captures(_ expression: NSRegularExpression, _ line: String) -> [String]? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = expression.firstMatch(in: line, range: range) else { return nil }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: line).map { String(line[$0]) } }
    }

    public static func parse(_ line: String) -> GameEvent? {
        // Checked first: message bodies are game-controlled and may imitate other markers.
        if let marker = line.range(of: "[FLog::Output] [BloxstrapRPC] ") {
            return .message(json: String(line[marker.upperBound...]))
        }
        if line.contains("[FLog::Output] ! Joining game"), let c = captures(joining, line), c.count == 2 {
            return .joining(placeID: c[1], jobID: c[0])
        }
        if line.contains("[FLog::Network] serverId:"), let c = captures(joined, line), c.count == 2 {
            return .joined(serverIP: c[0], port: c[1])
        }
        if line.contains("[FLog::Network] Time to disconnect replication data:") { return .disconnected }
        if line.contains("[FLog::SingleSurfaceApp] leaveUGCGameInternal") { return .leaving }
        if line.contains("[FLog::SingleSurfaceApp] returnToLuaApp") { return .returnedToApp }
        return nil
    }
}

/// Follows a growing log file, emitting complete lines only.
public final class LogTail {
    private let handle: FileHandle
    private var pending = Data()
    private static let chunk = 64 * 1024
    private static let maxLine = 1 << 20

    public init(file: URL) throws {
        handle = try FileHandle(forReadingFrom: file)
    }

    deinit { try? handle.close() }

    public func readLines() -> [String] {
        var lines: [String] = []
        while let data = try? handle.read(upToCount: Self.chunk), !data.isEmpty {
            pending.append(data)
            while let newline = pending.firstIndex(of: 0x0A) {
                lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...newline)
            }
            if pending.count > Self.maxLine { pending.removeAll() }
        }
        return lines
    }
}

public enum RobloxLogs {
    /// The newest client log created at or after `date`. Roblox's crash handler writes its own
    /// logs beside them, which never mention games.
    public static func newestFile(in directory: URL, createdAfter date: Date) -> URL? {
        Files.contents(directory)
            .filter { $0.pathExtension == "log" && !$0.lastPathComponent.contains("CrashHandler") }
            .compactMap { url -> (URL, Date)? in
                guard let created = try? Files.fm.attributesOfItem(atPath: url.path)[.creationDate] as? Date,
                      created >= date else { return nil }
                return (url, created)
            }
            .max { $0.1 < $1.1 }?
            .0
    }
}
