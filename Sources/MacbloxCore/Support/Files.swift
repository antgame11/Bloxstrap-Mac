import Foundation

public enum Files {
    public static var fm: FileManager { .default }

    public static func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    public static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    public static func createDirectory(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public static func remove(_ url: URL) throws {
        guard exists(url) || isSymlink(url) else { return }
        try fm.removeItem(at: url)
    }

    public static func isSymlink(_ url: URL) -> Bool {
        (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    /// Copies `source` to exactly `destination`, replacing whatever is there.
    public static func replace(_ destination: URL, withCopyOf source: URL) throws {
        try remove(destination)
        try createDirectory(destination.deletingLastPathComponent())
        try fm.copyItem(at: source, to: destination)
    }

    public static func contents(_ url: URL) -> [URL] {
        ((try? fm.contentsOfDirectory(atPath: url.path)) ?? [])
            .filter { $0 != ".DS_Store" }
            .sorted()
            .map { url.appendingPathComponent($0) }
    }

    /// Every regular file below `url`, as paths relative to it.
    public static func relativeFiles(in url: URL) -> [String] {
        guard let enumerator = fm.enumerator(atPath: url.path) else { return [] }
        var files: [String] = []
        while let path = enumerator.nextObject() as? String {
            if enumerator.fileAttributes?[.type] as? FileAttributeType == .typeRegular,
               (path as NSString).lastPathComponent != ".DS_Store" {
                files.append(path)
            }
        }
        return files.sorted()
    }

    /// Merges the contents of `source` into `destination`, overwriting files with the same name.
    /// Symbolic links in the source are skipped so a mod cannot point Roblox at arbitrary files.
    public static func merge(_ source: URL, into destination: URL, excluding: (String) -> Bool = { _ in false }) throws {
        if !isDirectory(source) {
            if excluding(source.lastPathComponent) || isSymlink(source) { return }
            try replace(destination, withCopyOf: source)
            return
        }
        if isSymlink(source) { return }
        if exists(destination) && !isDirectory(destination) { try remove(destination) }
        try createDirectory(destination)
        for child in contents(source) {
            try merge(child, into: destination.appendingPathComponent(child.lastPathComponent), excluding: excluding)
        }
    }

    public static func writeAtomically(_ data: Data, to url: URL) throws {
        try createDirectory(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
    }

    /// True when `url` resolves to a location inside `directory`.
    public static func isContained(_ url: URL, in directory: URL) -> Bool {
        let child = url.standardizedFileURL.resolvingSymlinksInPath().path
        let parent = directory.standardizedFileURL.resolvingSymlinksInPath().path
        return child.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/")
    }
}

public enum JSONFile {
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            Log.error("Couldn't decode \(url.lastPathComponent): \(error)", "JSON")
            return nil
        }
    }

    public static func write<T: Encodable>(_ value: T, to url: URL, pretty: Bool = true) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        try Files.writeAtomically(encoder.encode(value), to: url)
    }
}
