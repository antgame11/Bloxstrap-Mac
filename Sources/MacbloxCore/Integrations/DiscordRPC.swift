import Foundation

public struct Presence: Equatable, Sendable {
    public struct Button: Equatable, Sendable {
        public var label: String
        public var url: String
        public init(_ label: String, _ url: String) {
            self.label = label
            self.url = url
        }
    }

    public var details: String?
    public var state: String?
    public var largeImage: String?
    public var largeText: String?
    public var smallImage: String?
    public var smallText: String?
    public var buttons: [Button] = []
    public var start: Date?
    public var end: Date?

    public init() {}

    /// The `activity` object of Discord's SET_ACTIVITY command.
    public var activity: [String: Any] {
        var result: [String: Any] = [:]
        // Discord rejects text fields shorter than 2 or longer than 128 characters.
        func text(_ value: String?) -> String? {
            guard let value, !value.isEmpty else { return nil }
            let padded = value.count < 2 ? value + " " : value
            return String(padded.prefix(128))
        }
        if let details = text(details) { result["details"] = details }
        if let state = text(state) { result["state"] = state }
        var assets: [String: Any] = [:]
        if let largeImage { assets["large_image"] = largeImage }
        if let largeText = text(largeText) { assets["large_text"] = largeText }
        if let smallImage { assets["small_image"] = smallImage }
        if let smallText = text(smallText) { assets["small_text"] = smallText }
        if !assets.isEmpty { result["assets"] = assets }
        var timestamps: [String: Any] = [:]
        if let start { timestamps["start"] = Int(start.timeIntervalSince1970) }
        if let end { timestamps["end"] = Int(end.timeIntervalSince1970) }
        if !timestamps.isEmpty { result["timestamps"] = timestamps }
        if !buttons.isEmpty {
            result["buttons"] = buttons.prefix(2).map { ["label": String($0.label.prefix(32)), "url": $0.url] }
        }
        return result
    }
}

public enum DiscordFrame {
    public enum Opcode: UInt32 {
        case handshake = 0, frame = 1, close = 2, ping = 3, pong = 4
    }

    public static func encode(_ opcode: Opcode, _ payload: [String: Any]) throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        var data = Data()
        for value in [opcode.rawValue, UInt32(body.count)] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(body)
        return data
    }

    /// Removes and returns the first complete frame in `buffer`.
    public static func decode(_ buffer: inout Data) -> (opcode: UInt32, body: Data)? {
        guard buffer.count >= 8 else { return nil }
        let bytes = [UInt8](buffer.prefix(8))
        func word(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(bytes[o + $1]) << (8 * $1) } }
        let length = Int(word(4))
        guard buffer.count >= 8 + length else { return nil }
        let body = Data(buffer.dropFirst(8).prefix(length))
        buffer = Data(buffer.dropFirst(8 + length))
        return (word(0), body)
    }
}

/// Speaks Discord's local IPC protocol. All socket work happens on a private queue.
public final class DiscordClient: @unchecked Sendable {
    private let clientID: String
    private let socketDirectory: String
    private let queue = DispatchQueue(label: "macblox.discord")
    private var descriptor: Int32 = -1
    private var pending: Presence?
    private var lastSent = Date.distantPast
    private var flushScheduled = false
    private let minimumInterval: TimeInterval

    public init(clientID: String = AppInfo.discordClientID, socketDirectory: String? = nil, minimumInterval: TimeInterval = 1) {
        self.clientID = clientID
        self.socketDirectory = socketDirectory
            ?? ProcessInfo.processInfo.environment["TMPDIR"]
            ?? NSTemporaryDirectory()
        self.minimumInterval = minimumInterval
    }

    /// Shows `presence`. Rapid updates are coalesced so the latest one always wins.
    public func set(_ presence: Presence) {
        queue.async { [self] in
            pending = presence
            scheduleFlush()
        }
    }

    public func stop() {
        queue.sync {
            pending = nil
            // Closing the connection clears the activity in Discord.
            disconnect()
        }
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        let delay = max(0, minimumInterval - Date().timeIntervalSince(lastSent))
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            flushScheduled = false
            flush()
        }
    }

    private func flush() {
        guard let presence = pending else { return }
        pending = nil
        lastSent = Date()
        let payload: [String: Any] = [
            "cmd": "SET_ACTIVITY",
            "args": ["pid": Int(getpid()), "activity": presence.activity],
            "nonce": UUID().uuidString,
        ]
        // One reconnect covers Discord having restarted since the last update.
        for _ in 0..<2 {
            guard descriptor >= 0 || connectAndHandshake() else {
                Log.info("Discord isn't running; presence not shown", "RPC")
                return
            }
            if send(.frame, payload), receive() != nil { return }
            disconnect()
        }
        Log.warn("Couldn't update Discord presence", "RPC")
    }

    private func connectAndHandshake() -> Bool {
        for index in 0..<10 {
            let path = (socketDirectory as NSString).appendingPathComponent("discord-ipc-\(index)")
            guard FileManager.default.fileExists(atPath: path), let socket = Self.connect(path) else { continue }
            descriptor = socket
            if send(.handshake, ["v": 1, "client_id": clientID]), let reply = receive(),
               reply.opcode == DiscordFrame.Opcode.frame.rawValue {
                return true
            }
            disconnect()
        }
        return false
    }

    private static func connect(_ path: String) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            close(fd)
            return nil
        }
        return fd
    }

    private func send(_ opcode: DiscordFrame.Opcode, _ payload: [String: Any]) -> Bool {
        guard let data = try? DiscordFrame.encode(opcode, payload) else { return false }
        return data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    private func receive() -> (opcode: UInt32, body: Data)? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < (1 << 20) {
            if let frame = DiscordFrame.decode(&buffer) { return frame }
            let count = read(descriptor, &chunk, chunk.count)
            if count <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<count])
        }
        return nil
    }

    private func disconnect() {
        if descriptor >= 0 { close(descriptor) }
        descriptor = -1
    }
}
