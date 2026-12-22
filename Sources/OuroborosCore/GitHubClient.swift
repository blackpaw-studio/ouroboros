// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// The few GitHub REST calls a pull request needs, for one repo. The token goes only in the Authorization header: never
/// in a URL, a body, a log line, an error or this value's description. Every call is logged as method, path and
/// status through `log`.
public struct GitHubClient: Sendable {
    public static let host = "api.github.com"
    public static let apiVersion = "2022-11-28"
    static let jsonAccept = "application/vnd.github+json"
    static let rawAccept = "application/vnd.github.raw+json"

    public let repo: String
    private let session: URLSession
    private let token: String
    private let log: @Sendable (String) -> Void

    public init(session: URLSession, token: String, repo: String, log: @escaping @Sendable (String) -> Void) {
        self.session = session; self.token = token; self.repo = repo; self.log = log
    }

    /// A private session (no cache, cookies or credential store) that never follows a redirect, so the token can't be
    /// forwarded to another origin.
    public static func makeSession() -> URLSession {
        let configuration = URLSessionTransport.makeConfiguration()
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return URLSessionTransport.makeNonRedirectingSession(configuration: configuration)
    }

    // MARK: Calls

    /// The branch's head commit.
    func branchHead(_ branch: String) async throws(PublishError) -> String {
        let data = try await call("GET", "git/ref/heads/\(branch)", notFound: .notFound(repo: repo, branch: branch))
        let ref: RefBody = try decode(data, "the branch")
        guard ref.object.type == "commit" else { throw .unexpected("\(branch) doesn't point at a commit") }
        return try sha(ref.object.sha)
    }

    /// The commit's tree.
    func tree(ofCommit commit: String, branch: String) async throws(PublishError) -> String {
        let data = try await call("GET", "git/commits/\(commit)", notFound: .notFound(repo: repo, branch: branch))
        let body: CommitBody = try decode(data, "the base commit")
        return try sha(body.tree.sha)
    }

    /// A file as it is at `commit`; `.absent` when there is none.
    func file(_ path: String, at commit: String, branch: String) async throws(PublishError) -> BaseFile {
        let response = try await send("GET", "contents/\(path)", query: [URLQueryItem(name: "ref", value: commit)],
                                      accept: Self.rawAccept)
        if response.status == 404 { return .absent }
        let data = try check(response, notFound: .notFound(repo: repo, branch: branch))
        return String(data: data, encoding: .utf8).map(BaseFile.text) ?? .unreadable
    }

    func createBlob(_ content: String) async throws(PublishError) -> String {
        let data = try await call("POST", "git/blobs", body: BlobBody(content: content, encoding: "utf-8"))
        return try sha((try decode(data, "the new blob") as ShaBody).sha)
    }

    func createTree(base: String, entries: [TreeEntry]) async throws(PublishError) -> String {
        let data = try await call("POST", "git/trees", body: TreeBody(base_tree: base, tree: entries))
        return try sha((try decode(data, "the new tree") as ShaBody).sha)
    }

    func createCommit(message: String, tree: String, parent: String) async throws(PublishError) -> String {
        let data = try await call("POST", "git/commits", body: CommitRequest(message: message, tree: tree, parents: [parent]))
        return try sha((try decode(data, "the new commit") as ShaBody).sha)
    }

    /// Creates `refs/heads/<branch>`; false when it already exists. Never moves an existing ref.
    func createBranch(_ branch: String, at commit: String) async throws(PublishError) -> Bool {
        let body = try encode(RefRequest(ref: "refs/heads/\(branch)", sha: commit))
        let response = try await send("POST", "git/refs", body: body)
        if response.status == 422, GitHubMessage.decode(response.data).localizedCaseInsensitiveContains("already exists") {
            return false
        }
        _ = try check(response, notFound: .notFound(repo: repo, branch: branch))
        return true
    }

    func openPullRequest(title: String, body: String, head: String, base: String, draft: Bool) async throws(PublishError)
        -> (number: Int, url: URL) {
        let data = try await call("POST", "pulls", body: PullRequest(title: title, head: head, base: base, body: body, draft: draft),
                                  notFound: .notFound(repo: repo, branch: base))
        let pull: PullBody = try decode(data, "the pull request")
        let fallback = Self.webURL(repo: repo, "pull", "\(pull.number)")
        guard let url = pull.html_url.flatMap(URL.init(string:)), url.scheme == "https", url.host() == "github.com" else {
            return (pull.number, fallback)
        }
        return (pull.number, url)
    }

    /// `https://github.com/<repo>/<kind>/<name>`.
    static func webURL(repo: String, _ kind: String, _ name: String) -> URL {
        URL(string: "https://github.com/\(repo)/\(kind)/\(encodePath(name))")!
    }

    // MARK: Plumbing

    struct Response {
        let status: Int
        let headers: [String: String]
        let data: Data
    }

    private func call(_ method: String, _ path: String, body: (some Encodable)? = String?.none,
                      notFound: PublishError? = nil) async throws(PublishError) -> Data {
        let response = try await send(method, path, body: try body.map(encode))
        return try check(response, notFound: notFound ?? .notFound(repo: repo, branch: ""))
    }

    private func check(_ response: Response, notFound: PublishError) throws(PublishError) -> Data {
        guard (200..<300).contains(response.status) else {
            throw PublishError.from(status: response.status, headers: response.headers, body: response.data, repo: repo,
                                    notFound: notFound)
        }
        return response.data
    }

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                      accept: String = jsonAccept) async throws(PublishError) -> Response {
        guard let url = url(path, query: query) else { throw .unexpected("a path that can't be a URL") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let label = "GitHub \(method) \(path)"
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            log("\(label) failed: URLError \(error.code.rawValue)")
            throw PublishError.from(error)
        } catch {
            log("\(label) failed")
            throw .unexpected("the request didn't finish")
        }
        guard let http = response as? HTTPURLResponse else { throw .unexpected("not an HTTP answer") }
        log("\(label) → \(http.statusCode)")
        if (300..<400).contains(http.statusCode) { throw .unexpected("a redirect (HTTP \(http.statusCode))") }
        let headers = Dictionary(http.allHeaderFields.compactMap { key, value in
            (key as? String).map { ($0.lowercased(), "\(value)") }
        }, uniquingKeysWith: { first, _ in first })
        return Response(status: http.statusCode, headers: headers, data: data)
    }

    /// `https://api.github.com/repos/<repo>/<path>`, each path segment percent-encoded.
    private func url(_ path: String, query: [URLQueryItem]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.host
        components.percentEncodedPath = "/repos/\(Self.encodePath(repo))/\(Self.encodePath(path))"
        components.queryItems = query.isEmpty ? nil : query
        return components.url
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encodePath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
            .joined(separator: "/")
    }

    private func encode(_ value: some Encodable) throws(PublishError) -> Data {
        do { return try JSONEncoder().encode(value) } catch { throw .unexpected("a request that can't be encoded") }
    }

    private func decode<T: Decodable>(_ data: Data, _ what: String) throws(PublishError) -> T {
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw .unexpected("\(what) couldn't be read") }
    }

    /// A SHA GitHub sent, checked before it goes in a path or a body.
    private func sha(_ value: String) throws(PublishError) -> String {
        guard OuroborosManifest.isCommit(value) else { throw .unexpected("a malformed object id") }
        return value
    }
}

extension GitHubClient: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "GitHubClient(\(repo))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["repo": repo]) }
}

/// A file on the base branch, as the contents API gave it.
enum BaseFile: Equatable {
    case absent
    case text(String)
    /// Not UTF-8: it can't be compared with Swift sources, so any change to it is a conflict.
    case unreadable
}

/// One `git/trees` entry: a blob, or `sha: null` to delete the path.
struct TreeEntry: Encodable, Equatable {
    let path: String
    let sha: String?

    private enum Keys: String, CodingKey { case path, mode, type, sha }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(path, forKey: .path)
        try container.encode("100644", forKey: .mode)
        try container.encode("blob", forKey: .type)
        if let sha { try container.encode(sha, forKey: .sha) } else { try container.encodeNil(forKey: .sha) }
    }
}

// The wire shapes, named as GitHub names their fields.
// swiftlint:disable identifier_name
private struct RefBody: Decodable { struct Object: Decodable { let sha: String; let type: String }; let object: Object }
private struct CommitBody: Decodable { struct Tree: Decodable { let sha: String }; let tree: Tree }
private struct ShaBody: Decodable { let sha: String }
private struct PullBody: Decodable { let number: Int; let html_url: String? }
private struct BlobBody: Encodable { let content: String; let encoding: String }
private struct TreeBody: Encodable { let base_tree: String; let tree: [TreeEntry] }
private struct CommitRequest: Encodable { let message: String; let tree: String; let parents: [String] }
private struct RefRequest: Encodable { let ref: String; let sha: String }
private struct PullRequest: Encodable { let title: String; let head: String; let base: String; let body: String; let draft: Bool }
// swiftlint:enable identifier_name
