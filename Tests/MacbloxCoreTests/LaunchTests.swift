import CoreGraphics
import Foundation
import Testing
@testable import MacbloxCore

/// Stands in for Roblox: writes a log, then "exits" when told to.
private final class FakeHost: RobloxHost, @unchecked Sendable {
    private let lock = NSLock()
    private var alive = false
    private(set) var killed = false
    private(set) var startedURL: String?
    private(set) var observed: [String: String] = [:]
    let box: Sandbox
    let logLines: [String]
    let lifetime: Duration
    var failure: Error?
    var showsWindow = true

    init(box: Sandbox, logLines: [String] = [], lifetime: Duration = .milliseconds(300)) {
        self.box = box
        self.logLines = logLines
        self.lifetime = lifetime
    }

    func terminateRunningPlayers() async {}

    func start(app: URL, url: String?, legacyResolution: Bool) async throws -> pid_t {
        // Snapshot what Roblox would see at launch.
        lock.withLock {
            startedURL = url
            observed["cursor"] = box.read(box.resource("content/textures/cursor.png"))
            observed["flags"] = box.read(FastFlags.settingsDirectory(in: app).appendingPathComponent("ClientAppSettings.json"))
        }
        if let failure { throw failure }
        try box.write(logLines.joined(separator: "\n") + "\n", to: box.paths.robloxLogsDir.appendingPathComponent("p.log"))
        lock.withLock { alive = true }
        Task {
            try? await Task.sleep(for: lifetime)
            lock.withLock { alive = false }
        }
        return 4242
    }

    func isAlive(_ pid: pid_t) -> Bool { lock.withLock { alive } }
    func hasOpenWindow(_ pid: pid_t) -> Bool { showsWindow }
    func kill(_ pid: pid_t) { lock.withLock { alive = false; killed = true } }
}

private final class Recorder: LaunchDelegate, PresenceSink, @unchecked Sendable {
    private let lock = NSLock()
    private var _messages: [String] = []
    private var _notices: [UserNotice] = []
    private var _presences: [Presence] = []
    private var _stops = 0
    private var _warnings: [FlagWarning] = []
    private var _windowsOpened = 0
    var choice = FlagWarningChoice.ignore
    var windowsOpened: Int { lock.withLock { _windowsOpened } }

    var messages: [String] { lock.withLock { _messages } }
    var notices: [UserNotice] { lock.withLock { _notices } }
    var presences: [Presence] { lock.withLock { _presences } }
    var stops: Int { lock.withLock { _stops } }
    var warnings: [FlagWarning] { lock.withLock { _warnings } }

    func resolve(_ warning: FlagWarning) async -> FlagWarningChoice { lock.withLock { _warnings.append(warning); return choice } }
    func progress(_ message: String, fraction: Double) async { lock.withLock { _messages.append(message) } }
    func willStartRoblox() async {}
    func robloxDidOpenWindow() async { lock.withLock { _windowsOpened += 1 } }
    func startVirtualDisplay() async -> (@Sendable () -> Void) { {} }
    func notify(_ notice: UserNotice) { lock.withLock { _notices.append(notice) } }
    func set(_ presence: Presence) { lock.withLock { _presences.append(presence) } }
    func stop() { lock.withLock { _stops += 1 } }
}

private func session(_ box: Sandbox, _ host: FakeHost, _ recorder: Recorder, transport: FakeTransport,
                     url: String? = nil, installed: Bool = true,
                     windowTimeout: Duration = .seconds(20),
                     sign: @escaping @Sendable (URL) throws -> Void = { _ in }) -> LaunchSession {
    let api = RobloxAPI(transport: transport)
    let app = box.app
    let dependencies = LaunchSession.Dependencies(
        paths: box.paths, settings: box.settings, profiles: FlagProfileStore(paths: box.paths),
        mods: ModManager(paths: box.paths, settings: box.settings), host: host,
        robloxPath: { installed ? app : nil }, selectRegion: { _ in nil },
        makeTracker: { close in
            ActivityTracker(settings: box.settings, api: api, presence: recorder,
                            notify: { recorder.notify($0) }, closeRoblox: close)
        }, setEntitlements: sign)
    return LaunchSession(dependencies: dependencies, delegate: recorder, options: LaunchOptions(
        url: url, windowTimeout: windowTimeout, logTimeout: .milliseconds(200), pollInterval: .milliseconds(10),
        settingsLifetime: .milliseconds(100)))
}

private final class Observed: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [String] = []
    var values: [String] { lock.withLock { _values } }
    func add(_ text: String, _ flag: Bool) { lock.withLock { _values.append("\(text) \(flag)") } }
}

@Suite struct LaunchTests {
    private let job = "0f8e3c9a-1111-2222-3333-444455556666"

    private func transport() -> FakeTransport {
        let t = FakeTransport()
        t.on("universes/v1/places/99", #"{"universeId":7}"#)
        t.on("v1/games?universeIds=7", #"{"data":[{"id":7,"rootPlaceId":99,"name":"Obby","creator":{"name":"Ann"}}]}"#)
        t.on("games/icons", #"{"data":[{"targetId":7,"imageUrl":"https://icon"}]}"#)
        t.on("ipinfo.io/1.2.3.4", #"{"city":"Paris","region":"IDF","country":"FR"}"#)
        return t
    }

    @Test func backgroundCopyIsNotAClient() {
        let listing = """
          101 /Applications/Roblox.app/Contents/MacOS/RobloxPlayer -launchToTray
          202 /Applications/Roblox.app/Contents/MacOS/RobloxPlayer
          303 /Users/a b/Roblox.app/Contents/MacOS/RobloxPlayer -AppleMagnifiedMode YES

        """
        #expect(RobloxProcesses.foregroundPIDs(in: listing) == [202, 303])
        #expect(RobloxProcesses.foregroundPIDs(in: "") == [])
    }

    @Test(arguments: [true, false])
    func entitlementsAreSetOnCleanFilesOnlyWhenWanted(wanted: Bool) async throws {
        let box = try Sandbox(); defer { box.destroy() }
        box.settings[Settings.setEntitlements] = wanted
        box.settings[Settings.modsEnabled] = true
        try box.write("modded", to: box.paths.modsDir.appendingPathComponent("M/content/textures/cursor.png"))
        let seen = Observed()
        try await session(box, FakeHost(box: box), Recorder(), transport: transport(), sign: { app in
            seen.add(box.read(box.resource("content/textures/cursor.png")) ?? "",
                     Files.exists(FastFlags.settingsDirectory(in: app)))
        }).run()
        #expect(seen.values == (wanted ? ["original false"] : []))
    }

    @Test func failingToSignStillLaunches() async throws {
        let box = try Sandbox(); defer { box.destroy() }
        box.settings[Settings.setEntitlements] = true
        let host = FakeHost(box: box)
        let recorder = Recorder()
        try await session(box, host, recorder, transport: transport(),
                          sign: { _ in throw RobloxError.notInstalled }).run()
        #expect(!host.observed.isEmpty)
        #expect(recorder.notices.contains { $0.title == "Entitlements not set" })
    }

    @Test func signingGivesExactlyTheseEntitlements() throws {
        let box = try Sandbox(); defer { box.destroy() }
        // codesign needs a real program to sign.
        let binary = box.app.appendingPathComponent("Contents/MacOS/RobloxPlayer")
        try Files.replace(binary, withCopyOf: URL(fileURLWithPath: "/usr/bin/true"))
        let plist: [String: Any] = ["CFBundleIdentifier": AppInfo.robloxBundleID, "CFBundleExecutable": "RobloxPlayer"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: box.app.appendingPathComponent("Contents/Info.plist"))

        #expect(!RobloxEntitlements.areSet(on: box.app))
        #expect(try RobloxEntitlements.ensure(on: box.app))
        #expect(RobloxEntitlements.areSet(on: box.app))
        #expect(RobloxEntitlements.current(of: box.app)?.count == 4)
        #expect(try !RobloxEntitlements.ensure(on: box.app), "already signed")
        #expect(box.read(box.resource("content/textures/cursor.png")) == "original")
        let leftovers = try Files.fm.contentsOfDirectory(atPath: box.root.path).filter { $0.contains("signing") }
        #expect(leftovers.isEmpty)
    }

    @Test func crashHandlerLogsAreNotWatched() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let began = Date().addingTimeInterval(-3)
        let logs = box.paths.robloxLogsDir
        try box.write("client", to: logs.appendingPathComponent("v_Player_a_last.log"))
        try box.write("crash", to: logs.appendingPathComponent("v_Player_b_CrashHandler_last.log"))
        #expect(RobloxLogs.newestFile(in: logs, createdAfter: began)?.lastPathComponent == "v_Player_a_last.log")
    }

    @Test func onlyAnOrdinaryClientWindowCounts() {
        func window(pid: Int, layer: Int = 0, width: Double = 800, height: Double = 600) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
             kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": width, "Height": height]]
        }
        let others = [window(pid: 2), window(pid: 1, layer: 25), window(pid: 1, width: 60, height: 20)]
        #expect(!RobloxProcesses.hasClientWindow(in: others, pid: 1))
        #expect(RobloxProcesses.hasClientWindow(in: others + [window(pid: 1)], pid: 1))
    }

    @Test(arguments: [true, false])
    func reportsTheWindowOnlyWhenItAppears(appears: Bool) async throws {
        let box = try Sandbox(); defer { box.destroy() }
        let host = FakeHost(box: box)
        host.showsWindow = appears
        let recorder = Recorder()
        try await session(box, host, recorder, transport: transport()).run()
        #expect(recorder.windowsOpened == (appears ? 1 : 0))
    }

    @Test func stopsWaitingForAWindowItCannotSee() async throws {
        let box = try Sandbox(); defer { box.destroy() }
        let host = FakeHost(box: box)
        host.showsWindow = false
        let recorder = Recorder()
        try await session(box, host, recorder, transport: transport(), windowTimeout: .milliseconds(50)).run()
        #expect(recorder.windowsOpened == 1)
    }

    @Test func fullSession() async throws {
        let box = try Sandbox(); defer { box.destroy() }
        box.settings[Settings.modsEnabled] = true
        box.settings[Settings.rpcJoining] = true
        try box.write("modded", to: box.paths.modsDir.appendingPathComponent("M/content/textures/cursor.png"))
        let host = FakeHost(box: box, logLines: [
            "t [FLog::Output] ! Joining game '\(job)' place 99 at 10.0.0.1",
            "t [FLog::Network] serverId: 1.2.3.4|5000",
        ])
        let recorder = Recorder()
        try await session(box, host, recorder, transport: transport()).run()

        #expect(host.observed["cursor"] == "modded", "mods are in place at launch")
        #expect(host.observed["flags"]?.contains("DFFlagDisableDPIScale") == true)
        #expect(box.read(box.resource("content/textures/cursor.png")) == "original", "restored after exit")
        #expect(!Files.exists(FastFlags.settingsDirectory(in: box.app)))

        #expect(recorder.presences.contains { $0.details == "Obby" && $0.buttons.count == 2 })
        #expect(recorder.notices.contains { $0.body.contains("Paris, IDF, FR") })
        #expect(recorder.stops == 1)
        #expect(recorder.windowsOpened == 1)
    }

    @Test func failedStartRestoresFiles() async throws {
        let box = try Sandbox(); defer { box.destroy() }
        box.settings[Settings.modsEnabled] = true
        try box.write("modded", to: box.paths.modsDir.appendingPathComponent("M/content/textures/cursor.png"))
        let host = FakeHost(box: box)
        host.failure = RobloxError.processNotFound
        await #expect(throws: RobloxError.self) {
            try await session(box, host, Recorder(), transport: transport()).run()
        }
        #expect(box.read(box.resource("content/textures/cursor.png")) == "original")
        #expect(!Files.exists(FastFlags.settingsDirectory(in: box.app)))
    }

    @Test func missingRobloxTouchesNothing() async throws {
        let box = try Sandbox(); defer { box.destroy() }
        let host = FakeHost(box: box)
        await #expect(throws: RobloxError.self) {
            try await session(box, host, Recorder(), transport: transport(), installed: false).run()
        }
        #expect(host.observed.isEmpty)
    }

    @Test func removingInvalidFlagsAndDisablingDesktopApp() async throws {
        let box = try Sandbox(); defer { box.destroy() }
        box.settings[Settings.disableDesktopApp] = true
        let profiles = FlagProfileStore(paths: box.paths)
        try profiles.create(FlagProfile(name: "P", flags: [EditorFlag(flag: "Nope", value: .int(1))]))
        let host = FakeHost(box: box, logLines: ["t [FLog::SingleSurfaceApp] returnToLuaApp"], lifetime: .seconds(30))
        let recorder = Recorder()
        recorder.choice = .remove
        try await session(box, host, recorder, transport: transport()).run()
        #expect(recorder.warnings.first?.removable == ["Nope"])
        #expect(profiles.profile(named: "P")?.flags.isEmpty == true)
        #expect(host.killed)
    }
}
