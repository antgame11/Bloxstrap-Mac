import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let output: String
    public let errorOutput: String
}

public struct CommandError: LocalizedError {
    public let command: String
    public let result: CommandResult
    public var errorDescription: String? {
        "\(command) failed with status \(result.status): \(result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

/// Runs system tools directly, without a shell, so arguments never need escaping.
public enum Shell {
    @discardableResult
    public static func run(_ executable: String, _ arguments: [String] = [], currentDirectory: URL? = nil) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()

        // Both pipes are drained concurrently so a chatty tool can't block on a full buffer.
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        return CommandResult(
            status: process.terminationStatus,
            output: String(decoding: outData, as: UTF8.self),
            errorOutput: String(decoding: errData, as: UTF8.self)
        )
    }

    /// Like `run`, but throws when the tool exits with a non-zero status.
    @discardableResult
    public static func check(_ executable: String, _ arguments: [String] = [], currentDirectory: URL? = nil) throws -> CommandResult {
        let result = try run(executable, arguments, currentDirectory: currentDirectory)
        guard result.status == 0 else {
            throw CommandError(command: (executable as NSString).lastPathComponent, result: result)
        }
        return result
    }
}
