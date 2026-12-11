import Foundation

@testable import GlitchTip

enum Fixture {
    static func exampleCrash() throws -> Data {
        guard let resources = Bundle.module.resourceURL else { throw FixtureError.missing }
        return try Data(contentsOf: resources.appendingPathComponent("Fixtures/Example-crash.ips"))
    }

    static func exampleReport() throws -> CrashReport {
        try CrashReport.parse(exampleCrash())
    }

    enum FixtureError: Error { case missing }
}

/// The date every selection and upload test treats as "now".
let testNow = Date(timeIntervalSince1970: 1_800_000_000)

func crashTimestamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSS xx"
    return formatter.string(from: date)
}

/// A minimal valid report. `captureTime` nil leaves the field out so the fallbacks can be tested.
func makeReport(
    incident: String?,
    captureTime: Date?,
    headerTime: Date? = nil,
    bundleID: String? = "com.example.app"
) -> Data {
    var header: [String: Any] = ["app_name": "Example", "bug_type": "309"]
    if let incident { header["incident_id"] = incident }
    if let bundleID { header["bundleID"] = bundleID }
    if let headerTime { header["timestamp"] = crashTimestamp(headerTime) }
    var body: [String: Any] = [
        "procName": "Example",
        "exception": ["type": "EXC_CRASH", "signal": "SIGABRT"],
        "threads": [["triggered": true, "frames": [["imageOffset": 4, "imageIndex": 0, "symbol": "abort"]]]],
        "usedImages": [["name": "Example", "base": 4096, "path": "/Applications/Example.app/Contents/MacOS/Example"]],
    ]
    if let captureTime { body["captureTime"] = crashTimestamp(captureTime) }
    var data = (try? JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])) ?? Data()
    data.append(0x0A)
    data.append((try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data())
    return data
}

func makeFile(
    _ name: String, incident: String? = nil, crashedAt: Date?, modified: Date? = nil,
    bundleID: String? = "com.example.app"
) -> ReportFile {
    ReportFile(
        fileName: name,
        modified: modified ?? crashedAt ?? testNow,
        data: makeReport(
            incident: incident ?? UUID().uuidString, captureTime: crashedAt, bundleID: bundleID))
}

struct TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("glitchtip-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    func write(_ data: Data, named name: String, modified: Date, inSubdirectory subdirectory: String? = nil) throws {
        let folder = subdirectory.map { url.appendingPathComponent($0, isDirectory: true) } ?? url
        let file = folder.appendingPathComponent(name)
        try data.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    }
}

struct RecordedRequest: Sendable {
    let url: URL
    let headers: [String: String]
    let body: Data
}

enum StubResponse: Sendable {
    case status(Int)
    case failure(URLError.Code)
}

/// Answers requests by host, so tests that run in parallel each get their own stub without sharing global state.
final class StubServer: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: StubServer] = [:]

    let host: String
    private let stateLock = NSLock()
    private var responses: [StubResponse]
    private var recorded: [RecordedRequest] = []

    /// Each request takes the next response; the last one repeats.
    init(responses: [StubResponse]) {
        host = "stub-\(UUID().uuidString.lowercased()).test"
        self.responses = responses
        Self.lock.withLock { Self.servers[host] = self }
    }

    deinit {
        Self.lock.withLock { _ = Self.servers.removeValue(forKey: host) }
    }

    var dsn: String { "https://publickey@\(host)/70" }
    var requests: [RecordedRequest] { stateLock.withLock { recorded } }

    var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    func setResponses(_ responses: [StubResponse]) {
        stateLock.withLock { self.responses = responses }
    }

    fileprivate static func server(for host: String?) -> StubServer? {
        guard let host else { return nil }
        return lock.withLock { servers[host] }
    }

    fileprivate func respond(to request: RecordedRequest) -> StubResponse {
        stateLock.withLock {
            recorded.append(request)
            return responses.count > 1 ? responses.removeFirst() : (responses.first ?? .status(200))
        }
    }
}

final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let server = StubServer.server(for: url.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let recorded = RecordedRequest(
            url: url, headers: request.allHTTPHeaderFields ?? [:], body: request.httpBody ?? readBodyStream())
        switch server.respond(to: recorded) {
        case .status(let code):
            let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: [:])
            if let response {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    private func readBodyStream() -> Data {
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

extension CrashReport {
    static var empty: CrashReport {
        CrashReport(
            incidentID: nil, processName: nil, processPath: nil, bundleID: nil, appVersion: nil, buildVersion: nil,
            bugType: nil, osVersion: nil, osTrain: nil, osBuild: nil, modelCode: nil, cpuType: nil, captureTime: nil,
            headerTimestamp: nil, exceptionType: nil, signal: nil, exceptionSubtype: nil, termination: nil, asi: nil,
            faultingThread: nil, threads: [], images: [])
    }
}
