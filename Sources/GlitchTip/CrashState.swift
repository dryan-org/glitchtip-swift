import Foundation

/// What survives between launches: when reporting began, and which crashes were already delivered.
struct CrashState: Codable, Sendable, Equatable {
    /// Crashes at or before this moment are never sent, so installing the library does not replay old history.
    var baseline: Date
    /// Event id to the crash time, so entries can be dropped once `maxAge` would filter the report out anyway.
    var handled: [String: Date] = [:]

    mutating func markHandled(_ eventID: String, crashTime: Date) {
        handled[eventID] = crashTime
    }

    func isHandled(_ eventID: String) -> Bool {
        handled[eventID] != nil
    }

    mutating func prune(now: Date, maxAge: TimeInterval) {
        let cutoff = now.addingTimeInterval(-maxAge)
        handled = handled.filter { $0.value >= cutoff }
    }
}

enum CrashStateStore {
    static let fileName = "glitchtip-crash-reports.json"

    /// Nil when no state file exists yet, which is how the first run is recognised.
    static func load(from url: URL) throws -> CrashState? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(CrashState.self, from: Data(contentsOf: url))
    }

    /// Atomic, so a crash while writing leaves the old state instead of a half file.
    static func save(_ state: CrashState, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(state).write(to: url, options: .atomic)
    }

    static func defaultURL(directoryName: String) throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(fileName)
    }
}
