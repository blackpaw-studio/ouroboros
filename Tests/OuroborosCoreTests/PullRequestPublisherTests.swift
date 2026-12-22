// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import Testing
@testable import OuroborosCore

/// The whole GitHub sequence against `GitHubStub`: nothing here reaches the network.
@Suite(.serialized)
struct PullRequestPublisherTests {
    static let token = "github_pat_11TESTSECRETdoNotLog_0123456789"
    static let baseSHA = String(repeating: "1", count: 40)
    static let treeSHA = String(repeating: "2", count: 40)
    static let commitSHA = String(repeating: "3", count: 40)
    static let branch = "ouroboros/2026-12-20-bigger-badges"

    /// A repo on GitHub as the stub plays it: `develop` at `baseSHA` with `files`; any route in `overrides` (matched by
    /// prefix) answers instead.
    struct FakeRepo: Sendable {
        var files: [String: String] = ["App/List/Item.swift": "struct Item {}\n", "App/Old.swift": "struct Old {}\n"]
        var takenBranches: Set<String> = []
        var overrides: [(String, GitHubStub.Reply)] = []

        func answer(_ request: GitHubStub.Recorded) -> GitHubStub.Reply {
            let route = request.route
            if let override = overrides.first(where: { route.hasPrefix($0.0) }) { return override.1 }
            switch route {
            case "GET git/ref/heads/develop":
                return .json(200, ["ref": "refs/heads/develop", "object": ["sha": baseSHA, "type": "commit"]])
            case "GET git/commits/\(baseSHA)":
                return .json(200, ["sha": baseSHA, "tree": ["sha": treeSHA]])
            case let get where get.hasPrefix("GET contents/"):
                let path = String(get.dropFirst("GET contents/".count).prefix { $0 != "?" }).removingPercentEncoding ?? ""
                guard get.hasSuffix("?ref=\(baseSHA)"), let text = files[path] else { return .json(404, ["message": "Not Found"]) }
                return .text(200, text)
            case "POST git/blobs":
                let content = request.json?["content"] as? String ?? ""
                return .json(201, ["sha": Insecure.SHA1.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()])
            case "POST git/trees":
                return .json(201, ["sha": String(repeating: "4", count: 40)])
            case "POST git/commits":
                return .json(201, ["sha": commitSHA])
            case "POST git/refs":
                let ref = request.json?["ref"] as? String ?? ""
                if takenBranches.contains(String(ref.dropFirst("refs/heads/".count))) {
                    return .json(422, ["message": "Reference already exists"])
                }
                return .json(201, ["ref": ref, "object": ["sha": commitSHA]])
            case "POST pulls":
                return .json(201, ["number": 7, "html_url": "https://github.com/o/r/pull/7"])
            default:
                return .json(500, ["message": "unexpected route \(route)"])
            }
        }
    }

    final class LogLines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func append(_ line: String) { lock.withLock { stored.append(line) } }
        var lines: [String] { lock.withLock { stored } }
    }

    let changes: [FileChange] = [
        .modified(path: "App/List/Item.swift", bundled: "struct Item {}\n", edited: "struct Item { let big = true }\n"),
        .added(path: "App/Badge.swift", contents: "struct Badge {}\n"),
        .deleted(path: "App/Old.swift", bundled: "struct Old {}\n"),
    ]

    /// Runs one publish against `repo`; returns the outcome, the requests GitHub saw and the log.
    private func publish(_ repo: FakeRepo, changes: [FileChange]? = nil)
        async -> (Result<PullRequestPublisher.Opened, PublishError>, [GitHubStub.Recorded], [String]) {
        let server = GitHubStub.register { repo.answer($0) }
        defer { GitHubStub.unregister(server) }
        let log = LogLines()
        let client = GitHubClient(session: server.session(), token: Self.token, repo: "o/r", log: log.append)
        let draft = PullRequestPublisher.Draft(baseBranch: "develop", changes: changes ?? self.changes,
                                               title: "Bigger badges", body: { _ in "The body." }, branch: Self.branch, isDraft: true)
        let result: Result<PullRequestPublisher.Opened, PublishError>
        do {
            result = .success(try await PullRequestPublisher(client: client).publish(draft))
        } catch {
            result = .failure(error)
        }
        return (result, server.requests, log.lines)
    }

    private func isWrite(_ request: GitHubStub.Recorded) -> Bool { request.method != "GET" }

    // MARK: The sequence

    @Test func aPublishMakesTheCallsInOrderWithTheRightBodies() async throws {
        let (result, requests, _) = await publish(FakeRepo())

        let opened = try result.get()
        #expect(opened == .init(url: URL(string: "https://github.com/o/r/pull/7")!, number: 7, branch: Self.branch))
        #expect(requests.map(\.route) == [
            "GET git/ref/heads/develop",
            "GET git/commits/\(Self.baseSHA)",
            "GET contents/App/Badge.swift?ref=\(Self.baseSHA)",
            "GET contents/App/List/Item.swift?ref=\(Self.baseSHA)",
            "GET contents/App/Old.swift?ref=\(Self.baseSHA)",
            "POST git/blobs", "POST git/blobs",
            "POST git/trees", "POST git/commits", "POST git/refs", "POST pulls",
        ])
        let blobs = requests.filter { $0.route == "POST git/blobs" }.compactMap { $0.json?["content"] as? String }
        #expect(Set(blobs) == ["struct Badge {}\n", "struct Item { let big = true }\n"])

        let tree = try #require(requests.first { $0.route == "POST git/trees" }?.json)
        #expect(tree["base_tree"] as? String == Self.treeSHA)
        let entries = try #require(tree["tree"] as? [[String: Any]])
        let deletion = try #require(entries.first { $0["path"] as? String == "App/Old.swift" })
        #expect(deletion["sha"] is NSNull && deletion["mode"] as? String == "100644" && deletion["type"] as? String == "blob")
        #expect(entries.count == 3)

        let commit = try #require(requests.first { $0.route == "POST git/commits" }?.json)
        #expect(commit["parents"] as? [String] == [Self.baseSHA])
        #expect((commit["message"] as? String)?.hasPrefix("Bigger badges") == true)

        let ref = try #require(requests.first { $0.route == "POST git/refs" }?.json)
        #expect(ref["ref"] as? String == "refs/heads/\(Self.branch)" && ref["sha"] as? String == Self.commitSHA)
        #expect(ref["force"] == nil)

        let pull = try #require(requests.first { $0.route == "POST pulls" }?.json)
        #expect(pull["draft"] as? Bool == true && pull["base"] as? String == "develop")
        #expect(pull["head"] as? String == Self.branch && pull["title"] as? String == "Bigger badges")
        #expect(pull["body"] as? String == "The body.")
    }

    @Test func everyRequestCarriesTheAPIVersionAndBearerAuthAndContentsComeRaw() async {
        let (_, requests, _) = await publish(FakeRepo())

        #expect(!requests.isEmpty)
        for request in requests {
            #expect(request.headers["Authorization"] == "Bearer \(Self.token)")
            #expect(request.headers["X-GitHub-Api-Version"] == "2022-11-28")
            #expect(request.url.host() == "api.github.com" && request.url.scheme == "https")
        }
        #expect(requests.filter { $0.route.hasPrefix("GET contents/") }
            .allSatisfy { $0.headers["Accept"] == "application/vnd.github.raw+json" })
    }

    @Test func aMovedBaseGetsTheEditsHunksNotTheWholeEditedFile() async throws {
        var repo = FakeRepo()
        let notes = "// one\n// two\n// three\n// four\n"
        repo.files["App/List/Item.swift"] = "// develop's header\n" + notes + "struct Item {}\n"
        let change = FileChange.modified(path: "App/List/Item.swift", bundled: notes + "struct Item {}\n",
                                         edited: notes + "struct Item { let big = true }\n")

        let (result, requests, _) = await publish(repo, changes: [change])

        _ = try result.get()
        let blob = requests.first { $0.route == "POST git/blobs" }?.json?["content"] as? String
        #expect(blob == "// develop's header\n" + notes + "struct Item { let big = true }\n")
    }

    // MARK: Branch names

    @Test func aTakenBranchMovesToTheNextSuffix() async throws {
        var repo = FakeRepo()
        repo.takenBranches = [Self.branch, "\(Self.branch)-2"]

        let (result, requests, _) = await publish(repo)

        #expect(try result.get().branch == "\(Self.branch)-3")
        #expect(requests.filter { $0.route == "POST git/refs" }.count == 3)
        #expect(requests.last?.json?["head"] as? String == "\(Self.branch)-3")
        #expect(!requests.contains { $0.method == "PATCH" || $0.method == "PUT" || $0.method == "DELETE" })
    }

    @Test func everySuffixTakenStopsBeforeThePullRequest() async {
        var repo = FakeRepo()
        repo.takenBranches = Set(PRText.branchCandidates(Self.branch))

        let (result, requests, _) = await publish(repo)

        #expect(result.failure == .branchesTaken)
        #expect(requests.filter { $0.route == "POST git/refs" }.count == PRText.maxSuffix)
        #expect(!requests.contains { $0.route == "POST pulls" })
    }

    @Test func theBaseBranchNameIsNeverPushed() async {
        let draft = PullRequestPublisher.Draft(baseBranch: "develop", changes: changes, title: "t", body: { _ in "b" },
                                               branch: "develop", isDraft: false)
        let server = GitHubStub.register { FakeRepo().answer($0) }
        defer { GitHubStub.unregister(server) }
        let client = GitHubClient(session: server.session(), token: Self.token, repo: "o/r", log: { _ in })

        _ = try? await PullRequestPublisher(client: client).publish(draft)

        let refs = server.requests.compactMap { request -> String? in request.json?["ref"] as? String }
        #expect(!refs.isEmpty && !refs.contains("refs/heads/develop"))
    }

    // MARK: Conflicts and empty sets

    @Test func aConflictNamesTheFilesAndWritesNothing() async {
        var repo = FakeRepo()
        repo.files["App/List/Item.swift"] = "struct Item { let changedOnDevelop = true }\n"
        repo.files["App/Badge.swift"] = "struct Badge { let other = 1 }\n"

        let (result, requests, _) = await publish(repo)

        #expect(result.failure == .conflict(paths: ["App/Badge.swift", "App/List/Item.swift"], branch: "develop"))
        #expect(!requests.contains(where: isWrite))
    }

    @Test func changesTheBaseAlreadyHasAreNothingToSend() async {
        var repo = FakeRepo()
        repo.files["App/Badge.swift"] = "struct Badge {}\n"
        repo.files["App/Old.swift"] = nil

        let (result, requests, _) = await publish(repo, changes: Array(changes.dropFirst()))

        #expect(result.failure == .nothingToSend)
        #expect(!requests.contains(where: isWrite))
    }

    @Test func everyFileTheBaseAlreadyHasIsNothingToSend() async {
        let bundled = (1...10).map { "line \($0)\n" }.joined()
        let edited = bundled.replacingOccurrences(of: "line 5\n", with: "five\n")
        var repo = FakeRepo()
        repo.files["App/List/Item.swift"] = edited   // the base branch already took the mid-file edit
        repo.files["App/Badge.swift"] = "struct Badge {}\n"
        repo.files["App/Old.swift"] = nil
        let changes: [FileChange] = [
            .modified(path: "App/List/Item.swift", bundled: bundled, edited: edited),
            .added(path: "App/Badge.swift", contents: "struct Badge {}\n"),
            .deleted(path: "App/Old.swift", bundled: "struct Old {}\n"),
        ]

        let (result, requests, _) = await publish(repo, changes: changes)

        #expect(result.failure == .nothingToSend)
        #expect(!requests.contains(where: isWrite))
    }

    @Test func noChangesMakeNoRequests() async {
        let (result, requests, _) = await publish(FakeRepo(), changes: [])

        #expect(result.failure == .nothingToSend)
        #expect(requests.isEmpty)
    }

    // MARK: Errors

    @Test func aRejectedTokenAsksForANewOne() async {
        var repo = FakeRepo()
        repo.overrides = [("GET git/ref/", .json(401, ["message": "Bad credentials"]))]

        let (result, requests, _) = await publish(repo)

        #expect(result.failure == .unauthorized)
        #expect(result.failure?.needsToken == true)
        #expect(requests.count == 1)
    }

    @Test func anExhaustedRateLimitSaysWhenItResets() async {
        var repo = FakeRepo()
        repo.overrides = [("GET git/commits/", .json(403, ["message": "API rate limit exceeded"],
                                                     headers: ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "1800000000"]))]

        let (result, _, _) = await publish(repo)

        #expect(result.failure == .rateLimited(reset: Date(timeIntervalSince1970: 1_800_000_000)))
    }

    @Test func aSecondaryRateLimitIsARateLimitToo() async {
        var repo = FakeRepo()
        repo.overrides = [("POST git/blobs", .json(429, ["message": "You have exceeded a secondary rate limit"]))]

        let (result, _, _) = await publish(repo)

        guard case .rateLimited? = result.failure else {
            Issue.record("expected a rate limit, got \(String(describing: result.failure))")
            return
        }
    }

    @Test func aForbiddenWriteSaysTheTokenCantWrite() async {
        var repo = FakeRepo()
        repo.overrides = [("POST git/blobs", .json(403, ["message": "Resource not accessible by personal access token"]))]

        let (result, requests, _) = await publish(repo)

        #expect(result.failure == .forbidden(repo: "o/r"))
        #expect(!requests.contains { $0.route == "POST git/trees" })
    }

    @Test func anUnseenRepoOrBranchIsNotFound() async {
        var repo = FakeRepo()
        repo.overrides = [("GET git/ref/", .json(404, ["message": "Not Found"]))]

        let (result, _, _) = await publish(repo)

        #expect(result.failure == .notFound(repo: "o/r", branch: "develop"))
    }

    @Test func anEmptyOrBusyRepoIs409() async {
        var repo = FakeRepo()
        repo.overrides = [("GET git/ref/", .json(409, ["message": "Git Repository is empty."]))]

        let (result, _, _) = await publish(repo)

        #expect(result.failure == .busy)
    }

    @Test func aRejectedPullRequestKeepsGitHubsMessageAndTheBranchLink() async {
        var repo = FakeRepo()
        repo.overrides = [("POST pulls", .json(422, ["message": "Validation Failed",
                                                   "errors": [["message": "Draft pull requests are not supported"]]]))]

        let (result, _, _) = await publish(repo)

        guard case .pullRequestFailed(let branch, let link, let reason)? = result.failure else {
            Issue.record("expected the pull request to fail, got \(String(describing: result.failure))")
            return
        }
        #expect(branch == Self.branch)
        #expect(link == URL(string: "https://github.com/o/r/tree/\(Self.branch)"))
        #expect(reason.contains("Draft pull requests are not supported"))
        #expect(result.failure?.errorDescription?.contains(link.absoluteString) == true)
    }

    @Test func a422BeforeThePullRequestIsGitHubsOwnMessage() async {
        var repo = FakeRepo()
        repo.overrides = [("POST git/trees", .json(422, ["message": "tree.sha is not a valid blob"]))]

        let (result, _, _) = await publish(repo)

        #expect(result.failure == .rejected("tree.sha is not a valid blob"))
    }

    @Test func aServerErrorIsGitHubUnavailable() async {
        var repo = FakeRepo()
        repo.overrides = [("POST git/commits", .json(502, ["message": "Bad Gateway"]))]

        let (result, requests, _) = await publish(repo)

        #expect(result.failure == .unavailable)
        #expect(!requests.contains { $0.route == "POST git/refs" })
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .timedOut, .networkConnectionLost, .cannotFindHost])
    func noNetworkIsSaidPlainly(_ code: URLError.Code) async {
        var repo = FakeRepo()
        repo.overrides = [("GET", .failure(code))]

        let (result, _, _) = await publish(repo)

        #expect(result.failure == .noNetwork)
    }

    @Test func aRedirectIsNeverFollowed() async {
        var repo = FakeRepo()
        repo.overrides = [("GET git/ref/", .http(301, ["Location": "https://example.com/elsewhere"], Data()))]

        let (result, requests, _) = await publish(repo)

        guard case .unexpected? = result.failure else {
            Issue.record("expected an unexpected answer, got \(String(describing: result.failure))")
            return
        }
        #expect(requests.allSatisfy { $0.url.host() == "api.github.com" })
    }

    @Test func aMalformedSHAFromGitHubIsRefusedBeforeItBecomesAPath() async {
        var repo = FakeRepo()
        repo.overrides = [("GET git/ref/", .json(200, ["object": ["sha": "../../evil", "type": "commit"]]))]

        let (result, requests, _) = await publish(repo)

        guard case .unexpected? = result.failure else {
            Issue.record("expected an unexpected answer, got \(String(describing: result.failure))")
            return
        }
        #expect(requests.count == 1)
    }

    // MARK: The token

    @Test func theTokenNeverAppearsInALogLineURLBodyOrError() async {
        let failures: [FakeRepo] = [
            FakeRepo(),
            FakeRepo(overrides: [("GET git/ref/", .json(401, ["message": "Bad credentials"]))]),
            FakeRepo(overrides: [("POST pulls", .json(422, ["message": "Validation Failed"]))]),
            FakeRepo(overrides: [("POST git/blobs", .failure(.notConnectedToInternet))]),
            FakeRepo(files: ["App/List/Item.swift": "conflict\n"]),
        ]
        for repo in failures {
            let (result, requests, log) = await publish(repo)

            #expect(!log.isEmpty)
            #expect(!log.contains { $0.contains(Self.token) })
            #expect(!requests.contains { $0.url.absoluteString.contains(Self.token) })
            #expect(!requests.contains { String(decoding: $0.body, as: UTF8.self).contains(Self.token) })
            if case .failure(let error) = result {
                #expect(!(error.errorDescription ?? "").contains(Self.token))
                #expect(!String(describing: error).contains(Self.token))
            }
        }
    }

    @Test func theClientsDescriptionHidesTheToken() {
        let client = GitHubClient(session: .shared, token: Self.token, repo: "o/r", log: { _ in })

        #expect(!String(describing: client).contains(Self.token))
        #expect(!String(reflecting: client).contains(Self.token))
    }
}

extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { error } else { nil }
    }
}
