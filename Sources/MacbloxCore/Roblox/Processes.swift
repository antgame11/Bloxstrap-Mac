import AppKit

/// Starting, finding and stopping Roblox. A protocol so the launch pipeline can be tested without Roblox.
public protocol RobloxHost: Sendable {
    func terminateRunningPlayers() async
    /// Opens the client and returns its process identifier.
    func start(app: URL, url: String?, legacyResolution: Bool) async throws -> pid_t
    func isAlive(_ pid: pid_t) -> Bool
    /// True once the client has a window on screen.
    func hasOpenWindow(_ pid: pid_t) -> Bool
    func kill(_ pid: pid_t)
}

public enum RobloxProcesses {
    public static let playerName = "RobloxPlayer"

    /// Roblox's menu bar helper keeps a hidden copy of the player running with this argument,
    /// and starts another as soon as that one is killed.
    private static let backgroundArgument = "-launchToTray"

    /// Every player process, including the hidden background copy.
    public static func allPlayerPIDs() -> [pid_t] {
        guard let result = try? Shell.run("/usr/bin/pgrep", ["-x", playerName]) else { return [] }
        return result.output.split(separator: "\n").compactMap { pid_t($0) }
    }

    /// The clients someone is using. The hidden background copy doesn't count.
    public static func playerPIDs() -> [pid_t] {
        let all = allPlayerPIDs()
        guard !all.isEmpty else { return [] }
        let list = all.map(String.init).joined(separator: ",")
        guard let result = try? Shell.run("/bin/ps", ["-ww", "-o", "pid=,args=", "-p", list]) else { return all }
        return foregroundPIDs(in: result.output)
    }

    /// Reads `ps -o pid=,args=` output, leaving out background copies.
    static func foregroundPIDs(in listing: String) -> [pid_t] {
        listing.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ")
            guard let first = fields.first, let pid = pid_t(first),
                  !fields.contains(Substring(backgroundArgument)) else { return nil }
            return pid
        }
    }

    public static func isPlayerRunning() -> Bool { !playerPIDs().isEmpty }

    /// Looks through a window server listing for an ordinary, visible window belonging to `pid`.
    /// Small helper windows are ignored.
    static func hasClientWindow(in windows: [[String: Any]], pid: pid_t) -> Bool {
        windows.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return frame.width >= 300 && frame.height >= 200
        }
    }

    /// Force closes every Roblox client and helper. Studio is left alone.
    public static func killAll() {
        for name in [playerName, "RobloxPlayerLauncher", "RobloxCrashHandler", "Roblox"] {
            _ = try? Shell.run("/usr/bin/pkill", ["-9", "-x", name])
        }
    }

    /// Opens an extra client by running the player binary directly.
    public static func openNewInstance(app: URL) throws {
        let process = Process()
        process.executableURL = app.appendingPathComponent("Contents/MacOS/\(playerName)")
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Removes the single-instance lock by starting Roblox once and killing every process it left.
    public static func enableMultiInstance(app: URL) async throws {
        if !allPlayerPIDs().isEmpty {
            killAll()
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        try Shell.check("/usr/bin/open", [app.path])
        try await Task.sleep(nanoseconds: 1_000_000_000)
        killAll()
    }
}

public struct SystemRobloxHost: RobloxHost {
    public init() {}

    /// The background copy is left alone: it makes way for a new client by itself.
    public func terminateRunningPlayers() async {
        let running = RobloxProcesses.playerPIDs()
        running.forEach(kill)
        for _ in 0..<40 where running.contains(where: isAlive) {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    public func start(app: URL, url: String?, legacyResolution: Bool) async throws -> pid_t {
        if legacyResolution {
            // The binary is opened directly so the argument reaches it. This can break voice chat.
            let binary = app.appendingPathComponent("Contents/MacOS/\(RobloxProcesses.playerName)")
            var arguments = ["-a", binary.path, "--args", "-AppleMagnifiedMode", "YES"]
            if let url { arguments.append(url) }
            try Shell.check("/usr/bin/open", arguments)
        } else {
            try Shell.check("/usr/bin/open", ["-a", app.path, url ?? "roblox-player:"])
        }
        // A background copy can still be exiting here, so the new client is waited for.
        // It is only accepted if nothing else has appeared after five seconds.
        for attempt in 0..<100 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if let pid = RobloxProcesses.playerPIDs().max() { return pid }
            if attempt >= 50, let pid = RobloxProcesses.allPlayerPIDs().max() { return pid }
        }
        throw RobloxError.processNotFound
    }

    public func isAlive(_ pid: pid_t) -> Bool {
        Darwin.kill(pid, 0) == 0 || errno == EPERM
    }

    /// Window owners and sizes can be read without screen recording permission.
    public func hasOpenWindow(_ pid: pid_t) -> Bool {
        let listing = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return RobloxProcesses.hasClientWindow(in: listing as? [[String: Any]] ?? [], pid: pid)
    }

    public func kill(_ pid: pid_t) {
        _ = Darwin.kill(pid, SIGKILL)
    }
}

/// Makes this app (or Roblox) the handler of `roblox:` links.
public enum LaunchDelegation {
    public static let schemes = ["roblox", "roblox-player"]

    /// True when this app is what opens both kinds of Roblox link.
    public static func isDelegated() -> Bool {
        schemes.allSatisfy { scheme in
            guard let url = URL(string: "\(scheme):"),
                  let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
            return Bundle(url: handler)?.bundleIdentifier == AppInfo.bundleID
        }
    }

    public static func set(delegated: Bool, robloxApp: URL?) async throws {
        let target = delegated ? Bundle.main.bundleURL : robloxApp
        guard let target, target.pathExtension == "app" else {
            throw ModError(message: "Launch delegation needs the packaged app and an installed Roblox.")
        }
        for scheme in schemes {
            try await NSWorkspace.shared.setDefaultApplication(at: target, toOpenURLsWithScheme: scheme)
        }
    }
}

/// A "Play Roblox" app the user can keep in the Dock or on the Desktop.
public enum LaunchShortcut {
    public static let name = "Play Roblox.app"

    public static func create(in folder: URL, icon: URL?) throws -> URL {
        let app = folder.appendingPathComponent(name, isDirectory: true)
        if Files.exists(app) && !isOurs(app) {
            throw ModError(message: "\(app.path) already exists and wasn't made by \(AppInfo.name).")
        }
        try Files.remove(app)
        let contents = app.appendingPathComponent("Contents")
        let plist: [String: Any] = [
            "CFBundleExecutable": "launch",
            "CFBundleIdentifier": "\(AppInfo.bundleID).shortcut",
            "CFBundleName": "Play Roblox",
            "CFBundlePackageType": "APPL",
            "CFBundleIconFile": "icon.icns",
            "LSApplicationCategoryType": "public.app-category.games",
            "LSUIElement": true,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try Files.writeAtomically(data, to: contents.appendingPathComponent("Info.plist"))
        let script = contents.appendingPathComponent("MacOS/launch")
        try Files.writeAtomically(Data("#!/bin/sh\nexec /usr/bin/open \(AppInfo.urlScheme)://launch\n".utf8), to: script)
        try Files.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        if let icon, Files.exists(icon) {
            try Files.replace(contents.appendingPathComponent("Resources/icon.icns"), withCopyOf: icon)
        }
        return app
    }

    public static func isOurs(_ app: URL) -> Bool {
        RobloxLocator.infoPlist(of: app)?["CFBundleIdentifier"] as? String == "\(AppInfo.bundleID).shortcut"
    }

    public static func exists(in folder: URL) -> Bool { isOurs(folder.appendingPathComponent(name)) }

    public static func remove(from folder: URL) throws {
        let app = folder.appendingPathComponent(name)
        if isOurs(app) { try Files.remove(app) }
    }
}
