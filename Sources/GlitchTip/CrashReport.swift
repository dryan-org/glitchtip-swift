import Foundation

enum CrashReportError: Error, Sendable, Equatable, CustomStringConvertible {
    case missingBody
    case invalidJSON(part: String, message: String)
    case notAnObject(part: String)

    var description: String {
        switch self {
        case .missingBody: "the file has no JSON body after the header line"
        case .invalidJSON(let part, let message): "the \(part) is not valid JSON: \(message)"
        case .notAnObject(let part): "the \(part) is not a JSON object"
        }
    }
}

/// The parts of a macOS `.ips` crash report the event needs. The file is a one-line JSON header followed by one JSON
/// body, and which fields exist depends on the macOS release, so every field is optional and a missing one just
/// leaves that part out of the event.
struct CrashReport: Sendable, Equatable {
    struct Image: Sendable, Equatable {
        var name: String?
        var path: String?
        var base: UInt64?
        var arch: String?
    }

    struct Frame: Sendable, Equatable {
        var imageIndex: Int?
        var imageOffset: UInt64?
        var symbol: String?
        var sourceFile: String?
        var sourceLine: Int?
    }

    struct Thread: Sendable, Equatable {
        var triggered: Bool
        var frames: [Frame]
    }

    var incidentID: String?
    var processName: String?
    var processPath: String?
    var bundleID: String?
    var appVersion: String?
    var buildVersion: String?
    var bugType: String?
    var osVersion: String?
    var osTrain: String?
    var osBuild: String?
    var modelCode: String?
    var cpuType: String?
    var captureTime: Date?
    var headerTimestamp: Date?
    var exceptionType: String?
    var signal: String?
    var exceptionSubtype: String?
    var termination: JSONValue?
    var asi: JSONValue?
    var faultingThread: Int?
    var threads: [Thread]
    var images: [Image]

    /// When the crash happened, for the baseline and age checks. The file's own modification date is the last resort
    /// because copying or syncing a report changes it.
    func crashTime(fallback modified: Date) -> Date {
        captureTime ?? headerTimestamp ?? modified
    }

    /// The thread that crashed: the one flagged `triggered`, else the one `faultingThread` points at.
    var crashedThread: Thread? {
        if let triggered = threads.first(where: { $0.triggered }) { return triggered }
        guard let faultingThread, threads.indices.contains(faultingThread) else { return nil }
        return threads[faultingThread]
    }

    /// The crashed app's bundle (`/Applications/Foo.app`), cut from the process path. Images inside it are the app's
    /// own code; everything else is the system or a third party.
    var appBundlePath: String? {
        guard let processPath else { return nil }
        let components = processPath.split(separator: "/", omittingEmptySubsequences: true)
        guard let appIndex = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return "/" + components[...appIndex].joined(separator: "/")
    }

    /// The report's own image for the crashed process, used for the device architecture.
    var mainImage: Image? {
        images.first { $0.name != nil && $0.name == processName } ?? images.first
    }

    func isInApp(_ image: Image) -> Bool {
        if let name = image.name, name == processName { return true }
        guard let bundle = appBundlePath, let path = image.path else { return false }
        return path.hasPrefix(bundle + "/")
    }
}

extension CrashReport {
    static func parse(_ data: Data) throws(CrashReportError) -> CrashReport {
        guard let newline = data.firstIndex(of: 0x0A) else { throw .missingBody }
        let header = try decodeObject(data[data.startIndex..<newline], part: "header")
        let body = try decodeObject(data[data.index(after: newline)...], part: "body")

        let threads = (body["threads"]?.arrayValue ?? []).map { thread in
            Thread(
                triggered: thread["triggered"]?.boolValue ?? false,
                frames: (thread["frames"]?.arrayValue ?? []).map(Frame.init(json:))
            )
        }
        let images = (body["usedImages"]?.arrayValue ?? []).map { image in
            Image(
                name: image["name"]?.stringValue,
                path: image["path"]?.stringValue,
                base: image["base"]?.uint64Value,
                arch: image["arch"]?.stringValue
            )
        }

        return CrashReport(
            incidentID: header["incident_id"]?.stringValue ?? body["incident"]?.stringValue,
            processName: body["procName"]?.stringValue ?? header["app_name"]?.stringValue
                ?? header["name"]?.stringValue,
            processPath: body["procPath"]?.stringValue,
            bundleID: header["bundleID"]?.stringValue ?? body["bundleInfo"]?["CFBundleIdentifier"]?.stringValue,
            appVersion: header["app_version"]?.stringValue
                ?? body["bundleInfo"]?["CFBundleShortVersionString"]?.stringValue,
            buildVersion: header["build_version"]?.stringValue ?? body["bundleInfo"]?["CFBundleVersion"]?.stringValue,
            bugType: header["bug_type"]?.stringValue,
            osVersion: header["os_version"]?.stringValue,
            osTrain: body["osVersion"]?["train"]?.stringValue,
            osBuild: body["osVersion"]?["build"]?.stringValue,
            modelCode: body["modelCode"]?.stringValue,
            cpuType: body["cpuType"]?.stringValue,
            captureTime: body["captureTime"]?.stringValue.flatMap(CrashTimestamp.parse),
            headerTimestamp: header["timestamp"]?.stringValue.flatMap(CrashTimestamp.parse),
            exceptionType: body["exception"]?["type"]?.stringValue,
            signal: body["exception"]?["signal"]?.stringValue,
            exceptionSubtype: body["exception"]?["subtype"]?.stringValue,
            termination: body["termination"],
            asi: body["asi"],
            faultingThread: body["faultingThread"]?.intValue,
            threads: threads,
            images: images
        )
    }

    private static func decodeObject(_ data: Data, part: String) throws(CrashReportError) -> JSONValue {
        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw .invalidJSON(part: part, message: error.localizedDescription)
        }
        guard value.isObject else { throw .notAnObject(part: part) }
        return value
    }
}

extension CrashReport.Frame {
    init(json: JSONValue) {
        self.init(
            imageIndex: json["imageIndex"]?.intValue,
            imageOffset: json["imageOffset"]?.uint64Value,
            symbol: json["symbol"]?.stringValue,
            sourceFile: json["sourceFile"]?.stringValue,
            sourceLine: json["sourceLine"]?.intValue
        )
    }
}

/// Parses the timestamps in crash reports (`2026-12-11 17:10:49.5200 -0500`). `DateFormatter` cannot cope with the
/// fractional part, which is 2 digits in the header and 4 in the body.
enum CrashTimestamp {
    static func parse(_ text: String) -> Date? {
        let parts = text.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let day = parts[0].split(separator: "-").compactMap { Int($0) }
        let clock = parts[1].split(separator: ":")
        guard day.count == 3, clock.count == 3 else { return nil }
        let secondParts = clock[2].split(separator: ".", maxSplits: 1)
        guard let hour = Int(clock[0]), let minute = Int(clock[1]), let second = secondParts.first.flatMap({ Int($0) })
        else { return nil }
        let fraction = secondParts.count == 2 ? Double("0." + secondParts[1]) ?? 0 : 0
        guard (1...12).contains(day[1]), (1...31).contains(day[2]), (0...23).contains(hour),
            (0...59).contains(minute), (0...60).contains(second)
        else { return nil }

        var offset = 0
        if parts.count >= 3 {
            guard let zone = zoneOffset(parts[2]) else { return nil }
            offset = zone
        }
        guard let timeZone = TimeZone(secondsFromGMT: offset) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(
            year: day[0], month: day[1], day: day[2], hour: hour, minute: minute, second: second)
        return calendar.date(from: components)?.addingTimeInterval(fraction)
    }

    private static func zoneOffset(_ text: Substring) -> Int? {
        guard text.count == 5, let sign = text.first, sign == "+" || sign == "-",
            let hours = Int(text.dropFirst().prefix(2)), let minutes = Int(text.suffix(2))
        else { return nil }
        return (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)
    }
}

extension Date {
    /// UTC with milliseconds, which is what Sentry reads. The formatter truncates and a parsed fraction such as .52
    /// is held as .5199999, so half a millisecond is added first to keep the printed value equal to the parsed one.
    var sentryTimestamp: String {
        addingTimeInterval(0.0005).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}
