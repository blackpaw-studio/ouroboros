// SPDX-License-Identifier: Apache-2.0
import AgentKit
/// The file open in the editor, with the previews its text has now.
public struct PreviewFile: Equatable, Sendable {
    /// Project-relative, as in `PreviewSession.Target`.
    public let path: String
    public let previews: [PreviewBlock]
    /// A `#Preview` is half-typed. It's missing from `previews`, which can shift the others, and any build of the file
    /// fails with the error for it.
    public let hasUnclosedPreview: Bool

    public init(path: String, source: String) {
        self.path = path
        previews = PreviewScanner.scan(source)
        hasUnclosedPreview = MacroTraps.hasUnclosedPreview(source)
    }
}
