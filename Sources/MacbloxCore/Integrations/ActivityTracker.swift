import Foundation

public struct UserNotice: Equatable, Sendable {
    public var title: String
    public var body: String
    public init(_ title: String, _ body: String) {
        self.title = title
        self.body = body
    }
}

public protocol PresenceSink: Sendable {
    func set(_ presence: Presence)
    func stop()
}

extension DiscordClient: PresenceSink {}

/// Turns log events into Discord presence and notifications.
/// Events are handled one at a time, in the order the log produced them.
public actor ActivityTracker {
    private let settings: SettingsStore
    private let api: RobloxAPI
    private let presence: PresenceSink
    private let notify: @Sendable (UserNotice) -> Void
    private let closeRoblox: @Sendable () -> Void

    private var gamePresence = Presence()
    private var lastServerIP: String?
    private var lastReturn = Date.distantPast

    public init(settings: SettingsStore, api: RobloxAPI, presence: PresenceSink,
                notify: @escaping @Sendable (UserNotice) -> Void, closeRoblox: @escaping @Sendable () -> Void) {
        self.settings = settings
        self.api = api
        self.presence = presence
        self.notify = notify
        self.closeRoblox = closeRoblox
    }

    public static func appPresence(showTime: Bool) -> Presence {
        var p = Presence()
        p.details = "Browsing the app"
        p.largeImage = "roblox"
        p.largeText = "Roblox"
        if showTime { p.start = Date() }
        return p
    }

    private func show(_ p: Presence) {
        if settings[Settings.rpcEnabled] { presence.set(p) }
    }

    public func started() {
        show(Self.appPresence(showTime: settings[Settings.rpcTime]))
    }

    public func ended() {
        presence.stop()
    }

    public func handle(_ event: GameEvent) async {
        switch event {
        case .joining(let placeID, let jobID): await joining(placeID: placeID, jobID: jobID)
        case .joined(let ip, _): await joined(ip: ip)
        case .message(let json): await message(json)
        case .disconnected, .leaving:
            show(Self.appPresence(showTime: settings[Settings.rpcTime]))
        case .returnedToApp: returnedToApp()
        }
    }

    private func joining(placeID: String, jobID: String) async {
        do {
            let universe = try await api.universeID(placeID: placeID)
            guard let game = try await api.games(universeIDs: [universe]).first else { return }

            var p = Presence()
            if settings[Settings.rpcActivity] {
                p.details = game.name
                p.state = "by \(game.creator)"
                p.largeImage = game.iconURL.isEmpty ? "roblox" : game.iconURL
                p.largeText = game.name
                p.buttons.append(.init("See game page", "https://www.roblox.com/games/\(placeID)/"))
                if settings[Settings.rpcJoining] {
                    p.buttons.append(.init("Join server", "roblox://experiences/start?placeId=\(placeID)&gameInstanceId=\(jobID)"))
                }
            } else {
                p.details = "Playing Roblox"
                p.largeImage = "roblox"
            }
            if settings[Settings.rpcTime] { p.start = Date() }
            gamePresence = p
            show(p)
        } catch {
            Log.warn("Couldn't load game details: \(error.localizedDescription)", "Activity")
        }
    }

    private func joined(ip: String) async {
        guard ip != lastServerIP else { return }
        lastServerIP = ip
        guard settings[Settings.notifyServerLocation] else { return }
        do {
            let location = try await api.location(ofIP: ip)
            notify(UserNotice("Server Joined", "Your server is located in \(location.description)"))
        } catch {
            notify(UserNotice("Server Joined", "The server's location couldn't be looked up."))
        }
    }

    private struct Message: Decodable {
        struct Presence: Decodable {
            struct Image: Decodable {
                let assetId: Int?
                let hoverText: String?
                let clear: Bool?
                let reset: Bool?
            }
            let details: String?
            let state: String?
            let timeStart: JSONValue?
            let timeEnd: JSONValue?
            let smallImage: Image?
            let largeImage: Image?
        }
        let command: String
        let data: Presence?
    }

    private func message(_ json: String) async {
        guard settings[Settings.sdkEnabled], settings[Settings.sdkRPC],
              let message = try? JSONDecoder().decode(Message.self, from: Data(json.utf8)),
              message.command == "SetRichPresence", let data = message.data else { return }
        var p = gamePresence
        if let details = data.details { p.details = details }
        if let state = data.state { p.state = state }
        if let start = data.timeStart?.intValue { p.start = start == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(start)) }
        if let end = data.timeEnd?.intValue { p.end = end == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(end)) }
        if let image = data.smallImage {
            if image.clear == true { p.smallImage = nil; p.smallText = nil }
            if image.reset == true { p.smallImage = gamePresence.smallImage; p.smallText = gamePresence.smallText }
            if let id = image.assetId, let url = await api.assetImageURL(assetID: id) { p.smallImage = url }
            if let text = image.hoverText { p.smallText = text }
        }
        if let image = data.largeImage {
            if image.clear == true { p.largeImage = nil; p.largeText = nil }
            if image.reset == true { p.largeImage = gamePresence.largeImage; p.largeText = gamePresence.largeText }
            if let id = image.assetId, let url = await api.assetImageURL(assetID: id) { p.largeImage = url }
            if let text = image.hoverText { p.largeText = text }
        }
        show(p)
    }

    private func returnedToApp() {
        guard Date().timeIntervalSince(lastReturn) >= 10 else { return }
        lastReturn = Date()
        guard settings[Settings.disableDesktopApp] else { return }
        notify(UserNotice("Closing desktop app", "The Disable Desktop App setting is enabled."))
        closeRoblox()
    }
}
