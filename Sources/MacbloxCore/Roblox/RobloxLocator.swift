import Foundation

public enum RobloxLocator {
    public static func infoPlist(of app: URL) -> [String: Any]? {
        let url = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// A Roblox Player bundle: an `.app` whose identifier is Roblox's player.
    public static func isValid(_ app: URL) -> Bool {
        guard app.pathExtension == "app",
              let id = infoPlist(of: app)?["CFBundleIdentifier"] as? String else { return false }
        return id.hasPrefix("com.roblox.") && !id.lowercased().contains("studio")
    }

    public static func version(of app: URL) -> String? {
        let info = infoPlist(of: app)
        return (info?["CFBundleShortVersionString"] as? String) ?? (info?["CFBundleVersion"] as? String)
    }

    /// Searches Spotlight and the usual folders, most recently modified first.
    public static func findInstallations(homeDir: URL) -> [URL] {
        var found: [URL] = []
        let folders = [URL(fileURLWithPath: "/Applications"), homeDir.appendingPathComponent("Applications")]
        for folder in folders {
            found += Files.contents(folder).filter {
                $0.pathExtension == "app" && $0.lastPathComponent.lowercased().contains("roblox")
            }
        }
        if !found.contains(where: isValid) {
            let query = "kMDItemCFBundleIdentifier == '\(AppInfo.robloxBundleID)'"
            if let result = try? Shell.run("/usr/bin/mdfind", [query]) {
                found += result.output.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
            }
        }
        func modified(_ url: URL) -> Date {
            (try? Files.fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
        }
        var seen = Set<String>()
        return found
            .filter { isValid($0) && seen.insert($0.path).inserted }
            .sorted { modified($0) > modified($1) }
    }
}

/// Remembers where Roblox is, preferring a path the user picked.
public final class RobloxPathManager: @unchecked Sendable {
    private let settings: SettingsStore
    private let search: () -> [URL]
    private let lock = NSLock()
    private var detected: URL?
    private var searched = false

    public init(settings: SettingsStore, paths: AppPaths, search: (() -> [URL])? = nil) {
        self.settings = settings
        self.search = search ?? { RobloxLocator.findInstallations(homeDir: paths.homeDir) }
    }

    public var isCustom: Bool { settings[Settings.customRobloxPath] != nil }

    public var path: URL? {
        lock.lock(); defer { lock.unlock() }
        if let custom = settings[Settings.customRobloxPath] {
            let url = URL(fileURLWithPath: custom)
            if RobloxLocator.isValid(url) { return url }
            Log.warn("Custom Roblox path is no longer valid: \(custom)", "Path")
            settings[Settings.customRobloxPath] = nil
        }
        if let detected, RobloxLocator.isValid(detected) { return detected }
        // A failed search is remembered so the interface doesn't rescan on every redraw.
        if searched && detected == nil { return nil }
        detected = search().first
        searched = true
        return detected
    }

    @discardableResult
    public func refresh() -> URL? {
        lock.lock()
        detected = nil
        searched = false
        lock.unlock()
        return path
    }

    public func setCustomPath(_ url: URL) throws {
        guard RobloxLocator.isValid(url) else {
            throw RobloxError.invalidInstallation
        }
        settings[Settings.customRobloxPath] = url.path
    }

    public func clearCustomPath() {
        settings[Settings.customRobloxPath] = nil
        refresh()
    }
}

public enum RobloxError: LocalizedError {
    case notInstalled
    case invalidInstallation
    case processNotFound
    case noLogFile

    public var errorDescription: String? {
        switch self {
        case .notInstalled: return "Roblox installation not found."
        case .invalidInstallation: return "The selected app is not a valid Roblox installation."
        case .processNotFound: return "Couldn't find the RobloxPlayer process."
        case .noLogFile: return "Couldn't find a new Roblox log file."
        }
    }
}
