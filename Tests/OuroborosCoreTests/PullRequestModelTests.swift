// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

@MainActor @Suite(.serialized)
struct PullRequestModelTests {
    let manifest = OuroborosManifest(repo: "o/r", baseBranch: "develop", baseCommit: String(repeating: "9", count: 40),
                                     sourcesRoot: "App", paths: ["Item.swift": "App/List/Item.swift"])
    let bundled = [SourceFile(name: "Item.swift", contents: "struct Item {}\n")]
    let edited = [SourceFile(name: "Item.swift", contents: "struct Item { let big = true }\n")]
    /// 2026-12-20 15:00 New York.
    let now = Date(timeIntervalSince1970: 1_797_796_800)

    private func model(token: String?, server: GitHubStub.Server, defaults: UserDefaults? = nil) -> PullRequestModel {
        PullRequestModel(manifest: manifest, tokens: InMemoryGitHubToken(token: token),
                         app: .init(name: "Example App", version: "0.1", build: "4"),
                         makeClient: { GitHubClient(session: server.session(), token: $0, repo: "o/r", log: { _ in }) },
                         defaults: defaults ?? UserDefaults(suiteName: "OuroborosTests-unused")!,
                         clock: { [now] in now }, timeZone: TimeZone(identifier: "America/New_York")!)
    }

    /// The offer for `edited` since the bundled sources.
    private func offer(edited: [SourceFile]?, manifest: OuroborosManifest?, prompts: [String] = []) -> PullRequestOffer? {
        let edits = edited.map { EditHistory.Edits.since(.init(files: bundled, manifest: self.manifest), edited: $0) }
        return PullRequestOffer.make(manifest: manifest, edits: edits ?? .none, prompts: prompts)
    }

    // MARK: The offer

    @Test func anEditBeyondTheBundledSourcesIsOffered() throws {
        let offer = try #require(self.offer(edited: edited, manifest: manifest, prompts: ["Bigger items.", "Bolder too."]))

        #expect(offer.repo == "o/r" && offer.baseBranch == "develop")
        #expect(offer.changes.map(\.path) == ["App/List/Item.swift"])
        #expect(offer.suggestedTitle == "Bigger items.")
        #expect(offer.rejection == nil)
    }

    @Test func noManifestNoEditOrNoDifferenceIsNoOffer() {
        #expect(offer(edited: edited, manifest: nil) == nil)
        #expect(offer(edited: nil, manifest: manifest) == nil)
        #expect(offer(edited: bundled, manifest: manifest) == nil)
    }

    @Test func anEditThatCantBeSentIsOfferedWithItsReason() throws {
        let stray = bundled + [SourceFile(name: WorkingCopy.entryFileName, contents: "x\n")]

        let offer = try #require(self.offer(edited: stray, manifest: manifest))

        #expect(offer.rejection != nil)
    }

    // MARK: The model

    @Test func withoutATokenItAsksForOneAndSendsNothing() async throws {
        let server = GitHubStub.register { _ in .json(500, [:]) }
        defer { GitHubStub.unregister(server) }
        let model = model(token: nil, server: server)
        let offer = try #require(self.offer(edited: edited, manifest: manifest))

        await model.open(offer, title: "x")

        #expect(model.hasToken == false)
        #expect(model.phase == .failed(.unauthorized))
        #expect(server.requests.isEmpty)
    }

    @Test func aPastedTokenIsCleanedAndABadOneIsRefused() {
        let server = GitHubStub.register { _ in .json(500, [:]) }
        defer { GitHubStub.unregister(server) }
        let model = model(token: nil, server: server)

        #expect(model.saveToken("has space") == false)
        #expect(model.tokenError != nil && model.hasToken == false)
        #expect(model.saveToken("  ghp_ok\n") == true)
        #expect(model.hasToken && model.tokenError == nil)
        model.deleteToken()
        #expect(model.hasToken == false)
    }

    @Test func anOpenedPullRequestUsesTheTitleDateAndPrompts() async throws {
        let base = String(repeating: "1", count: 40)
        let server = GitHubStub.register { request in
            switch request.route {
            case "GET git/ref/heads/develop": .json(200, ["object": ["sha": base, "type": "commit"]])
            case "GET git/commits/\(base)": .json(200, ["tree": ["sha": base]])
            case let route where route.hasPrefix("GET contents/"): .text(200, "struct Item {}\n")
            case "POST pulls": .json(201, ["number": 12, "html_url": "https://github.com/o/r/pull/12"])
            default: .json(201, ["sha": base])
            }
        }
        defer { GitHubStub.unregister(server) }
        let model = model(token: "ghp_ok", server: server)
        let offer = try #require(self.offer(edited: edited, manifest: manifest, prompts: ["Bigger items."]))

        await model.open(offer, title: "  ")

        let opened = PullRequestPublisher.Opened(url: URL(string: "https://github.com/o/r/pull/12")!, number: 12,
                                                 branch: "ouroboros/2026-12-20-bigger-items")
        #expect(model.phase == .opened(opened))
        let pull = try #require(server.requests.last?.json)
        #expect(pull["title"] as? String == "Bigger items.")
        let body = pull["body"] as? String ?? ""
        #expect(body.contains("1. Bigger items.") && body.contains("Example App 0.1 (4)"))
        #expect(body.contains(manifest.baseCommit))

        model.reset()
        #expect(model.phase == .ready)
    }

    @Test func anOfferThatCantBeSentFailsWithoutARequest() async throws {
        let server = GitHubStub.register { _ in .json(500, [:]) }
        defer { GitHubStub.unregister(server) }
        let model = model(token: "ghp_ok", server: server)
        let stray = bundled + [SourceFile(name: WorkingCopy.entryFileName, contents: "x\n")]
        let offer = try #require(self.offer(edited: stray, manifest: manifest))

        await model.open(offer, title: "x")

        guard case .failed(.invalidChanges) = model.phase else {
            Issue.record("expected invalid changes, got \(model.phase)")
            return
        }
        #expect(server.requests.isEmpty)
    }

    @Test func theBodyListsOnlyTheFilesTheCommitWrites() async throws {
        let base = String(repeating: "1", count: 40)
        let two = OuroborosManifest(repo: "o/r", baseBranch: "develop", baseCommit: manifest.baseCommit, sourcesRoot: "App",
                                    paths: ["A.swift": "App/A.swift", "B.swift": "App/B.swift"])
        let before = [SourceFile(name: "A.swift", contents: "a\n"), SourceFile(name: "B.swift", contents: "b\n")]
        let after = [SourceFile(name: "A.swift", contents: "a2\n"), SourceFile(name: "B.swift", contents: "b2\n")]
        // The base branch already has B as edited.
        let server = GitHubStub.register { request in
            switch request.route {
            case "GET git/ref/heads/develop": .json(200, ["object": ["sha": base, "type": "commit"]])
            case "GET git/commits/\(base)": .json(200, ["tree": ["sha": base]])
            case let route where route.hasPrefix("GET contents/App/A.swift"): .text(200, "a\n")
            case let route where route.hasPrefix("GET contents/App/B.swift"): .text(200, "b2\n")
            case "POST pulls": .json(201, ["number": 1, "html_url": "https://github.com/o/r/pull/1"])
            default: .json(201, ["sha": base])
            }
        }
        defer { GitHubStub.unregister(server) }
        let offer = try #require(PullRequestOffer.make(
            manifest: two, edits: .since(.init(files: before, manifest: two), edited: after), prompts: []))

        await model(token: "ghp_ok", server: server).open(offer, title: "x")

        let body = try #require(server.requests.last?.json?["body"] as? String)
        #expect(body.contains("- `App/A.swift` (modified)"))
        #expect(!body.contains("App/B.swift"))
    }

    @Test(arguments: [false, true])
    func thePullRequestIsADraftOnlyWhenChosenAndTheChoiceIsKept(asDraft: Bool) async throws {
        let suite = "OuroborosTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = String(repeating: "1", count: 40)
        let server = GitHubStub.register { request in
            switch request.route {
            case "GET git/ref/heads/develop": .json(200, ["object": ["sha": base, "type": "commit"]])
            case "GET git/commits/\(base)": .json(200, ["tree": ["sha": base]])
            case let route where route.hasPrefix("GET contents/"): .text(200, "struct Item {}\n")
            case "POST pulls": .json(201, ["number": 1, "html_url": "https://github.com/o/r/pull/1"])
            default: .json(201, ["sha": base])
            }
        }
        defer { GitHubStub.unregister(server) }
        let first = model(token: "ghp_ok", server: server, defaults: defaults)
        #expect(!first.opensAsDraft)   // off until chosen
        if asDraft { first.opensAsDraft = true }
        let offer = try #require(self.offer(edited: edited, manifest: manifest))

        await first.open(offer, title: "x")

        #expect(server.requests.last?.json?["draft"] as? Bool == asDraft)
        #expect(model(token: "ghp_ok", server: server, defaults: defaults).opensAsDraft == asDraft)
    }

    @Test func theBodyNamesTheCommitTheEditsBeganFromNotTheCurrentBuilds() async throws {
        let base = String(repeating: "1", count: 40)
        let began = OuroborosManifest(repo: "o/r", baseBranch: "develop", baseCommit: String(repeating: "a", count: 40),
                                      sourcesRoot: manifest.sourcesRoot, paths: manifest.paths)
        let server = GitHubStub.register { request in
            switch request.route {
            case "GET git/ref/heads/develop": .json(200, ["object": ["sha": base, "type": "commit"]])
            case "GET git/commits/\(base)": .json(200, ["tree": ["sha": base]])
            case let route where route.hasPrefix("GET contents/"): .text(200, "struct Item {}\n")
            case "POST pulls": .json(201, ["number": 1, "html_url": "https://github.com/o/r/pull/1"])
            default: .json(201, ["sha": base])
            }
        }
        defer { GitHubStub.unregister(server) }
        // `manifest` is the updated build's (commit 999…); the edits began on `began`'s.
        let offer = try #require(PullRequestOffer.make(
            manifest: manifest, edits: .since(.init(files: bundled, manifest: began), edited: edited), prompts: []))

        await model(token: "ghp_ok", server: server).open(offer, title: "x")

        let body = try #require(server.requests.last?.json?["body"] as? String)
        #expect(body.contains("Built from \(began.baseCommit)"))
        #expect(!body.contains(manifest.baseCommit))
    }
}
