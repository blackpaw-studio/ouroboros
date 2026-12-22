// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

struct GitHubTokenTests {
    @Test func aPastedTokenLosesSurroundingWhitespace() {
        #expect(GitHubToken.cleaned("  github_pat_11ABC_def\n") == "github_pat_11ABC_def")
    }

    @Test(arguments: ["", "   ", "has space", "tab\tinside", "naïve", String(repeating: "a", count: 300)])
    func somethingThatCantBeATokenIsRefused(_ raw: String) {
        #expect(GitHubToken.cleaned(raw) == nil)
    }

    @Test func theStoreSavesReadsAndDeletes() throws {
        let store = InMemoryGitHubToken()
        #expect(try store.readToken() == nil)

        try store.saveToken("ghp_x")
        #expect(try store.readToken() == "ghp_x")

        try store.deleteToken()
        #expect(try store.readToken() == nil)
    }
}
