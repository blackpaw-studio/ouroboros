// SPDX-License-Identifier: Apache-2.0
import Foundation

/// When "Reset to original" is offered: only while nothing else is going on, and not on the original itself.
public enum ResetRule {
    /// `original` is from `VersionStore.original(matching:)`. Nil means it has to be built first.
    public static func isOffered(phase: EditSession.Phase, activity: SwapCover.Activity?, isRecoveryPending: Bool, isExposed: Bool, current: Int?, original: Int?) -> Bool {
        guard let current, phase.isOver, activity == nil, !isRecoveryPending, !isExposed else { return false }
        return current != original
    }
}
