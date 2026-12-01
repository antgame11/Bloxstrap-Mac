import Foundation
import Testing
@testable import MacbloxCore

/// Builds a binarycookies file with a single page.
private func cookieFile(_ cookies: [(domain: String, name: String, value: String)]) -> Data {
    func le(_ v: Int) -> [UInt8] { (0..<4).map { UInt8(v >> (8 * $0) & 0xff) } }
    func be(_ v: Int) -> [UInt8] { le(v).reversed() }
    let records: [[UInt8]] = cookies.map { cookie in
        let strings = [cookie.domain, cookie.name, "/", cookie.value].map { Array($0.utf8) + [0] }
        var offsets: [Int] = []
        var at = 56
        for s in strings { offsets.append(at); at += s.count }
        var r = le(at) + le(5) + le(0) + le(0)
        r += offsets.flatMap(le)
        r += [UInt8](repeating: 0, count: 24)
        return r + strings.flatMap { $0 }
    }
    var offset = 12 + records.count * 4
    var page: [UInt8] = [0, 0, 1, 0] + le(records.count)
    for r in records { page += le(offset); offset += r.count }
    page += le(0) + records.flatMap { $0 }
    return Data(Array("cook".utf8) + be(1) + be(page.count) + page + [UInt8](repeating: 0, count: 16))
}

@Suite struct CookieTests {
    @Test func findsTheRobloxCookie() throws {
        let data = cookieFile([(".evil.com", ".ROBLOSECURITY", "no"), (".roblox.com.evil.com", ".ROBLOSECURITY", "no"),
                               (".roblox.com", "other", "x"), (".roblox.com", ".ROBLOSECURITY", "yes")])
        let cookies = try BinaryCookies.parse(data)
        #expect(cookies.count == 4)
        #expect(BinaryCookies.roblosecurity(in: cookies) == "yes")
    }

    @Test func truncatedAndHostileFilesDoNotCrash() {
        let valid = cookieFile([(".roblox.com", ".ROBLOSECURITY", "value")])
        for length in 0..<valid.count {
            _ = try? BinaryCookies.parse(valid.prefix(length))
        }
        for index in 4..<valid.count {
            var mutated = valid
            mutated[index] = 0xFF
            _ = try? BinaryCookies.parse(mutated)
        }
        #expect(throws: BinaryCookies.FormatError.self) { try BinaryCookies.parse(Data("nope".utf8)) }
    }
}

@Suite struct APITests {
    @Test func credentialsOnlyGoToRobloxOverHTTPS() async {
        for good in ["https://roblox.com/x", "https://auth.roblox.com/v2/logout"] {
            #expect(RobloxAPI.mayReceiveCredentials(URL(string: good)))
        }
        for bad in ["http://auth.roblox.com", "https://roblox.com.evil.com", "https://evilroblox.com",
                    "https://auth.roblox.com@evil.com", "https://evil.com/?u=roblox.com"] {
            #expect(!RobloxAPI.mayReceiveCredentials(URL(string: bad)), "\(bad)")
        }
        let transport = FakeTransport()
        let api = RobloxAPI(transport: transport)
        await #expect(throws: APIError.self) { try await api.request("https://evil.com", cookie: "secret") }
        await #expect(throws: APIError.self) { try await api.request("https://roblox.com", cookie: "a\r\nX: y") }
        #expect(transport.requests.isEmpty)
    }

    @Test func accountLifecycle() async throws {
        let box = try Sandbox(); defer { box.destroy() }
        let transport = FakeTransport()
        transport.on("users/authenticated", #"{"id":42,"name":"builder","displayName":"Builder"}"#)
        transport.on("avatar-headshot", #"{"data":[{"targetId":42,"imageUrl":"https://img"}]}"#)
        transport.on("v2/logout", status: 403, headers: ["x-csrf-token": "tok"])
        transport.on("authentication-ticket", headers: ["rbx-authentication-ticket": "TICKET"])
        let credentials = MemoryCredentials()
        let manager = AccountManager(paths: box.paths, credentials: credentials, api: RobloxAPI(transport: transport))
        let cookie = String(repeating: "c", count: 200)

        await #expect(throws: APIError.self) { try await manager.add(cookie: cookie, source: .manual) }
        await manager.grantKeychainConsent()
        let account = try await manager.add(cookie: "  \(cookie)\n", source: .manual)
        #expect(account.userId == 42)
        #expect(account.avatarUrl == "https://img")
        #expect(await manager.activeCookie() == cookie)
        #expect(credentials.keys == ["roblox-cookie-42"])
        #expect(box.read(box.paths.accountsFile)?.contains(cookie) == false, "cookies never reach disk")

        let url = try await manager.signInLaunchURL()
        #expect(url.hasPrefix("roblox-player:1+launchmode:play+gameinfo:TICKET+"))

        try await manager.remove(42)
        #expect(credentials.keys.isEmpty)
        #expect(await manager.activeUserID() == nil)
    }

    @Test func regionRules() {
        #expect(Region.classify(countryCode: "US", city: "San Jose") == "US-WEST")
        #expect(Region.classify(countryCode: "US", city: "Dallas") == "US-CENTRAL")
        #expect(Region.classify(countryCode: "US", city: "Ashburn") == "US-EAST")
        #expect(Region.classify(countryCode: "de", city: "Frankfurt") == "EU")
        #expect(Region.classify(countryCode: "ZZ", city: "") == "OTHER")
        #expect(Region.placeID(in: "roblox://experiences/start?placeId=123&x=1") == "123")
        #expect(Region.placeID(in: "roblox-player:1+placelauncherurl:https%3A%2F%2Fx%3FplaceId%3D77%26a") == "77")
        #expect(Region.placeID(in: "roblox://navigation/home") == nil)
    }

    @Test func regionSelectionRespectsExplicitServers() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let api = RobloxAPI(transport: FakeTransport())
        let selector = RegionSelector(settings: box.settings, api: api, rovalra: RoValra(paths: box.paths, api: api),
                                      accounts: AccountManager(paths: box.paths, credentials: MemoryCredentials(), api: api))
        let url = "roblox://experiences/start?placeId=1"
        #expect(!selector.applies(to: url))
        box.settings[Settings.regionEnabled] = true
        box.settings[Settings.preferredRegion] = "EU"
        #expect(!selector.applies(to: url), "needs consent")
        box.settings[Settings.contributionConsent] = true
        #expect(selector.applies(to: url))
        #expect(!selector.applies(to: url + "&gameInstanceId=abc"))
        #expect(!selector.applies(to: url + "&linkCode=abc"))
    }
}

@Suite struct DiscordTests {
    @Test func framing() throws {
        var buffer = try DiscordFrame.encode(.handshake, ["v": 1])
        buffer.append(try DiscordFrame.encode(.frame, ["a": "b"]))
        let first = try #require(DiscordFrame.decode(&buffer))
        #expect(first.opcode == 0)
        #expect(String(decoding: first.body, as: UTF8.self) == #"{"v":1}"#)
        #expect(DiscordFrame.decode(&buffer)?.opcode == 1)
        #expect(DiscordFrame.decode(&buffer) == nil)
    }

    @Test func activityRespectsDiscordLimits() throws {
        var presence = Presence()
        presence.details = "x"
        presence.state = String(repeating: "s", count: 300)
        presence.buttons = [.init("1", "u"), .init("2", "u"), .init("3", "u")]
        let activity = presence.activity
        #expect((activity["details"] as? String)?.count == 2)
        #expect((activity["state"] as? String)?.count == 128)
        #expect((activity["buttons"] as? [[String: String]])?.count == 2)
        #expect(activity["assets"] == nil)
    }

    /// Talks to a stand-in Discord over a real unix socket.
    @Test func sendsPresenceOverSocket() async throws {
        let folder = "/tmp/mbx-\(UInt32.random(in: 0..<1_000_000))"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-I", "-c", """
        import socket,struct,sys,json
        s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(); print('ready',flush=True)
        c,_=s.accept(); f=c.makefile('rb')
        for _ in range(2):
            op,n=struct.unpack('<II',f.read(8)); body=f.read(n)
            print(op,body.decode(),flush=True)
            r=b'{}'; c.sendall(struct.pack('<II',1,len(r))+r)
        """, "\(folder)/discord-ipc-0"]
        let output = Pipe()
        server.standardOutput = output
        try server.run()
        defer { server.terminate() }
        _ = output.fileHandleForReading.availableData

        let client = DiscordClient(clientID: "abc", socketDirectory: folder, minimumInterval: 0.05)
        var presence = Presence()
        presence.details = "Testing"
        client.set(presence)
        server.waitUntilExit()
        client.stop()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(text.contains(#"0 {"client_id":"abc","v":1}"#))
        #expect(text.contains("SET_ACTIVITY"))
        #expect(text.contains("Testing"))
    }
}

@Suite struct ThemeTests {
    private let xml = """
    <BloxstrapCustomBootstrapper Version="1" Width="600" Height="300" Theme="Dark" Background="#FF101010">
      <Grid>
        <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="40"/></Grid.RowDefinitions>
        <TextBlock Name="StatusText" Grid.Row="1" HorizontalAlignment="Center"/>
        <Image Source="theme://assets/logo.png" Width="10" Height="10"/>
      </Grid>
      <ProgressBar Name="PrimaryProgressBar" Width="100" Height="4"/>
    </BloxstrapCustomBootstrapper>
    """

    @Test func parses() throws {
        let theme = try BootstrapperThemeParser.parse(Data(xml.utf8))
        #expect(theme.width == 600)
        #expect(theme.mode == .dark)
        #expect(theme.root.children.map(\.tag) == ["Grid", "ProgressBar"])
        #expect(theme.root.children[0].properties["RowDefinitions"]?.count == 2)
        #expect(theme.root.children[0].children.first?.name == "StatusText")
    }

    @Test func rejectsHostileInput() {
        let bomb = "<!DOCTYPE x [<!ENTITY a \"aaaa\">]><BloxstrapCustomBootstrapper>&a;</BloxstrapCustomBootstrapper>"
        let deep = "<BloxstrapCustomBootstrapper>" + String(repeating: "<Grid>", count: 100)
            + String(repeating: "</Grid>", count: 100) + "</BloxstrapCustomBootstrapper>"
        for bad in [bomb, deep, "<Other/>", "not xml"] {
            #expect(throws: (any Error).self) { try BootstrapperThemeParser.parse(Data(bad.utf8)) }
        }
    }

    @Test func colorsAndThickness() {
        #expect(ThemeColor("#80FF0000") == ThemeColor(r: 1, g: 0, b: 0, a: 128.0 / 255))
        #expect(ThemeColor("White") == ThemeColor(r: 1, g: 1, b: 1))
        #expect(ThemeColor("nonsense") == nil)
        #expect(Thickness("1,2") == Thickness(left: 1, top: 2, right: 1, bottom: 2))
        #expect(Thickness("1,2,3,4") == Thickness(left: 1, top: 2, right: 3, bottom: 4))
    }

    @Test func importCopiesOnlyReferencedFilesAndBlocksEscapes() throws {
        let box = try Sandbox(); defer { box.destroy() }
        let folder = box.root.appendingPathComponent("download")
        try box.write(xml, to: folder.appendingPathComponent("Theme.xml"))
        try box.write("png", to: folder.appendingPathComponent("assets/logo.png"))
        try box.write("private", to: folder.appendingPathComponent("tax-return.pdf"))
        try box.write("secret", to: box.root.appendingPathComponent("secret"))
        #expect(ThemeLibrary.resolve("theme://../secret", in: folder) == nil)
        #expect(ThemeLibrary.resolve("theme://assets\\logo.png", in: folder) != nil)

        let library = ThemeLibrary(paths: box.paths)
        let entry = try library.importTheme(from: folder.appendingPathComponent("Theme.xml"))
        #expect(Files.relativeFiles(in: library.folder(of: entry.id)) == ["Theme.xml", "assets/logo.png"])
        try library.activate(entry.id)
        #expect(library.activeTheme()?.theme.width == 600)
        try library.delete(entry.id)
        #expect(library.activeTheme() == nil)
        #expect(library.themes().isEmpty)
    }
}
