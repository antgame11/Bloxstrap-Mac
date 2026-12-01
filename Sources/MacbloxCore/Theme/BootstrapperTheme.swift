import Foundation

/// A parsed Bloxstrap custom bootstrapper (`<BloxstrapCustomBootstrapper>` XML).
public struct BootstrapperTheme: Sendable {
    public enum Mode: String, Sendable { case system, dark, light }

    public let width: Double
    public let height: Double
    public let mode: Mode
    public let root: ThemeNode
}

/// One XAML element. Attributes are kept as written and interpreted by the renderer.
public struct ThemeNode: Sendable {
    public let tag: String
    public var attributes: [String: String]
    public var children: [ThemeNode]
    /// Property elements such as `<Grid.RowDefinitions>`, keyed by the part after the dot.
    public var properties: [String: [ThemeNode]]
    public var text: String

    public var name: String? { attributes["Name"] ?? attributes["x:Name"] }

    public subscript(_ key: String) -> String? { attributes[key] }

    public func number(_ key: String) -> Double? {
        guard let value = attributes[key]?.trimmingCharacters(in: .whitespaces), let n = Double(value), n.isFinite else { return nil }
        return n
    }
}

public struct ThemeColor: Equatable, Sendable {
    public var r, g, b, a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    private static let named: [String: UInt32] = [
        "white": 0xffffff, "black": 0x000000, "red": 0xff0000, "green": 0x008000, "lime": 0x00ff00,
        "blue": 0x0000ff, "yellow": 0xffff00, "orange": 0xffa500, "purple": 0x800080, "pink": 0xffc0cb,
        "gray": 0x808080, "grey": 0x808080, "darkgray": 0xa9a9a9, "lightgray": 0xd3d3d3, "silver": 0xc0c0c0,
        "cyan": 0x00ffff, "aqua": 0x00ffff, "magenta": 0xff00ff, "brown": 0xa52a2a, "navy": 0x000080,
        "teal": 0x008080, "gold": 0xffd700, "crimson": 0xdc143c, "violet": 0xee82ee, "indigo": 0x4b0082,
    ]

    /// Accepts `#RRGGBB`, `#AARRGGBB`, their short forms and common colour names.
    public init?(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value.lowercased() == "transparent" {
            self.init(r: 0, g: 0, b: 0, a: 0)
            return
        }
        if let rgb = Self.named[value.lowercased()] {
            self.init(r: Double(rgb >> 16 & 0xff) / 255, g: Double(rgb >> 8 & 0xff) / 255, b: Double(rgb & 0xff) / 255)
            return
        }
        guard value.hasPrefix("#") else { return nil }
        var hex = String(value.dropFirst())
        if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 || hex.count == 8, hex.allSatisfy(\.isHexDigit), let n = UInt64(hex, radix: 16) else { return nil }
        let alpha = hex.count == 8 ? Double(n >> 24 & 0xff) / 255 : 1
        self.init(r: Double(n >> 16 & 0xff) / 255, g: Double(n >> 8 & 0xff) / 255, b: Double(n & 0xff) / 255, a: alpha)
    }
}

/// XAML Thickness: "all", "horizontal,vertical" or "left,top,right,bottom".
public struct Thickness: Equatable, Sendable {
    public var left, top, right, bottom: Double
    public static let zero = Thickness(left: 0, top: 0, right: 0, bottom: 0)

    public init(left: Double, top: Double, right: Double, bottom: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    public init(_ text: String?) {
        let n = (text ?? "").split(whereSeparator: { $0 == "," || $0 == " " }).map { Double($0) ?? 0 }
        switch n.count {
        case 1: self.init(left: n[0], top: n[0], right: n[0], bottom: n[0])
        case 2: self.init(left: n[0], top: n[1], right: n[0], bottom: n[1])
        case 4: self.init(left: n[0], top: n[1], right: n[2], bottom: n[3])
        default: self.init(left: 0, top: 0, right: 0, bottom: 0)
        }
    }
}

public enum BootstrapperThemeParser {
    public struct ThemeError: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    private static let maxBytes = 1 << 20
    private static let maxDepth = 32

    public static func parse(_ data: Data) throws -> BootstrapperTheme {
        guard data.count <= maxBytes else { throw ThemeError(message: "The theme file is too large.") }
        // Entity declarations are never needed by a theme and can be used to exhaust memory.
        if String(decoding: data, as: UTF8.self).range(of: "<!DOCTYPE", options: .caseInsensitive) != nil {
            throw ThemeError(message: "Themes may not declare a DOCTYPE.")
        }
        let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        guard let element = document.rootElement(), element.name == "BloxstrapCustomBootstrapper" else {
            throw ThemeError(message: "This isn't a Bloxstrap bootstrapper theme.")
        }
        let root = try node(element, depth: 0)
        let mode: BootstrapperTheme.Mode = root["Theme"] == "Dark" ? .dark : root["Theme"] == "Light" ? .light : .system
        return BootstrapperTheme(
            width: min(max(root.number("Width") ?? 500, 50), 4000),
            height: min(max(root.number("Height") ?? 320, 50), 4000),
            mode: mode, root: root)
    }

    private static func node(_ element: XMLElement, depth: Int) throws -> ThemeNode {
        guard depth < maxDepth else { throw ThemeError(message: "The theme is nested too deeply.") }
        let tag = element.name ?? ""
        var attributes: [String: String] = [:]
        for attribute in element.attributes ?? [] {
            if let name = attribute.name { attributes[name] = attribute.stringValue ?? "" }
        }
        var result = ThemeNode(tag: tag, attributes: attributes, children: [], properties: [:], text: "")
        for child in element.children ?? [] {
            if let childElement = child as? XMLElement {
                let name = childElement.name ?? ""
                if let dot = name.firstIndex(of: ".") {
                    let property = String(name[name.index(after: dot)...])
                    let values = try (childElement.children ?? []).compactMap { $0 as? XMLElement }
                        .map { try node($0, depth: depth + 1) }
                    // Content and Child hold ordinary children.
                    if property == "Content" || property == "Child" {
                        result.children += values
                    } else {
                        result.properties[property] = values
                    }
                } else if name != "TitleBar" {
                    result.children.append(try node(childElement, depth: depth + 1))
                }
            } else if child.kind == .text {
                result.text += (child.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return result
    }
}

// MARK: - Library

public struct ThemeEntry: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var hasAssets: Bool
}

/// Imported themes, plus which one is active.
public final class ThemeLibrary: @unchecked Sendable {
    private struct Index: Codable {
        var themes: [ThemeEntry] = []
        var activeThemeId: String?
    }

    private let paths: AppPaths

    public init(paths: AppPaths) {
        self.paths = paths
    }

    private var indexFile: URL { paths.themesDir.appendingPathComponent("index.json") }
    private func load() -> Index { JSONFile.read(Index.self, from: indexFile) ?? Index() }
    private func save(_ index: Index) throws { try JSONFile.write(index, to: indexFile) }

    public func themes() -> [ThemeEntry] { load().themes }
    public var activeID: String? { load().activeThemeId }

    public func folder(of id: String) -> URL { paths.themesDir.appendingPathComponent(id, isDirectory: true) }

    /// The active theme and the folder its `theme://` references resolve against.
    public func activeTheme() -> (theme: BootstrapperTheme, assets: URL)? {
        guard let data = try? Data(contentsOf: paths.activeThemeFile) else { return nil }
        do {
            return (try BootstrapperThemeParser.parse(data), paths.activeThemeAssetsDir)
        } catch {
            Log.warn("Couldn't load the bootstrapper theme: \(error.localizedDescription)", "Theme")
            return nil
        }
    }

    /// Resolves a `theme://` reference, refusing anything outside the theme's folder.
    public static func resolve(_ reference: String, in folder: URL) -> URL? {
        guard reference.hasPrefix("theme://") else { return nil }
        var relative = String(reference.dropFirst("theme://".count))
        if let hash = relative.firstIndex(of: "#") { relative = String(relative[..<hash]) }
        relative = (relative.removingPercentEncoding ?? relative).replacingOccurrences(of: "\\", with: "/")
        let url = folder.appendingPathComponent(relative)
        return Files.isContained(url, in: folder) && Files.exists(url) ? url : nil
    }

    /// Imports a `.zip` containing Theme.xml, or a Theme.xml and the files it references.
    @discardableResult
    public func importTheme(from source: URL) throws -> ThemeEntry {
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        let destination = folder(of: id)
        do {
            if source.pathExtension.lowercased() == "zip" {
                let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("macblox-theme-\(id)")
                defer { try? Files.remove(temporary) }
                try Files.createDirectory(temporary)
                try Shell.check("/usr/bin/ditto", ["-xk", source.path, temporary.path])
                var root = temporary
                let top = Files.contents(temporary).filter { $0.lastPathComponent != "__MACOSX" }
                if top.count == 1, Files.exists(top[0].appendingPathComponent("Theme.xml")) { root = top[0] }
                let xml = root.appendingPathComponent("Theme.xml")
                guard Files.exists(xml), !Files.isSymlink(xml) else {
                    throw BootstrapperThemeParser.ThemeError(message: "The zip does not contain Theme.xml.")
                }
                _ = try BootstrapperThemeParser.parse(Data(contentsOf: xml))
                try Files.merge(root, into: destination, excluding: { $0 == ".DS_Store" })
            } else {
                let data = try Data(contentsOf: source)
                let theme = try BootstrapperThemeParser.parse(data)
                try Files.writeAtomically(data, to: destination.appendingPathComponent("Theme.xml"))
                // Only the referenced files are copied, never the whole folder the XML happens to be in.
                let sourceFolder = source.deletingLastPathComponent()
                for reference in Self.references(in: theme.root) {
                    guard let file = Self.resolve(reference, in: sourceFolder) else { continue }
                    let relative = String(file.standardizedFileURL.path.dropFirst(sourceFolder.standardizedFileURL.path.count + 1))
                    try Files.replace(destination.appendingPathComponent(relative), withCopyOf: file)
                }
            }
        } catch {
            try? Files.remove(destination)
            throw error
        }
        let hasAssets = Files.contents(destination).contains { $0.lastPathComponent != "Theme.xml" }
        let base = source.deletingPathExtension().lastPathComponent
        let entry = ThemeEntry(id: id, name: base, hasAssets: hasAssets)
        var index = load()
        index.themes.append(entry)
        try save(index)
        return entry
    }

    static func references(in node: ThemeNode) -> Set<String> {
        var result = Set(node.attributes.values.filter { $0.hasPrefix("theme://") })
        for child in node.children { result.formUnion(references(in: child)) }
        for list in node.properties.values { for child in list { result.formUnion(references(in: child)) } }
        return result
    }

    public func activate(_ id: String?) throws {
        var index = load()
        if let id, let entry = index.themes.first(where: { $0.id == id }) {
            let source = folder(of: id)
            try Files.replace(paths.activeThemeFile, withCopyOf: source.appendingPathComponent("Theme.xml"))
            try Files.remove(paths.activeThemeAssetsDir)
            if entry.hasAssets { try Files.replace(paths.activeThemeAssetsDir, withCopyOf: source) }
            index.activeThemeId = id
        } else {
            try Files.remove(paths.activeThemeFile)
            try Files.remove(paths.activeThemeAssetsDir)
            index.activeThemeId = nil
        }
        try save(index)
    }

    public func rename(_ id: String, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var index = load()
        guard let i = index.themes.firstIndex(where: { $0.id == id }) else { return }
        index.themes[i].name = trimmed
        try save(index)
    }

    public func delete(_ id: String) throws {
        if load().activeThemeId == id { try activate(nil) }
        var index = load()
        index.themes.removeAll { $0.id == id }
        try save(index)
        try Files.remove(folder(of: id))
    }

    public func export(_ id: String, to zip: URL) throws {
        try Files.remove(zip)
        try Shell.check("/usr/bin/ditto", ["-ck", "--norsrc", folder(of: id).path, zip.path])
    }
}
