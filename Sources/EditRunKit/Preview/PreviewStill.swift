// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What the preview pane keeps on screen while a refreshed preview's guest starts. The guest is composited out of
/// process and shows black from its launch until its first frame (about two seconds), so the pane covers it with the
/// last picture of the old preview, or a plain placeholder when there is none, until the new guest has drawn.
///
/// Pure: `reduce` returns the next state and what the owner has to do. The picture is taken while the compiler runs, so
/// it adds no wait, and only from a guest that has drawn (a guest that hasn't would answer with its black).
public enum PreviewStill {
    /// The longest the cover stays up if no guest ever draws. A launch that fails ends the cover sooner.
    public static let coverTimeout: Duration = .seconds(10)

    public struct State: Equatable, Sendable {
        /// The live preview guest has drawn its first frame.
        public var isGuestDrawn = false
        public var isCapturing = false
        public var isCovering = false
        /// A refresh is compiling and no launch has started from it yet.
        public var isBuilding = false
        /// The old preview's picture (PNG): what the cover shows. Nil with the cover up means the placeholder.
        public var picture: Data?
        /// Names the capture and the timeout in flight; each launch and each capture request takes a new one.
        var ticket = 0

        public init() {}
    }

    public enum Event: Equatable, Sendable {
        /// A preview guest drew its first frame.
        case guestDrawn
        /// A refresh started compiling.
        case buildStarted
        /// The compile ended without a launch following (it failed, or was discarded). A launch is `launching`.
        case buildEnded
        /// The picture asked for by `capture(ticket)`; nil when there was none (timeout, blank, no guest).
        case captured(Data?, ticket: Int)
        /// A new preview guest is being launched in place of the old one.
        case launching
        /// No preview guest is launching or running: it ended, failed to start, or the pane closed.
        case guestEnded
        case timedOut(ticket: Int)
    }

    public enum Effect: Equatable, Sendable {
        case capture(ticket: Int)
        case startTimeout(ticket: Int)
        case cancelTimeout
    }

    public static func reduce(_ state: State, _ event: Event) -> (State, [Effect]) {
        var next = state
        switch event {
        case .guestDrawn:
            var drawn = State(ticket: state.ticket, isGuestDrawn: true)
            drawn.isBuilding = state.isBuilding
            // A refresh that began while this guest was still starting has had nothing to photograph until now.
            guard drawn.isBuilding else { return (drawn, [.cancelTimeout]) }
            drawn.ticket += 1
            drawn.isCapturing = true
            return (drawn, [.cancelTimeout, .capture(ticket: drawn.ticket)])
        case .buildStarted:
            next.isBuilding = true
            // An earlier build's picture is stale; the cover's own is the one a launch is already holding.
            if !state.isCovering { next.picture = nil }
            guard state.isGuestDrawn, !state.isCovering, !state.isCapturing else { return (next, []) }
            next.ticket += 1
            next.isCapturing = true
            return (next, [.capture(ticket: next.ticket)])
        case .captured(let picture, let ticket):
            // A launch since asking makes the answer the new guest's, or nobody's.
            guard state.isCapturing, !state.isCovering, ticket == state.ticket else { return (state, []) }
            next.isCapturing = false
            next.picture = picture
            return (next, [])
        case .buildEnded:
            next.isBuilding = false
            return (next, [])
        case .launching:
            next.isBuilding = false
            next.ticket += 1
            next.isGuestDrawn = false
            next.isCapturing = false
            next.isCovering = true
            return (next, [.startTimeout(ticket: next.ticket)])
        case .guestEnded:
            return (State(ticket: state.ticket), [.cancelTimeout])
        case .timedOut(let ticket):
            guard state.isCovering, ticket == state.ticket else { return (state, []) }
            return (State(ticket: state.ticket), [])
        }
    }
}

private extension PreviewStill.State {
    init(ticket: Int, isGuestDrawn: Bool = false) {
        self.init()
        self.ticket = ticket
        self.isGuestDrawn = isGuestDrawn
    }
}
