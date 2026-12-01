import Foundation

/// Identity of the app. Change these to rename the app.
public enum AppInfo {
    public static let name = "Bloxstrap"
    /// Names the data folder and identifies the app to outside services. Kept apart from the
    /// display name so existing settings stay put and nothing claims to be the official Bloxstrap.
    public static let internalName = "Macblox"
    public static let bundleID = "io.github.macblox"
    public static let version = "0.9.0"
    public static let urlScheme = "macblox"
    public static let userAgent = "Macblox/1.0"

    public static let robloxBundleID = "com.roblox.RobloxPlayer"

    /// Discord application registered by the AppleBlox project. Presence shows under its name and artwork.
    public static let discordClientID = "1257650541677383721"

    public static let upstreamURL = URL(string: "https://github.com/AppleBlox/appleblox")!
    public static let documentationURL = URL(string: "https://docs.appleblox.com")!
    public static let discordInviteURL = URL(string: "https://appleblox.com/discord")!
}
