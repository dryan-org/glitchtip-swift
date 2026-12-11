import Foundation
import Testing

@testable import GlitchTip

@Suite("Crash report parsing")
struct CrashReportTests {
    @Test func parsesTheFixture() throws {
        let report = try Fixture.exampleReport()
        #expect(report.incidentID == "B2C3D4E5-1111-4222-8333-444455556666")
        #expect(report.processName == "Example")
        #expect(report.bundleID == "com.example.app")
        #expect(report.appVersion == "2.4.0")
        #expect(report.buildVersion == "57")
        #expect(report.bugType == "309")
        #expect(report.osVersion == "macOS 14.5 (23F79)")
        #expect(report.osTrain == "macOS 14.5")
        #expect(report.osBuild == "23F79")
        #expect(report.modelCode == "Mac14,2")
        #expect(report.exceptionType == "EXC_BAD_ACCESS")
        #expect(report.signal == "SIGSEGV")
        #expect(report.exceptionSubtype == "KERN_INVALID_ADDRESS at 0x0000000000000114")
        #expect(report.faultingThread == 0)
        #expect(report.threads.count == 2)
        #expect(report.images.count == 5)
        #expect(report.termination?["code"]?.intValue == 11)
        #expect(report.appBundlePath == "/Applications/Example.app")
    }

    @Test func picksTheTriggeredThread() throws {
        let report = try Fixture.exampleReport()
        #expect(report.crashedThread?.frames.count == 7)
        #expect(report.crashedThread?.frames.first?.symbol == "objc_msgSend")
    }

    @Test func fallsBackToTheFaultingThreadIndex() throws {
        var report = try Fixture.exampleReport()
        report.threads = report.threads.map { CrashReport.Thread(triggered: false, frames: $0.frames) }
        report.faultingThread = 1
        #expect(report.crashedThread?.frames.first?.symbol == "mach_msg2_trap")
        report.faultingThread = 9
        #expect(report.crashedThread == nil)
    }

    @Test func readsTheCaptureTimeWithItsFraction() throws {
        let report = try Fixture.exampleReport()
        // 2026-03-14 09:26:52.52 +0100 is 08:26:52.52 UTC.
        let expected = Date(timeIntervalSince1970: 1_773_476_812.52)
        let captured = try #require(report.captureTime)
        #expect(abs(captured.timeIntervalSince(expected)) < 0.001)
        #expect(report.headerTimestamp != nil)
    }

    @Test func prefersCaptureTimeThenHeaderThenTheFile() {
        let capture = Date(timeIntervalSince1970: 100)
        let header = Date(timeIntervalSince1970: 200)
        let modified = Date(timeIntervalSince1970: 300)
        var report = CrashReport.empty
        #expect(report.crashTime(fallback: modified) == modified)
        report.headerTimestamp = header
        #expect(report.crashTime(fallback: modified) == header)
        report.captureTime = capture
        #expect(report.crashTime(fallback: modified) == capture)
    }

    @Test func parsesLeniently() throws {
        let data = Data("{}\n{\"threads\": 5, \"exception\": \"nope\", \"usedImages\": [{\"base\": \"x\"}]}".utf8)
        let report = try CrashReport.parse(data)
        #expect(report.incidentID == nil)
        #expect(report.threads.isEmpty)
        #expect(report.exceptionType == nil)
        #expect(report.images == [CrashReport.Image()])
    }

    @Test func rejectsAFileWithoutABody() {
        #expect(throws: CrashReportError.missingBody) { try CrashReport.parse(Data("{}".utf8)) }
    }

    @Test func rejectsABrokenBody() {
        #expect(throws: (any Error).self) { try CrashReport.parse(Data("{}\n{broken".utf8)) }
        #expect(throws: CrashReportError.notAnObject(part: "body")) { try CrashReport.parse(Data("{}\n[1]".utf8)) }
        #expect(throws: CrashReportError.notAnObject(part: "header")) { try CrashReport.parse(Data("3\n{}".utf8)) }
    }

    @Test(arguments: [
        ("2026-12-11 17:10:50.00 -0500", 1_797_027_050.0),
        ("2026-12-11 17:10:49.5200 -0500", 1_797_027_049.52),
        ("2026-12-11 22:10:50 +0000", 1_797_027_050.0),
        ("2026-12-11 22:10:50", 1_797_027_050.0),
    ])
    func parsesTimestamps(text: String, expected: Double) throws {
        let date = try #require(CrashTimestamp.parse(text))
        #expect(abs(date.timeIntervalSince1970 - expected) < 0.001)
    }

    @Test(arguments: [
        "", "yesterday", "2026-13-01 10:00:00 +0000", "2026-12-11 25:00:00 +0000", "2026-12-11 10:00 +0000",
    ])
    func rejectsBadTimestamps(text: String) {
        #expect(CrashTimestamp.parse(text) == nil)
    }
}

extension CrashReport.Image {
    fileprivate init() {
        self.init(name: nil, path: nil, base: nil, arch: nil)
    }
}
