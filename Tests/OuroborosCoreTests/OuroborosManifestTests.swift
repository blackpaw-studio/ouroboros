// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

struct OuroborosManifestTests {
    private static let commit = String(repeating: "a", count: 40)

    private func manifest(repo: String = "example/app", baseBranch: String = "develop",
                          baseCommit: String = commit, sourcesRoot: String = "App",
                          paths: [String: String] = ["Item.swift": "App/List/Item.swift", "Root.swift": "App/Root.swift"],
                          schema: Int = 1) -> OuroborosManifest {
        OuroborosManifest(schema: schema, repo: repo, baseBranch: baseBranch, baseCommit: baseCommit,
                          sourcesRoot: sourcesRoot, paths: paths)
    }

    private let bundledNames: Set<String> = ["Item.swift", "Root.swift"]

    @Test func theBuildScriptsJSONDecodes() throws {
        let json = """
            {"baseBranch": "develop", "baseCommit": "\(Self.commit)", "paths": {"Item.swift": "App/List/Item.swift",
             "Root.swift": "App/Root.swift"}, "repo": "example/app", "schema": 1, "sourcesRoot": "App"}
            """

        let decoded = try OuroborosManifest.decode(Data(json.utf8))

        #expect(decoded == manifest())
        #expect(decoded.validated(bundledNames: bundledNames) == decoded)
    }

    @Test func aRepoPathComesFromTheManifestAndANewFileGoesUnderTheSourcesRoot() {
        let manifest = manifest()

        #expect(manifest.repoPath(for: "Item.swift") == "App/List/Item.swift")
        #expect(manifest.repoPath(for: "New.swift") == "App/New.swift")
        #expect(self.manifest(sourcesRoot: "", paths: ["Item.swift": "Item.swift", "Root.swift": "Root.swift"])
            .repoPath(for: "New.swift") == "New.swift")
    }

    @Test func aNameSetThatDiffersFromTheBundleIsRefused() {
        #expect(manifest().validationProblem(bundledNames: ["Item.swift"]) != nil)
        #expect(manifest().validationProblem(bundledNames: ["Item.swift", "Root.swift", "Extra.swift"]) != nil)
        #expect(manifest().validated(bundledNames: ["Item.swift"]) == nil)
    }

    @Test(arguments: ["/App/Root.swift", "App/../Root.swift", "App/Root.txt", "App//Root.swift", "Other/Root.swift",
                      "App/./Root.swift", "App/Moved.swift", "App\\Root.swift"])
    func anUnsafeOrMismatchedPathIsRefused(_ path: String) {
        let paths = ["Item.swift": "App/List/Item.swift", "Root.swift": path]

        #expect(manifest(paths: paths).validationProblem(bundledNames: bundledNames) != nil)
    }

    @Test(arguments: ["/\u{0301}App/Root.swift", "App\\\u{0301}/Root.swift", "App/Ro\u{0}\u{0301}ot.swift"])
    func aSlashBackslashOrNulBehindACombiningMarkIsUnsafe(_ path: String) {
        #expect(!OuroborosManifest.isSafeRelativePath(path))
    }

    @Test func twoNamesWithOneRepoPathAreRefused() {
        let paths = ["Item.swift": "App/Item.swift", "Root.swift": "App/Item.swift"]

        #expect(manifest(paths: paths).validationProblem(bundledNames: bundledNames) != nil)
    }

    @Test(arguments: ["app", "a/b/c", "owner/..", "-owner/name", "owner/na me", "owner/"])
    func anInvalidRepoIsRefused(_ repo: String) {
        #expect(manifest(repo: repo).validationProblem(bundledNames: bundledNames) != nil)
    }

    @Test(arguments: ["", "has space", "a..b", "-x", "ends/", "x.lock", "a~b", "a:b"])
    func anInvalidBaseBranchIsRefused(_ branch: String) {
        #expect(manifest(baseBranch: branch).validationProblem(bundledNames: bundledNames) != nil)
    }

    @Test func anInvalidCommitSourcesRootOrSchemaIsRefused() {
        #expect(manifest(baseCommit: "abc").validationProblem(bundledNames: bundledNames) != nil)
        #expect(manifest(baseCommit: String(repeating: "g", count: 40)).validationProblem(bundledNames: bundledNames) != nil)
        #expect(manifest(sourcesRoot: "../App").validationProblem(bundledNames: bundledNames) != nil)
        #expect(manifest(sourcesRoot: "/App").validationProblem(bundledNames: bundledNames) != nil)
        #expect(manifest(schema: 2).validationProblem(bundledNames: bundledNames) != nil)
    }

    @Test func aMissingManifestLoadsAsNoneAndAnUnreadableOneAsAProblem() throws {
        let temp = try TempDirectory()

        #expect(OuroborosManifest.load(from: temp.url, bundledNames: bundledNames) == .none)

        try Data("{not json".utf8).write(to: temp.url.appendingPathComponent(OuroborosManifest.fileName))
        guard case .unusable = OuroborosManifest.load(from: temp.url, bundledNames: bundledNames) else {
            Issue.record("an unreadable manifest should be unusable")
            return
        }
    }

    @Test func aValidManifestLoads() throws {
        let temp = try TempDirectory()
        try JSONEncoder().encode(manifest()).write(to: temp.url.appendingPathComponent(OuroborosManifest.fileName))

        #expect(OuroborosManifest.load(from: temp.url, bundledNames: bundledNames) == .valid(manifest()))
    }
}
