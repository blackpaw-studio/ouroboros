// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Maps a finger on the history strip to a version. Pure geometry: the strip shows `versions` oldest first, the oldest
/// at the left end and the newest at the right. The answer is a version number, not a position, so gaps left by pruned
/// versions don't matter. Past an end, the end version stays selected. Sliding far off the strip vertically cancels, so
/// letting go there launches nothing.
public struct ScrubMap: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case version(Int), cancel }

    /// How far above or below the strip a finger may wander before it counts as sliding off.
    public static let verticalSlop: Double = 60

    public let versions: [Int]
    public let width: Double
    public let height: Double

    /// `versions` are the numbers shown on the strip, oldest first.
    public init(versions: [Int], width: Double, height: Double) {
        self.versions = versions; self.width = width; self.height = height
    }

    public func outcome(x: Double, y: Double) -> Outcome {
        guard !versions.isEmpty, width > 0 else { return .cancel }
        guard y >= -Self.verticalSlop, y <= height + Self.verticalSlop else { return .cancel }
        // Equal-width bins, so every version owns a slice of the strip and the two ends land on the first and last.
        let index = Int((x / width * Double(versions.count)).rounded(.down))
        return .version(versions[min(max(index, 0), versions.count - 1)])
    }
}
