import Foundation
import Testing

@testable import GlitchTip

@Suite("Report selection")
struct ReportSelectionTests {
    private let day: TimeInterval = 24 * 3600
    private let maxAge: TimeInterval = 7 * 24 * 3600
    private var baseline: Date { testNow.addingTimeInterval(-2 * day) }
    private var state: CrashState { CrashState(baseline: baseline) }

    private func plan(
        _ files: [ReportFile], state: CrashState? = nil, bundleID: String? = "com.example.app", limit: Int = 10
    ) -> ReportPlan {
        ReportSelection.plan(
            files: files, state: state ?? self.state, now: testNow, maxAge: maxAge, bundleID: bundleID, limit: limit)
    }

    @Test(arguments: [
        ("Example-2026-12-11-171050.ips", true),
        ("Example-2026-12-11-171050.ips.synced", false),
        ("Example-2026-12-11-171050.crash", false),
        ("Example-Helper-2026-12-11-171050.ips", false),
        ("Example2-2026-12-11-171050.ips", false),
        ("Other-2026-12-11-171050.ips", false),
        ("example-2026-12-11-171050.ips", false),
        ("Example-.ips", false),
    ])
    func matchesByName(fileName: String, expected: Bool) {
        #expect(ReportSelection.matches(fileName: fileName, processName: "Example") == expected)
    }

    @Test func sendsOnlyCrashesAfterTheBaseline() {
        let before = makeFile("Example-2026-01-01-000001.ips", crashedAt: baseline.addingTimeInterval(-60))
        let after = makeFile("Example-2026-01-01-000002.ips", crashedAt: baseline.addingTimeInterval(60))
        let planned = plan([before, after])
        #expect(planned.reports.map(\.file.fileName) == ["Example-2026-01-01-000002.ips"])
    }

    @Test func dropsCrashesOlderThanMaxAge() {
        let stale = makeFile("Example-2026-01-01-000001.ips", crashedAt: testNow.addingTimeInterval(-8 * day))
        let old = CrashState(baseline: testNow.addingTimeInterval(-30 * day))
        #expect(plan([stale], state: old).reports.isEmpty)

        let inside = makeFile("Example-2026-01-01-000002.ips", crashedAt: testNow.addingTimeInterval(-6 * day))
        #expect(plan([inside], state: old).reports.count == 1)
    }

    @Test func skipsCrashesAlreadyHandled() {
        let incident = "AAAAAAAA-0000-4000-8000-000000000001"
        let file = makeFile(
            "Example-2026-01-01-000001.ips", incident: incident, crashedAt: testNow.addingTimeInterval(-60))
        var handled = state
        #expect(plan([file], state: handled).reports.count == 1)
        handled.markHandled("aaaaaaaa000040008000000000000001", crashTime: testNow)
        #expect(plan([file], state: handled).reports.isEmpty)
    }

    @Test func sendsNewestFirstAndCapsAtTen() {
        let files = (1...13).map { index in
            makeFile(
                "Example-2026-01-01-\(String(format: "%06d", index)).ips",
                crashedAt: baseline.addingTimeInterval(TimeInterval(index) * 60))
        }
        let planned = plan(files.shuffled())
        #expect(planned.reports.count == 10)
        #expect(planned.reports.first?.file.fileName == "Example-2026-01-01-000013.ips")
        #expect(planned.reports.last?.file.fileName == "Example-2026-01-01-000004.ips")
        #expect(planned.reports.map(\.crashTime) == planned.reports.map(\.crashTime).sorted(by: >))
    }

    @Test func ignoresAReportForAnotherBundleSilently() {
        let other = makeFile(
            "Example-2026-01-01-000001.ips", crashedAt: testNow.addingTimeInterval(-60), bundleID: "com.other.app")
        let planned = plan([other])
        #expect(planned.reports.isEmpty)
        #expect(planned.unreadable.isEmpty)
    }

    @Test func acceptsEveryBundleWhenNoneIsGiven() {
        let other = makeFile(
            "Example-2026-01-01-000001.ips", crashedAt: testNow.addingTimeInterval(-60), bundleID: "com.other.app")
        #expect(plan([other], bundleID: nil).reports.count == 1)
    }

    @Test func acceptsAReportWithoutABundleID() {
        let file = makeFile("Example-2026-01-01-000001.ips", crashedAt: testNow.addingTimeInterval(-60), bundleID: nil)
        #expect(plan([file]).reports.count == 1)
    }

    @Test func fallsBackToTheFileDateWhenTheReportHasNoTime() {
        let file = ReportFile(
            fileName: "Example-2026-01-01-000001.ips",
            modified: testNow.addingTimeInterval(-60),
            data: makeReport(incident: UUID().uuidString, captureTime: nil))
        let planned = plan([file])
        #expect(planned.reports.first?.crashTime == file.modified)
    }

    @Test func reportsAnUnparseableFileOnceAndLeavesItOutOfTheSendList() {
        let broken = ReportFile(
            fileName: "Example-2026-01-01-000009.ips", modified: testNow.addingTimeInterval(-60),
            data: Data("garbage".utf8))
        let planned = plan([broken])
        #expect(planned.reports.isEmpty)
        #expect(planned.unreadable.map(\.fileName) == ["Example-2026-01-01-000009.ips"])
        #expect(planned.unreadable.first?.message.isEmpty == false)

        var handled = state
        handled.markHandled(EventID.derived(from: broken.fileName), crashTime: broken.modified)
        #expect(plan([broken], state: handled).unreadable.isEmpty)
    }

    @Test func ignoresAnUnparseableFileFromBeforeTheBaseline() {
        let broken = ReportFile(
            fileName: "Example-2026-01-01-000009.ips", modified: baseline.addingTimeInterval(-60),
            data: Data("garbage".utf8))
        #expect(plan([broken]).unreadable.isEmpty)
    }

    @Test func loadsOnlyMatchingFilesDirectlyInTheDirectory() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let recent = testNow.addingTimeInterval(-60)
        let data = makeReport(incident: UUID().uuidString, captureTime: recent)
        try directory.write(data, named: "Example-2026-01-01-000001.ips", modified: recent)
        try directory.write(data, named: "Other-2026-01-01-000001.ips", modified: recent)
        try directory.write(
            data, named: "Example-2026-01-01-000002.ips", modified: testNow.addingTimeInterval(-30 * day))
        let sub = directory.url.appendingPathComponent("Retired", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try data.write(to: sub.appendingPathComponent("Example-2026-01-01-000003.ips"))

        let loaded = try ReportFiles.load(
            in: directory.url, processName: "Example", modifiedSince: testNow.addingTimeInterval(-maxAge))
        #expect(loaded.files.map(\.fileName) == ["Example-2026-01-01-000001.ips"])
        #expect(loaded.errors.isEmpty)
    }

    @Test func loadsNothingFromAMissingDirectory() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("glitchtip-missing-\(UUID())")
        let loaded = try ReportFiles.load(in: missing, processName: "Example", modifiedSince: .distantPast)
        #expect(loaded == ReportFiles.Loaded())
    }
}
