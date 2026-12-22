// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Which versions the history strip shows when there are too many to pick by finger. The strip keeps every version;
/// this is a window onto them, at most `capacity` wide, that slides toward older or newer ones.
public struct StripWindow: Equatable, Sendable {
    /// At today's spacing this many fit and can still be told apart.
    public static let capacity = 51

    /// Every version number, oldest first.
    public let all: [Int]
    /// Index in `all` of the left end of the window.
    public private(set) var start: Int

    /// The window opens with `current` in the middle, or as near as the ends allow.
    public init(all: [Int], showing current: Int) {
        self.all = all
        let index = all.firstIndex(of: current) ?? max(all.count - 1, 0)
        start = Self.clamped(index - Self.capacity / 2, count: all.count)
    }

    public var visible: [Int] { all.isEmpty ? [] : Array(all[start..<(start + length)]) }
    /// How many versions lie beyond the left and the right end of the window.
    public var older: Int { start }
    public var newer: Int { all.count - start - length }

    private var length: Int { min(all.count, Self.capacity) }

    /// Moves toward newer for a positive `count`, older for a negative one, and stops at the ends.
    public mutating func slide(by count: Int) { start = Self.clamped(start + count, count: all.count) }

    /// Brings `version` into view if it isn't.
    public mutating func reveal(_ version: Int) {
        guard let index = all.firstIndex(of: version), !(start..<(start + length)).contains(index) else { return }
        start = Self.clamped(index - Self.capacity / 2, count: all.count)
    }

    private static func clamped(_ start: Int, count: Int) -> Int { max(0, min(start, count - min(count, capacity))) }

    // MARK: Holding at an edge

    /// How often the window moves while the finger rests at an end, in seconds.
    public static let tick = 0.05

    private static let slowest = 10.0, doubling = 0.4, fastest = 600.0

    /// A finger that lands at an end and lifts at once is picking the version it touched, not asking for more. Nothing
    /// slides until it has stayed this long.
    public static let edgeDelay = 0.3

    /// Versions per second after the finger has stayed at the edge for `seconds`. Nothing before `edgeDelay`; then it
    /// doubles every 0.4 s, so a short hold is gentle and the whole of a long history is crossed in about three seconds.
    public static func speed(heldFor seconds: Double) -> Double {
        guard seconds >= edgeDelay else { return 0 }
        return min(slowest * pow(2, (seconds - edgeDelay) / doubling), fastest)
    }

    /// How many versions to move in one `tick` (seconds): none before `edgeDelay`, then never none.
    public static func step(heldFor seconds: Double, tick: Double) -> Int {
        seconds < edgeDelay ? 0 : max(1, Int((speed(heldFor: seconds) * tick).rounded()))
    }
}
