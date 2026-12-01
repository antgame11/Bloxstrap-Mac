import Foundation

public struct DownloadProgress: Sendable {
    public var message: String
    /// 0...1, or nil while the size is unknown.
    public var fraction: Double?
    public var receivedBytes: Int64 = 0
    public var totalBytes: Int64 = 0
    public var bytesPerSecond: Double = 0

    public var secondsRemaining: Double? {
        guard bytesPerSecond > 0, totalBytes > receivedBytes else { return nil }
        return Double(totalBytes - receivedBytes) / bytesPerSecond
    }
}

public struct RobloxRelease: Decodable, Equatable, Sendable {
    public let version: String
    public let clientVersionUpload: String
}

public enum RobloxArchitecture: Sendable {
    case apple, intel

    public static var current: RobloxArchitecture {
        // hw.optional.arm64 reports the hardware even when running under Rosetta.
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1 ? .apple : .intel
    }
}

public struct InstallError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/// Downloads Roblox from Roblox's own CDN and installs it.
public final class RobloxInstaller: Sendable {
    private let host = "https://setup-aws.rbxcdn.com"
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func latestRelease(channel: String = "LIVE") async throws -> RobloxRelease {
        let url = URL(string: "https://clientsettings.roblox.com/v2/client-version/MacPlayer/channel/\(channel)")!
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw InstallError(message: "Couldn't fetch the latest Roblox version.")
        }
        return try JSONDecoder().decode(RobloxRelease.self, from: data)
    }

    public func downloadURL(for release: RobloxRelease, architecture: RobloxArchitecture = .current) -> URL {
        let version = release.clientVersionUpload.hasPrefix("version-")
            ? release.clientVersionUpload : "version-\(release.clientVersionUpload)"
        let folder = architecture == .intel ? "mac" : "mac/arm64"
        return URL(string: "\(host)/\(folder)/\(version)-RobloxPlayer.zip")!
    }

    /// Downloads the player zip into `directory`.
    public func download(
        _ release: RobloxRelease, into directory: URL,
        progress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> URL {
        try Files.createDirectory(directory)
        let destination = directory.appendingPathComponent("RobloxPlayer.zip")
        try Files.remove(destination)
        let delegate = DownloadDelegate(progress: progress)
        let (temporary, response) = try await session.download(from: downloadURL(for: release), delegate: delegate)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw InstallError(message: "The Roblox download failed.")
        }
        try Files.fm.moveItem(at: temporary, to: destination)
        return destination
    }

    /// Where a fresh installation should go.
    public static func defaultDestination(homeDir: URL) -> URL {
        let system = URL(fileURLWithPath: "/Applications")
        let folder = Files.fm.isWritableFile(atPath: system.path) ? system : homeDir.appendingPathComponent("Applications")
        return folder.appendingPathComponent("Roblox.app")
    }

    /// Unpacks the zip and swaps it into place. The old copy is only deleted once the new one is installed.
    public func install(zip: URL, to destination: URL) throws {
        let work = zip.deletingLastPathComponent().appendingPathComponent("extract-\(UUID().uuidString)")
        defer { try? Files.remove(work) }
        try Files.createDirectory(work)
        try Shell.check("/usr/bin/ditto", ["-xk", zip.path, work.path])
        let app = work.appendingPathComponent("RobloxPlayer.app")
        guard RobloxLocator.isValid(app) else {
            throw InstallError(message: "The download didn't contain a valid Roblox app.")
        }
        try Files.createDirectory(destination.deletingLastPathComponent())
        let previous = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).previous")
        try Files.remove(previous)
        let hadPrevious = Files.exists(destination)
        if hadPrevious { try Files.fm.moveItem(at: destination, to: previous) }
        do {
            try Files.fm.moveItem(at: app, to: destination)
        } catch {
            if hadPrevious { try? Files.fm.moveItem(at: previous, to: destination) }
            throw error
        }
        try? Files.remove(previous)
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (DownloadProgress) -> Void
    private let started = Date()
    private var lastReport = Date.distantPast

    init(progress: @escaping @Sendable (DownloadProgress) -> Void) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = Date()
        guard now.timeIntervalSince(lastReport) > 0.1 || totalBytesWritten == totalBytesExpectedToWrite else { return }
        lastReport = now
        let elapsed = max(now.timeIntervalSince(started), 0.001)
        progress(DownloadProgress(
            message: "Downloading Roblox...",
            fraction: totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil,
            receivedBytes: totalBytesWritten,
            totalBytes: max(totalBytesExpectedToWrite, 0),
            bytesPerSecond: Double(totalBytesWritten) / elapsed
        ))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

/// Keeps Roblox current while neither app is open, via a per-user LaunchAgent that runs this app headlessly.
public struct BackgroundUpdater {
    public static let label = "\(AppInfo.bundleID).roblox-updater"
    public static let argument = "--update-roblox"
    private let agentFile: URL

    public init(homeDir: URL) {
        agentFile = homeDir.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
    }

    public var isInstalled: Bool { Files.exists(agentFile) }

    public func propertyList(executable: URL) -> [String: Any] {
        [
            "Label": Self.label,
            "ProgramArguments": [executable.path, Self.argument],
            "StartInterval": 600,
            "RunAtLoad": true,
            "ProcessType": "Background",
        ]
    }

    public func install(executable: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: propertyList(executable: executable), format: .xml, options: 0)
        let domain = "gui/\(getuid())"
        try Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(Self.label)"])
        try Files.writeAtomically(data, to: agentFile)
        do {
            try Shell.check("/bin/launchctl", ["bootstrap", domain, agentFile.path])
        } catch {
            try? Files.remove(agentFile)
            throw error
        }
    }

    public func uninstall() throws {
        try Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(Self.label)"])
        try Files.remove(agentFile)
    }

    /// One update pass. Returns the new version when Roblox was updated.
    public static func run(paths: AppPaths, installer: RobloxInstaller = RobloxInstaller()) async throws -> String? {
        let settings = SettingsStore(directory: paths.configDir)
        guard let app = RobloxPathManager(settings: settings, paths: paths).path else { return nil }
        let release = try await installer.latestRelease()
        guard RobloxLocator.version(of: app) != release.version else { return nil }
        // An open client is left alone; the next scheduled run tries again.
        guard !RobloxProcesses.isPlayerRunning() else { return nil }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("macblox-update-\(UUID().uuidString)")
        defer { try? Files.remove(work) }
        let zip = try await installer.download(release, into: work) { _ in }
        guard !RobloxProcesses.isPlayerRunning() else { return nil }
        try installer.install(zip: zip, to: app)
        return release.version
    }
}
