import Foundation

public struct Mod: Equatable, Sendable {
    public let name: String
    public let url: URL
    public let isEnabled: Bool
}

public struct ModDetails: Equatable, Sendable {
    public let fileCount: Int
    public let bytes: Int64
    public let previews: [URL]
}

public final class ModManager: @unchecked Sendable {
    private static let disabledSuffix = ".disabled"
    private let paths: AppPaths
    private let settings: SettingsStore

    public init(paths: AppPaths, settings: SettingsStore) {
        self.paths = paths
        self.settings = settings
    }

    // MARK: - Library

    public func mods() -> [Mod] {
        Files.contents(paths.modsDir)
            .filter { Files.isDirectory($0) }
            .map { url in
                let folder = url.lastPathComponent
                let disabled = folder.hasSuffix(Self.disabledSuffix)
                let name = disabled ? String(folder.dropLast(Self.disabledSuffix.count)) : folder
                return Mod(name: name, url: url, isEnabled: !disabled)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @discardableResult
    public func setEnabled(_ mod: Mod, _ enabled: Bool) throws -> Mod {
        guard mod.isEnabled != enabled else { return mod }
        let folder = enabled ? mod.name : mod.name + Self.disabledSuffix
        let destination = paths.modsDir.appendingPathComponent(folder, isDirectory: true)
        try Files.fm.moveItem(at: mod.url, to: destination)
        return Mod(name: mod.name, url: destination, isEnabled: enabled)
    }

    /// Copies a dropped folder into the mods library.
    public func install(_ folder: URL) throws {
        guard Files.isDirectory(folder) else { throw ModError(message: "Mods are folders. Unzip the download first.") }
        let destination = paths.modsDir.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
        guard !Files.exists(destination) else { throw ModError(message: "A mod named \(folder.lastPathComponent) already exists.") }
        try Files.createDirectory(paths.modsDir)
        try Files.fm.copyItem(at: folder, to: destination)
    }

    public func details(of mod: Mod) -> ModDetails {
        var bytes: Int64 = 0
        var previews: [URL] = []
        let files = Files.relativeFiles(in: mod.url)
        for relative in files {
            let url = mod.url.appendingPathComponent(relative)
            let size = (try? Files.fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            bytes += size ?? 0
            if previews.count < 3, ["png", "jpg", "jpeg", "webp"].contains(url.pathExtension.lowercased()) {
                previews.append(url)
            }
        }
        return ModDetails(fileCount: files.count, bytes: bytes, previews: previews)
    }

    // MARK: - Resources backup

    private var backupDir: URL { paths.modsCacheDir.appendingPathComponent("Resources", isDirectory: true) }
    private var backupInfoFile: URL { paths.modsCacheDir.appendingPathComponent("backup.json") }

    private struct BackupInfo: Codable {
        var app: String
        var version: String
    }

    public var hasResourcesBackup: Bool { Files.exists(backupDir) }

    /// True when a backup belongs to this installation and Roblox hasn't been updated since.
    private func backupMatches(_ app: URL) -> Bool {
        guard let info = JSONFile.read(BackupInfo.self, from: backupInfoFile) else { return false }
        return info.app == app.path && info.version == RobloxLocator.version(of: app) ?? ""
    }

    private func createBackup(of app: URL) throws {
        if hasResourcesBackup {
            if backupMatches(app) { return }
            Log.warn("Discarding a Resources backup made for a different Roblox version", "Mods")
            try Files.remove(backupDir)
        }
        try Files.createDirectory(paths.modsCacheDir)
        // Copied under a temporary name so an interrupted copy is never mistaken for a backup.
        let partial = paths.modsCacheDir.appendingPathComponent("Resources.partial", isDirectory: true)
        try Files.replace(partial, withCopyOf: app.appendingPathComponent("Contents/Resources"))
        try JSONFile.write(BackupInfo(app: app.path, version: RobloxLocator.version(of: app) ?? ""), to: backupInfoFile)
        try Files.fm.moveItem(at: partial, to: backupDir)
    }

    // MARK: - Applying

    static func isMeshFile(_ name: String) -> Bool {
        (name as NSString).pathExtension.lowercased().hasSuffix("mesh")
    }

    /// Merges every enabled mod into Roblox's Resources folder. Mesh files are never copied.
    public func applyMods(to app: URL) throws {
        let enabled = mods().filter(\.isEnabled)
        guard !enabled.isEmpty else {
            Log.info("No mods to apply.", "Mods")
            return
        }
        try createBackup(of: app)
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        for mod in enabled {
            Log.info("Applying mod \(mod.name)", "Mods")
            for child in Files.contents(mod.url) {
                try Files.merge(child, into: resources.appendingPathComponent(child.lastPathComponent), excluding: Self.isMeshFile)
            }
        }
    }

    /// Puts Roblox's original Resources back. Returns true when something was restored.
    @discardableResult
    public func restoreResources(of app: URL) throws -> Bool {
        try removeCustomFont(from: app)
        guard hasResourcesBackup else { return false }
        guard backupMatches(app) else {
            // Roblox replaced its files, so the old backup must not be written over them.
            try Files.remove(backupDir)
            return false
        }
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        let aside = resources.deletingLastPathComponent().appendingPathComponent("Resources.\(AppInfo.name)-old")
        try Files.remove(aside)
        try Files.fm.moveItem(at: resources, to: aside)
        do {
            try Files.fm.copyItem(at: backupDir, to: resources)
        } catch {
            try? Files.remove(resources)
            try? Files.fm.moveItem(at: aside, to: resources)
            throw error
        }
        try Files.remove(aside)
        try Files.remove(backupDir)
        return true
    }

    // MARK: - Custom font

    public static let fontExtensions = ["ttf", "otf", "ttc"]
    private var fontBackupDir: URL { paths.fontsCacheDir.appendingPathComponent("families", isDirectory: true) }

    private func cachedFont(extension ext: String) -> URL {
        paths.fontsCacheDir.appendingPathComponent("CustomFont.\(ext)")
    }

    /// Stores a copy of the chosen font so it survives the original being moved.
    public func setCustomFont(_ source: URL) throws {
        let ext = source.pathExtension.lowercased()
        guard Self.fontExtensions.contains(ext) else { throw ModError(message: "Choose a .ttf, .otf or .ttc font.") }
        for other in Self.fontExtensions { try Files.remove(cachedFont(extension: other)) }
        try Files.replace(cachedFont(extension: ext), withCopyOf: source)
        settings[Settings.customFont] = source.path
    }

    public func clearCustomFont() throws {
        for ext in Self.fontExtensions { try Files.remove(cachedFont(extension: ext)) }
        settings[Settings.customFont] = nil
    }

    public func applyCustomFont(to app: URL) throws {
        guard let chosen = settings[Settings.customFont] else { return }
        let ext = (chosen as NSString).pathExtension.lowercased()
        let cached = cachedFont(extension: ext)
        guard Files.exists(cached) else {
            Log.error("Could not find the cached custom font.", "Mods")
            return
        }
        let fonts = app.appendingPathComponent("Contents/Resources/content/fonts", isDirectory: true)
        let families = fonts.appendingPathComponent("families", isDirectory: true)
        guard Files.isDirectory(families) else {
            Log.error("Could not find the Roblox fonts folder.", "Mods")
            return
        }
        if !Files.exists(fontBackupDir) {
            try Files.replace(fontBackupDir, withCopyOf: families)
        }
        try Files.replace(fonts.appendingPathComponent("CustomFont.\(ext)"), withCopyOf: cached)
        for file in Files.contents(families) where file.pathExtension == "json" {
            guard var family = JSONFile.read([String: JSONValue].self, from: file),
                  let faces = family["faces"]?.arrayValue else { continue }
            family["faces"] = .array(faces.map { face in
                guard var object = face.objectValue else { return face }
                object["assetId"] = .string("rbxasset://fonts/CustomFont.\(ext)")
                return .object(object)
            })
            try JSONFile.write(family, to: file, pretty: false)
        }
        Log.info("Added custom font", "Mods")
    }

    public func removeCustomFont(from app: URL) throws {
        guard Files.exists(fontBackupDir) else { return }
        let fonts = app.appendingPathComponent("Contents/Resources/content/fonts", isDirectory: true)
        let families = fonts.appendingPathComponent("families", isDirectory: true)
        // Without our font in place Roblox has been reinstalled, so the backup is stale.
        let installed = Self.fontExtensions
            .map { fonts.appendingPathComponent("CustomFont.\($0)") }
            .filter { Files.exists($0) }
        if !installed.isEmpty {
            try Files.replace(families, withCopyOf: fontBackupDir)
            for font in installed { try Files.remove(font) }
            Log.info("Removed custom font", "Mods")
        }
        try Files.remove(fontBackupDir)
    }

    // MARK: - Icon colour

    public static let builderIconsPath = "Contents/Resources/ExtraContent/LuaPackages/Packages/_Index/BuilderIcons/BuilderIcons"

    private func builderIcons(in app: URL) -> URL { app.appendingPathComponent(Self.builderIconsPath, isDirectory: true) }

    /// Saves the original icon fonts. Must run before mods are applied.
    public func backupIconFonts(of app: URL) throws {
        guard !Files.exists(paths.iconColorBackupDir) else { return }
        let source = builderIcons(in: app)
        guard Files.isDirectory(source.appendingPathComponent("Font")) else { return }
        let partial = paths.cacheDir.appendingPathComponent("icon-color-backup.partial", isDirectory: true)
        try Files.remove(partial)
        try Files.createDirectory(partial)
        for item in ["Font", "BuilderIcons.json"] {
            try Files.replace(partial.appendingPathComponent(item), withCopyOf: source.appendingPathComponent(item))
        }
        try Files.fm.moveItem(at: partial, to: paths.iconColorBackupDir)
    }

    public func applyIconColor(to app: URL) throws {
        guard settings[Settings.iconColorEnabled] else { return }
        let cache = paths.iconColorCacheDir
        guard Files.exists(cache.appendingPathComponent("Font/BuilderIcons-Regular.otf")) else {
            Log.warn("Icon colour is enabled but no coloured fonts have been generated", "Mods")
            return
        }
        let target = builderIcons(in: app)
        try Files.merge(cache.appendingPathComponent("Font"), into: target.appendingPathComponent("Font"))
        try Files.replace(target.appendingPathComponent("BuilderIcons.json"),
                          withCopyOf: cache.appendingPathComponent("BuilderIcons.json"))
        Log.info("Applied custom icon colour", "Mods")
    }

    public func restoreIconFonts(of app: URL) throws {
        let backup = paths.iconColorBackupDir
        guard Files.exists(backup) else { return }
        let target = builderIcons(in: app)
        if Files.isDirectory(target) {
            try Files.replace(target.appendingPathComponent("Font"), withCopyOf: backup.appendingPathComponent("Font"))
            try Files.replace(target.appendingPathComponent("BuilderIcons.json"),
                              withCopyOf: backup.appendingPathComponent("BuilderIcons.json"))
        }
        try Files.remove(backup)
    }

    /// Generates coloured copies of Roblox's icon fonts in the cache.
    public func generateIconColor(_ hex: String, from app: URL) throws {
        guard let color = RGBColor(hex: hex) else { throw ModError(message: "Invalid colour: \(hex)") }
        // Colour from the pristine backup when one exists, so an already coloured font is never the source.
        let original = Files.exists(paths.iconColorBackupDir) ? paths.iconColorBackupDir : builderIcons(in: app)
        let sources = ["Regular", "Filled"].map {
            (original.appendingPathComponent("Font/BuilderIcons-\($0).ttf"), "BuilderIcons-\($0).otf")
        }
        guard sources.allSatisfy({ Files.exists($0.0) }) else {
            throw ModError(message: "BuilderIcons fonts weren't found. Roblox may need to be updated.")
        }
        var outputs: [(String, Data)] = []
        for (source, name) in sources {
            outputs.append((name, try FontColorizer.colorize(Data(contentsOf: source), color: color)))
        }
        try Files.remove(paths.iconColorCacheDir)
        for (name, data) in outputs {
            try Files.writeAtomically(data, to: paths.iconColorCacheDir.appendingPathComponent("Font/\(name)"))
        }
        let assetBase = "rbxasset://LuaPackages/Packages/_Index/BuilderIcons/BuilderIcons/Font/"
        func face(_ name: String, _ weight: Int, _ file: String) -> JSONValue {
            .object(["name": .string(name), "weight": .int(weight), "style": .string("normal"),
                     "assetId": .string(assetBase + file)])
        }
        let manifest: [String: JSONValue] = [
            "name": .string("Builder Icons"),
            "loadStrategy": .string("sameFamilyOnly"),
            "faces": .array([face("Regular", 400, "BuilderIcons-Regular.otf"), face("Bold", 700, "BuilderIcons-Filled.otf")]),
        ]
        try JSONFile.write(manifest, to: paths.iconColorCacheDir.appendingPathComponent("BuilderIcons.json"))
    }

    public func removeIconColorCache() throws {
        try Files.remove(paths.iconColorCacheDir)
    }
}

public struct ModError: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}
