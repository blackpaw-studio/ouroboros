// SPDX-License-Identifier: Apache-2.0
import AgentKit
import EditRunKit

/// A build that one step stopped for a reason the agent can't fix.
///
/// AgentKit has one outcome for all of them. A reason from after the compile is marked (`AgentUnrunnableBuild`), so its card
/// doesn't blame the compiler, and the chat adds which step failed and the whole reason.
public enum ReloadFailure {
    /// AgentKit's label for the outcome, as it is saved with a request.
    private static let outcome = "build_unavailable"

    /// The reason the build gives, which the chat saves with the request: the step, then its own message.
    public static func reason(_ step: ReloadStep, _ message: String) -> String {
        let reason = prefix(step) + message
        return step == .compile ? reason : AgentUnrunnableBuild.reason(reason)
    }

    /// A reason without AgentKit's mark: the step, then its message.
    public static func unmarked(_ reason: String) -> String { AgentUnrunnableBuild.detail(in: reason) ?? reason }

    /// What to say about a request whose edit compiled but couldn't be signed or loaded; nil for any other.
    public static func notice(for request: AgentRequestSummary) -> String? {
        guard request.outcome == outcome, let reason = request.outcomeDetail.map(unmarked) else { return nil }
        if let message = message(of: .sign, in: reason) {
            return "Couldn't sign the edit. It compiled, but the new library couldn't be signed: \(message)"
        }
        if let message = message(of: .load, in: reason) {
            return "Couldn't load the edit. It compiled, but iOS didn't load the new library: \(message)"
        }
        return nil
    }

    private static func prefix(_ step: ReloadStep) -> String { "\(step.rawValue): " }

    private static func message(of step: ReloadStep, in reason: String) -> Substring? {
        reason.hasPrefix(prefix(step)) ? reason.dropFirst(prefix(step).count) : nil
    }
}
