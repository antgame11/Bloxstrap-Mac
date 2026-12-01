import Foundation
import Testing
@testable import MacbloxCore

/// A throwaway home folder, data directory and Roblox bundle. Nothing outside it is touched.
struct Sandbox {
    let root: URL
    let paths: AppPaths
    let settings: SettingsStore
    let app: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("macblox-tests-\(UUID().uuidString)")
        paths = AppPaths(dataDir: root.appendingPathComponent("data"), homeDir: root.appendingPathComponent("home"))
        try paths.ensureDirectories()
        try Files.createDirectory(paths.robloxLogsDir)
        settings = SettingsStore(directory: paths.configDir)
        app = root.appendingPathComponent("Roblox.app")
        try makeRoblox(version: "1.0")
    }

    func makeRoblox(version: String) throws {
        let plist: [String: Any] = ["CFBundleIdentifier": AppInfo.robloxBundleID, "CFBundleShortVersionString": version]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try Files.writeAtomically(data, to: app.appendingPathComponent("Contents/Info.plist"))
        try write("original", to: resource("content/textures/cursor.png"))
        try write(#"{"name":"A","faces":[{"name":"Regular","weight":400,"assetId":"rbxasset://fonts/A.otf"}]}"#,
                  to: resource("content/fonts/families/A.json"))
        let icons = app.appendingPathComponent(ModManager.builderIconsPath)
        try write("regular", to: icons.appendingPathComponent("Font/BuilderIcons-Regular.ttf"))
        try write("{}", to: icons.appendingPathComponent("BuilderIcons.json"))
    }

    func resource(_ path: String) -> URL { app.appendingPathComponent("Contents/Resources/\(path)") }

    func write(_ text: String, to url: URL) throws { try Files.writeAtomically(Data(text.utf8), to: url) }

    func read(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    func destroy() { try? Files.remove(root) }
}

/// Answers requests from a table of URL fragments and records what was sent.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [(String, HTTPResponse)] = []
    private var log: [URLRequest] = []

    var requests: [URLRequest] { lock.withLock { log } }

    func on(_ fragment: String, status: Int = 200, headers: [String: String] = [:], _ body: String = "{}") {
        lock.withLock {
            routes.append((fragment, HTTPResponse(status: status, body: Data(body.utf8), headers: headers)))
        }
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        try lock.withLock {
            log.append(request)
            let address = request.url!.absoluteString
            guard let route = routes.first(where: { address.contains($0.0) }) else {
                throw APIError(message: "No fake route for \(address)")
            }
            return route.1
        }
    }
}

final class MemoryCredentials: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    var keys: [String] { lock.withLock { values.keys.sorted() } }
    func store(_ secret: String, account: String) throws { lock.withLock { values[account] = secret } }
    func retrieve(account: String) throws -> String? { lock.withLock { values[account] } }
    func delete(account: String) throws { lock.withLock { values[account] = nil } }
}
