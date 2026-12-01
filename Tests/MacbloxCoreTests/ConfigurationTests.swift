import Foundation
import Testing
@testable import MacbloxCore

@Suite struct SettingsTests {
    @Test func defaultsAndRoundTrip() throws {
        let box = try Sandbox(); defer { box.destroy() }
        #expect(box.settings[Settings.fractionalScalingFix])
        #expect(box.settings[Settings.qualityDistance] == 5)
        box.settings[Settings.graphicsAPI] = "vulkan"
        box.settings[Settings.qualityDistance] = 12
        let reloaded = SettingsStore(directory: box.paths.configDir)
        #expect(reloaded[Settings.graphicsAPI] == "vulkan")
        #expect(reloaded[Settings.qualityDistance] == 12)
    }

    @Test func readsAppleBloxFileFormat() throws {
        let box = try Sandbox(); defer { box.destroy() }
        try box.write(#"{"graphics":{"engine":{"label":"Metal","value":"metal"},"quality_distance":[9],"lod":true}}"#,
                      to: box.paths.configDir.appendingPathComponent("engine.json"))
        #expect(box.settings[Settings.graphicsAPI] == "metal")
        #expect(box.settings[Settings.qualityDistance] == 9)
        #expect(box.settings[Settings.levelOfDetail])
    }

    @Test func reportsOnlyRealChanges() throws {
        let box = try Sandbox(); defer { box.destroy() }
        var changes = 0
        box.settings.onChange = { changes += 1 }
        box.settings[Settings.modsEnabled] = true
        box.settings[Settings.modsEnabled] = true
        #expect(changes == 1)
        #expect(SettingsStore(directory: box.paths.configDir)[Settings.modsEnabled], "changes are saved at once")
    }
}

@Suite struct ProfileTests {
    @Test func identifiers() {
        #expect(FlagProfileStore.identifier(for: "  My Cool  Profile! ") == "my-cool-profile")
        #expect(FlagProfileStore.identifier(for: "--a__b--") == "a__b")
        #expect(FlagProfileStore.identifier(for: "../../etc") == "etc")
        #expect(FlagProfileStore.identifier(for: "???") == "")
    }

    @Test func createSelectAndRemoveFlags() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let store = FlagProfileStore(paths: box.paths)
        try store.create(FlagProfile(name: "One", flags: [EditorFlag(flag: "A", value: .int(1))]))
        try store.create(FlagProfile(name: "Two", flags: [EditorFlag(flag: "A", value: .int(2)), EditorFlag(flag: "B", value: .bool(true))]))
        #expect(throws: ProfileError.self) { try store.create(FlagProfile(name: "one")) }
        #expect(throws: ProfileError.self) { try store.create(FlagProfile(name: "!!")) }
        try store.select("Two")
        #expect(store.selectedProfile()?.name == "Two")
        try store.removeFlags(["A"])
        #expect(store.profile(named: "One")?.flags.isEmpty == true)
        #expect(store.profile(named: "Two")?.flags.map(\.flag) == ["B"])
    }
}

@Suite struct FastFlagTests {
    @Test func presetsFollowSettings() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let profiles = FlagProfileStore(paths: box.paths)
        var report = FastFlags.evaluate(settings: box.settings, profiles: profiles)
        #expect(report.flags == ["DFFlagDisableDPIScale": .bool(true)])

        box.settings[Settings.graphicsAPI] = "opengl"
        box.settings[Settings.qualityDistance] = 7
        report = FastFlags.evaluate(settings: box.settings, profiles: profiles)
        #expect(report.flags["FFlagDebugGraphicsPreferOpenGL"] == .bool(true))
        #expect(report.flags["DFIntDebugFRMQualityLevelOverride"] == nil, "slider needs its toggle")

        box.settings[Settings.qualityDistanceToggle] = true
        report = FastFlags.evaluate(settings: box.settings, profiles: profiles)
        #expect(report.flags["DFIntDebugFRMQualityLevelOverride"] == .string("7"))
        #expect(report.invalidPresets.isEmpty)
    }

    @Test func allowlistAndGameProfiles() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let profiles = FlagProfileStore(paths: box.paths)
        try profiles.create(FlagProfile(name: "Main", flags: [
            EditorFlag(flag: "FIntFRMMaxGrassDistance", value: .int(100)),
            EditorFlag(flag: "FFlagNotAllowed", value: .bool(true)),
            EditorFlag(flag: "FIntFRMMinGrassDistance", enabled: false, value: .int(1)),
            EditorFlag(flag: "DFFlagDisableDPIScale", value: .bool(false)),
        ]))
        try profiles.create(FlagProfile(name: "Game", type: .game, games: ["12", "34"], flags: [
            EditorFlag(flag: "FFlagDebugSkyGray", value: .bool(true)),
            EditorFlag(flag: "Bogus", value: .int(1)),
        ]))
        try profiles.select("Main")
        let report = FastFlags.evaluate(settings: box.settings, profiles: profiles)
        #expect(report.flags["FIntFRMMaxGrassDistance"] == .int(100))
        #expect(report.flags["FIntFRMMinGrassDistance"] == nil)
        #expect(report.flags["DFFlagDisableDPIScale"] == .bool(true), "presets win over profiles")
        #expect(report.flags["FFlagDebugSkyGray_PlaceFilter"] == .string("true;12;34"))
        #expect(report.invalidSelectedFlags == ["FFlagNotAllowed"])
        #expect(report.invalidGameProfiles.map(\.profile) == ["Game"])
    }

    @Test func writesAndRemovesClientSettings() throws {
        let box = try Sandbox(); defer { box.destroy() }
        try FastFlags.write(["FFlagDebugSkyGray": .bool(true)], to: box.app)
        let file = FastFlags.settingsDirectory(in: box.app).appendingPathComponent("ClientAppSettings.json")
        #expect(box.read(file) == #"{"FFlagDebugSkyGray":true}"#)
        try FastFlags.remove(from: box.app)
        #expect(!Files.exists(file))
    }
}

@Suite struct LenientJSONTests {
    @Test(arguments: [
        #"{"A": 1, "B": true}"#,
        #""A": 1, "B": true"#,
        "{A: 1, B: true,}",
        "// comment\n{'A': 1 /* x */\n 'B': TRUE}",
        "{\"A\":1\n\"B\":true",
    ])
    func repairs(_ input: String) throws {
        let parsed = try LenientJSON.parseObject(input)
        #expect(parsed.map(\.0) == ["A", "B"])
        #expect(parsed.map(\.1) == [.int(1), .bool(true)])
    }

    @Test(arguments: ["", "   ", "{", #"{"A" 1}"#, #"{"A": "unterminated}"#, "{} trailing", "[1,2]"])
    func rejects(_ input: String) {
        #expect(throws: LenientJSON.ParseError.self) { try LenientJSON.parseObject(input) }
    }

    @Test func deepNestingFailsCleanly() {
        let input = "{\"a\":" + String(repeating: "[", count: 10_000)
        #expect(throws: LenientJSON.ParseError.self) { try LenientJSON.parseObject(input) }
    }
}

@Suite struct SupportTests {
    @Test func redactsSecrets() {
        let secret = "_|WARNING:-DO-NOT-SHARE-THIS.--abc123"
        let samples = [".ROBLOSECURITY=\(secret)", "Cookie: foo=bar", "roblox-player:1+gameinfo:TICKET123+x",
                       "x-csrf-token: abcd", "?privateServerLinkCode=999", "value \(secret)"]
        for sample in samples {
            let redacted = Log.redact(sample)
            for leaked in ["abc123", "foo=bar", "TICKET123", "abcd", "999"] {
                #expect(!redacted.contains(leaked), "\(redacted)")
            }
        }
    }

    @Test func dataDirectoryOverrides() {
        #expect(AppPaths.standard(arguments: ["app", "--data-dir=/tmp/x"], environment: [:]).dataDir.path == "/tmp/x")
        #expect(AppPaths.standard(arguments: [], environment: ["MACBLOX_DATA_DIR": "/tmp/y"]).dataDir.path == "/tmp/y")
        #expect(AppPaths.standard(arguments: [], environment: [:]).dataDir.path.hasSuffix("Application Support/Macblox"))
    }

    @Test func resetRefusesImportantFolders() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let dangerous = AppPaths(dataDir: box.paths.homeDir, homeDir: box.paths.homeDir)
        #expect(throws: ModError.self) { try DataReset.eraseData(paths: dangerous) }
        try box.write("keep", to: box.paths.dataDir.appendingPathComponent("unrelated.txt"))
        try DataReset.eraseData(paths: box.paths)
        #expect(!Files.exists(box.paths.configDir))
        #expect(box.read(box.paths.dataDir.appendingPathComponent("unrelated.txt")) == "keep")
    }

    @Test func exportLeavesOutAccounts() throws {
        let box = try Sandbox(); defer { box.destroy() }
        try box.write("{}", to: box.paths.accountsFile)
        box.settings[Settings.sdkEnabled] = true
        let zip = box.root.appendingPathComponent("out.zip")
        try Diagnostics.export(to: zip, paths: box.paths, report: "r", includeConfig: true, includeLogs: true)
        let listing = try Shell.check("/usr/bin/unzip", ["-l", zip.path]).output
        #expect(listing.contains("summary.txt"))
        #expect(listing.contains("integrations.json"))
        #expect(!listing.contains("accounts.json"))
    }

    @Test func importsAppleBloxData() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let source = AppleBloxImporter.source(homeDir: box.paths.homeDir)
        try box.write(#"{"visual":{"debug_sky":true}}"#, to: source.appendingPathComponent("config/engine.json"))
        try box.write("{}", to: source.appendingPathComponent("config/accounts.json"))
        try box.write("x", to: source.appendingPathComponent("mods/Cool/content/a.png"))
        #expect(AppleBloxImporter.isAvailable(homeDir: box.paths.homeDir))
        try AppleBloxImporter.importData(from: source, to: box.paths)
        box.settings.reload()
        #expect(box.settings[Settings.debugSky])
        #expect(!Files.exists(box.paths.accountsFile))
        #expect(Files.exists(box.paths.modsDir.appendingPathComponent("Cool/content/a.png")))
    }
}
