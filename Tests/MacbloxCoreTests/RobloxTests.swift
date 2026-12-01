import CoreText
import Foundation
import Testing
@testable import MacbloxCore

@Suite struct ModTests {
    private func install(_ box: Sandbox, _ name: String, _ files: [String: String]) throws {
        for (path, text) in files {
            try box.write(text, to: box.paths.modsDir.appendingPathComponent("\(name)/\(path)"))
        }
    }

    @Test func applyAndRestore() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let mods = ModManager(paths: box.paths, settings: box.settings)
        try install(box, "Cursor", ["content/textures/cursor.png": "modded", "content/new.txt": "new",
                                    "content/avatar/head.mesh": "bad"])
        try install(box, "Off.disabled", ["content/off.txt": "off"])
        #expect(mods.mods().map(\.name) == ["Cursor", "Off"])
        #expect(mods.mods().map(\.isEnabled) == [true, false])

        try mods.applyMods(to: box.app)
        #expect(box.read(box.resource("content/textures/cursor.png")) == "modded")
        #expect(box.read(box.resource("content/new.txt")) == "new")
        #expect(!Files.exists(box.resource("content/avatar/head.mesh")))
        #expect(!Files.exists(box.resource("content/off.txt")))
        #expect(Files.exists(box.paths.modsDir.appendingPathComponent("Cursor/content/avatar/head.mesh")),
                "the user's mod folder is not modified")

        #expect(try mods.restoreResources(of: box.app))
        #expect(box.read(box.resource("content/textures/cursor.png")) == "original")
        #expect(!Files.exists(box.resource("content/new.txt")))
        #expect(!mods.hasResourcesBackup)
    }

    @Test func staleBackupIsNotRestoredOverAnUpdate() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let mods = ModManager(paths: box.paths, settings: box.settings)
        try install(box, "M", ["content/textures/cursor.png": "modded"])
        try mods.applyMods(to: box.app)
        try box.makeRoblox(version: "2.0")
        try box.write("updated", to: box.resource("content/textures/cursor.png"))
        #expect(try !mods.restoreResources(of: box.app))
        #expect(box.read(box.resource("content/textures/cursor.png")) == "updated")
        #expect(!mods.hasResourcesBackup)
    }

    @Test func toggling() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let mods = ModManager(paths: box.paths, settings: box.settings)
        try install(box, "M", ["a": "a"])
        let disabled = try mods.setEnabled(mods.mods()[0], false)
        #expect(disabled.url.lastPathComponent == "M.disabled")
        #expect(mods.mods()[0].isEnabled == false)
        try mods.setEnabled(mods.mods()[0], true)
        #expect(mods.mods()[0].url.lastPathComponent == "M")
        #expect(mods.details(of: mods.mods()[0]).fileCount == 1)
    }

    @Test func customFontRoundTrip() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let mods = ModManager(paths: box.paths, settings: box.settings)
        let source = box.root.appendingPathComponent("Fancy.otf")
        try box.write("font", to: source)
        try mods.setCustomFont(source)
        try mods.applyCustomFont(to: box.app)
        let family = box.resource("content/fonts/families/A.json")
        #expect(box.read(family)?.contains("rbxasset://fonts/CustomFont.otf") == true)
        #expect(Files.exists(box.resource("content/fonts/CustomFont.otf")))
        // Removing the setting must not strand the modified files.
        try mods.clearCustomFont()
        try mods.removeCustomFont(from: box.app)
        #expect(box.read(family)?.contains("rbxasset://fonts/A.otf") == true)
        #expect(!Files.exists(box.resource("content/fonts/CustomFont.otf")))
    }

    @Test func iconBackupRestores() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let mods = ModManager(paths: box.paths, settings: box.settings)
        let icon = box.app.appendingPathComponent(ModManager.builderIconsPath).appendingPathComponent("Font/BuilderIcons-Regular.ttf")
        try mods.backupIconFonts(of: box.app)
        try box.write("tinted", to: icon)
        try mods.restoreIconFonts(of: box.app)
        #expect(box.read(icon) == "regular")
        #expect(!Files.exists(box.paths.iconColorBackupDir))
    }
}

@Suite struct FontColorizerTests {
    @Test func producesAValidColourFont() throws {
        // Any TrueType font shipped with macOS works as input.
        let source = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")
        let output = try FontColorizer.colorize(Data(contentsOf: source), color: RGBColor(hex: "#FF8800")!)
        let provider = try #require(CGDataProvider(data: output as CFData))
        let font = try #require(CGFont(provider))
        let ct = CTFontCreateWithGraphicsFont(font, 12, nil, nil)
        #expect(CTFontCopyTable(ct, CTFontTableTag(kCTFontTableCOLR), []) != nil)
        let palette = try #require(CTFontCopyTable(ct, CTFontTableTag(kCTFontTableCPAL), []) as Data?)
        #expect([UInt8](palette.suffix(4)) == [0x00, 0x88, 0xFF, 0xFF])
        #expect(font.numberOfGlyphs > 100)
        // checkSumAdjustment makes the whole file sum to the OpenType magic number.
        #expect(FontColorizer.checksum([UInt8](output)[...]) == 0xB1B0_AFBA)
    }

    @Test(arguments: [Data(), Data(repeating: 0, count: 64), Data([0, 1, 0, 0, 0xFF, 0xFF, 0, 0, 0, 0, 0, 0])])
    func rejectsGarbage(_ data: Data) {
        #expect(throws: FontColorizer.FontError.self) {
            try FontColorizer.colorize(data, color: RGBColor(r: 0, g: 0, b: 0))
        }
    }

    @Test func hexParsing() {
        #expect(RGBColor(hex: "#0a0B0c") == RGBColor(r: 10, g: 11, b: 12))
        #expect(RGBColor(hex: "FFFFFF")?.hex == "#FFFFFF")
        #expect(RGBColor(hex: "#FFF") == nil)
        #expect(RGBColor(hex: "#GGGGGG") == nil)
    }
}

@Suite struct LogTests {
    @Test func parsesEvents() {
        let job = "0f8e3c9a-1111-2222-3333-444455556666"
        #expect(LogParser.parse("x [FLog::Output] ! Joining game '\(job)' place 920587237 at 10.0.0.1")
                == .joining(placeID: "920587237", jobID: job))
        #expect(LogParser.parse("x [FLog::Network] serverId: 128.116.1.2|53640") == .joined(serverIP: "128.116.1.2", port: "53640"))
        #expect(LogParser.parse("x [FLog::Network] Time to disconnect replication data: 1") == .disconnected)
        #expect(LogParser.parse("x [FLog::SingleSurfaceApp] leaveUGCGameInternal") == .leaving)
        #expect(LogParser.parse("x [FLog::SingleSurfaceApp] returnToLuaApp") == .returnedToApp)
        #expect(LogParser.parse(#"x [FLog::Output] [BloxstrapRPC] {"command":"SetRichPresence"}"#)
                == .message(json: #"{"command":"SetRichPresence"}"#))
        #expect(LogParser.parse("nothing to see") == nil)
    }

    @Test func gameMessagesCannotSpoofEvents() {
        let line = "x [FLog::Output] [BloxstrapRPC] [FLog::SingleSurfaceApp] returnToLuaApp"
        #expect(LogParser.parse(line) == .message(json: "[FLog::SingleSurfaceApp] returnToLuaApp"))
    }

    @Test func tailKeepsPartialLines() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let file = box.paths.robloxLogsDir.appendingPathComponent("a.log")
        try Data("one\ntw".utf8).write(to: file)
        let tail = try LogTail(file: file)
        #expect(tail.readLines() == ["one"])
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("o\nthree\n".utf8))
        try handle.close()
        #expect(tail.readLines() == ["two", "three"])
        #expect(tail.readLines().isEmpty)
    }
}

@Suite struct InstallerTests {
    @Test func locatorValidation() throws {
        let box = try Sandbox(); defer { box.destroy() }
        #expect(RobloxLocator.isValid(box.app))
        #expect(RobloxLocator.version(of: box.app) == "1.0")
        #expect(!RobloxLocator.isValid(box.root))
        let manager = RobloxPathManager(settings: box.settings, paths: box.paths, search: { [] })
        #expect(manager.path == nil)
        try manager.setCustomPath(box.app)
        #expect(manager.path?.path == box.app.path)
        #expect(manager.isCustom)
        #expect(throws: RobloxError.self) { try manager.setCustomPath(box.root) }
    }

    @Test func downloadAddresses() {
        let release = RobloxRelease(version: "1", clientVersionUpload: "version-abc")
        let installer = RobloxInstaller()
        #expect(installer.downloadURL(for: release, architecture: .apple).absoluteString
                == "https://setup-aws.rbxcdn.com/mac/arm64/version-abc-RobloxPlayer.zip")
        #expect(installer.downloadURL(for: release, architecture: .intel).absoluteString
                == "https://setup-aws.rbxcdn.com/mac/version-abc-RobloxPlayer.zip")
    }

    @Test func installReplacesOnlyWithAValidApp() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let installer = RobloxInstaller()
        let work = box.root.appendingPathComponent("work")
        try box.write("junk", to: work.appendingPathComponent("payload/Other.app/file"))
        let bad = work.appendingPathComponent("bad.zip")
        try Shell.check("/usr/bin/ditto", ["-ck", work.appendingPathComponent("payload").path, bad.path])
        #expect(throws: InstallError.self) { try installer.install(zip: bad, to: box.app) }
        #expect(RobloxLocator.version(of: box.app) == "1.0")

        let good = work.appendingPathComponent("good.zip")
        let staged = work.appendingPathComponent("good/RobloxPlayer.app")
        try Files.replace(staged, withCopyOf: box.app)
        let plist: [String: Any] = ["CFBundleIdentifier": AppInfo.robloxBundleID, "CFBundleShortVersionString": "2.0"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: staged.appendingPathComponent("Contents/Info.plist"))
        try Shell.check("/usr/bin/ditto", ["-ck", work.appendingPathComponent("good").path, good.path])
        try installer.install(zip: good, to: box.app)
        #expect(RobloxLocator.version(of: box.app) == "2.0")
    }

    @Test func shortcutsOnlyTouchTheirOwnBundles() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let folder = box.root.appendingPathComponent("Desktop")
        let app = try LaunchShortcut.create(in: folder, icon: nil)
        #expect(LaunchShortcut.exists(in: folder))
        #expect(box.read(app.appendingPathComponent("Contents/MacOS/launch"))?.contains("macblox://launch") == true)
        try LaunchShortcut.remove(from: folder)
        #expect(!Files.exists(app))
        try box.write("mine", to: app.appendingPathComponent("Contents/Info.plist"))
        #expect(throws: ModError.self) { try LaunchShortcut.create(in: folder, icon: nil) }
        try LaunchShortcut.remove(from: folder)
        #expect(Files.exists(app))
    }
}
