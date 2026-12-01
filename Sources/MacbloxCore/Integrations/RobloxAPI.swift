import Foundation

public struct UserInfo: Decodable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let displayName: String
}

public struct RobloxServer: Decodable, Equatable, Sendable {
    public let id: String
    public let maxPlayers: Int?
    public let playing: Int?
}

public struct GameInfo: Equatable, Sendable {
    public let universeID: String
    public let rootPlaceID: String
    public let name: String
    public let creator: String
    public let iconURL: String
}

public struct APIError: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct HTTPResponse: Sendable {
    public let status: Int
    public let body: Data
    /// Header names are lowercased.
    public let headers: [String: String]
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

/// Ephemeral networking: no cookie jar, no cache, and credentials never follow a redirect off Roblox.
public final class URLSessionTransport: NSObject, HTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError(message: "Invalid response") }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key).lowercased()] = String(describing: value)
        }
        return HTTPResponse(status: http.statusCode, body: data, headers: headers)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        let original = task.originalRequest
        let carriesCredentials = original?.value(forHTTPHeaderField: "Cookie") != nil
        if carriesCredentials && !RobloxAPI.mayReceiveCredentials(request.url) { return nil }
        return request
    }
}

public struct RobloxAPI: Sendable {
    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionTransport()) {
        self.transport = transport
    }

    /// Only HTTPS requests to roblox.com may carry the account cookie.
    public static func mayReceiveCredentials(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil else { return false }
        return host == "roblox.com" || host.hasSuffix(".roblox.com")
    }

    public func request(
        _ address: String, method: String = "GET", cookie: String? = nil,
        headers: [String: String] = [:], json: [String: Any]? = nil
    ) async throws -> HTTPResponse {
        guard let url = URL(string: address) else { throw APIError(message: "Invalid URL") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(AppInfo.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let cookie {
            guard Self.mayReceiveCredentials(url) else {
                throw APIError(message: "Refusing to send credentials to a non-Roblox address.")
            }
            guard !cookie.contains(where: { $0.isNewline || $0 == ";" }) else {
                throw APIError(message: "The cookie contains invalid characters.")
            }
            request.setValue(".ROBLOSECURITY=\(cookie)", forHTTPHeaderField: "Cookie")
        }
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await transport.send(request)
    }

    private func get<T: Decodable>(_ type: T.Type, _ address: String) async throws -> T {
        let response = try await request(address)
        guard response.status == 200 else { throw APIError(message: "Request failed with status \(response.status)") }
        return try JSONDecoder().decode(T.self, from: response.body)
    }

    // MARK: - Accounts

    /// Nil when the cookie is rejected.
    public func authenticatedUser(cookie: String) async throws -> UserInfo? {
        let response = try await request("https://users.roblox.com/v1/users/authenticated", cookie: cookie)
        if response.status == 401 || response.status == 403 { return nil }
        guard response.status == 200 else { throw APIError(message: "Couldn't check the account (\(response.status))") }
        return try JSONDecoder().decode(UserInfo.self, from: response.body)
    }

    public func csrfToken(cookie: String) async throws -> String {
        // Roblox answers an unauthenticated-for-CSRF POST with the token in a header.
        let response = try await request("https://auth.roblox.com/v2/logout", method: "POST", cookie: cookie)
        guard let token = response.headers["x-csrf-token"] else { throw APIError(message: "Couldn't get a CSRF token") }
        return token
    }

    public func authenticationTicket(cookie: String) async throws -> String {
        let token = try await csrfToken(cookie: cookie)
        let response = try await request(
            "https://auth.roblox.com/v1/authentication-ticket", method: "POST", cookie: cookie,
            headers: ["x-csrf-token": token, "Referer": "https://www.roblox.com/", "Content-Type": "application/json"])
        guard let ticket = response.headers["rbx-authentication-ticket"] else {
            throw APIError(message: "Couldn't get an authentication ticket")
        }
        return ticket
    }

    public func avatarURL(userID: Int) async -> String? {
        let address = "https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds=\(userID)&size=48x48&format=Png"
        return (try? await get(Thumbnails.self, address))?.data.first?.imageUrl
    }

    // MARK: - Games

    private struct Thumbnails: Decodable {
        struct Item: Decodable {
            let targetId: Int
            let imageUrl: String?
        }
        let data: [Item]
    }

    private struct Games: Decodable {
        struct Item: Decodable {
            struct Creator: Decodable { let name: String? }
            let id: Int
            let rootPlaceId: Int
            let name: String
            let creator: Creator?
        }
        let data: [Item]
    }

    private struct Universe: Decodable { let universeId: Int? }

    public func universeID(placeID: String) async throws -> String {
        let universe = try await get(Universe.self, "https://apis.roblox.com/universes/v1/places/\(Self.digits(placeID))/universe")
        guard let id = universe.universeId else { throw APIError(message: "Unknown place") }
        return String(id)
    }

    /// Details and icons for universes, in the order requested.
    public func games(universeIDs: [String]) async throws -> [GameInfo] {
        let ids = universeIDs.map(Self.digits).joined(separator: ",")
        guard !ids.isEmpty else { return [] }
        async let details = get(Games.self, "https://games.roblox.com/v1/games?universeIds=\(ids)")
        async let icons = get(Thumbnails.self,
            "https://thumbnails.roblox.com/v1/games/icons?universeIds=\(ids)&returnPolicy=PlaceHolder&size=512x512&format=Png&isCircular=false")
        let byID = Dictionary(try await details.data.map { (String($0.id), $0) }, uniquingKeysWith: { a, _ in a })
        let iconByID = Dictionary(((try? await icons)?.data ?? []).map { (String($0.targetId), $0.imageUrl ?? "") },
                                  uniquingKeysWith: { a, _ in a })
        return universeIDs.compactMap { id in
            byID[id].map {
                GameInfo(universeID: id, rootPlaceID: String($0.rootPlaceId), name: $0.name,
                         creator: $0.creator?.name ?? "Unknown", iconURL: iconByID[id] ?? "")
            }
        }
    }

    public func assetImageURL(assetID: Int) async -> String? {
        guard assetID > 0 else { return nil }
        let address = "https://thumbnails.roblox.com/v1/assets?assetIds=\(assetID)&returnPolicy=PlaceHolder&size=420x420&format=png&isCircular=false"
        return (try? await get(Thumbnails.self, address))?.data.first?.imageUrl
    }

    // MARK: - Servers

    public func publicServers(placeID: String) async throws -> [RobloxServer] {
        struct List: Decodable { let data: [RobloxServer] }
        return try await get(List.self,
            "https://games.roblox.com/v1/games/\(Self.digits(placeID))/servers/Public?limit=100&sortOrder=Desc").data
    }

    /// The datacenter hosting one server instance.
    public func dataCenterID(placeID: String, serverID: String, cookie: String, csrf: String) async throws -> Int? {
        guard let place = Int(Self.digits(placeID)) else { return nil }
        let response = try await request(
            "https://gamejoin.roblox.com/v1/join-game-instance", method: "POST", cookie: cookie,
            headers: ["x-csrf-token": csrf],
            json: ["placeId": place, "gameId": serverID, "gameJoinAttemptId": UUID().uuidString])
        guard response.status == 200 else { return nil }
        struct Join: Decodable {
            struct Script: Decodable { let DataCenterId: Int? }
            let joinScript: Script?
        }
        return try JSONDecoder().decode(Join.self, from: response.body).joinScript?.DataCenterId
    }

    static func digits(_ value: String) -> String { value.filter { "0123456789".contains($0) } }

    // MARK: - Server location

    public struct IPLocation: Codable, Equatable, Sendable {
        public let city: String
        public let region: String
        public let country: String
        public var description: String {
            [city, region, country].filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    /// Looks the address up on ipinfo.io. No credentials are sent.
    public func location(ofIP ip: String) async throws -> IPLocation {
        guard ip.range(of: "^[0-9]{1,3}(\\.[0-9]{1,3}){3}$", options: .regularExpression) != nil else {
            throw APIError(message: "Invalid server address")
        }
        return try await get(IPLocation.self, "https://ipinfo.io/\(ip)/json")
    }
}
