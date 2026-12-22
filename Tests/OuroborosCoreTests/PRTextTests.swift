// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

struct PRTextTests {
    /// 2026-12-21 03:30 UTC, which is still the 20th in New York.
    let now = Date(timeIntervalSince1970: 1797823800)
    let newYork = TimeZone(identifier: "America/New_York")!

    @Test func theBranchIsNamedByLocalDateAndTheFirstPrompt() {
        let name = PRText.branchName(firstPrompt: "Make the list badges bigger and rounder.", now: now,
                                     timeZone: newYork)

        #expect(name == "ouroboros/2026-12-20-make-the-list-badges-bigger-and-rounder")
        #expect(PRText.branchName(firstPrompt: "x", now: now, timeZone: TimeZone(identifier: "UTC")!)
            == "ouroboros/2026-12-21-x")
    }

    @Test func theSlugFoldsAccentsAndNeverEndsInADash() {
        #expect(PRText.slug("Café & Crème!!") == "cafe-creme")
        #expect(PRText.slug("  --Hello__World--  ") == "hello-world")
        let long = PRText.slug(String(repeating: "abcd ", count: 20))
        #expect(long.count <= PRText.maxSlug && !long.hasSuffix("-") && long.hasPrefix("abcd-abcd"))
    }

    @Test(arguments: ["", "   ", "🎉🎉", "!!!"])
    func aPromptWithNothingToSlugGivesEdit(_ prompt: String) {
        #expect(PRText.slug(prompt) == "edit")
    }

    @Test func noPromptStillNamesABranch() {
        #expect(PRText.branchName(firstPrompt: nil, now: now, timeZone: newYork) == "ouroboros/2026-12-20-edit")
    }

    @Test func collisionsTrySuffixesTwoThroughTwenty() {
        let candidates = PRText.branchCandidates("ouroboros/2026-12-20-x")

        #expect(candidates.count == 20)
        #expect(candidates.first == "ouroboros/2026-12-20-x")
        #expect(candidates[1] == "ouroboros/2026-12-20-x-2")
        #expect(candidates.last == "ouroboros/2026-12-20-x-20")
    }

    @Test func theTitleIsTheFirstLineOfTheFirstPromptCutAt72() {
        #expect(PRText.title(firstPrompt: "  Bigger badges\nand more detail  ") == "Bigger badges")
        let long = PRText.title(firstPrompt: String(repeating: "word ", count: 30))
        #expect(long.count <= PRText.maxTitle && long.hasSuffix("…"))
        #expect(PRText.title(firstPrompt: nil) == PRText.fallbackTitle)
        #expect(PRText.title(firstPrompt: "\n\n") == PRText.fallbackTitle)
    }

    @Test func theBodyListsPromptsFilesBuildAndBaseCommit() {
        let commit = String(repeating: "c", count: 40)
        let body = PRText.body(.init(prompts: ["Bigger badges.", "Rename the label\nto Most Recent."],
                                     changes: [.modified(path: "App/List/Item.swift", bundled: "a", edited: "b"),
                                               .added(path: "App/Badge.swift", contents: "c")],
                                     appName: "Example App", version: "0.1", build: "4", baseCommit: commit))

        #expect(body.contains("1. Bigger badges.\n2. Rename the label\n   to Most Recent."))
        #expect(body.contains("- `App/List/Item.swift` (modified)\n- `App/Badge.swift` (added)"))
        #expect(body.contains("Example App 0.1 (4)"))
        #expect(body.contains(commit))
        #expect(body.contains("Made on device with Ouroboros"))
    }

    @Test func aHugeChatStillFitsGitHubsBodyLimit() {
        let prompts = Array(repeating: String(repeating: "p", count: 5_000), count: 200)
        let body = PRText.body(.init(prompts: prompts, changes: [], appName: "A", version: "1", build: "1",
                                     baseCommit: String(repeating: "c", count: 40)))

        #expect(body.count <= PRText.maxBody)
        #expect(body.contains("Made on device with Ouroboros"))
    }
}
