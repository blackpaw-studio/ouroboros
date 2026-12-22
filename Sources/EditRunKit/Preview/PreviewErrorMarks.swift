// SPDX-License-Identifier: Apache-2.0
import AgentKit
/// The errors whose lines a preview's failed build may have marked in the editor. Only a build takes a mark away: the pane
/// also stops listing errors when another file opens (tapping one there does that), when it pauses and when it closes.
public struct PreviewErrorMarks: Equatable, Sendable {
    private var marked: [Diagnostic] = []

    public init() {}

    /// The marks after the pane changed to `display`, and the errors that lost theirs.
    public func after(_ display: PreviewPaneDisplay?) -> (marks: Self, gone: [Diagnostic]) {
        guard let errors = Self.buildResult(display) else { return (self, []) }
        var next = self
        next.marked = errors
        return (next, marked.filter { !errors.contains($0) })
    }

    /// What a finished build reported; nil when the pane doesn't show one. A new preview starting is the sign of one that
    /// worked: `live` isn't, the preview may be older than the errors.
    private static func buildResult(_ display: PreviewPaneDisplay?) -> [Diagnostic]? {
        switch display?.status {
        case .buildFailed(_, let errors): errors
        case .starting: []
        default: nil
        }
    }
}
