import Foundation

/// A typed settings key. `path` is `panel.category.widget`, matching the AppleBlox file layout.
public struct Setting<Value>: Sendable where Value: Sendable {
    public let path: String
    public let defaultValue: Value
    let decode: @Sendable (JSONValue) -> Value?
    let encode: @Sendable (Value) -> JSONValue
}

extension Setting where Value == Bool {
    static func flag(_ path: String, _ value: Bool) -> Setting<Bool> {
        Setting(path: path, defaultValue: value, decode: { $0.boolValue }, encode: { .bool($0) })
    }
}

extension Setting where Value == String? {
    static func optionalString(_ path: String) -> Setting<String?> {
        Setting(
            path: path, defaultValue: nil,
            decode: { value in value == .null ? .some(nil) : value.stringValue.map { .some($0) } },
            encode: { $0.map(JSONValue.string) ?? .null }
        )
    }
}

public struct SelectOption: Equatable, Sendable {
    public let label: String
    public let value: String
    public init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

public enum Settings {
    public static let graphicsAPIOptions = [
        SelectOption("Default", "default"), SelectOption("Metal", "metal"),
        SelectOption("Vulkan", "vulkan"), SelectOption("OpenGL", "opengl"),
    ]

    // Engine
    public static let fpsCapRemoval = Setting.flag("engine.graphics.fps_cap", false)
    public static let graphicsAPI = Setting<String>(
        path: "engine.graphics.engine", defaultValue: "default",
        decode: { $0.objectValue?["value"]?.stringValue ?? $0.stringValue },
        encode: { value in
            let label = graphicsAPIOptions.first { $0.value == value }?.label ?? value
            return .object(["label": .string(label), "value": .string(value)])
        }
    )
    public static let qualityDistanceToggle = Setting.flag("engine.graphics.quality_distance_toggle", false)
    public static let qualityDistance = Setting<Int>(
        path: "engine.graphics.quality_distance", defaultValue: 5,
        decode: { $0.arrayValue?.first?.intValue ?? $0.intValue },
        encode: { .array([.int($0)]) }
    )
    public static let levelOfDetail = Setting.flag("engine.graphics.lod", false)
    public static let fractionalScalingFix = Setting.flag("engine.graphics.fracscaling", true)
    public static let debugSky = Setting.flag("engine.visual.debug_sky", false)

    // Integrations
    public static let notifyServerLocation = Setting.flag("integrations.activity.notify_location", true)
    public static let sdkEnabled = Setting.flag("integrations.sdk.enabled", false)
    public static let sdkRPC = Setting.flag("integrations.sdk.rpc", false)
    public static let rpcEnabled = Setting.flag("integrations.rpc.enabled", true)
    public static let rpcActivity = Setting.flag("integrations.rpc.activity", true)
    public static let rpcTime = Setting.flag("integrations.rpc.time", true)
    public static let rpcJoining = Setting.flag("integrations.rpc.joining", false)

    // Behaviour
    public static let customRobloxPath = Setting.optionalString("roblox.installation.custom_path")
    public static let backgroundUpdates = Setting.flag("roblox.background.background_updates", false)
    public static let delegateLaunching = Setting.flag("roblox.behavior.delegate", true)
    public static let setEntitlements = Setting.flag("roblox.behavior.set_entitlements", false)
    public static let returnToWebsite = Setting.flag("roblox.behavior.return_to_website", false)
    public static let disableDesktopApp = Setting.flag("roblox.behavior.disable_desktop_app", false)

    // Mods
    public static let customFont = Setting.optionalString("mods.builtin.custom_font")
    public static let iconColorEnabled = Setting.flag("mods.builtin.icon_color_enabled", false)
    public static let iconColor = Setting<String>(
        path: "mods.builtin.icon_color", defaultValue: "#FFFFFF",
        decode: { $0.stringValue }, encode: { .string($0) }
    )
    public static let modsEnabled = Setting.flag("mods.general.enabled", false)
    public static let legacyResolution = Setting.flag("mods.general.fix_res", false)

    // Appearance
    public static let selectedIcon = Setting.optionalString("appearance.icon.selected")
    public static let appearanceMode = Setting<String>(
        path: "appearance.general.mode", defaultValue: "system",
        decode: { $0.stringValue }, encode: { .string($0) }
    )

    // Misc
    public static let notificationSounds = Setting.flag("misc.advanced.notify_all", false)
    public static let alternativeNotifications = Setting.flag("misc.advanced.alternative_notifications", false)

    // Setup
    public static let onboardingCompleted = Setting.flag("onboarding.setup.completed", false)

    // Region selection
    public static let regionEnabled = Setting.flag("region.preferences.enabled", false)
    public static let preferredRegion = Setting<String>(
        path: "region.preferences.preferred_region", defaultValue: "AUTO",
        decode: { $0.stringValue }, encode: { .string($0) }
    )
    public static let contributionConsent = Setting.flag("region.preferences.contribution_consent", false)
}

/// One JSON file per panel: `{ category: { widget: value } }`.
public final class SettingsStore: @unchecked Sendable {
    public typealias Panel = [String: [String: JSONValue]]

    private let directory: URL
    private let lock = NSRecursiveLock()
    private var cache: [String: Panel] = [:]

    public init(directory: URL) {
        self.directory = directory
    }

    private func file(_ panel: String) -> URL { directory.appendingPathComponent("\(panel).json") }

    private func load(_ panel: String) -> Panel {
        if let cached = cache[panel] { return cached }
        let result = readFromDisk(panel)
        cache[panel] = result
        return result
    }

    private func readFromDisk(_ panel: String) -> Panel {
        var result: Panel = [:]
        if let raw = JSONFile.read([String: JSONValue].self, from: file(panel)) {
            for (category, value) in raw {
                if let widgets = value.objectValue { result[category] = widgets }
            }
        }
        return result
    }

    private static func split(_ path: String) -> (String, String, String) {
        let parts = path.split(separator: ".", maxSplits: 2).map(String.init)
        precondition(parts.count == 3, "Setting path must be panel.category.widget: \(path)")
        return (parts[0], parts[1], parts[2])
    }

    public func rawValue(_ path: String) -> JSONValue? {
        lock.lock(); defer { lock.unlock() }
        let (panel, category, widget) = Self.split(path)
        return load(panel)[category]?[widget]
    }

    public subscript<Value>(_ setting: Setting<Value>) -> Value {
        get { rawValue(setting.path).flatMap(setting.decode) ?? setting.defaultValue }
        set { set(setting.path, setting.encode(newValue)) }
    }

    public func set(_ path: String, _ value: JSONValue) {
        lock.lock()
        let (panel, category, widget) = Self.split(path)
        var contents = load(panel)
        let changed = contents[category]?[widget] != value
        contents[category, default: [:]][widget] = value
        cache[panel] = contents
        do {
            try JSONFile.write(contents, to: file(panel))
        } catch {
            Log.error("Couldn't save panel \(panel): \(error.localizedDescription)", "Settings")
        }
        lock.unlock()
        if changed { onChange?() }
    }

    /// Called after a setting changes value.
    public var onChange: (() -> Void)?

    /// Drops cached values so files changed on disk are read again.
    public func reload() {
        lock.lock(); defer { lock.unlock() }
        cache.removeAll()
    }

    /// All saved panels, for the debug report.
    public func snapshot() -> [String: Panel] {
        lock.lock(); defer { lock.unlock() }
        var result: [String: Panel] = [:]
        for url in Files.contents(directory) where url.pathExtension == "json" {
            let name = url.deletingPathExtension().lastPathComponent
            if name == "accounts" || name == "profiles" { continue }
            let panel = load(name)
            if !panel.isEmpty { result[name] = panel }
        }
        return result
    }
}
