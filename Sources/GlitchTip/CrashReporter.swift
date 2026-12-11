import Foundation

/// What one call to `CrashReporter.sendNewReports()` did. Nothing here throws: the app logs `errors` and carries on.
public struct CrashReportSummary: Sendable, Equatable {
    /// Reports the server accepted (2xx).
    public var sent: Int
    /// Reports that could not be delivered (network failure or a non-2xx answer). They are tried again next start.
    public var failed: Int
    /// Reports that could not be parsed. They are marked handled and never retried.
    public var skipped: Int
    /// One human-readable line per problem, including any that did not change the counts (an unwritable state file).
    public var errors: [String]

    public init(sent: Int = 0, failed: Int = 0, skipped: Int = 0, errors: [String] = []) {
        self.sent = sent
        self.failed = failed
        self.skipped = skipped
        self.errors = errors
    }
}

/// Sends the crash reports macOS wrote for this app to GlitchTip. macOS writes the report after the process is gone,
/// so this runs at the next start: nothing here lives inside the crashing process.
public struct CrashReporter: Sendable {
    public static var defaultReportsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
    }

    private let dsn: Result<DSN, DSNError>
    private let processName: String
    private let bundleID: String?
    private let environment: String?
    private let reportsDirectory: URL
    private let stateURL: URL?
    private let maxAge: TimeInterval
    private let session: URLSession

    /// - Parameters:
    ///   - dsn: The GlitchTip DSN, for example `https://<key>@errors.example.com/70`. A bad one is reported by
    ///     `sendNewReports()` instead of failing here, so a typo in an Info.plist cannot crash the launch.
    ///   - processName: Reports are matched by `<processName>-*.ips`.
    ///   - bundleID: When set, reports whose header names another bundle are ignored.
    ///   - environment: Sent as the event `environment`.
    ///   - reportsDirectory: Where macOS writes reports.
    ///   - stateURL: Where the baseline and handled ids are kept. Defaults to a file in Application Support named for
    ///     the bundle id (or the process name).
    ///   - maxAge: Reports older than this are never sent, which also bounds how long handled ids are remembered.
    ///   - session: The session used to post. Tests pass one with a stubbed protocol.
    public init(
        dsn: String,
        processName: String = ProcessInfo.processInfo.processName,
        bundleID: String? = Bundle.main.bundleIdentifier,
        environment: String? = nil,
        reportsDirectory: URL = CrashReporter.defaultReportsDirectory,
        stateURL: URL? = nil,
        maxAge: TimeInterval = 7 * 24 * 3600,
        session: URLSession = .shared
    ) {
        self.dsn = Result { () throws(DSNError) -> DSN in try DSN(dsn) }
        self.processName = processName
        self.bundleID = bundleID
        self.environment = environment
        self.reportsDirectory = reportsDirectory
        self.stateURL = stateURL
        self.maxAge = maxAge
        self.session = session
    }

    /// Sends up to 10 reports that appeared since the first run, newest first. The very first call only records
    /// the starting point and sends nothing.
    @discardableResult
    public func sendNewReports() async -> CrashReportSummary {
        await run(now: Date())
    }

    /// Sends now, waits, then sends once more. macOS takes a few seconds to write a report, and launchd restarts a
    /// crashed agent sooner than that, so a single pass at start would miss the very crash that caused the restart.
    @discardableResult
    public func sendNewReports(thenAgainAfter delay: Duration) async -> CrashReportSummary {
        var summary = await sendNewReports()
        do {
            try await Task.sleep(for: delay)
        } catch {
            // Task.sleep only throws when the caller cancelled the task: the first pass stands.
            return summary
        }
        let second = await sendNewReports()
        summary.sent += second.sent
        summary.failed += second.failed
        summary.skipped += second.skipped
        summary.errors.append(contentsOf: second.errors.filter { !summary.errors.contains($0) })
        return summary
    }

    /// Forgets the starting point and the handled reports. Call it when the user turns sharing off: the next
    /// `sendNewReports()` then starts over from that moment, so a crash from the time sharing was off is never sent.
    public func reset() throws {
        let url = try stateURL ?? CrashStateStore.defaultURL(directoryName: bundleID ?? processName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    @discardableResult
    func run(now: Date) async -> CrashReportSummary {
        var summary = CrashReportSummary()

        let dsn: DSN
        switch self.dsn {
        case .success(let parsed): dsn = parsed
        case .failure(let error):
            summary.errors.append("Invalid DSN, nothing was sent: \(error)")
            return summary
        }

        let stateURL: URL
        do {
            stateURL = try self.stateURL ?? CrashStateStore.defaultURL(directoryName: bundleID ?? processName)
        } catch {
            summary.errors.append("Could not locate the state file, nothing was sent: \(error.localizedDescription)")
            return summary
        }

        var state: CrashState
        do {
            guard let existing = try CrashStateStore.load(from: stateURL) else {
                state = CrashState(baseline: now)
                save(state, to: stateURL, into: &summary)
                return summary
            }
            state = existing
        } catch {
            summary.errors.append(
                "The state file \(stateURL.lastPathComponent) is unreadable, so reporting starts over from now: "
                    + error.localizedDescription)
            save(CrashState(baseline: now), to: stateURL, into: &summary)
            return summary
        }

        let loaded: ReportFiles.Loaded
        do {
            loaded = try ReportFiles.load(
                in: reportsDirectory, processName: processName, modifiedSince: now.addingTimeInterval(-maxAge))
        } catch {
            summary.errors.append("Could not read \(reportsDirectory.path): \(error.localizedDescription)")
            return summary
        }
        summary.errors.append(contentsOf: loaded.errors)

        let plan = ReportSelection.plan(
            files: loaded.files, state: state, now: now, maxAge: maxAge, bundleID: bundleID)

        for unreadable in plan.unreadable {
            summary.skipped += 1
            summary.errors.append("\(unreadable.fileName): skipped, \(unreadable.message)")
            state.markHandled(unreadable.eventID, crashTime: unreadable.modified)
        }

        for planned in plan.reports {
            let fileName = planned.file.fileName
            let event = EventBuilder.build(
                report: planned.report, fileName: fileName, modified: planned.file.modified, environment: environment)
            let envelope: Data
            do {
                envelope = try Envelope.encode(event: event, dsn: dsn, sentAt: Date())
            } catch {
                summary.failed += 1
                summary.errors.append("\(fileName): could not encode the event: \(error.localizedDescription)")
                continue
            }

            switch await Transport.upload(envelope, dsn: dsn, session: session) {
            case .accepted:
                summary.sent += 1
                state.markHandled(planned.eventID, crashTime: planned.crashTime)
            case .rejected(let status):
                summary.failed += 1
                summary.errors.append("\(fileName): the server answered HTTP \(status)")
            case .failed(let message):
                summary.failed += 1
                summary.errors.append("\(fileName): could not be sent: \(message)")
            }
        }

        state.prune(now: now, maxAge: maxAge)
        save(state, to: stateURL, into: &summary)
        return summary
    }

    private func save(_ state: CrashState, to url: URL, into summary: inout CrashReportSummary) {
        do {
            try CrashStateStore.save(state, to: url)
        } catch {
            summary.errors.append("Could not write \(url.path): \(error.localizedDescription)")
        }
    }
}
