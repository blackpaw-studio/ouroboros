// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A `URLProtocol` that answers GitHub requests in-process, so no test ever reaches the network. Each test makes its own
/// `GitHubStub.Server` and session; the session tags its requests with the server's id, and the registry keeps one
/// server per id, so tests never see each other's requests.
final class GitHubStub: URLProtocol, @unchecked Sendable {
    static let serverHeader = "X-Stub-Server"

    struct Recorded: Sendable {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data

        /// The path below `/repos/<owner>/<name>/`, with the query.
        var route: String {
            let path = url.path(percentEncoded: true)
            let parts = path.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: true)
            let below = parts.count == 4 ? String(parts[3]) : path
            return "\(method) \(below)" + (url.query(percentEncoded: true).map { "?\($0)" } ?? "")
        }

        var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
    }

    enum Reply: Sendable {
        case http(Int, [String: String], Data)
        case failure(URLError.Code)

        static func json(_ status: Int, _ object: [String: Any], headers: [String: String] = [:]) -> Reply {
            .http(status, headers.merging(["Content-Type": "application/json"]) { a, _ in a },
                  (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
        }

        static func text(_ status: Int, _ text: String) -> Reply { .http(status, [:], Data(text.utf8)) }
    }

    final class Server: @unchecked Sendable {
        let id = UUID().uuidString
        private let lock = NSLock()
        private var handler: @Sendable (Recorded) -> Reply
        private var recordedRequests: [Recorded] = []

        init(handler: @escaping @Sendable (Recorded) -> Reply) { self.handler = handler }

        var requests: [Recorded] { lock.withLock { recordedRequests } }

        func answer(_ request: Recorded) -> Reply {
            let handler = lock.withLock { recordedRequests.append(request); return self.handler }
            return handler(request)
        }

        /// A session whose requests only this server answers.
        func session() -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [GitHubStub.self]
            configuration.httpAdditionalHeaders = [GitHubStub.serverHeader: id]
            return URLSession(configuration: configuration)
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: Server] = [:]

    static func register(_ handler: @escaping @Sendable (Recorded) -> Reply) -> Server {
        let server = Server(handler: handler)
        lock.withLock { servers[server.id] = server }
        return server
    }

    static func unregister(_ server: Server) { _ = lock.withLock { servers.removeValue(forKey: server.id) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.serverHeader) ?? ""
        guard let server = Self.lock.withLock({ Self.servers[id] }), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let recorded = Recorded(method: request.httpMethod ?? "GET", url: url,
                                headers: request.allHTTPHeaderFields ?? [:], body: Self.body(of: request))
        switch server.answer(recorded) {
        case .http(let status, let headers, let data):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}

    /// URLSession hands a protocol the body as a stream.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
