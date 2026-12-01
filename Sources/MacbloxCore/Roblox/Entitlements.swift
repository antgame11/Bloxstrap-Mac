import Foundation

/// Re-signs Roblox so that it carries a fixed set of entitlements.
///
/// This swaps whatever signature Roblox has for a local (ad hoc) one. The entitlements loosen
/// Roblox's protection: `get-task-allow` lets other programs attach to it, so it is only done
/// when the user has switched it on.
public enum RobloxEntitlements {
    public static let keys = [
        "com.apple.security.cs.disable-executable-page-protection",
        "com.apple.security.device.audio-input",
        "com.apple.security.device.camera",
        "com.apple.security.get-task-allow",
    ]

    private static let lock = NSLock()
    private static var wanted: [String: Bool] { Dictionary(uniqueKeysWithValues: keys.map { ($0, true) }) }

    /// What the app is signed with now, or nil when it has no readable signature.
    static func current(of app: URL) -> NSDictionary? {
        guard let result = try? Shell.run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", app.path]),
              result.status == 0 else { return nil }
        guard !result.output.isEmpty else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: Data(result.output.utf8), format: nil)) as? NSDictionary
    }

    /// True when the app has exactly these entitlements.
    public static func areSet(on app: URL) -> Bool {
        current(of: app)?.isEqual(to: wanted) == true
    }

    /// Signs the app if it needs it. Returns true when it was signed.
    ///
    /// A copy is signed and checked before it takes the original's place, so a failure leaves
    /// Roblox as it was.
    @discardableResult
    public static func ensure(on app: URL) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !areSet(on: app) else {
            Log.info("Roblox has the debug entitlements", "Entitlements")
            return false
        }

        let parent = app.deletingLastPathComponent()
        let work = parent.appendingPathComponent(".\(app.lastPathComponent).signing", isDirectory: true)
        let previous = work.appendingPathComponent("previous.app", isDirectory: true)
        guard !Files.exists(previous) || Files.exists(app) else {
            throw ModError(message: "Roblox was left in \(previous.path). Move it back or reinstall Roblox.")
        }
        try Files.remove(work)
        try Files.createDirectory(work)
        // Kept if the original ever ends up stranded in here.
        defer { if Files.exists(app) { try? Files.remove(work) } }

        let copy = work.appendingPathComponent(app.lastPathComponent, isDirectory: true)
        try Files.fm.copyItem(at: app, to: copy)
        let list = work.appendingPathComponent("entitlements.plist")
        try PropertyListSerialization.data(fromPropertyList: wanted, format: .xml, options: 0).write(to: list)

        // --deep gives Roblox's helper apps the same signature and entitlements.
        try Shell.check("/usr/bin/codesign",
                        ["--force", "--deep", "--sign", "-", "--entitlements", list.path, copy.path])
        try Shell.check("/usr/bin/codesign", ["--verify", "--deep", "--strict", copy.path])
        guard areSet(on: copy) else {
            throw ModError(message: "Roblox was signed but didn't keep the entitlements.")
        }

        try Files.fm.moveItem(at: app, to: previous)
        do {
            try Files.fm.moveItem(at: copy, to: app)
        } catch {
            try? Files.fm.moveItem(at: previous, to: app)
            throw error
        }
        Log.info("Set Roblox's entitlements", "Entitlements")
        return true
    }
}
