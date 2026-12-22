// SPDX-License-Identifier: Apache-2.0
import Foundation

/// "Reset to original" when no saved version is the original any more. When one is, `go(to:)` opens it like any other.
extension SwapDriver {
    static var undoneFirst: String { "An earlier change was still being undone. It has been put back, so try again." }
    static var notUndone: String { "An earlier change couldn't be undone yet. Try again in a moment." }
    static var mendedFirst: String { "The saved copy of your calculator was damaged. It has been repaired, so try again." }
    static var notMended: String { "The saved copy of your calculator is damaged. Close the app and open it again to repair it." }

    /// The saved version that is `seed`, to open with `go(to:)`. Nil when it has to be built.
    public func original(matching seed: CalculatorSeed) async -> Int? {
        (try? await onDisk { $0.versions.original(matching: seed) }.get()) ?? nil
    }

    /// Carries out `EditSession.Effect.beginReset`. True when the original source is in place: build it, send `.agentEnded`
    /// with how that went, also after a Cancel, and then `swap` with `isOriginal`. When false the session knows already and
    /// everything is as it was.
    public func beginReset(_ id: EditSession.EditID, to seed: CalculatorSeed) async -> Bool {
        // Without a request, so nothing is ever offered again for it. The journal is first: undoing goes by it.
        if case .failure(let error) = await onDisk({ try $0.journal.begin(prompt: "") }) {
            _ = session(.beginFailed(id, reason: await reason(notBegun: id, error)))
            return false
        }
        guard case .failure(let error) = await onDisk({ try $0.versions.putOriginalInPlace(seed) }) else { return true }
        let ended = session(.agentEnded(id, .buildUnavailable(PlainReason.text(of: error)), sourceChanged: false))
        if ended.contains(.restoreSource(id)) { await restoreSource(id) }
        return false
    }

    /// What is in the way of a change is put right at once, so that Retry works. That withdraws this one.
    private func reason(notBegun id: EditSession.EditID, _ error: any Error) async -> String {
        switch error as? EditJournalError {
        case .recoveryPending:
            await restoreSource(id)
            return isRecoveryPending ? Self.notUndone : Self.undoneFirst
        case .noGoodVersion:
            await restoreSource(id)
            return isRecoveryPending ? Self.notMended : Self.mendedFirst
        default: return PlainReason.text(of: error)
        }
    }
}
