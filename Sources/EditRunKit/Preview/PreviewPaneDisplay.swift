// SPDX-License-Identifier: Apache-2.0
import AgentKit
/// What the preview pane shows: one status for its header, and whether the guest or a message fills it.
public struct PreviewPaneDisplay: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// The open file has no `#Preview`.
        case noPreviews
        case building
        /// Launched, with no first frame yet.
        case starting
        case live
        /// The last build's errors. They stay while the next build runs, so the pane doesn't flicker as the user types.
        case buildFailed(summary: String, errors: [Diagnostic])
        case paused(isOutOfDate: Bool)
        case agentWorking
        /// The last preview build took the app down.
        case pausedAfterCrash
        case stopped(GuestSession.ExitReason)
    }

    public let status: Status
    /// A preview runs (or is starting) and fills the pane, whatever the status says about the source.
    public let showsGuest: Bool
    /// Something new is on its way to the screen.
    public let isBusy: Bool

    public init(status: Status, showsGuest: Bool, isBusy: Bool) {
        self.status = status
        self.showsGuest = showsGuest
        self.isBusy = isBusy
    }

    /// The failed build's errors; none for any other status, and none for a failure without a compiler error.
    public var errors: [Diagnostic] {
        guard case .buildFailed(_, let errors) = status else { return [] }
        return errors
    }
}

extension PreviewSession.State {
    /// Nil while the pane is closed.
    public var display: PreviewPaneDisplay? {
        guard let pane else { return nil }
        let status = status(of: pane)
        return PreviewPaneDisplay(status: status, showsGuest: pane.guest != nil,
                                  isBusy: isBuildWanted || pane.guest?.hasDrawn == false)
    }

    /// A build runs whose result will be shown. A discarded one only keeps the compiler busy.
    private var isBuildWanted: Bool { build.map { !$0.isDiscarded } ?? false }

    /// Most important first: what holds the preview back, what went wrong, then what it is doing.
    private func status(of pane: PreviewSession.Pane) -> PreviewPaneDisplay.Status {
        if pane.pause == .afterCrash { return .pausedAfterCrash }
        if isAgentWorking { return .agentWorking }
        if case .buildFailed(let summary, let errors)? = pane.problem {
            return .buildFailed(summary: summary, errors: errors.filter { $0.severity == .error })
        }
        if pane.target == nil { return .noPreviews }
        // Asked for by name, so it builds even while paused.
        if isBuildWanted, pane.isRequested || pane.pause == nil { return .building }
        if case .ended(let reason)? = pane.problem, !pane.isRequested { return .stopped(reason) }
        if pane.pause == .user { return .paused(isOutOfDate: isOutOfDate || pane.guest == nil) }
        guard let guest = pane.guest else { return .building }
        return guest.hasDrawn ? .live : .starting
    }
}

extension PreviewPaneDisplay.Status {
    /// The header's line under the preview's name.
    public var text: String {
        switch self {
        case .noPreviews: "No previews"
        case .building: "Building…"
        case .starting: "Starting…"
        case .live: "Live"
        case .buildFailed(let summary, _): "Build failed — \(summary)"
        case .paused(let isOutOfDate): isOutOfDate ? PreviewNotice.pausedOutOfDate : PreviewNotice.paused
        case .agentWorking: PreviewNotice.agentWorking
        case .pausedAfterCrash: PreviewNotice.paused
        case .stopped: "Stopped"
        }
    }
}
