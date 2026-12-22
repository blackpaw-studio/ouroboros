// SPDX-License-Identifier: Apache-2.0
/// A version that couldn't go on, and the one that took its place without anybody asking.
public struct LeftVersion: Equatable, Sendable {
    public let number: Int
    public let backTo: Int
    /// It had been on screen, so it stopped. Otherwise it never started.
    public let hadDrawn: Bool

    public init(number: Int, backTo: Int, hadDrawn: Bool) { self.number = number; self.backTo = backTo; self.hadDrawn = hadDrawn }
}
