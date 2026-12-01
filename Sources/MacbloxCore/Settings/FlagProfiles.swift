import Foundation

public struct EditorFlag: Codable, Equatable, Sendable {
    public var flag: String
    public var enabled: Bool
    public var value: JSONValue

    public init(flag: String, enabled: Bool = true, value: JSONValue) {
        self.flag = flag
        self.enabled = enabled
        self.value = value
    }

    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.range(of: "^[A-Za-z0-9_;]+$", options: .regularExpression) != nil
    }
}

public struct FlagProfile: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case `default`, game
    }

    public var name: String
    public var type: Kind
    public var games: [String]?
    public var flags: [EditorFlag]

    public init(name: String, type: Kind = .default, games: [String]? = [], flags: [EditorFlag] = []) {
        self.name = name
        self.type = type
        self.games = games
        self.flags = flags
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        type = (try? c.decode(Kind.self, forKey: .type)) ?? .default
        games = try c.decodeIfPresent([String].self, forKey: .games)
        flags = try c.decode([EditorFlag].self, forKey: .flags)
    }
}

public struct ProfileError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

public final class FlagProfileStore: @unchecked Sendable {
    private let paths: AppPaths

    public init(paths: AppPaths) {
        self.paths = paths
    }

    private var selectionFile: URL { paths.configDir.appendingPathComponent("profiles.json") }

    private struct Selection: Codable {
        var selected: String?
    }

    /// Turns a profile name into a lowercase identifier that is safe as a file name.
    public static func identifier(for name: String) -> String {
        var id = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        id = id.replacingOccurrences(of: "\\s+", with: "-", options: .regularExpression)
        id = id.replacingOccurrences(of: "[^a-z0-9\\-_]", with: "", options: .regularExpression)
        id = id.replacingOccurrences(of: "^-+|-+$", with: "", options: .regularExpression)
        return id.replacingOccurrences(of: "--+", with: "-", options: .regularExpression)
    }

    private func file(for name: String) throws -> URL {
        let id = Self.identifier(for: name)
        guard !id.isEmpty else { throw ProfileError(message: "The profile name needs at least one letter or number.") }
        return paths.profilesDir.appendingPathComponent("\(id).json")
    }

    public func all() -> [FlagProfile] {
        Files.contents(paths.profilesDir)
            .filter { $0.pathExtension == "json" }
            .compactMap { JSONFile.read(FlagProfile.self, from: $0) }
    }

    public func profile(named name: String) -> FlagProfile? {
        guard let url = try? file(for: name) else { return nil }
        return JSONFile.read(FlagProfile.self, from: url)
    }

    public func create(_ profile: FlagProfile) throws {
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ProfileError(message: "Profile name can't be blank.") }
        let url = try file(for: name)
        guard !Files.exists(url) else { throw ProfileError(message: "A profile with the same name already exists.") }
        var copy = profile
        copy.name = name
        try JSONFile.write(copy, to: url)
    }

    public func save(_ profile: FlagProfile) throws {
        try JSONFile.write(profile, to: file(for: profile.name))
    }

    public func delete(named name: String) throws {
        let url = try file(for: name)
        guard Files.exists(url) else { throw ProfileError(message: "Couldn't delete the profile, it doesn't exist.") }
        try Files.remove(url)
    }

    public func importProfile(from url: URL) throws -> FlagProfile {
        guard let profile = JSONFile.read(FlagProfile.self, from: url) else {
            throw ProfileError(message: "That file isn't a flag profile.")
        }
        try create(profile)
        return profile
    }

    public func selectedProfile(among profiles: [FlagProfile]? = nil) -> FlagProfile? {
        let list = profiles ?? all()
        let selected = JSONFile.read(Selection.self, from: selectionFile)?.selected
        return list.first { Self.identifier(for: $0.name) == selected } ?? list.first
    }

    public func select(_ name: String) throws {
        try JSONFile.write(Selection(selected: Self.identifier(for: name)), to: selectionFile)
    }

    /// Removes the given flags from every profile.
    public func removeFlags(_ names: Set<String>) throws {
        for var profile in all() {
            profile.flags.removeAll { names.contains($0.flag) }
            try save(profile)
        }
    }
}
