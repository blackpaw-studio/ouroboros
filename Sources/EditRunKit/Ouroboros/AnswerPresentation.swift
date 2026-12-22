// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Where the sheet with the whole answer, or the question about a new version, is. The pill can ask for it while the prompt sheet is up, and SwiftUI can't
/// present one sheet over another that is on its way out, so the ask waits for the prompt to go. Until the sheet has
/// really appeared it may still be dropped, so every stage is undone by `clear`, and a sheet that never shows times out.
/// While anything but `closed`, the screen is held: no swap starts and the prompt doesn't open.
public struct AnswerPresentation: Equatable, Sendable {
    public enum Stage: Equatable, Sendable { case closed, waitingForPrompt, presenting, shown }

    public private(set) var stage = Stage.closed
    /// Nobody asked for it, so a tap may have been meant for what it covers.
    private var isByItself = false
    private var takesAnswersFrom: ContinuousClock.Instant?

    /// From when it starts to slide in, which takes about half a second: so it has been in sight for about one.
    static let strayTaps: Duration = .milliseconds(1500)

    public init() {}

    public var isHolding: Bool { stage != .closed }
    /// What the sheet's binding reads.
    public var isPresented: Bool { stage == .presenting || stage == .shown }

    /// Whether a tap on one of its buttons counts. Not while it may be a stray one.
    public func takesAnswers(at now: ContinuousClock.Instant) -> Bool {
        isByItself ? takesAnswersFrom.map { now >= $0 } ?? false : true
    }

    /// Returns whether the prompt has to be closed first.
    public mutating func show(isPromptUp: Bool, byItself: Bool = false) -> Bool {
        guard stage == .closed else { return false }
        isByItself = byItself
        stage = isPromptUp ? .waitingForPrompt : .presenting
        return isPromptUp
    }

    /// The prompt has finished closing.
    public mutating func promptGone() { if stage == .waitingForPrompt { stage = .presenting } }
    /// The sheet is on screen. With VoiceOver a tap chooses before it presses, so none is stray.
    public mutating func appeared(at now: ContinuousClock.Instant = .now, isVoiceOverOn: Bool = false) {
        guard stage == .presenting else { return }
        stage = .shown
        takesAnswersFrom = isVoiceOverOn ? now : now + Self.strayTaps
    }
    /// It was asked for and never appeared, or the prompt it waited for never finished closing.
    public mutating func presentationTimedOut() { if stage == .presenting || stage == .waitingForPrompt { clear() } }
    /// The reader is done, or the message it showed has moved on.
    public mutating func clear() { self = AnswerPresentation() }
}
