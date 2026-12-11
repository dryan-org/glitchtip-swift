import Foundation
import Testing

@testable import GlitchTip

@Suite("Version")
struct VersionTests {
    @Test func theConstantMatchesTheVersionFile() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let file = try String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8)
        #expect(file.trimmingCharacters(in: .whitespacesAndNewlines) == GlitchTipSDK.version)
    }
}
