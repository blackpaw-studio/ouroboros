// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
@testable import EditRunKit

@Suite struct PreviewChoiceTests {
    /// Previews with these names, in source order.
    func blocks(_ names: String?...) -> [PreviewBlock] {
        names.enumerated().map { PreviewBlock(index: $0, name: $1, line: $0 + 1, macroRange: 0..<0, bodyRange: 0..<0) }
    }

    func chosen(_ choice: PreviewChoice, _ blocks: [PreviewBlock], file: String = "A.swift") -> Int? {
        choice.target(in: file, of: blocks)?.index
    }

    @Test func theFirstPreviewIsTheDefault() {
        #expect(PreviewChoice().target(in: "A.swift", of: blocks("Light", "Dark")) == .init(file: "A.swift", index: 0))
        #expect(chosen(PreviewChoice(), []) == nil)
    }

    @Test func eachFileRemembersItsOwnPick() {
        let two = blocks("Light", "Dark")
        let choice = PreviewChoice().picking(two[1], in: "A.swift")
        #expect(chosen(choice, two) == 1)
        #expect(chosen(choice, two, file: "B.swift") == 0)
    }

    @Test func aNamedPickFollowsItsNameWhenPreviewsMove() {
        let choice = PreviewChoice().picking(blocks("Light", "Dark")[1], in: "A.swift")
        #expect(chosen(choice, blocks("New", "Light", "Dark")) == 2)
    }

    @Test func aRenamedOrUnnamedPickFallsBackToItsIndex() {
        let named = PreviewChoice().picking(blocks("Light", "Dark")[1], in: "A.swift")
        #expect(chosen(named, blocks("Light", "Night")) == 1)
        let unnamed = PreviewChoice().picking(blocks(nil, nil)[1], in: "A.swift")
        #expect(chosen(unnamed, blocks(nil, nil)) == 1)
    }

    @Test func ofTwoPreviewsWithOneNameThePickedOneStaysPicked() {
        let same = blocks("Row", "Row")
        #expect(chosen(PreviewChoice().picking(same[1], in: "A.swift"), same) == 1)
    }

    @Test func aPickThatIsGoneFallsBackToTheFirstPreview() {
        let choice = PreviewChoice().picking(blocks("Light", "Dark")[1], in: "A.swift")
        #expect(chosen(choice, blocks("Light")) == 0)
    }
}
