import Foundation

public struct Service: Codable, Identifiable {
    public let name: String
    public let binary: String
    public let arguments: [String]
    public let supervisor: Int32?
    public let processes: [Int32]
    public let stopped: Bool
    public let log: String
    public let issue: String?
    public var id: String { name }
    public init(name: String, binary: String, arguments: [String], supervisor: Int32?, processes: [Int32], stopped: Bool, log: String, issue: String?) {
        self.name = name; self.binary = binary; self.arguments = arguments
        self.supervisor = supervisor; self.processes = processes; self.stopped = stopped; self.log = log; self.issue = issue
    }
    public var bundleURL: URL? { Self.bundleURL(for: binary) }
    public static func bundleURL(for binary: String) -> URL? {
        var path = URL(fileURLWithPath: binary).standardizedFileURL
        while path.path != "/" && !path.path.isEmpty {
            if path.pathExtension.lowercased() == "app" { return path }
            path.deleteLastPathComponent()
        }
        return nil
    }
}

public struct WatchError: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public enum Command {
    public static func run(_ path: String, _ args: [String]) throws -> (Int32, Data) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }
    public static func checked(_ path: String, _ args: [String]) throws -> Data {
        let (status, data) = try run(path, args)
        guard status == 0 else { throw WatchError(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
        return data
    }
}
