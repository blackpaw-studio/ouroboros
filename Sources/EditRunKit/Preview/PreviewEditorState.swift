// SPDX-License-Identifier: Apache-2.0
/// What the preview follows on the project screen.
public struct PreviewEditorState: Equatable, Sendable {
    /// The open file; nil when none is.
    public let path: String?
    /// Goes up with every change to the project's files or settings.
    public let revision: Int
    public let isAgentWorking: Bool

    public init(path: String?, revision: Int, isAgentWorking: Bool) {
        self.path = path
        self.revision = revision
        self.isAgentWorking = isAgentWorking
    }
}

/// The pane header's one line.
public enum PreviewNotice {
    public static let paused = "Paused"
    public static let pausedOutOfDate = "Paused · out of date"
    public static let agentWorking = "Paused while the agent works"
}

extension PreviewSession.State {
    /// Why the preview isn't keeping up with the source; nil when it is.
    public var notice: String? {
        guard let pane else { return nil }
        if isAgentWorking { return PreviewNotice.agentWorking }
        if let failure = pane.failureNotice { return failure }
        guard pane.pause == .user else { return nil }
        return isOutOfDate ? PreviewNotice.pausedOutOfDate : PreviewNotice.paused
    }
}
