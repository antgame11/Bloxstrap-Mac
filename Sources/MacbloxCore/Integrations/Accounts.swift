import Foundation
import Security

public protocol CredentialStore: Sendable {
    func store(_ secret: String, account: String) throws
    func retrieve(account: String) throws -> String?
    func delete(account: String) throws
}

public struct KeychainError: LocalizedError {
    public let status: OSStatus
    public var errorDescription: String? {
        "Keychain error: \(SecCopyErrorMessageString(status, nil) as String? ?? String(status))"
    }
}

/// Secrets live in the login keychain, on this device only.
public struct Keychain: CredentialStore {
    private let service: String

    public init(service: String = AppInfo.bundleID) {
        self.service = service
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func store(_ secret: String, account: String) throws {
        try delete(account: account)
        var attributes = query(account)
        attributes[kSecValueData as String] = Data(secret.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecAttrSynchronizable as String] = false
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func retrieve(account: String) throws -> String? {
        var attributes = query(account)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    public func delete(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

public struct Account: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        case autoDetect = "auto-detect"
        case webview, manual
    }

    public var userId: Int
    public var username: String
    public var displayName: String
    public var avatarUrl: String?
    public var addedAt: Double
    /// Milliseconds since 1970, or 0 when the session is no longer valid.
    public var lastValidated: Double
    public var source: Source

    public var isValid: Bool { lastValidated > 0 }
}

public actor AccountManager {
    private struct Document: Codable {
        var activeUserId: Int?
        var accounts: [Account] = []
        var version = 1
    }

    private let paths: AppPaths
    private let credentials: CredentialStore
    private let api: RobloxAPI
    private var consented = false

    public init(paths: AppPaths, credentials: CredentialStore = Keychain(), api: RobloxAPI = RobloxAPI()) {
        self.paths = paths
        self.credentials = credentials
        self.api = api
    }

    private func load() -> Document { JSONFile.read(Document.self, from: paths.accountsFile) ?? Document() }
    private func save(_ document: Document) throws { try JSONFile.write(document, to: paths.accountsFile) }
    private func key(_ userID: Int) -> String { "roblox-cookie-\(userID)" }
    private func now() -> Double { (Date().timeIntervalSince1970 * 1000).rounded() }

    /// The keychain isn't read until the user agrees, once per run.
    public func grantKeychainConsent() { consented = true }
    public var hasKeychainConsent: Bool { consented }

    public func accounts() -> [Account] { load().accounts }
    public func activeUserID() -> Int? { load().activeUserId }
    public func activeAccount() -> Account? {
        let document = load()
        return document.accounts.first { $0.userId == document.activeUserId }
    }

    public func activeCookie() -> String? {
        guard consented, let account = activeAccount() else { return nil }
        return try? credentials.retrieve(account: key(account.userId))
    }

    @discardableResult
    public func add(cookie raw: String, source: Account.Source) async throws -> Account {
        guard consented else { throw APIError(message: "Keychain access hasn't been allowed.") }
        let cookie = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cookie.count >= 100, let user = try await api.authenticatedUser(cookie: cookie) else {
            throw APIError(message: "The cookie is invalid or expired.")
        }
        try credentials.store(cookie, account: key(user.id))
        var document = load()
        var account = document.accounts.first { $0.userId == user.id }
            ?? Account(userId: user.id, username: user.name, displayName: user.displayName, avatarUrl: nil,
                       addedAt: now(), lastValidated: 0, source: source)
        account.username = user.name
        account.displayName = user.displayName
        account.source = source
        account.lastValidated = now()
        if account.avatarUrl == nil { account.avatarUrl = await api.avatarURL(userID: user.id) }
        // Reloaded after the await so concurrent edits aren't lost.
        document = load()
        if let index = document.accounts.firstIndex(where: { $0.userId == user.id }) {
            document.accounts[index] = account
        } else {
            document.accounts.append(account)
        }
        if document.activeUserId == nil { document.activeUserId = user.id }
        try save(document)
        return account
    }

    /// Adds the account the Roblox app is signed in to, if there is one.
    @discardableResult
    public func detectFromRobloxApp() async throws -> Account? {
        guard consented, let data = try? Data(contentsOf: paths.robloxCookiesFile),
              let cookie = BinaryCookies.roblosecurity(in: try BinaryCookies.parse(data)) else { return nil }
        return try await add(cookie: cookie, source: .autoDetect)
    }

    public func setActive(_ userID: Int) throws {
        var document = load()
        guard document.accounts.contains(where: { $0.userId == userID }) else {
            throw APIError(message: "Account not found.")
        }
        document.activeUserId = userID
        try save(document)
    }

    public func remove(_ userID: Int) throws {
        try credentials.delete(account: key(userID))
        var document = load()
        document.accounts.removeAll { $0.userId == userID }
        if document.activeUserId == userID { document.activeUserId = document.accounts.first?.userId }
        try save(document)
    }

    public func removeAll() throws {
        for account in load().accounts { try remove(account.userId) }
    }

    public func validateAll() async {
        guard consented else { return }
        for account in load().accounts {
            var user: UserInfo?
            if let cookie = try? credentials.retrieve(account: key(account.userId)) {
                // A network failure says nothing about the session, so the account is left as it was.
                do { user = try await api.authenticatedUser(cookie: cookie) } catch { continue }
            }
            var document = load()
            guard let index = document.accounts.firstIndex(where: { $0.userId == account.userId }) else { continue }
            if let user, user.id == account.userId {
                document.accounts[index].lastValidated = now()
                document.accounts[index].username = user.name
                document.accounts[index].displayName = user.displayName
            } else {
                document.accounts[index].lastValidated = 0
            }
            try? save(document)
        }
    }

    // MARK: - Switching

    /// The place the upstream launcher opens to sign the Roblox app in to the chosen account.
    public static let signInPlaceID = "109510215435892"

    /// A `roblox-player:` link that signs Roblox in as the active account.
    public func signInLaunchURL() async throws -> String {
        guard let cookie = activeCookie() else { throw APIError(message: "No account cookie is available.") }
        let ticket = try await api.authenticationTicket(cookie: cookie)
        let tracker = Int.random(in: 1..<1_000_000_000)
        let time = Int(Date().timeIntervalSince1970 * 1000)
        let launcher = "https://assetgame.roblox.com/game/PlaceLauncher.ashx?request=RequestGame&browserTrackerId=\(tracker)&placeId=\(Self.signInPlaceID)&isPlayTogetherGame=false"
        let encoded = launcher.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? launcher
        return "roblox-player:1+launchmode:play+gameinfo:\(ticket)+launchtime:\(time)+placelauncherurl:\(encoded)"
    }

    /// Removes Roblox's stored session so the next launch uses the new ticket.
    public func clearRobloxAppSession() {
        try? Files.remove(paths.robloxCookiesFile)
    }
}
