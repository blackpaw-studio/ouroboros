// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// What an Ouroboros edit brought in from outside, read from the snapshot store's general API.
extension AgentSnapshotStore {
    /// What came into the project from outside since it was as in `folder` (made by `write(to:)`). What can't be read there
    /// counts as having had no packages and no network.
    func outsideContent(since folder: URL?, log: [AgentLogEntry]) -> OutsideContent {
        let before = folder.flatMap { try? sourceFiles(in: $0) }.map { NetworkHint.uses(in: $0.values) } ?? []
        let new = networkUse.subtracting(before)
        return OutsideContent(log: log, packages: OutsideContent.packages(in: Self.pins(in: projectDirectory),
                                                                          since: folder.map(Self.pins(in:)) ?? PackagesResolved()),
                              startsUsing: new)
    }

    /// The project has packages, or Swift that names something that uses the internet.
    func usesOutsideContent() -> Bool { !Self.pins(in: projectDirectory).pins.isEmpty || !networkUse.isEmpty }

    private var networkUse: NetworkUse { NetworkHint.uses(in: currentSourceTexts()) }
}
