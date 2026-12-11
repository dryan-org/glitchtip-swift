import Foundation

enum DSNError: Error, Sendable, Equatable, CustomStringConvertible {
    case empty
    case notAURL
    case unsupportedScheme(String)
    case missingKey
    case missingHost
    case missingProjectID

    var description: String {
        switch self {
        case .empty: "the DSN is empty"
        case .notAURL: "the DSN is not a URL"
        case .unsupportedScheme(let scheme): "the DSN scheme must be http or https, not \"\(scheme)\""
        case .missingKey: "the DSN has no public key before the @"
        case .missingHost: "the DSN has no host"
        case .missingProjectID: "the DSN has no project id at the end of its path"
        }
    }
}

/// A Sentry-style DSN (`https://<key>@<host>[:port]/[prefix/]<projectId>`), reduced to what posting an envelope needs.
struct DSN: Sendable, Equatable {
    let raw: String
    let publicKey: String
    let projectID: String
    let envelopeURL: URL

    init(_ string: String) throws(DSNError) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .empty }
        guard let components = URLComponents(string: trimmed), components.scheme != nil else { throw .notAURL }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw .unsupportedScheme(components.scheme ?? "")
        }
        guard let key = components.user, !key.isEmpty else { throw .missingKey }
        guard let host = components.host, !host.isEmpty else { throw .missingHost }

        var segments = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let projectID = segments.popLast() else { throw .missingProjectID }

        var target = URLComponents()
        target.scheme = scheme
        target.host = host
        target.port = components.port
        target.path = "/" + (segments + ["api", projectID, "envelope", ""]).joined(separator: "/")
        guard let envelopeURL = target.url else { throw .notAURL }

        self.raw = trimmed
        self.publicKey = key
        self.projectID = projectID
        self.envelopeURL = envelopeURL
    }

    /// The `X-Sentry-Auth` value. GlitchTip needs the key and version here, not only in the envelope.
    var authHeader: String {
        "Sentry sentry_version=7, sentry_key=\(publicKey), sentry_client=\(GlitchTipSDK.name)/\(GlitchTipSDK.version)"
    }
}
