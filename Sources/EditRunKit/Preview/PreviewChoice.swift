// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// Which `#Preview` of each file the user picked, kept for the session.
public struct PreviewChoice: Equatable, Sendable {
    private struct Pick: Equatable, Sendable {
        let name: String?
        let index: Int
    }

    private let picks: [String: Pick]

    public init() { self.init(picks: [:]) }

    private init(picks: [String: Pick]) { self.picks = picks }

    public func picking(_ block: PreviewBlock, in file: String) -> PreviewChoice {
        PreviewChoice(picks: picks.merging([file: Pick(name: block.name, index: block.index)]) { _, new in new })
    }

    /// The preview to show for `file`, given the previews it has now; nil when it has none.
    public func target(in file: String, of blocks: [PreviewBlock]) -> PreviewSession.Target? {
        (picks[file].flatMap { Self.find($0, in: blocks) } ?? blocks.first)
            .map { PreviewSession.Target(file: file, index: $0.index) }
    }

    /// By name, since edits move previews around; by index when the pick is unnamed or was renamed, or when several
    /// share its name.
    private static func find(_ pick: Pick, in blocks: [PreviewBlock]) -> PreviewBlock? {
        let sameIndex = blocks.first { $0.index == pick.index }
        guard let name = pick.name, sameIndex?.name != name else { return sameIndex }
        return blocks.first { $0.name == name } ?? sameIndex
    }
}
