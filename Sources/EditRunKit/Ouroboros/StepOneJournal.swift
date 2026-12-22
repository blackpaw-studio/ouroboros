// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The journal as the app wrote it before it kept versions: its restore point is an agent checkpoint, and the build to go
/// back to is a copy in `Previous/`. Read once, to turn such an install into version 0.
public struct StepOneJournal: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case editing, swapping, done }

    public let checkpointID: Int
    public let phase: Phase
    public let prompt: String

    public init(checkpointID: Int, phase: Phase, prompt: String) {
        self.checkpointID = checkpointID; self.phase = phase; self.prompt = prompt
    }
}
