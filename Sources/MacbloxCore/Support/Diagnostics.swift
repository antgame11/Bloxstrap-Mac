import Foundation

public enum Diagnostics {
    private static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "Unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "Unknown" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public static func report(settings: SettingsStore, robloxApp: URL?, displays: [String]) -> String {
        let process = ProcessInfo.processInfo
        let stamp = ISO8601DateFormatter().string(from: Date())
        var lines = ["=== \(AppInfo.name) Debug Report ===", "Generated: \(stamp)", ""]
        lines += ["--- System ---",
                  "OS: macOS \(process.operatingSystemVersionString) (\(RobloxArchitecture.current == .apple ? "arm64" : "x86_64"))",
                  "CPU: \(sysctl("machdep.cpu.brand_string")) (\(process.processorCount) threads)",
                  "RAM: \(process.physicalMemory / 1_048_576) MB"]
        lines += displays.enumerated().map { "Display \($0.offset + 1): \($0.element)" }
        lines += ["", "--- Application ---", "Version: \(AppInfo.version)", "Bundle ID: \(AppInfo.bundleID)",
                  "Roblox: \(robloxApp.flatMap(RobloxLocator.version(of:)) ?? "not found")", "", "--- Active Settings ---"]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for (panel, categories) in settings.snapshot().sorted(by: { $0.key < $1.key }) {
            for (category, widgets) in categories.sorted(by: { $0.key < $1.key }) {
                let json = (try? encoder.encode(widgets)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                lines.append("\(panel).\(category): \(json)")
            }
        }
        let errors = Log.shared.recentErrors()
        lines += ["", "--- Recent Errors (last \(errors.count)) ---"]
        lines += errors.isEmpty ? ["(none)"] : errors.map(\.formatted)
        // Home folder paths carry the user's name.
        return Log.redact(lines.joined(separator: "\n"))
            .replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
    }

    /// Zips the report, settings and recent logs. Account details are never included.
    public static func export(to zip: URL, paths: AppPaths, report: String, includeConfig: Bool, includeLogs: Bool) throws {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("macblox-export-\(UUID().uuidString)")
        defer { try? Files.remove(staging) }
        try Files.createDirectory(staging)
        try Files.writeAtomically(Data(report.utf8), to: staging.appendingPathComponent("summary.txt"))
        if includeConfig {
            try Files.merge(paths.configDir, into: staging.appendingPathComponent("config"),
                            excluding: { $0 == "accounts.json" })
        }
        if includeLogs {
            let logs = Files.contents(paths.logsDir).filter { $0.pathExtension == "log" }.suffix(10)
            for log in logs {
                try Files.replace(staging.appendingPathComponent("logs/\(log.lastPathComponent)"), withCopyOf: log)
            }
        }
        try Files.remove(zip)
        try Shell.check("/usr/bin/ditto", ["-ck", "--norsrc", staging.path, zip.path])
    }
}

/// Brings settings over from an existing AppleBlox installation. The original is only read.
public enum AppleBloxImporter {
    private static let items = ["config", "mods", "bootstrapper-themes", "bootstrapper-theme.xml",
                                "bootstrapper-theme-assets", "cache/fonts", "cache/icon-color", "icons"]

    public static func source(homeDir: URL) -> URL {
        homeDir.appendingPathComponent("Library/Application Support/AppleBlox", isDirectory: true)
    }

    public static func isAvailable(homeDir: URL) -> Bool {
        Files.isDirectory(source(homeDir: homeDir).appendingPathComponent("config"))
    }

    /// Copies supported items, overwriting files of the same name. Accounts aren't imported:
    /// their cookies are in a keychain entry that belongs to AppleBlox.
    @discardableResult
    public static func importData(from source: URL, to paths: AppPaths) throws -> [String] {
        var imported: [String] = []
        for item in items {
            let from = source.appendingPathComponent(item)
            guard Files.exists(from) else { continue }
            try Files.merge(from, into: paths.dataDir.appendingPathComponent(item),
                            excluding: { $0 == "accounts.json" || $0 == ".DS_Store" })
            imported.append(item)
        }
        return imported
    }
}

/// Deletes everything the app has stored.
public enum DataReset {
    public static func eraseData(paths: AppPaths) throws {
        let target = paths.dataDir.standardizedFileURL
        // A mistyped data directory override must never erase a home or system folder.
        let forbidden = ["/", "/Users", "/Applications", "/Library",
                         paths.homeDir.path, paths.homeDir.appendingPathComponent("Library").path,
                         paths.homeDir.appendingPathComponent("Library/Application Support").path,
                         paths.homeDir.appendingPathComponent("Documents").path,
                         paths.homeDir.appendingPathComponent("Desktop").path,
                         paths.homeDir.appendingPathComponent("Downloads").path]
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        guard !forbidden.contains(target.path) else {
            throw ModError(message: "Refusing to erase \(target.path).")
        }
        // Only known items are removed, so unrelated files in a custom folder survive.
        // The history file is one that earlier versions wrote.
        for item in ["config", "cache", "logs", "mods", "icons", "bootstrapper-themes", "bootstrapper-theme.xml",
                     "bootstrapper-theme-assets", "activity-history.json"] {
            try Files.remove(target.appendingPathComponent(item))
        }
        if Files.contents(target).isEmpty { try Files.remove(target) }
    }
}
