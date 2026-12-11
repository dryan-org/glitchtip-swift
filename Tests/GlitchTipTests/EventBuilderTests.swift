import Foundation
import Testing

@testable import GlitchTip

@Suite("Event building")
struct EventBuilderTests {
    private func fixtureEvent(environment: String? = nil) throws -> CrashEvent {
        EventBuilder.build(
            report: try Fixture.exampleReport(), fileName: "Example-2026-03-14-092653.ips",
            modified: Date(timeIntervalSince1970: 0), environment: environment)
    }

    private func frames(of event: CrashEvent) throws -> [JSONValue] {
        try #require(event.json["exception"]?["values"]?[0]?["stacktrace"]?["frames"]?.arrayValue)
    }

    @Test func usesTheIncidentIDAsTheEventID() throws {
        let event = try fixtureEvent()
        #expect(event.id == "b2c3d4e5111142228333444455556666")
        #expect(event.json["event_id"]?.stringValue == event.id)
    }

    @Test func derivesAStableEventIDWithoutAnIncident() {
        let first = EventID.make(incidentID: nil, fileName: "Example-2026-03-14-092653.ips")
        let again = EventID.make(incidentID: nil, fileName: "Example-2026-03-14-092653.ips")
        let other = EventID.make(incidentID: nil, fileName: "Example-2026-03-14-092654.ips")
        #expect(first == again)
        #expect(first != other)
        #expect(first.count == 32)
        #expect(first.allSatisfy { $0.isHexDigit })
    }

    @Test func ignoresAnIncidentThatIsNotAUUID() {
        let id = EventID.make(incidentID: "not-a-uuid", fileName: "x.ips")
        #expect(id == EventID.derived(from: "x.ips"))
    }

    @Test func putsTheCrashingFrameLast() throws {
        let functions = try frames(of: fixtureEvent()).compactMap { $0["function"]?.stringValue }
        #expect(
            functions == [
                "start",
                "main",
                "0x" + String(6_910_000_000 + 556_677, radix: 16),
                "ExampleKit.Cache.evict()",
                "Loader.reload()",
                "-[NSObject(NSKeyValueObserverRegistration) removeObserver:forKeyPath:context:]",
                "objc_msgSend",
            ])
    }

    @Test func computesInstructionAddressesFromTheImageBase() throws {
        let frames = try frames(of: fixtureEvent())
        // Example base 4300000000 + offset 48212, ExampleKit base 4310000000 + 9100.
        #expect(frames[4]["instruction_addr"]?.stringValue == "0x" + String(4_300_000_000 + 48212, radix: 16))
        #expect(frames[3]["instruction_addr"]?.stringValue == "0x" + String(4_310_000_000 + 9100, radix: 16))
        #expect(frames[6]["package"]?.stringValue == "libobjc.A.dylib")
    }

    @Test func marksOnlyTheAppsOwnImagesInApp() throws {
        let frames = try frames(of: fixtureEvent())
        let inApp = frames.map { $0["in_app"]?.boolValue }
        // start (dyld), main (Example), Foundation, ExampleKit, Loader (Example), removeObserver, objc_msgSend.
        #expect(inApp == [false, true, false, true, true, false, false])
    }

    @Test func recognisesTheMainImageByNameWhenThereIsNoProcessPath() {
        var report = CrashReport.empty
        report.processName = "Example"
        #expect(report.isInApp(CrashReport.Image(name: "Example", path: "/elsewhere/Example", base: nil, arch: nil)))
        #expect(
            !report.isInApp(CrashReport.Image(name: "Other", path: "/Applications/Example.app/x", base: nil, arch: nil))
        )
    }

    @Test func includesSourceLocationsWhenTheReportHasThem() throws {
        let frames = try frames(of: fixtureEvent())
        #expect(frames[4]["filename"]?.stringValue == "/Users/USER/Code/Example/Sources/Example/Loader.swift")
        #expect(frames[4]["lineno"]?.intValue == 88)
        #expect(frames[6]["filename"] == nil)
        #expect(frames[6]["lineno"] == nil)
    }

    @Test func buildsTheReleaseFromTheReport() throws {
        let event = try fixtureEvent()
        #expect(event.json["release"]?.stringValue == "com.example.app@2.4.0+57")

        var report = try Fixture.exampleReport()
        report.buildVersion = nil
        #expect(EventBuilder.release(for: report) == "com.example.app@2.4.0")
        report.bundleID = nil
        #expect(EventBuilder.release(for: report) == "2.4.0")
        report.appVersion = nil
        #expect(EventBuilder.release(for: report) == nil)
        report.buildVersion = "57"
        #expect(EventBuilder.release(for: report) == "57")
        report.bundleID = "com.example.app"
        #expect(EventBuilder.release(for: report) == "com.example.app+57")
    }

    @Test func describesTheException() throws {
        let exception = try #require(fixtureEvent().json["exception"]?["values"]?[0])
        #expect(exception["type"]?.stringValue == "EXC_BAD_ACCESS")
        #expect(exception["value"]?.stringValue == "SIGSEGV: KERN_INVALID_ADDRESS at 0x0000000000000114")
        #expect(exception["mechanism"]?["type"]?.stringValue == "mach")
        #expect(exception["mechanism"]?["handled"]?.boolValue == false)
    }

    @Test func fallsBackWhenTheExceptionIsPartlyMissing() {
        var report = CrashReport.empty
        #expect(EventBuilder.exceptionValue(for: report) == "The app crashed")
        report.termination = ["indicator": "Abort trap: 6"]
        #expect(EventBuilder.exceptionValue(for: report) == "Abort trap: 6")
        report.signal = "SIGABRT"
        #expect(EventBuilder.exceptionValue(for: report) == "SIGABRT")
        report.exceptionSubtype = "KERN_FAILURE"
        #expect(EventBuilder.exceptionValue(for: report) == "SIGABRT: KERN_FAILURE")
    }

    @Test func setsTheEventEnvelopeFields() throws {
        let event = try fixtureEvent(environment: "production")
        #expect(event.json["platform"]?.stringValue == "cocoa")
        #expect(event.json["level"]?.stringValue == "fatal")
        #expect(event.json["logger"]?.stringValue == "glitchtip-swift")
        #expect(event.json["sdk"]?["name"]?.stringValue == "glitchtip-swift")
        #expect(event.json["sdk"]?["version"]?.stringValue == GlitchTipSDK.version)
        #expect(event.json["environment"]?.stringValue == "production")
        let plain = try fixtureEvent()
        #expect(plain.json["environment"] == nil)
        #expect(event.json["timestamp"]?.stringValue == "2026-03-14T08:26:52.520Z")
    }

    @Test func fillsTagsAndContexts() throws {
        let json = try fixtureEvent().json
        #expect(json["tags"]?["bug_type"]?.stringValue == "309")
        #expect(json["tags"]?["os_version"]?.stringValue == "macOS 14.5 (23F79)")
        #expect(json["tags"]?["model"]?.stringValue == "Mac14,2")
        #expect(json["tags"]?["app_version"]?.stringValue == "2.4.0")
        #expect(json["tags"]?["build_version"]?.stringValue == "57")
        #expect(json["contexts"]?["os"]?["name"]?.stringValue == "macOS")
        #expect(json["contexts"]?["os"]?["version"]?.stringValue == "14.5")
        #expect(json["contexts"]?["os"]?["build"]?.stringValue == "23F79")
        #expect(json["contexts"]?["device"]?["model"]?.stringValue == "Mac14,2")
        #expect(json["contexts"]?["device"]?["arch"]?.stringValue == "arm64")
        #expect(json["contexts"]?["app"]?["app_name"]?.stringValue == "Example")
        #expect(json["contexts"]?["app"]?["app_identifier"]?.stringValue == "com.example.app")
        #expect(json["contexts"]?["app"]?["app_version"]?.stringValue == "2.4.0")
        #expect(json["contexts"]?["app"]?["app_build"]?.stringValue == "57")
    }

    @Test func readsTheOSFromTheHeaderWhenTheBodyLacksIt() {
        let os = OSVersion(header: "macOS 27.2.1 (26B8132)", train: nil, build: nil)
        #expect(os.version == "27.2.1")
        #expect(os.build == "26B8132")
    }

    @Test func carriesTerminationAndASIInExtra() throws {
        let extra = try #require(fixtureEvent().json["extra"])
        #expect(extra["termination"]?["indicator"]?.stringValue == "Segmentation fault: 11")
        #expect(extra["asi"]?["libsystem_c.dylib"]?[0]?.stringValue == "abort() called")
    }

    @Test func scrubsTheUserFolderFromEveryString() throws {
        let event = try fixtureEvent()
        let encoded = try String(decoding: JSONEncoder.glitchTip().encode(event.json), as: UTF8.self)
        #expect(!encoded.contains("/Users/example"))
        #expect(encoded.contains("/Users/USER/Library/Preferences/com.example.app.plist"))
        #expect(encoded.contains("/Users/USER/Code/Example/Sources/Example/Loader.swift"))
    }

    @Test(arguments: [
        ("/Users/jane/Library/x", "/Users/USER/Library/x"),
        ("/Users/jane", "/Users/USER"),
        ("see \"/Users/jane/a.txt\" and /Users/bob/b.txt", "see \"/Users/USER/a.txt\" and /Users/USER/b.txt"),
        ("/Users/USER/x", "/Users/USER/x"),
        ("/Applications/Example.app", "/Applications/Example.app"),
    ])
    func scrubsPaths(input: String, expected: String) {
        #expect(PathScrubber.scrub(input) == expected)
    }

    @Test func neverSendsTheMachineOrUserIdentifiers() throws {
        let data = try Fixture.exampleCrash()
        let source = String(decoding: data, as: UTF8.self)
        let identifiers = [
            "00000000-AAAA-BBBB-CCCC-000000000001",
            "00000000-AAAA-BBBB-CCCC-000000000002",
            "00000000-AAAA-BBBB-CCCC-000000000003",
            "00000000-AAAA-BBBB-CCCC-000000000004",
            "crashReporterKey", "sleepWakeUUID", "bootSessionUUID", "deviceIdentifierForVendor", "ABCDE12345",
        ]
        for identifier in identifiers {
            #expect(source.contains(identifier), "the fixture should contain \(identifier)")
        }

        let encoded = try String(decoding: JSONEncoder.glitchTip().encode(fixtureEvent().json), as: UTF8.self)
        for identifier in identifiers {
            #expect(!encoded.contains(identifier), "the event must not contain \(identifier)")
        }
    }

    @Test func omitsTheStacktraceWhenThereIsNoCrashedThread() throws {
        var report = try Fixture.exampleReport()
        report.threads = []
        let event = EventBuilder.build(report: report, fileName: "x.ips", modified: Date(), environment: nil)
        #expect(event.json["exception"]?["values"]?[0]?["stacktrace"] == nil)
    }

    @Test func fallsBackToAnAddressWhenAFrameHasNoSymbolOrImage() {
        var report = CrashReport.empty
        report.threads = [
            CrashReport.Thread(
                triggered: true,
                frames: [
                    CrashReport.Frame(imageIndex: 7, imageOffset: 255, symbol: nil, sourceFile: nil, sourceLine: nil),
                    CrashReport.Frame(imageIndex: nil, imageOffset: nil, symbol: nil, sourceFile: nil, sourceLine: nil),
                ])
        ]
        let event = EventBuilder.build(report: report, fileName: "x.ips", modified: Date(), environment: nil)
        let frames = event.json["exception"]?["values"]?[0]?["stacktrace"]?["frames"]?.arrayValue
        #expect(frames?.compactMap { $0["function"]?.stringValue } == ["<unknown>", "0xff"])
        #expect(frames?.first?["instruction_addr"] == nil)
    }
}
