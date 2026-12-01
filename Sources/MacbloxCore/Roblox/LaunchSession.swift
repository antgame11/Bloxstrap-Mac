import Foundation

/// A problem with FastFlags that the user should decide about before launching.
public struct FlagWarning: Sendable {
    public let title: String
    public let message: String
    public let detail: String
    /// Flags that can be removed from the user's profiles. Empty for preset problems.
    public let removable: [String]
}

public enum FlagWarningChoice: Sendable { case ignore, remove }

/// Everything the launch pipeline needs from the interface.
public protocol LaunchDelegate: Sendable {
    func resolve(_ warning: FlagWarning) async -> FlagWarningChoice
    /// `fraction` is 0...1.
    func progress(_ message: String, fraction: Double) async
    /// Roblox is about to be opened.
    func willStartRoblox() async
    /// Roblox's window is on screen; the launcher can get out of the way.
    func robloxDidOpenWindow() async
    /// Starts the frame rate limit remover and returns a closure that stops it.
    func startVirtualDisplay() async -> (@Sendable () -> Void)
    func notify(_ notice: UserNotice)
}

public struct LaunchOptions: Sendable {
    public var url: String?
    public var checkFlags: Bool
    /// How long to wait to see Roblox's window before assuming it is there.
    public var windowTimeout: Duration
    /// How long to wait for Roblox to create its log file.
    public var logTimeout: Duration
    public var pollInterval: Duration
    /// How long Roblox has to read ClientAppSettings.json before it is deleted.
    public var settingsLifetime: Duration

    public init(url: String? = nil, checkFlags: Bool = true, windowTimeout: Duration = .seconds(20),
                logTimeout: Duration = .seconds(15), pollInterval: Duration = .milliseconds(100),
                settingsLifetime: Duration = .seconds(5)) {
        self.url = url
        self.checkFlags = checkFlags
        self.windowTimeout = windowTimeout
        self.logTimeout = logTimeout
        self.pollInterval = pollInterval
        self.settingsLifetime = settingsLifetime
    }
}

/// One run of Roblox, from preparing files to cleaning them up after it exits.
public final class LaunchSession: @unchecked Sendable {
    public struct Dependencies: Sendable {
        public let paths: AppPaths
        public let settings: SettingsStore
        public let profiles: FlagProfileStore
        public let mods: ModManager
        public let host: RobloxHost
        public let robloxPath: @Sendable () -> URL?
        public let selectRegion: @Sendable (String) async -> RegionSelector.Choice?
        public let makeTracker: @Sendable (@escaping @Sendable () -> Void) -> ActivityTracker
        public let setEntitlements: @Sendable (URL) throws -> Void

        public init(paths: AppPaths, settings: SettingsStore, profiles: FlagProfileStore, mods: ModManager,
                    host: RobloxHost, robloxPath: @escaping @Sendable () -> URL?,
                    selectRegion: @escaping @Sendable (String) async -> RegionSelector.Choice?,
                    makeTracker: @escaping @Sendable (@escaping @Sendable () -> Void) -> ActivityTracker,
                    setEntitlements: @escaping @Sendable (URL) throws -> Void = { try RobloxEntitlements.ensure(on: $0) }) {
            self.paths = paths
            self.settings = settings
            self.profiles = profiles
            self.mods = mods
            self.host = host
            self.robloxPath = robloxPath
            self.selectRegion = selectRegion
            self.makeTracker = makeTracker
            self.setEntitlements = setEntitlements
        }
    }

    private let deps: Dependencies
    private let delegate: LaunchDelegate
    private let options: LaunchOptions
    private let lock = NSLock()
    private var pid: pid_t?
    private var stopRequested = false

    public init(dependencies: Dependencies, delegate: LaunchDelegate, options: LaunchOptions = LaunchOptions()) {
        self.deps = dependencies
        self.delegate = delegate
        self.options = options
    }

    /// Force closes the Roblox this session started.
    public func stop() {
        lock.lock()
        stopRequested = true
        let running = pid
        lock.unlock()
        if let running { deps.host.kill(running) }
    }

    private var shouldStop: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopRequested
    }

    private func step(_ message: String, _ fraction: Double) async throws {
        try Task.checkCancellation()
        await delegate.progress(message, fraction: fraction)
    }

    private func resolve(_ warning: FlagWarning) async throws {
        if await delegate.resolve(warning) == .remove {
            try deps.profiles.removeFlags(Set(warning.removable))
        }
    }

    private func prepareFlags() async throws -> FlagMap {
        try await step("Validating FastFlags...", 0.25)
        var report = FastFlags.evaluate(settings: deps.settings, profiles: deps.profiles)
        guard options.checkFlags else { return report.flags }
        if !report.invalidPresets.isEmpty {
            try await resolve(FlagWarning(
                title: "Outdated presets",
                message: "Some preset flags are no longer valid. Make sure you are on the latest version of \(AppInfo.name).",
                detail: report.invalidPresets.joined(separator: ", "), removable: []))
        }
        if !report.invalidSelectedFlags.isEmpty {
            try await resolve(FlagWarning(
                title: "Invalid flags in selected profile",
                message: "These flags in your current profile are not allowed by Roblox and will have no effect.",
                detail: report.invalidSelectedFlags.joined(separator: "\n"), removable: report.invalidSelectedFlags))
        }
        if !report.invalidGameProfiles.isEmpty {
            let detail = report.invalidGameProfiles
                .map { "\($0.profile.uppercased()):\n" + $0.flags.keys.sorted().joined(separator: "\n") }
                .joined(separator: "\n\n")
            try await resolve(FlagWarning(
                title: "Invalid flags in game profiles",
                message: "Some game-specific profiles contain flags that will have no effect.",
                detail: detail, removable: report.invalidGameProfiles.flatMap { $0.flags.keys }.sorted()))
        }
        report = FastFlags.evaluate(settings: deps.settings, profiles: deps.profiles)
        return report.flags
    }

    /// Signs Roblox while its files are clean, so the signature never covers temporary changes.
    /// A failure is reported and Roblox is opened as it is.
    private func applyEntitlements(to app: URL) throws {
        try deps.mods.restoreResources(of: app)
        try deps.mods.restoreIconFonts(of: app)
        try FastFlags.remove(from: app)
        do {
            try deps.setEntitlements(app)
        } catch {
            Log.error("Couldn't set entitlements: \(error.localizedDescription)", "Launch")
            delegate.notify(UserNotice("Entitlements not set", "Roblox couldn't be re-signed, so it opens unchanged."))
        }
    }

    private func cleanUp(_ app: URL) {
        do {
            let restored = try deps.mods.restoreResources(of: app)
            // Restored separately: icon colours apply even when mods are off.
            try deps.mods.restoreIconFonts(of: app)
            try FastFlags.remove(from: app)
            if restored { delegate.notify(UserNotice("Resources restored", "Roblox has been cleaned of any mods.")) }
        } catch {
            Log.error("Cleanup failed: \(error.localizedDescription)", "Launch")
            delegate.notify(UserNotice("Cleanup failed", "Some Roblox files couldn't be restored. Reinstall Roblox if it misbehaves."))
        }
    }

    /// Runs the whole session and returns once Roblox has exited and its files are restored.
    public func run() async throws {
        let clock = ContinuousClock()
        let requested = clock.now
        try await step("Checking Roblox installation...", 0.10)
        guard let app = deps.robloxPath() else { throw RobloxError.notInstalled }
        let flags = try await prepareFlags()

        var url = options.url
        if let original = url, deps.settings[Settings.regionEnabled] {
            await delegate.progress("Finding a server in your region...", fraction: 0.3)
            if let choice = await deps.selectRegion(original) {
                url = choice.url
                delegate.notify(UserNotice("Region selection", choice.message))
            }
        }

        await deps.host.terminateRunningPlayers()
        var stopDisplay: (@Sendable () -> Void)?
        defer { stopDisplay?() }
        let startedAt: Date
        let process: pid_t
        do {
            if deps.settings[Settings.setEntitlements] {
                try await step("Setting entitlements...", 0.30)
                try applyEntitlements(to: app)
            }
            try await step("Writing FastFlags configuration...", 0.35)
            try FastFlags.write(flags, to: app)

            // Icon fonts are saved before mods so the backup holds Roblox's originals.
            try await step("Creating backups...", 0.50)
            try deps.mods.restoreResources(of: app)
            try deps.mods.restoreIconFonts(of: app)
            try deps.mods.backupIconFonts(of: app)

            if deps.settings[Settings.modsEnabled] {
                try await step("Applying mods...", 0.60)
                try deps.mods.applyMods(to: app)
            }
            try await step("Applying custom font...", 0.70)
            try deps.mods.applyCustomFont(to: app)
            // Applied after mods so the chosen colour wins over a mod's icons.
            try await step("Applying icon colour...", 0.80)
            try deps.mods.applyIconColor(to: app)

            try await step("Starting Roblox...", 1.0)
            if deps.settings[Settings.fpsCapRemoval] { stopDisplay = await delegate.startVirtualDisplay() }
            try Task.checkCancellation()
            await delegate.willStartRoblox()
            // File creation times have coarser precision than Date.
            startedAt = Date().addingTimeInterval(-3)
            process = try await deps.host.start(app: app, url: url, legacyResolution: deps.settings[Settings.legacyResolution])
            Log.info("Roblox opened \(clock.now - requested) after the launch began", "Launch")
        } catch {
            cleanUp(app)
            throw error
        }

        let stopNow = lock.withLock {
            pid = process
            return stopRequested
        }
        if stopNow { deps.host.kill(process) }

        await watch(pid: process, app: app, since: startedAt)
        cleanUp(app)
    }

    private func watch(pid: pid_t, app: URL, since: Date) async {
        let tracker = deps.makeTracker { [weak self] in self?.stop() }
        await tracker.started()

        let clock = ContinuousClock()
        let started = clock.now
        var tail: LogTail?
        var settingsRemoved = false
        var gaveUpOnLog = false
        var windowOpened = false
        let (events, feed) = AsyncStream.makeStream(of: GameEvent.self)
        // Network lookups run beside the polling loop so a slow request never delays exit detection.
        let consumer = Task { for await event in events { await tracker.handle(event) } }

        while true {
            let alive = deps.host.isAlive(pid) && !shouldStop
            if alive, !windowOpened,
               deps.host.hasOpenWindow(pid) || clock.now - started > options.windowTimeout {
                windowOpened = true
                await delegate.robloxDidOpenWindow()
            }
            if tail == nil, !gaveUpOnLog {
                if let file = RobloxLogs.newestFile(in: deps.paths.robloxLogsDir, createdAfter: since) {
                    Log.info("Watching \(file.lastPathComponent)", "Launch")
                    tail = try? LogTail(file: file)
                } else if clock.now - started > options.logTimeout {
                    gaveUpOnLog = true
                    delegate.notify(UserNotice("Activity tracking unavailable", "No new Roblox log file was found."))
                }
            }
            for line in tail?.readLines() ?? [] {
                if let event = LogParser.parse(line) { feed.yield(event) }
            }
            if !settingsRemoved, clock.now - started > options.settingsLifetime {
                try? FastFlags.remove(from: app)
                settingsRemoved = true
            }
            if !alive { break }
            if (try? await Task.sleep(for: options.pollInterval)) == nil { break }
        }
        feed.finish()
        await consumer.value
        await tracker.ended()
    }
}
