import Foundation
import Testing

@testable import GlitchTip

@Suite("Crash state")
struct CrashStateTests {
    @Test func roundTripsThroughAFileAndCreatesTheDirectory() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.url.appendingPathComponent("nested/deeper/state.json")

        var state = CrashState(baseline: Date(timeIntervalSince1970: 1_800_000_000))
        state.markHandled("abc", crashTime: Date(timeIntervalSince1970: 1_800_000_100))
        try CrashStateStore.save(state, to: url)

        #expect(try CrashStateStore.load(from: url) == state)
    }

    @Test func loadsNilWhenThereIsNoFile() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        #expect(try CrashStateStore.load(from: directory.url.appendingPathComponent("none.json")) == nil)
    }

    @Test func throwsOnACorruptFile() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.url.appendingPathComponent("state.json")
        try Data("not json".utf8).write(to: url)
        #expect(throws: (any Error).self) { try CrashStateStore.load(from: url) }
    }

    @Test func overwritesAnExistingFile() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let url = directory.url.appendingPathComponent("state.json")
        try CrashStateStore.save(CrashState(baseline: Date(timeIntervalSince1970: 1_000_000_000)), to: url)
        let newer = CrashState(baseline: Date(timeIntervalSince1970: 1_900_000_000))
        try CrashStateStore.save(newer, to: url)
        #expect(try CrashStateStore.load(from: url) == newer)
    }

    @Test func prunesHandledIDsOlderThanMaxAge() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 24 * 3600
        var state = CrashState(baseline: now.addingTimeInterval(-30 * day))
        state.markHandled("old", crashTime: now.addingTimeInterval(-8 * day))
        state.markHandled("edge", crashTime: now.addingTimeInterval(-7 * day))
        state.markHandled("new", crashTime: now.addingTimeInterval(-1 * day))

        state.prune(now: now, maxAge: 7 * day)
        #expect(Set(state.handled.keys) == ["edge", "new"])
        #expect(!state.isHandled("old"))
    }

    @Test func defaultLocationIsNamedForTheBundle() throws {
        let url = try CrashStateStore.defaultURL(directoryName: "com.example.app")
        #expect(
            url.pathComponents.suffix(3) == ["Application Support", "com.example.app", "glitchtip-crash-reports.json"])
    }
}
