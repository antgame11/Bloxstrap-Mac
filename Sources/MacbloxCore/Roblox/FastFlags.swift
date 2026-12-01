import Foundation

public typealias FlagMap = [String: JSONValue]

public struct FlagReport: Equatable, Sendable {
    public struct ProfileIssue: Equatable, Sendable {
        public let profile: String
        public let flags: FlagMap
    }

    /// Flags that will be written to ClientAppSettings.json.
    public var flags: FlagMap = [:]
    /// Presets that rely on a flag Roblox no longer allows.
    public var invalidPresets: [String] = []
    /// Disallowed flags in the selected profile.
    public var invalidSelectedFlags: [String] = []
    /// Disallowed flags in per-game profiles.
    public var invalidGameProfiles: [ProfileIssue] = []
}

public enum FastFlags {
    /// Roblox ignores local FastFlags that are not on its allowlist.
    public static let allowed: Set<String> = [
        // Geometry
        "DFIntCSGLevelOfDetailSwitchingDistance",
        "DFIntCSGLevelOfDetailSwitchingDistanceL12",
        "DFIntCSGLevelOfDetailSwitchingDistanceL23",
        "DFIntCSGLevelOfDetailSwitchingDistanceL34",
        // Rendering
        "FFlagHandleAltEnterFullscreenManually",
        "DFFlagTextureQualityOverrideEnabled",
        "DFIntTextureQualityOverride",
        "FIntDebugForceMSAASamples",
        "DFFlagDisableDPIScale",
        "FFlagDebugGraphicsPreferD3D11",
        "FFlagDebugSkyGray",
        "DFFlagDebugPauseVoxelizer",
        "DFIntDebugFRMQualityLevelOverride",
        "DFIntDebugDynamicRenderKiloPixels",
        "FIntFRMMaxGrassDistance",
        "FIntFRMMinGrassDistance",
        "FFlagDebugGraphicsPreferVulkan",
        "FFlagDebugGraphicsPreferOpenGL",
        "FFlagDebugGraphicsDisableMetal",
        "FFlagDebugGraphicsPreferMetal",
        // User interface
        "FIntGrassMovementReducedMotionFactor",
    ]

    struct Preset {
        let name: String
        let flags: [(String, JSONValue)]
        let isActive: (SettingsStore) -> Bool
    }

    static func presets(_ settings: SettingsStore) -> [Preset] {
        [
            Preset(name: "Graphics API (OpenGL)",
                   flags: [("FFlagDebugGraphicsDisableMetal", .bool(true)), ("FFlagDebugGraphicsPreferOpenGL", .bool(true))],
                   isActive: { $0[Settings.graphicsAPI] == "opengl" }),
            Preset(name: "Graphics API (Metal)",
                   flags: [("FFlagDebugGraphicsPreferMetal", .bool(true))],
                   isActive: { $0[Settings.graphicsAPI] == "metal" }),
            Preset(name: "Graphics API (Vulkan)",
                   flags: [("FFlagDebugGraphicsPreferVulkan", .bool(true)), ("FFlagDebugGraphicsDisableMetal", .bool(true))],
                   isActive: { $0[Settings.graphicsAPI] == "vulkan" }),
            Preset(name: "Graphics Quality",
                   flags: [("DFIntDebugFRMQualityLevelOverride", .string(String(settings[Settings.qualityDistance])))],
                   isActive: { $0[Settings.qualityDistanceToggle] }),
            Preset(name: "Level-of-detail",
                   flags: [("DFIntCSGLevelOfDetailSwitchingDistance", .int(0)), ("DFIntCSGLevelOfDetailSwitchingDistanceL12", .int(0))],
                   isActive: { $0[Settings.levelOfDetail] }),
            Preset(name: "Fractional Scaling",
                   flags: [("DFFlagDisableDPIScale", .bool(true))],
                   isActive: { $0[Settings.fractionalScalingFix] }),
            Preset(name: "Debug Sky",
                   flags: [("FFlagDebugSkyGray", .bool(true))],
                   isActive: { $0[Settings.debugSky] }),
        ]
    }

    public static func partition(_ flags: FlagMap) -> (valid: FlagMap, invalid: FlagMap) {
        (flags.filter { allowed.contains($0.key) }, flags.filter { !allowed.contains($0.key) })
    }

    private static func enabledFlags(_ profile: FlagProfile) -> FlagMap {
        Dictionary(profile.flags.filter(\.enabled).map { ($0.flag, $0.value) }, uniquingKeysWith: { _, new in new })
    }

    /// Combines preset flags, the selected profile and every per-game profile. Presets win over profiles.
    public static func evaluate(settings: SettingsStore, profiles: FlagProfileStore) -> FlagReport {
        var report = FlagReport()
        let all = profiles.all()

        var custom: FlagMap = [:]
        if let selected = profiles.selectedProfile(among: all), selected.type == .default {
            let (valid, invalid) = partition(enabledFlags(selected))
            custom = valid
            report.invalidSelectedFlags = invalid.keys.sorted()
        }

        for profile in all where profile.type == .game {
            let (valid, invalid) = partition(enabledFlags(profile))
            if !invalid.isEmpty {
                report.invalidGameProfiles.append(.init(profile: profile.name, flags: invalid))
            }
            let games = (profile.games ?? []).filter { !$0.isEmpty }
            guard !games.isEmpty else { continue }
            for (flag, value) in valid where !flag.hasSuffix("_PlaceFilter") {
                custom["\(flag)_PlaceFilter"] = .string("\(value.plainDescription);\(games.joined(separator: ";"))")
            }
        }

        var presetFlags: FlagMap = [:]
        for preset in presets(settings) where preset.isActive(settings) {
            if preset.flags.contains(where: { !allowed.contains($0.0) }) {
                report.invalidPresets.append(preset.name)
            }
            for (flag, value) in preset.flags where allowed.contains(flag) {
                presetFlags[flag] = value
            }
        }

        report.flags = custom.merging(presetFlags) { _, preset in preset }
        return report
    }

    public static func settingsDirectory(in app: URL) -> URL {
        app.appendingPathComponent("Contents/MacOS/ClientSettings", isDirectory: true)
    }

    public static func write(_ flags: FlagMap, to app: URL) throws {
        let directory = settingsDirectory(in: app)
        try Files.remove(directory)
        try JSONFile.write(flags, to: directory.appendingPathComponent("ClientAppSettings.json"), pretty: false)
    }

    public static func remove(from app: URL) throws {
        try Files.remove(settingsDirectory(in: app))
    }
}
