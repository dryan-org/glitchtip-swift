import Foundation

struct CrashEvent: Sendable, Equatable {
    let id: String
    let json: JSONValue
}

/// Derives the event id. It comes from the report, never from a fresh UUID, so sending the same crash twice (after a
/// lost response, or a state file that was reset) is a duplicate on the server instead of a second issue.
enum EventID {
    static func make(incidentID: String?, fileName: String) -> String {
        if let incidentID {
            let id = incidentID.lowercased().replacingOccurrences(of: "-", with: "")
            if id.count == 32, id.allSatisfy(\.isHexDigit) { return id }
        }
        return derived(from: fileName)
    }

    /// Two FNV-1a passes with different seeds make the 128 bits an event id needs. Not for security, only so the
    /// same file name always yields the same id.
    static func derived(from fileName: String) -> String {
        func fnv(seed: UInt64) -> UInt64 {
            var hash = seed
            for byte in fileName.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01B3
            }
            return hash
        }
        let high = fnv(seed: 0xCBF2_9CE4_8422_2325)
        let low = fnv(seed: 0x8422_2325_CBF2_9CE4)
        return hex16(high) + hex16(low)
    }

    private static func hex16(_ value: UInt64) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }
}

/// Reports carry the user's home folder in image paths, source file paths and crash annotations.
enum PathScrubber {
    static func scrub(_ text: String) -> String {
        text.replacing(#//Users/[^/\s"'<>()\[\]]+/#, with: "/Users/USER")
    }
}

/// Turns a parsed report into a Sentry event. Pure: the same report always gives the same JSON.
enum EventBuilder {
    static func build(report: CrashReport, fileName: String, modified: Date, environment: String?) -> CrashEvent {
        let id = EventID.make(incidentID: report.incidentID, fileName: fileName)
        let crashTime = report.crashTime(fallback: modified)

        let event = JSONValue.compact([
            "event_id": .string(id),
            "timestamp": .string(crashTime.sentryTimestamp),
            "platform": "cocoa",
            "level": "fatal",
            "logger": .string(GlitchTipSDK.name),
            "sdk": ["name": .string(GlitchTipSDK.name), "version": .string(GlitchTipSDK.version)],
            "release": release(for: report).map(JSONValue.string),
            "environment": environment.map(JSONValue.string),
            "exception": ["values": [exception(for: report)]],
            "tags": tags(for: report),
            "contexts": contexts(for: report),
            "extra": extra(for: report),
        ])

        // Scrubbing the finished tree, not each field, so a new field cannot forget it.
        return CrashEvent(id: id, json: event.mappingStrings(PathScrubber.scrub))
    }

    /// From the report, not the running app: the crash may come from an older build than the one now reporting it.
    static func release(for report: CrashReport) -> String? {
        var release = report.bundleID ?? ""
        if let version = report.appVersion { release += (release.isEmpty ? "" : "@") + version }
        if let build = report.buildVersion { release += (release.isEmpty ? "" : "+") + build }
        return release.isEmpty ? nil : release
    }

    static func exceptionValue(for report: CrashReport) -> String {
        switch (report.signal, report.exceptionSubtype) {
        case (let signal?, let subtype?): return "\(signal): \(subtype)"
        case (let signal?, nil): return signal
        case (nil, let subtype?): return subtype
        case (nil, nil): return report.termination?["indicator"]?.stringValue ?? "The app crashed"
        }
    }

    private static func exception(for report: CrashReport) -> JSONValue {
        let frames = (report.crashedThread?.frames ?? []).reversed().map { frame(for: $0, in: report) }
        return .compact([
            "type": .string(report.exceptionType ?? report.termination?["namespace"]?.stringValue ?? "Crash"),
            "value": .string(exceptionValue(for: report)),
            "mechanism": ["type": "mach", "handled": false],
            "stacktrace": frames.isEmpty ? nil : ["frames": .array(frames)],
        ])
    }

    private static func frame(for frame: CrashReport.Frame, in report: CrashReport) -> JSONValue {
        let image = frame.imageIndex.flatMap { report.images.indices.contains($0) ? report.images[$0] : nil }
        let address = image?.base.flatMap { base in
            frame.imageOffset.flatMap { offset -> UInt64? in
                let (sum, overflow) = base.addingReportingOverflow(offset)
                return overflow ? nil : sum
            }
        }
        let function = frame.symbol ?? address.map(hex) ?? frame.imageOffset.map(hex) ?? "<unknown>"
        return .compact([
            "function": .string(function),
            "package": image?.name.map(JSONValue.string),
            "instruction_addr": address.map { .string(hex($0)) },
            "filename": frame.sourceFile.map(JSONValue.string),
            "lineno": frame.sourceLine.map(JSONValue.int),
            "in_app": .bool(image.map(report.isInApp) ?? false),
        ])
    }

    private static func tags(for report: CrashReport) -> JSONValue {
        .compact([
            "bug_type": report.bugType.map(JSONValue.string),
            "os_version": (report.osVersion ?? report.osTrain).map(JSONValue.string),
            "model": report.modelCode.map(JSONValue.string),
            "app_version": report.appVersion.map(JSONValue.string),
            "build_version": report.buildVersion.map(JSONValue.string),
        ])
    }

    private static func contexts(for report: CrashReport) -> JSONValue {
        let os = OSVersion(header: report.osVersion, train: report.osTrain, build: report.osBuild)
        return .compact([
            "os": .compact([
                "name": "macOS",
                "version": os.version.map(JSONValue.string),
                "build": os.build.map(JSONValue.string),
            ]),
            "device": .compact([
                "model": report.modelCode.map(JSONValue.string),
                "arch": architecture(for: report).map(JSONValue.string),
            ]),
            "app": .compact([
                "app_name": report.processName.map(JSONValue.string),
                "app_identifier": report.bundleID.map(JSONValue.string),
                "app_version": report.appVersion.map(JSONValue.string),
                "app_build": report.buildVersion.map(JSONValue.string),
            ]),
        ])
    }

    private static func extra(for report: CrashReport) -> JSONValue {
        .compact([
            "termination": report.termination,
            "asi": report.asi,
        ])
    }

    private static func architecture(for report: CrashReport) -> String? {
        if let arch = report.mainImage?.arch { return arch }
        switch report.cpuType {
        case "ARM-64": return "arm64"
        case "X86-64": return "x86_64"
        case let other?: return other.lowercased()
        case nil: return nil
        }
    }

    private static func hex(_ value: UInt64) -> String {
        "0x" + String(value, radix: 16)
    }
}

/// `macOS 27.2.1 (26B8132)` in the header, or `train` and `build` in the body.
struct OSVersion: Sendable, Equatable {
    var version: String?
    var build: String?

    init(header: String?, train: String?, build: String?) {
        let fromHeader = Self.parse(header)
        self.version = Self.parse(train).version ?? fromHeader.version
        self.build = build ?? fromHeader.build
    }

    private static func parse(_ text: String?) -> (version: String?, build: String?) {
        guard let text else { return (nil, nil) }
        let words = text.split(separator: " ").map(String.init)
        let version = words.first { $0.first?.isNumber == true }
        let build = words.first { $0.hasPrefix("(") && $0.hasSuffix(")") }.map { String($0.dropFirst().dropLast()) }
        return (version, build)
    }
}
