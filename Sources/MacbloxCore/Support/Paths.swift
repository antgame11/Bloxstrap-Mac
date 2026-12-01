import Foundation

/// Every location the app reads or writes. Injectable so tests never touch real user data.
public struct AppPaths: Sendable {
    public let dataDir: URL
    public let homeDir: URL

    public init(dataDir: URL, homeDir: URL) {
        self.dataDir = dataDir
        self.homeDir = homeDir
    }

    /// Default locations, honouring `--data-dir=` and `MACBLOX_DATA_DIR`.
    public static func standard(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppPaths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var override: String?
        if let arg = arguments.first(where: { $0.hasPrefix("--data-dir=") }) {
            override = String(arg.dropFirst("--data-dir=".count))
        } else if let env = environment["MACBLOX_DATA_DIR"], !env.isEmpty {
            override = env
        }
        let dataDir = override.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent("Library/Application Support/\(AppInfo.internalName)", isDirectory: true)
        return AppPaths(dataDir: dataDir, homeDir: home)
    }

    public var configDir: URL { dataDir.appendingPathComponent("config", isDirectory: true) }
    public var profilesDir: URL { configDir.appendingPathComponent("profiles", isDirectory: true) }
    public var cacheDir: URL { dataDir.appendingPathComponent("cache", isDirectory: true) }
    public var logsDir: URL { dataDir.appendingPathComponent("logs", isDirectory: true) }
    public var modsDir: URL { dataDir.appendingPathComponent("mods", isDirectory: true) }
    public var iconsDir: URL { dataDir.appendingPathComponent("icons", isDirectory: true) }
    public var modsCacheDir: URL { cacheDir.appendingPathComponent("mods", isDirectory: true) }
    public var fontsCacheDir: URL { cacheDir.appendingPathComponent("fonts", isDirectory: true) }
    public var iconColorCacheDir: URL { cacheDir.appendingPathComponent("icon-color", isDirectory: true) }
    public var iconColorBackupDir: URL { cacheDir.appendingPathComponent("icon-color-backup", isDirectory: true) }

    public var accountsFile: URL { configDir.appendingPathComponent("accounts.json") }
    public var datacentersFile: URL { cacheDir.appendingPathComponent("datacenters.json") }

    public var themesDir: URL { dataDir.appendingPathComponent("bootstrapper-themes", isDirectory: true) }
    public var activeThemeFile: URL { dataDir.appendingPathComponent("bootstrapper-theme.xml") }
    public var activeThemeAssetsDir: URL { dataDir.appendingPathComponent("bootstrapper-theme-assets", isDirectory: true) }

    public var robloxLogsDir: URL { homeDir.appendingPathComponent("Library/Logs/Roblox", isDirectory: true) }
    public var robloxCookiesFile: URL {
        homeDir.appendingPathComponent("Library/HTTPStorages/\(AppInfo.robloxBundleID).binarycookies")
    }

    public func ensureDirectories() throws {
        for dir in [dataDir, configDir, profilesDir, cacheDir, logsDir, modsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
