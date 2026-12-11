import Foundation

/// The Sentry envelope format: a header line, an item header line carrying the payload's byte length, the payload,
/// newline separated. The length is in bytes, not characters, so it is taken from the encoded payload.
enum Envelope {
    static func encode(event: CrashEvent, dsn: DSN, sentAt: Date) throws -> Data {
        let encoder = JSONEncoder.glitchTip()
        let payload = try encoder.encode(event.json)
        let header = try encoder.encode(
            JSONValue.object([
                "event_id": .string(event.id),
                "dsn": .string(dsn.raw),
                "sent_at": .string(sentAt.sentryTimestamp),
            ]))
        let item = try encoder.encode(JSONValue.object(["type": "event", "length": .int(payload.count)]))

        var body = Data()
        for part in [header, item, payload] {
            body.append(part)
            body.append(0x0A)
        }
        return body
    }
}

enum UploadOutcome: Sendable, Equatable {
    case accepted
    case rejected(status: Int)
    case failed(message: String)
}

enum Transport {
    static func request(for dsn: DSN) -> URLRequest {
        var request = URLRequest(url: dsn.envelopeURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue(dsn.authHeader, forHTTPHeaderField: "X-Sentry-Auth")
        request.setValue("application/x-sentry-envelope", forHTTPHeaderField: "Content-Type")
        return request
    }

    /// Only a 2xx answer counts as delivered. A non-2xx answer and a network failure are different outcomes only so
    /// the summary can say which one it was; both leave the report for the next start.
    static func upload(_ envelope: Data, dsn: DSN, session: URLSession) async -> UploadOutcome {
        do {
            let (_, response) = try await session.upload(for: request(for: dsn), from: envelope)
            guard let http = response as? HTTPURLResponse else {
                return .failed(message: "the server did not answer with an HTTP response")
            }
            return (200..<300).contains(http.statusCode) ? .accepted : .rejected(status: http.statusCode)
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }
}
