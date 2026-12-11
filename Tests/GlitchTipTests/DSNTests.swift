import Testing

@testable import GlitchTip

@Suite("DSN parsing")
struct DSNTests {
    @Test func parsesAPlainDSN() throws {
        let dsn = try DSN("https://abc123@errors.example.com/70")
        #expect(dsn.publicKey == "abc123")
        #expect(dsn.projectID == "70")
        #expect(dsn.envelopeURL.absoluteString == "https://errors.example.com/api/70/envelope/")
    }

    @Test func keepsThePort() throws {
        let dsn = try DSN("http://key@localhost:8000/3")
        #expect(dsn.envelopeURL.absoluteString == "http://localhost:8000/api/3/envelope/")
    }

    @Test func keepsAPathPrefix() throws {
        let dsn = try DSN("https://key@example.com/sentry/eu/12")
        #expect(dsn.projectID == "12")
        #expect(dsn.envelopeURL.absoluteString == "https://example.com/sentry/eu/api/12/envelope/")
    }

    @Test func ignoresALegacySecretAndSurroundingWhitespace() throws {
        let dsn = try DSN("  https://key:secret@example.com/9\n")
        #expect(dsn.publicKey == "key")
        #expect(dsn.raw == "https://key:secret@example.com/9")
    }

    @Test func buildsTheAuthHeader() throws {
        let dsn = try DSN("https://abc@example.com/1")
        #expect(
            dsn.authHeader
                == "Sentry sentry_version=7, sentry_key=abc, sentry_client=glitchtip-swift/\(GlitchTipSDK.version)")
    }

    @Test(arguments: [
        ("", DSNError.empty),
        ("   ", DSNError.empty),
        ("not a dsn", DSNError.notAURL),
        ("ftp://key@example.com/1", DSNError.unsupportedScheme("ftp")),
        ("https://example.com/1", DSNError.missingKey),
        ("https://key@example.com", DSNError.missingProjectID),
        ("https://key@example.com/", DSNError.missingProjectID),
        ("https://key@/1", DSNError.missingHost),
    ])
    func rejectsABadDSN(text: String, expected: DSNError) {
        #expect(throws: expected) { try DSN(text) }
    }
}
