// SPDX-License-Identifier: Apache-2.0
import Foundation
import Observation

/// What is known about the isolation check, between launches and during them. `GuestLauncher` reports to it.
@MainActor @Observable
public final class IsolationGate {
    /// The last check that was finished, for what the app shows. It stays while the next launch is being checked.
    public private(set) var latest = IsolationCheck.notRun
    /// What may be relied on now: unknown from the moment a launch starts until that launch's own check is finished. Web
    /// access and packages go by this.
    public private(set) var outcome = IsolationOutcome.unknown
    /// Told about every finished check.
    @ObservationIgnored public var onCheck: (@MainActor (IsolationCheck) -> Void)?
    /// Told what `outcome` has become: as each launch starts, and when its check is finished.
    @ObservationIgnored public var onOutcome: (@MainActor (IsolationOutcome) -> Void)?

    public init() {}

    public func launchStarted() { become(.unknown) }

    public func finished(_ check: IsolationCheck) {
        latest = check
        onCheck?(check)
        become(check.outcome)
    }

    private func become(_ outcome: IsolationOutcome) {
        self.outcome = outcome
        onOutcome?(outcome)
    }
}
