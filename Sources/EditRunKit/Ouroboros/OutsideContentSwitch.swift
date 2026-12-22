// SPDX-License-Identifier: Apache-2.0
import Foundation
import Observation

/// The one switch for everything that brings in what other people wrote: downloads, web pages, web search and packages. Off
/// until the app has confirmed that the calculator can't read the AI's key, because what comes in can steer the code the AI
/// writes, and a package is other people's code inside the calculator.
///
/// The check (`IsolationGate`) runs each time the calculator opens and reports here, with `checked(_:)`. Nothing else turns the switch on. An
/// edit reads `isOn` once, as it starts.
@MainActor @Observable
public final class OutsideContentSwitch {
    /// What the check found, and `unknown` from the moment a launch starts until its own check is finished.
    public typealias Outcome = IsolationOutcome

    public private(set) var outcome = Outcome.unknown
    private let isForced: Bool

    public init() { isForced = false }

    #if DEBUG
    /// Simulator runs only: on, whatever the check says.
    public init(forcedOn: Bool) { isForced = forcedOn }
    #endif

    /// Takes the newest outcome. An earlier `separate` doesn't outlive a later check that found something else.
    public func checked(_ outcome: Outcome) { self.outcome = outcome }

    /// Why it is off, for Settings. Nil while it is on.
    public var offReason: String? {
        guard !isOn else { return nil }
        return outcome == .exposed ? IsolationCopy.offWhileExposed : IsolationCopy.offUntilConfirmed
    }

    public var isOn: Bool { isForced || outcome == .separate }
}
