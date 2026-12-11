import Foundation
import Testing

@testable import GlitchTip

@Suite("Crash reporter upload")
struct CrashReporterTests {
    private let day: TimeInterval = 24 * 3600
    private let incident = "AAAAAAAA-0000-4000-8000-000000000001"

    private struct Harness {
        let directory: TemporaryDirectory
        let server: StubServer
        let reporter: CrashReporter
        let stateURL: URL

        var reports: URL { directory.url.appendingPathComponent("reports", isDirectory: true) }
    }

    private func harness(
        responses: [StubResponse] = [.status(200)], dsn: String? = nil, bundleID: String? = "com.example.app"
    ) throws -> Harness {
        let directory = try TemporaryDirectory()
        let server = StubServer(responses: responses)
        let reports = directory.url.appendingPathComponent("reports", isDirectory: true)
        try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        let stateURL = directory.url.appendingPathComponent("state/glitchtip-crash-reports.json")
        let reporter = CrashReporter(
            dsn: dsn ?? server.dsn, processName: "Example", bundleID: bundleID, environment: "test",
            reportsDirectory: reports, stateURL: stateURL, session: server.session)
        return Harness(directory: directory, server: server, reporter: reporter, stateURL: stateURL)
    }

    private func writeCrash(
        _ harness: Harness, name: String = "Example-2026-01-01-000001.ips", at date: Date
    ) throws {
        try harness.directory.write(
            makeReport(incident: incident, captureTime: date), named: name, modified: date, inSubdirectory: "reports")
    }

    private func savedState(_ harness: Harness) throws -> CrashState {
        let state = try CrashStateStore.load(from: harness.stateURL)
        return try #require(state)
    }

    private func seedState(_ harness: Harness, baseline: Date) throws {
        try CrashStateStore.save(CrashState(baseline: baseline), to: harness.stateURL)
    }

    @Test func firstRunRecordsTheBaselineAndSendsNothing() async throws {
        let harness = try harness()
        defer { harness.directory.remove() }
        try writeCrash(harness, at: testNow.addingTimeInterval(-60))

        let summary = await harness.reporter.run(now: testNow)

        #expect(summary == CrashReportSummary())
        #expect(harness.server.requests.isEmpty)
        let state = try savedState(harness)
        #expect(abs(state.baseline.timeIntervalSince(testNow)) < 1)
        #expect(state.handled.isEmpty)
    }

    @Test func theSecondPassSendsAReportWrittenAfterTheFirst() async throws {
        let harness = try harness()
        defer { harness.directory.remove() }
        try seedState(harness, baseline: Date().addingTimeInterval(-3600))
        let reporter = harness.reporter
        let pending = Task { await reporter.sendNewReports(thenAgainAfter: .milliseconds(300)) }
        try await Task.sleep(for: .milliseconds(50))
        try writeCrash(harness, at: Date().addingTimeInterval(-1))

        let summary = await pending.value

        #expect(summary.sent == 1)
        #expect(harness.server.requests.count == 1)
    }

    @Test func resetStartsOverSoACrashFromBeforeIsNeverSent() async throws {
        let harness = try harness()
        defer { harness.directory.remove() }
        try seedState(harness, baseline: testNow.addingTimeInterval(-day))
        try writeCrash(harness, at: testNow.addingTimeInterval(-60))

        try harness.reporter.reset()
        try harness.reporter.reset()
        let summary = await harness.reporter.run(now: testNow)

        #expect(summary == CrashReportSummary())
        #expect(harness.server.requests.isEmpty)
        #expect(abs(try savedState(harness).baseline.timeIntervalSince(testNow)) < 1)
    }

    @Test func aSuccessfulUploadMarksTheReportHandled() async throws {
        let harness = try harness()
        defer { harness.directory.remove() }
        try seedState(harness, baseline: testNow.addingTimeInterval(-day))
        try writeCrash(harness, at: testNow.addingTimeInterval(-60))

        let first = await harness.reporter.run(now: testNow)
        #expect(first == CrashReportSummary(sent: 1))
        let state = try savedState(harness)
        #expect(state.isHandled("aaaaaaaa000040008000000000000001"))

        let second = await harness.reporter.run(now: testNow.addingTimeInterval(60))
        #expect(second == CrashReportSummary())
        #expect(harness.server.requests.count == 1)
    }

    @Test func postsAnEnvelopeToTheProjectEndpoint() async throws {
        let harness = try harness()
        defer { harness.directory.remove() }
        try seedState(harness, baseline: testNow.addingTimeInterval(-day))
        try writeCrash(harness, at: testNow.addingTimeInterval(-60))

        await harness.reporter.run(now: testNow)

        let request = try #require(harness.server.requests.first)
        #expect(request.url.absoluteString == "https://\(harness.server.host)/api/70/envelope/")
        #expect(request.headers["Content-Type"] == "application/x-sentry-envelope")
        #expect(request.headers["X-Sentry-Auth"]?.contains("sentry_key=publickey") == true)

        let lines = request.body.split(separator: 0x0A)
        #expect(lines.count == 3)
        let header = try JSONDecoder().decode(JSONValue.self, from: Data(lines[0]))
        #expect(header["event_id"]?.stringValue == "aaaaaaaa000040008000000000000001")
        let event = try JSONDecoder().decode(JSONValue.self, from: Data(lines[2]))
        #expect(event["environment"]?.stringValue == "test")
        #expect(event["exception"]?["values"]?[0]?["type"]?.stringValue == "EXC_CRASH")
    }

    @Test func aServerErrorLeavesTheReportForNextTime() async throws {
        let harness = try harness(responses: [.status(500), .status(200)])
        defer { harness.directory.remove() }
        try seedState(harness, baseline: testNow.addingTimeInterval(-day))
        try writeCrash(harness, at: testNow.addingTimeInterval(-60))

        let first = await harness.reporter.run(now: testNow)
        #expect(first.sent == 0)
        #expect(first.failed == 1)
        #expect(first.errors.count == 1)
        #expect(first.errors.first?.contains("HTTP 500") == true)
        #expect(try savedState(harness).handled.isEmpty)

        let second = await harness.reporter.run(now: testNow.addingTimeInterval(60))
        #expect(second == CrashReportSummary(sent: 1))
        #expect(harness.server.requests.count == 2)
    }

    @Test func aNetworkErrorLeavesTheReportForNextTime() async throws {
        let harness = try harness(responses: [.failure(.notConnectedToInternet), .status(202)])
        defer { harness.directory.remove() }
        try seedState(harness, baseline: testNow.addingTimeInterval(-day))
        try writeCrash(harness, at: testNow.addingTimeInterval(-60))

        let first = await harness.reporter.run(now: testNow)
        #expect(first.sent == 0)
        #expect(first.failed == 1)
        #expect(first.errors.first?.hasPrefix("Example-2026-01-01-000001.ips: could not be sent") == true)
        #expect(try savedState(harness).handled.isEmpty)

        let second = await harness.reporter.run(now: testNow.addingTimeInterval(60))
        #expect(second == CrashReportSummary(sent: 1))
    }

    @Test func anUnparseableReportIsSkippedOnceWithAnError() async throws {
        let harness = try harness()
        defer { harness.directory.remove() }
        try seedState(harness, baseline: testNow.addingTimeInterval(-day))
        let name = "Example-2026-01-01-000009.ips"
        try harness.directory.write(
            Data("garbage".utf8), named: name, modified: testNow.addingTimeInterval(-60), inSubdirectory: "reports")

        let first = await harness.reporter.run(now: testNow)
        #expect(first.sent == 0)
        #expect(first.skipped == 1)
        #expect(first.errors.count == 1)
        #expect(first.errors.first?.hasPrefix(name) == true)

        let second = await harness.reporter.run(now: testNow.addingTimeInterval(60))
        #expect(second == CrashReportSummary())
        #expect(harness.server.requests.isEmpty)
    }

    @Test func aBadDSNIsOneErrorAndNothingIsSent() async throws {
        let harness = try harness(dsn: "nonsense")
        defer { harness.directory.remove() }
        try seedState(harness, baseline: testNow.addingTimeInterval(-day))
        try writeCrash(harness, at: testNow.addingTimeInterval(-60))

        let summary = await harness.reporter.run(now: testNow)
        #expect(summary.sent == 0)
        #expect(summary.failed == 0)
        #expect(summary.errors.count == 1)
        #expect(summary.errors.first?.contains("Invalid DSN") == true)
        #expect(harness.server.requests.isEmpty)
    }

    @Test func aCorruptStateFileStartsOverFromNowWithAnError() async throws {
        let harness = try harness()
        defer { harness.directory.remove() }
        try FileManager.default.createDirectory(
            at: harness.stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: harness.stateURL)
        try writeCrash(harness, at: testNow.addingTimeInterval(-60))

        let summary = await harness.reporter.run(now: testNow)
        #expect(summary.sent == 0)
        #expect(summary.errors.count == 1)
        #expect(harness.server.requests.isEmpty)
        _ = try savedState(harness)
    }

    @Test func aMissingReportsDirectoryIsNotAnError() async throws {
        let harness = try harness()
        defer { harness.directory.remove() }
        try seedState(harness, baseline: testNow.addingTimeInterval(-day))
        try FileManager.default.removeItem(at: harness.reports)

        let summary = await harness.reporter.run(now: testNow)
        #expect(summary == CrashReportSummary())
    }

    @Test func ignoresOtherAppsReports() async throws {
        let harness = try harness(bundleID: "com.different.app")
        defer { harness.directory.remove() }
        try seedState(harness, baseline: testNow.addingTimeInterval(-day))
        try writeCrash(harness, at: testNow.addingTimeInterval(-60))

        let summary = await harness.reporter.run(now: testNow)
        #expect(summary == CrashReportSummary())
        #expect(harness.server.requests.isEmpty)
    }

    @Test func prunesHandledIDsOnceTheyAgeOut() async throws {
        let harness = try harness()
        defer { harness.directory.remove() }
        var state = CrashState(baseline: testNow.addingTimeInterval(-30 * day))
        state.markHandled("stale", crashTime: testNow.addingTimeInterval(-9 * day))
        state.markHandled("fresh", crashTime: testNow.addingTimeInterval(-1 * day))
        try CrashStateStore.save(state, to: harness.stateURL)

        await harness.reporter.run(now: testNow)

        let saved = try savedState(harness)
        #expect(Set(saved.handled.keys) == ["fresh"])
    }
}
