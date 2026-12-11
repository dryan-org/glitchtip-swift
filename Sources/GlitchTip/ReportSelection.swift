import Foundation

/// A candidate file read from the reports directory.
struct ReportFile: Sendable, Equatable {
    let fileName: String
    let modified: Date
    let data: Data
}

struct PlannedReport: Sendable, Equatable {
    let file: ReportFile
    let report: CrashReport
    let crashTime: Date
    let eventID: String
}

/// A report that matched by name and age but could not be parsed. It is marked handled so it is not retried forever.
struct UnreadableReport: Sendable, Equatable {
    let fileName: String
    let eventID: String
    let modified: Date
    let message: String
}

struct ReportPlan: Sendable, Equatable {
    var reports: [PlannedReport] = []
    var unreadable: [UnreadableReport] = []
}

/// Decides which report files to send. Pure: it takes the file contents, the state and the clock, so the rules can be
/// tested without a reports directory or a network.
enum ReportSelection {
    static let maxReportsPerRun = 10

    /// `<processName>-<date>.ips`. The character after the dash must be a digit so that `Foo-Helper-2026...ips` is not
    /// taken for a report of the process `Foo`.
    static func matches(fileName: String, processName: String) -> Bool {
        let prefix = processName + "-"
        guard fileName.hasPrefix(prefix), fileName.hasSuffix(".ips") else { return false }
        return fileName.dropFirst(prefix.count).first?.isNumber == true
    }

    static func plan(
        files: [ReportFile],
        state: CrashState,
        now: Date,
        maxAge: TimeInterval,
        bundleID: String?,
        limit: Int = maxReportsPerRun
    ) -> ReportPlan {
        let cutoff = now.addingTimeInterval(-maxAge)
        var plan = ReportPlan()
        var candidates: [PlannedReport] = []

        for file in files {
            let report: CrashReport
            do {
                report = try CrashReport.parse(file.data)
            } catch {
                let eventID = EventID.derived(from: file.fileName)
                if file.modified > state.baseline, file.modified >= cutoff, !state.isHandled(eventID) {
                    plan.unreadable.append(
                        UnreadableReport(
                            fileName: file.fileName, eventID: eventID, modified: file.modified,
                            message: error.description))
                }
                continue
            }

            if let bundleID, let reportBundleID = report.bundleID, reportBundleID != bundleID { continue }
            let crashTime = report.crashTime(fallback: file.modified)
            let eventID = EventID.make(incidentID: report.incidentID, fileName: file.fileName)
            guard crashTime > state.baseline, crashTime >= cutoff, !state.isHandled(eventID) else { continue }
            candidates.append(PlannedReport(file: file, report: report, crashTime: crashTime, eventID: eventID))
        }

        plan.reports = Array(candidates.sorted { $0.crashTime > $1.crashTime }.prefix(limit))
        return plan
    }
}

enum ReportFiles {
    struct Loaded: Sendable, Equatable {
        var files: [ReportFile] = []
        var errors: [String] = []
    }

    /// Reads the matching files directly inside `directory`. Files last modified before `cutoff` are skipped unread:
    /// a report is written when the crash happens, so an old modification date means an old crash.
    static func load(in directory: URL, processName: String, modifiedSince cutoff: Date) throws -> Loaded {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return Loaded()
        }

        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        let urls = try manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys,
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])

        var loaded = Loaded()
        for url in urls where matches(url, processName: processName) {
            do {
                let values = try url.resourceValues(forKeys: Set(keys))
                guard values.isRegularFile == true, let modified = values.contentModificationDate, modified >= cutoff
                else { continue }
                loaded.files.append(
                    ReportFile(fileName: url.lastPathComponent, modified: modified, data: try Data(contentsOf: url)))
            } catch {
                loaded.errors.append("\(url.lastPathComponent): could not be read: \(error.localizedDescription)")
            }
        }
        return loaded
    }

    private static func matches(_ url: URL, processName: String) -> Bool {
        ReportSelection.matches(fileName: url.lastPathComponent, processName: processName)
    }
}
