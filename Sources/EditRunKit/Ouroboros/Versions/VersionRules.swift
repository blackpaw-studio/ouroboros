// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Which version comes before another.
public enum VersionRules {
    /// The version to go back to from `number`: the one it was made from. When that one is gone or damaged, the newest
    /// version older than it, else the newest one older than `number`. Nil when nothing older is usable. A damaged version
    /// isn't in `usable`, so give its `parent` when its record can still be read.
    public static func previous(of number: Int, in usable: [Version], parent: Int? = nil) -> Int? {
        before(number, in: usable.map(\.number), parent: parent ?? usable.first { $0.number == number }?.record.parent).first
    }

    /// Every version that could be gone back to from `number`, the best one first, for when each still has to be checked.
    static func before(_ number: Int, in numbers: [Int], parent: Int?) -> [Int] {
        let older = numbers.filter { $0 < number }.sorted(by: >)
        guard let parent else { return older }
        return older.filter { $0 <= parent } + older.filter { $0 > parent }
    }
}
