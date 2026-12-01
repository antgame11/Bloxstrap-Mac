import Foundation

public struct Datacenter: Codable, Equatable, Sendable {
    public var id: Int
    public var city: String
    public var state: String
    public var country: String
    public var countryCode: String
    public var region: String

    public var location: String {
        let parts = [city == "Unknown" ? "" : city, state, country == "Unknown" ? "" : country].filter { !$0.isEmpty }
        return parts.isEmpty ? "Unknown Location" : parts.joined(separator: ", ")
    }
}

public enum Region {
    public static let options = [
        SelectOption("Automatic (Best)", "AUTO"), SelectOption("US East", "US-EAST"),
        SelectOption("US West", "US-WEST"), SelectOption("US Central", "US-CENTRAL"),
        SelectOption("Europe", "EU"), SelectOption("Asia", "ASIA"),
        SelectOption("Oceania", "OCEANIA"), SelectOption("South America", "SOUTH-AMERICA"),
    ]

    public static func classify(countryCode: String, city: String) -> String {
        let country = countryCode.uppercased()
        let city = city.lowercased()
        if country == "US" {
            let west = ["los angeles", "san jose", "seattle", "phoenix", "denver", "las vegas", "boardman"]
            let central = ["dallas", "chicago", "kansas", "houston"]
            if west.contains(where: city.contains) { return "US-WEST" }
            if central.contains(where: city.contains) { return "US-CENTRAL" }
            return "US-EAST"
        }
        if ["DE", "GB", "UK", "NL", "FR", "PL", "IE", "ES", "IT", "SE", "FI", "NO", "DK"].contains(country) { return "EU" }
        if ["JP", "SG", "HK", "KR", "IN", "TW", "TH", "MY", "ID", "PH", "VN", "CN"].contains(country) { return "ASIA" }
        if ["AU", "NZ"].contains(country) { return "OCEANIA" }
        if ["BR", "CL", "AR", "CO", "PE", "MX"].contains(country) { return "SOUTH-AMERICA" }
        return "OTHER"
    }

    /// The place being joined by a Roblox link, if it names one.
    public static func placeID(in url: String) -> String? {
        let decoded = url.removingPercentEncoding ?? url
        guard let expression = try? NSRegularExpression(pattern: #"placeId(?:=|:|%3D|"\s*:\s*)(\d+)"#, options: .caseInsensitive),
              let match = expression.firstMatch(in: decoded, range: NSRange(decoded.startIndex..., in: decoded)),
              let range = Range(match.range(at: 1), in: decoded) else { return nil }
        return String(decoded[range])
    }
}

/// Server location data from RoValra (rovalra.com).
public actor RoValra {
    private let base = "https://apis.rovalra.com"
    private let paths: AppPaths
    private let api: RobloxAPI
    private var memory: (date: Date, centers: [Int: Datacenter])?

    public init(paths: AppPaths, api: RobloxAPI = RobloxAPI()) {
        self.paths = paths
        self.api = api
    }

    private struct Cache: Codable {
        let data: [String: Datacenter]
        let timestamp: Double
    }

    private struct Entry: Decodable {
        struct Location: Decodable {
            let city: String?
            let region: String?
            let country: String?
            let country_name: String?
        }
        let dataCenterIds: [Int]?
        let location: Location?
        let inactive: Bool?
    }

    static func decodeList(_ data: Data) throws -> [Int: Datacenter] {
        var result: [Int: Datacenter] = [:]
        for entry in try JSONDecoder().decode([Entry].self, from: data) {
            guard let ids = entry.dataCenterIds, let location = entry.location, entry.inactive != true else { continue }
            for id in ids {
                result[id] = Datacenter(
                    id: id, city: location.city ?? "Unknown", state: location.region ?? "",
                    country: location.country_name ?? location.country ?? "Unknown",
                    countryCode: location.country ?? "",
                    region: Region.classify(countryCode: location.country ?? "", city: location.city ?? ""))
            }
        }
        return result
    }

    public func datacenters() async -> [Int: Datacenter] {
        let day: TimeInterval = 86400
        if let memory, Date().timeIntervalSince(memory.date) < day { return memory.centers }
        var stale: [Int: Datacenter] = [:]
        if let cache = JSONFile.read(Cache.self, from: paths.datacentersFile), cache.data.count >= 10 {
            let centers = Dictionary(uniqueKeysWithValues: cache.data.compactMap { key, value in
                Int(key).map { ($0, value) }
            })
            let date = Date(timeIntervalSince1970: cache.timestamp / 1000)
            if Date().timeIntervalSince(date) < day {
                memory = (date, centers)
                return centers
            }
            stale = centers
        }
        do {
            let response = try await api.request("\(base)/v1/datacenters/list")
            guard response.status == 200 else { throw APIError(message: "RoValra returned \(response.status)") }
            let centers = try Self.decodeList(response.body)
            memory = (Date(), centers)
            let cache = Cache(data: Dictionary(uniqueKeysWithValues: centers.map { (String($0.key), $0.value) }),
                              timestamp: Date().timeIntervalSince1970 * 1000)
            try? JSONFile.write(cache, to: paths.datacentersFile, pretty: false)
            return centers
        } catch {
            Log.warn("Couldn't fetch datacenters: \(error.localizedDescription)", "RoValra")
            return stale
        }
    }

    public func serverIDs(placeID: String, countryCode: String, city: String) async -> [String] {
        var components = URLComponents(string: "\(base)/v1/servers/region")!
        components.queryItems = [
            URLQueryItem(name: "place_id", value: placeID), URLQueryItem(name: "country", value: countryCode),
            URLQueryItem(name: "city", value: city), URLQueryItem(name: "cursor", value: "0"),
        ]
        struct Reply: Decodable {
            struct Server: Decodable { let server_id: String }
            let servers: [Server]?
        }
        guard let response = try? await api.request(components.url!.absoluteString), response.status == 200,
              let reply = try? JSONDecoder().decode(Reply.self, from: response.body) else { return [] }
        return reply.servers?.map(\.server_id) ?? []
    }

    /// Shares which datacenter a public server is in. Only called when the user has agreed.
    public func contribute(serverID: String, placeID: String, datacenterID: Int) async {
        _ = try? await api.request(
            "\(base)/v1/servers/contribute", method: "POST", headers: ["X-Client": AppInfo.internalName],
            json: ["server_id": serverID, "place_id": placeID, "datacenter_id": datacenterID])
    }
}

/// Picks a server in the preferred region before launching.
public struct RegionSelector: Sendable {
    public struct Choice: Sendable {
        public let url: String
        public let message: String
    }

    private let settings: SettingsStore
    private let api: RobloxAPI
    private let rovalra: RoValra
    private let accounts: AccountManager

    public init(settings: SettingsStore, api: RobloxAPI, rovalra: RoValra, accounts: AccountManager) {
        self.settings = settings
        self.api = api
        self.rovalra = rovalra
        self.accounts = accounts
    }

    /// True when the feature is switched on, consented to, and a link joins a place without naming a server.
    public func applies(to url: String) -> Bool {
        settings[Settings.regionEnabled] && settings[Settings.contributionConsent]
            && settings[Settings.preferredRegion] != "AUTO" && Region.placeID(in: url) != nil
            // Links that name a server, a private server or a person are respected as they are.
            && url.range(of: "gameInstanceId|linkCode|accessCode|RequestPrivateGame|RequestFollowUser|RequestGameJob",
                         options: [.regularExpression, .caseInsensitive]) == nil
    }

    public func choose(for url: String) async -> Choice? {
        guard applies(to: url), let placeID = Region.placeID(in: url), let cookie = await accounts.activeCookie() else { return nil }
        let region = settings[Settings.preferredRegion]
        do {
            let live = try await api.publicServers(placeID: placeID)
            guard !live.isEmpty else { return nil }
            let liveIDs = Set(live.map(\.id))
            let centers = await rovalra.datacenters()

            var tried = Set<String>()
            for center in centers.values.sorted(by: { $0.id < $1.id }) where center.region == region {
                try Task.checkCancellation()
                guard tried.insert("\(center.countryCode):\(center.city)").inserted else { continue }
                let candidates = await rovalra.serverIDs(placeID: placeID, countryCode: center.countryCode, city: center.city)
                if let match = candidates.first(where: liveIDs.contains) {
                    return choice(placeID: placeID, serverID: match, center: center)
                }
            }

            // Fall back to asking Roblox where individual servers are.
            let csrf = try await api.csrfToken(cookie: cookie)
            for server in live.prefix(20) {
                try Task.checkCancellation()
                guard let id = try await api.dataCenterID(placeID: placeID, serverID: server.id, cookie: cookie, csrf: csrf) else { continue }
                await rovalra.contribute(serverID: server.id, placeID: placeID, datacenterID: id)
                if let center = centers[id], center.region == region {
                    return choice(placeID: placeID, serverID: server.id, center: center)
                }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        } catch {
            Log.warn("Region selection failed: \(error.localizedDescription)", "Region")
        }
        return nil
    }

    private func choice(placeID: String, serverID: String, center: Datacenter) -> Choice {
        Choice(url: "roblox://experiences/start?placeId=\(placeID)&gameInstanceId=\(serverID)",
               message: "Joining server in \(center.location)")
    }
}
