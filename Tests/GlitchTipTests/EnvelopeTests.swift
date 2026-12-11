import Foundation
import Testing

@testable import GlitchTip

@Suite("Envelope encoding")
struct EnvelopeTests {
    private let dsn = try? DSN("https://abc@errors.example.com/70")

    @Test func writesHeaderItemHeaderAndPayloadOnSeparateLines() throws {
        let dsn = try #require(dsn)
        let event = CrashEvent(id: "abcd", json: ["event_id": "abcd", "message": "héllo"])
        let body = try Envelope.encode(event: event, dsn: dsn, sentAt: Date(timeIntervalSince1970: 1_800_000_000))

        let payload = Data(#"{"event_id":"abcd","message":"héllo"}"#.utf8)
        let expected =
            #"{"dsn":"https://abc@errors.example.com/70","event_id":"abcd","sent_at":"2027-01-15T08:00:00.000Z"}"#
            + "\n"
            + #"{"length":\#(payload.count),"type":"event"}"# + "\n"
            + String(decoding: payload, as: UTF8.self) + "\n"
        #expect(String(decoding: body, as: UTF8.self) == expected)
    }

    @Test func countsTheLengthInBytesNotCharacters() throws {
        let dsn = try #require(dsn)
        let event = CrashEvent(id: "abcd", json: ["note": "héllo wörld ✓"])
        let body = try Envelope.encode(event: event, dsn: dsn, sentAt: Date())

        let lines = body.split(separator: 0x0A, omittingEmptySubsequences: false)
        #expect(lines.count == 4)
        #expect(lines[3].isEmpty)
        let item = try JSONDecoder().decode(JSONValue.self, from: Data(lines[1]))
        #expect(item["length"]?.intValue == lines[2].count)
        #expect(lines[2].count > String(decoding: lines[2], as: UTF8.self).count)
    }

    @Test func keepsTheWholeEventOnOneLine() throws {
        let dsn = try #require(dsn)
        let event = try EventBuilder.build(
            report: Fixture.exampleReport(), fileName: "x.ips", modified: Date(), environment: nil)
        let body = try Envelope.encode(event: event, dsn: dsn, sentAt: Date())
        #expect(body.filter { $0 == 0x0A }.count == 3)
    }

    @Test func buildsTheRequest() throws {
        let dsn = try #require(dsn)
        let request = Transport.request(for: dsn)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://errors.example.com/api/70/envelope/")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-sentry-envelope")
        #expect(
            request.value(forHTTPHeaderField: "X-Sentry-Auth")
                == "Sentry sentry_version=7, sentry_key=abc, sentry_client=glitchtip-swift/\(GlitchTipSDK.version)")
    }
}
